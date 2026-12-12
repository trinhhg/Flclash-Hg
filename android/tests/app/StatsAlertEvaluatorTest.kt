package com.follow.clash.stats

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.util.Calendar
import java.util.TimeZone

class StatsAlertEvaluatorTest {
    private val gib = 1024L * 1024L * 1024L

    private fun utcMs(year: Int, month: Int, day: Int, hour: Int, minute: Int): Long {
        val cal = Calendar.getInstance(TimeZone.getTimeZone("UTC"))
        cal.set(year, month - 1, day, hour, minute, 0)
        cal.set(Calendar.MILLISECOND, 0)
        return cal.timeInMillis
    }

    private fun sampleSub() = WorkerSubConfig(
        id = "sub-alert",
        name = "Alpha 1TB",
        url = "https://panel.example.com/sub?token=synthetic",
        enabled = true,
        smartAlertsEnabled = true,
    )

    @Test
    fun `isInQuietHours handles overnight, same-day, boundary, and equal windows`() {
        // UTC+7 (420m) 23:00..07:00 overnight -> UTC 16:00..00:00
        val at2259Local = utcMs(2026, 12, 12, 15, 59)
        val at2300Local = utcMs(2026, 12, 12, 16, 0)
        val at0230Local = utcMs(2026, 12, 12, 19, 30)
        val at0659Local = utcMs(2026, 12, 12, 23, 59)
        val at0700Local = utcMs(2026, 12, 13, 0, 0)

        assertFalse(StatsAlertEvaluator.isInQuietHours(at2259Local, 420, 23 * 60, 7 * 60))
        assertTrue(StatsAlertEvaluator.isInQuietHours(at2300Local, 420, 23 * 60, 7 * 60))
        assertTrue(StatsAlertEvaluator.isInQuietHours(at0230Local, 420, 23 * 60, 7 * 60))
        assertTrue(StatsAlertEvaluator.isInQuietHours(at0659Local, 420, 23 * 60, 7 * 60))
        assertFalse(StatsAlertEvaluator.isInQuietHours(at0700Local, 420, 23 * 60, 7 * 60))

        // Same-day window 09:00..17:00 UTC+0
        val sDay0859 = utcMs(2026, 12, 12, 8, 59)
        val sDay0900 = utcMs(2026, 12, 12, 9, 0)
        val sDay1700 = utcMs(2026, 12, 12, 17, 0)
        assertFalse(StatsAlertEvaluator.isInQuietHours(sDay0859, 0, 9 * 60, 17 * 60))
        assertTrue(StatsAlertEvaluator.isInQuietHours(sDay0900, 0, 9 * 60, 17 * 60))
        assertFalse(StatsAlertEvaluator.isInQuietHours(sDay1700, 0, 9 * 60, 17 * 60))

        // Equal start/end means disabled
        assertFalse(StatsAlertEvaluator.isInQuietHours(sDay0900, 0, 9 * 60, 9 * 60))
    }

    @Test
    fun `evaluateSuccess triggers quota threshold once and resets on counter reset`() {
        val cfg = WorkerConfigPayload(
            smartAlertsEnabled = true,
            quotaAlertEnabled = true,
            quotaAlertThresholds = listOf(80, 90, 95),
        )
        val sub = sampleSub()
        val t0 = utcMs(2026, 12, 12, 10, 0)

        // Crosses 80% and 90% -> fires highest (90%) once
        val out1 = StatsAlertEvaluator.evaluateSuccess(
            sub = sub,
            prevState = WorkerSubState(),
            newUp = 0L,
            newDown = 920L * gib,
            newTotal = 1000L * gib,
            newExpireEpochSec = 0L,
            prevSuccessMs = null,
            currMs = t0,
            currDayKey = "2026-12-12",
            resetDetected = false,
            deltaBytes = 0L,
            config = cfg,
        )
        assertEquals(1, out1.alerts.size)
        assertEquals(SmartAlertKind.QUOTA_THRESHOLD, out1.alerts.single().kind)
        assertTrue(out1.alerts.single().isCritical)
        assertEquals(90, out1.nextAlertedQuotaThreshold)

        // Still at 92% -> no duplicate alert
        val out2 = StatsAlertEvaluator.evaluateSuccess(
            sub = sub,
            prevState = WorkerSubState(lastAlertedQuotaThreshold = out1.nextAlertedQuotaThreshold),
            newUp = 0L,
            newDown = 920L * gib,
            newTotal = 1000L * gib,
            newExpireEpochSec = 0L,
            prevSuccessMs = t0,
            currMs = t0 + 30 * 60_000L,
            currDayKey = "2026-12-12",
            resetDetected = false,
            deltaBytes = 0L,
            config = cfg,
        )
        assertTrue(out2.alerts.isEmpty())
        assertEquals(90, out2.nextAlertedQuotaThreshold)

        // Counter resets to 10% -> re-arms threshold tracking
        val outReset = StatsAlertEvaluator.evaluateSuccess(
            sub = sub,
            prevState = WorkerSubState(lastAlertedQuotaThreshold = out2.nextAlertedQuotaThreshold),
            newUp = 0L,
            newDown = 100L * gib,
            newTotal = 1000L * gib,
            newExpireEpochSec = 0L,
            prevSuccessMs = t0 + 30 * 60_000L,
            currMs = t0 + 60 * 60_000L,
            currDayKey = "2026-12-12",
            resetDetected = true,
            deltaBytes = 100L * gib,
            config = cfg,
        )
        assertTrue(outReset.alerts.isEmpty())
        assertNull(outReset.nextAlertedQuotaThreshold)
    }

    @Test
    fun `evaluateSuccess triggers expiry once per day and enforces spike cooldown and min elapsed`() {
        val nowMs = utcMs(2026, 12, 12, 10, 0)
        val expireIn3DaysSec = (nowMs + 3L * StatsTimeMath.MS_PER_DAY) / 1000L
        val cfg = WorkerConfigPayload(
            smartAlertsEnabled = true,
            quotaAlertEnabled = false,
            expiryAlertEnabled = true,
            expiryAlertDays = 7,
            spikeAlertEnabled = true,
            spikeAlertGbPerHour = 10.0,
        )
        val sub = sampleSub()

        // 30 minutes elapsed, +15 GiB = 30 GB/h -> triggers both EXPIRY_SOON and TRAFFIC_SPIKE
        val first = StatsAlertEvaluator.evaluateSuccess(
            sub = sub,
            prevState = WorkerSubState(),
            newUp = 0L,
            newDown = 50L * gib,
            newTotal = 1000L * gib,
            newExpireEpochSec = expireIn3DaysSec,
            prevSuccessMs = nowMs - 30 * 60_000L,
            currMs = nowMs,
            currDayKey = "2026-12-12",
            resetDetected = false,
            deltaBytes = 15L * gib,
            config = cfg,
        )
        assertEquals(
            setOf(SmartAlertKind.EXPIRY_SOON, SmartAlertKind.TRAFFIC_SPIKE),
            first.alerts.map { it.kind }.toSet(),
        )
        assertEquals("2026-12-12", first.nextExpiryAlertDayKey)
        assertEquals(nowMs, first.nextSpikeAlertAtMs)

        // 20 minutes later: same day dedupes expiry; 1h cooldown dedupes spike
        val cooledDown = StatsAlertEvaluator.evaluateSuccess(
            sub = sub,
            prevState = WorkerSubState(
                lastExpiryAlertDayKey = first.nextExpiryAlertDayKey,
                lastSpikeAlertAtMs = first.nextSpikeAlertAtMs,
            ),
            newUp = 0L,
            newDown = 65L * gib,
            newTotal = 1000L * gib,
            newExpireEpochSec = expireIn3DaysSec,
            prevSuccessMs = nowMs,
            currMs = nowMs + 20 * 60_000L,
            currDayKey = "2026-12-12",
            resetDetected = false,
            deltaBytes = 15L * gib,
            config = cfg,
        )
        assertTrue(cooledDown.alerts.isEmpty())

        // Short < 5m elapsed does not trigger spike even after cooldown
        val tooShort = StatsAlertEvaluator.evaluateSuccess(
            sub = sub,
            prevState = WorkerSubState(lastExpiryAlertDayKey = "2026-12-12"),
            newUp = 0L,
            newDown = 70L * gib,
            newTotal = 1000L * gib,
            newExpireEpochSec = expireIn3DaysSec,
            prevSuccessMs = nowMs + 90 * 60_000L,
            currMs = nowMs + 92 * 60_000L,
            currDayKey = "2026-12-12",
            resetDetected = false,
            deltaBytes = 5L * gib,
            config = cfg,
        )
        assertTrue(tooShort.alerts.isEmpty())

        // Respects per-sub smartAlertsEnabled = false
        val disabledSub = StatsAlertEvaluator.evaluateSuccess(
            sub = sub.copy(smartAlertsEnabled = false),
            prevState = WorkerSubState(),
            newUp = 0L,
            newDown = 990L * gib,
            newTotal = 1000L * gib,
            newExpireEpochSec = expireIn3DaysSec,
            prevSuccessMs = nowMs - 30 * 60_000L,
            currMs = nowMs,
            currDayKey = "2026-12-12",
            resetDetected = false,
            deltaBytes = 50L * gib,
            config = cfg,
        )
        assertTrue(disabledSub.alerts.isEmpty())
    }

    @Test
    fun `evaluateAuthFailure alerts after two non-WAF 403 errors and ignores WAF challenges`() {
        val cfg = WorkerConfigPayload(
            smartAlertsEnabled = true,
            revokedAlertEnabled = true,
        )
        val sub = sampleSub()
        val nowMs = utcMs(2026, 12, 12, 12, 0)

        val wafBlocked = StatsAlertEvaluator.evaluateAuthFailure(
            sub = sub,
            prevState = WorkerSubState(consecutiveAuthErrors = 1),
            httpStatus = 403,
            wafDetected = true,
            currMs = nowMs,
            currDayKey = "2026-12-12",
            config = cfg,
        )
        assertEquals(0, wafBlocked.nextConsecutiveAuthErrors)
        assertTrue(wafBlocked.alerts.isEmpty())

        val firstNonWaf = StatsAlertEvaluator.evaluateAuthFailure(
            sub = sub,
            prevState = WorkerSubState(),
            httpStatus = 403,
            wafDetected = false,
            currMs = nowMs,
            currDayKey = "2026-12-12",
            config = cfg,
        )
        assertEquals(1, firstNonWaf.nextConsecutiveAuthErrors)
        assertTrue(firstNonWaf.alerts.isEmpty())

        val secondNonWaf = StatsAlertEvaluator.evaluateAuthFailure(
            sub = sub,
            prevState = WorkerSubState(consecutiveAuthErrors = firstNonWaf.nextConsecutiveAuthErrors),
            httpStatus = 403,
            wafDetected = false,
            currMs = nowMs + 60_000L,
            currDayKey = "2026-12-12",
            config = cfg,
        )
        assertEquals(2, secondNonWaf.nextConsecutiveAuthErrors)
        assertEquals(1, secondNonWaf.alerts.size)
        assertEquals(SmartAlertKind.SUB_REVOKED, secondNonWaf.alerts.single().kind)
        assertEquals("2026-12-12", secondNonWaf.nextRevokedAlertDayKey)
    }
}
