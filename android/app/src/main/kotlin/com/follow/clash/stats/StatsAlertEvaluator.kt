package com.follow.clash.stats

enum class SmartAlertKind {
    QUOTA_THRESHOLD,
    EXPIRY_SOON,
    TRAFFIC_SPIKE,
    SUB_REVOKED,
}

data class SmartAlertEvent(
    val kind: SmartAlertKind,
    val title: String,
    val body: String,
    val isCritical: Boolean,
)

data class AlertEvaluationOutput(
    val alerts: List<SmartAlertEvent>,
    val nextAlertedQuotaThreshold: Int?,
    val nextExpiryAlertDayKey: String?,
    val nextSpikeAlertAtMs: Long?,
    val nextConsecutiveAuthErrors: Int,
    val nextRevokedAlertDayKey: String?,
)

object StatsAlertEvaluator {
    private const val SPIKE_COOLDOWN_MS = 60 * 60_000L
    private const val MIN_SPIKE_ELAPSED_MS = 5 * 60_000L

    fun isInQuietHours(
        utcMs: Long,
        tzOffsetMinutes: Int,
        startMinute: Int,
        endMinute: Int,
    ): Boolean {
        val shiftedMinutes = Math.floorDiv(utcMs + tzOffsetMinutes * 60_000L, 60_000L)
        val minuteOfDay = Math.floorMod(shiftedMinutes, 1440L).toInt()
        val s = startMinute.coerceIn(0, 1439)
        val e = endMinute.coerceIn(0, 1439)
        if (s == e) {
            return false
        }
        return if (s < e) {
            minuteOfDay >= s && minuteOfDay < e
        } else {
            minuteOfDay >= s || minuteOfDay < e
        }
    }

    fun evaluateSuccess(
        sub: WorkerSubConfig,
        prevState: WorkerSubState?,
        newUp: Long?,
        newDown: Long?,
        newTotal: Long?,
        newExpireEpochSec: Long?,
        prevSuccessMs: Long?,
        currMs: Long,
        currDayKey: String,
        resetDetected: Boolean,
        deltaBytes: Long,
        config: WorkerConfigPayload,
    ): AlertEvaluationOutput {
        val prevThreshold = prevState?.lastAlertedQuotaThreshold
        val prevExpiryDay = prevState?.lastExpiryAlertDayKey
        val prevSpikeAt = prevState?.lastSpikeAlertAtMs

        if (!config.smartAlertsEnabled || !sub.smartAlertsEnabled) {
            return AlertEvaluationOutput(
                alerts = emptyList(),
                nextAlertedQuotaThreshold = if (resetDetected) null else prevThreshold,
                nextExpiryAlertDayKey = prevExpiryDay,
                nextSpikeAlertAtMs = prevSpikeAt,
                nextConsecutiveAuthErrors = 0,
                nextRevokedAlertDayKey = prevState?.lastRevokedAlertDayKey,
            )
        }

        val alerts = mutableListOf<SmartAlertEvent>()
        var nextThreshold = if (resetDetected ||
            (newTotal != null && prevState?.lastTotalBytes != null && newTotal > prevState.lastTotalBytes)
        ) {
            0
        } else {
            prevThreshold ?: 0
        }

        if (config.quotaAlertEnabled && newTotal != null && newTotal > 0L && (newUp != null || newDown != null)) {
            val used = (newUp ?: 0L) + (newDown ?: 0L)
            val usedPct = (used.toDouble() / newTotal.toDouble()) * 100.0
            val thresholds = (sub.quotaAlertThresholdsOverride?.takeIf { it.isNotEmpty() }
                ?: config.quotaAlertThresholds.takeIf { it.isNotEmpty() }
                ?: listOf(80, 90, 95)).sorted()

            val crossed = thresholds.filter { usedPct >= it.toDouble() && it > nextThreshold }
            val highest = crossed.maxOrNull()
            if (highest != null) {
                nextThreshold = highest
                val remain = (newTotal - used).coerceAtLeast(0L)
                val remainStr = StatsNotifier.formatTraffic(remain, config.unitSystem, config.displayMode)
                val totalStr = StatsNotifier.formatTraffic(newTotal, config.unitSystem, "auto")
                val pctStr = String.format(java.util.Locale.US, "%.1f", usedPct.coerceAtMost(100.0))
                alerts.add(
                    SmartAlertEvent(
                        kind = SmartAlertKind.QUOTA_THRESHOLD,
                        title = "${sub.name} · Đã dùng $pctStr%",
                        body = "Đã vượt ngưỡng $highest% ($remainStr còn lại / $totalStr)",
                        isCritical = highest >= 90,
                    ),
                )
            }
        }

        var nextExpiryDay = prevExpiryDay
        if (config.expiryAlertEnabled && newExpireEpochSec != null && newExpireEpochSec > 0L) {
            val daysLeft = ((newExpireEpochSec * 1000L) - currMs).toDouble() / StatsTimeMath.MS_PER_DAY.toDouble()
            if (daysLeft <= config.expiryAlertDays.toDouble() && prevExpiryDay != currDayKey) {
                nextExpiryDay = currDayKey
                val body = if (daysLeft <= 0.0) {
                    "Gói đã hết hạn theo header expire"
                } else {
                    val dInt = kotlin.math.ceil(daysLeft).toInt()
                    "Còn khoảng $dInt ngày là hết hạn"
                }
                alerts.add(
                    SmartAlertEvent(
                        kind = SmartAlertKind.EXPIRY_SOON,
                        title = "${sub.name} · Sắp hết hạn",
                        body = body,
                        isCritical = daysLeft <= 2.0,
                    ),
                )
            }
        }

        var nextSpikeAt = prevSpikeAt
        if (config.spikeAlertEnabled && prevSuccessMs != null && deltaBytes > 0L) {
            val elapsedMs = currMs - prevSuccessMs
            if (elapsedMs >= MIN_SPIKE_ELAPSED_MS) {
                val hours = elapsedMs.toDouble() / 3_600_000.0
                val step = if (config.unitSystem == "decimal1000") 1000.0 else 1024.0
                val bytesPerGb = step * step * step
                val gbPerHour = (deltaBytes.toDouble() / bytesPerGb) / hours
                val threshold = (sub.spikeAlertGbPerHourOverride ?: config.spikeAlertGbPerHour)
                val cooldownOk = prevSpikeAt == null || (currMs - prevSpikeAt) >= SPIKE_COOLDOWN_MS
                if (threshold > 0.0 && gbPerHour >= threshold && cooldownOk) {
                    nextSpikeAt = currMs
                    val rateStr = String.format(java.util.Locale.US, "%.2f", gbPerHour)
                    val deltaStr = StatsNotifier.formatTraffic(deltaBytes, config.unitSystem, config.displayMode)
                    alerts.add(
                        SmartAlertEvent(
                            kind = SmartAlertKind.TRAFFIC_SPIKE,
                            title = "${sub.name} · Tiêu thụ đột biến",
                            body = "+$deltaStr ($rateStr GB/h ≥ ngưỡng ${String.format(java.util.Locale.US, "%.1f", threshold)} GB/h)",
                            isCritical = true,
                        ),
                    )
                }
            }
        }

        return AlertEvaluationOutput(
            alerts = alerts,
            nextAlertedQuotaThreshold = if (nextThreshold > 0) nextThreshold else null,
            nextExpiryAlertDayKey = nextExpiryDay,
            nextSpikeAlertAtMs = nextSpikeAt,
            nextConsecutiveAuthErrors = 0,
            nextRevokedAlertDayKey = prevState?.lastRevokedAlertDayKey,
        )
    }

    fun evaluateAuthFailure(
        sub: WorkerSubConfig,
        prevState: WorkerSubState?,
        httpStatus: Int?,
        wafDetected: Boolean,
        currMs: Long,
        currDayKey: String,
        config: WorkerConfigPayload,
    ): AlertEvaluationOutput {
        val isRevokedHttp = httpStatus == 401 || httpStatus == 403 || httpStatus == 404 || httpStatus == 410
        val nextErrors = if (isRevokedHttp && !wafDetected) {
            (prevState?.consecutiveAuthErrors ?: 0) + 1
        } else {
            0
        }

        val alerts = mutableListOf<SmartAlertEvent>()
        var nextRevokedDay = prevState?.lastRevokedAlertDayKey
        if (config.smartAlertsEnabled &&
            sub.smartAlertsEnabled &&
            config.revokedAlertEnabled &&
            isRevokedHttp &&
            !wafDetected &&
            nextErrors >= 2 &&
            prevState?.lastRevokedAlertDayKey != currDayKey
        ) {
            nextRevokedDay = currDayKey
            alerts.add(
                SmartAlertEvent(
                    kind = SmartAlertKind.SUB_REVOKED,
                    title = "${sub.name} · Lỗi HTTP $httpStatus",
                    body = "Liên kết báo lỗi HTTP $httpStatus liên tiếp ($nextErrors lần). Hãy kiểm tra hạn mức hoặc link gốc.",
                    isCritical = true,
                ),
            )
        }

        return AlertEvaluationOutput(
            alerts = alerts,
            nextAlertedQuotaThreshold = prevState?.lastAlertedQuotaThreshold,
            nextExpiryAlertDayKey = prevState?.lastExpiryAlertDayKey,
            nextSpikeAlertAtMs = prevState?.lastSpikeAlertAtMs,
            nextConsecutiveAuthErrors = nextErrors,
            nextRevokedAlertDayKey = nextRevokedDay,
        )
    }
}
