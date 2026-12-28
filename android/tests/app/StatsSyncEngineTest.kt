package com.follow.clash.stats

import kotlinx.coroutines.async
import kotlinx.coroutines.delay
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File
import java.util.Calendar
import java.util.TimeZone
import java.util.concurrent.atomic.AtomicInteger

class StatsSyncEngineTest {
    @get:Rule
    val tempFolder = TemporaryFolder()

    private fun sub(
        id: String = "sub-1",
        name: String = "Origin 10TB",
        url: String = "https://panel.example.com/sub?token=supersecret123",
        intervalMinutes: Int = 60,
        lastSuccessAtMs: Long? = null,
        lastAttemptAtMs: Long? = null,
    ) = WorkerSubConfig(
        id = id,
        name = name,
        url = url,
        enabled = true,
        intervalMinutes = intervalMinutes,
        lastAttemptAtMs = lastAttemptAtMs,
        lastSuccessAtMs = lastSuccessAtMs,
    )

    private fun okFetch(
        atMs: Long,
        upload: Long = 1_000L,
        download: Long = 2_000L,
        total: Long = 10_000L,
        expire: Long? = 0L,
    ): HeaderFetchResult {
        return HeaderFetchResult(
            requestedAtMs = atMs - 50,
            recordedAtMs = atMs,
            status = "ok",
            httpStatus = 200,
            parsedHeader = ParsedHeaderResult(
                status = "ok",
                rawHeader = "upload=$upload; download=$download; total=$total; expire=${expire ?: ""}",
                uploadBytes = upload,
                downloadBytes = download,
                totalBytes = total,
                expireEpochSec = expire,
                missingFields = emptyList(),
                invalidFields = emptyList(),
            ),
            errorMessage = null,
            isTransientFailure = false,
        )
    }

    @Test
    fun `schedule planner avoids resetting active unchanged schedule and updates on interval change`() {
        val store = StatsWorkerStore(tempFolder.root)
        val config = WorkerConfigPayload(subscriptions = listOf(sub()))

        val createPlan = StatsSchedulePlanner.plan(
            enabled = true,
            intervalMinutes = 60,
            existingActive = false,
            previousScheduledIntervalMinutes = null,
            config = config,
            store = store,
            nowMs = 1_000_000L,
        )
        assertEquals(ScheduleAction.ENQUEUE_KEEP, createPlan.action)

        val noopPlan = StatsSchedulePlanner.plan(
            enabled = true,
            intervalMinutes = 60,
            existingActive = true,
            previousScheduledIntervalMinutes = 60,
            config = config,
            store = store,
            nowMs = 2_000_000L,
        )
        assertEquals(ScheduleAction.NOOP_KEEP_EXISTING, noopPlan.action)

        val changePlan = StatsSchedulePlanner.plan(
            enabled = true,
            intervalMinutes = 30,
            existingActive = true,
            previousScheduledIntervalMinutes = 60,
            config = config,
            store = store,
            nowMs = 2_000_000L,
        )
        assertEquals(ScheduleAction.ENQUEUE_UPDATE, changePlan.action)
        assertEquals(30, changePlan.clampedIntervalMinutes)

        val cancelPlan = StatsSchedulePlanner.plan(
            enabled = false,
            intervalMinutes = 30,
            existingActive = true,
            previousScheduledIntervalMinutes = 30,
            config = config,
            store = store,
        )
        assertEquals(ScheduleAction.CANCEL_NEEDED, cancelPlan.action)
    }

    @Test
    fun `retry after transient network error is NOT blocked by periodic leeway and succeeds independently of VPN`() = runTest {
        val store = StatsWorkerStore(tempFolder.root)
        val t0 = 10_000_000L
        store.writeConfig(
            WorkerConfigPayload(
                autoSyncEnabled = true,
                localProxyPort = null, // VPN completely OFF
                subscriptions = listOf(sub(lastSuccessAtMs = t0 - 3_600_000L)),
            ),
        )

        var nowMs = t0
        val outcome1 = StatsSyncEngine.run(
            store = store,
            targetId = null,
            isManual = false,
            triggerSource = "workmanager",
            runAttemptCount = 0,
            clock = { nowMs },
            fetcher = { s, _ ->
                HeaderFetchResult(
                    requestedAtMs = nowMs - 20,
                    recordedAtMs = nowMs,
                    status = "network_error",
                    httpStatus = null,
                    parsedHeader = null,
                    errorMessage = StatsHeaderParser.sanitizeErrorMessage("Connect failed ${s.url}", secretUrl = s.url),
                    isTransientFailure = true,
                )
            },
        )
        assertEquals(SyncRunOutcome.RETRY, outcome1)
        val stateAfterFail = store.getSubState("sub-1")
        assertNotNull(stateAfterFail)
        assertTrue(stateAfterFail!!.retryPending)
        assertNull(stateAfterFail.lastSuccessAtMs)

        // WorkManager retries only 5 minutes later (way earlier than 60m interval - 15m leeway!)
        nowMs = t0 + 5 * 60_000L
        val fetchCalls = AtomicInteger(0)
        val outcome2 = StatsSyncEngine.run(
            store = store,
            targetId = null,
            isManual = false,
            triggerSource = "workmanager",
            runAttemptCount = 1,
            clock = { nowMs },
            fetcher = { _, _ ->
                fetchCalls.incrementAndGet()
                okFetch(nowMs, upload = 3_000L, download = 7_000L)
            },
        )
        assertEquals(SyncRunOutcome.SUCCESS, outcome2)
        assertEquals(1, fetchCalls.get())

        val stateAfterRetry = store.getSubState("sub-1")!!
        assertFalse(stateAfterRetry.retryPending)
        assertEquals(nowMs, stateAfterRetry.lastSuccessAtMs)
        assertEquals(2, store.takePendingSnapshots().size)
        store.ackPendingSnapshots()
    }

    @Test
    fun `early periodic flex execution within 15 min leeway still executes without silent skip`() = runTest {
        val store = StatsWorkerStore(tempFolder.root)
        val cal = Calendar.getInstance(TimeZone.getTimeZone("UTC"))
        cal.set(2026, 11, 13, 11, 0, 0) // 18:00 UTC+7
        cal.set(Calendar.MILLISECOND, 0)
        val tSlot18 = cal.timeInMillis
        store.writeConfig(
            WorkerConfigPayload(
                tzOffsetMinutes = 420,
                subscriptions = listOf(sub(intervalMinutes = 60, lastSuccessAtMs = tSlot18)),
            ),
        )
        // 18:52 UTC+7 (52m elapsed, within 10m WorkManager tolerance of 19:00 slot)
        val tEarly = tSlot18 + 52 * 60_000L
        val calls = AtomicInteger(0)
        val outcome = StatsSyncEngine.run(
            store = store,
            targetId = null,
            isManual = false,
            triggerSource = "workmanager",
            runAttemptCount = 0,
            clock = { tEarly },
            fetcher = { _, _ ->
                calls.incrementAndGet()
                okFetch(tEarly)
            },
        )
        assertEquals(SyncRunOutcome.SUCCESS, outcome)
        assertEquals(1, calls.get())
    }

    @Test
    fun `handles missing header, invalid header, counter unchanged, counter reset, revoked 403, and multiple subs safely`() = runTest {
        val store = StatsWorkerStore(tempFolder.root)
        val t0 = 20_000_000L
        store.writeConfig(
            WorkerConfigPayload(
                subscriptions = listOf(
                    sub(id = "s-missing", name = "MissingSub"),
                    sub(id = "s-invalid", name = "InvalidSub"),
                    sub(id = "s-reset", name = "ResetSub"),
                    sub(id = "s-revoked", name = "RevokedSub"),
                ),
            ),
        )

        var nowMs = t0
        // Seed ResetSub with initial high counter
        store.appendPendingSnapshot(
            PendingSnapshotRecord(
                subscriptionId = "s-reset",
                requestedAtMs = t0 - 10_000_000L,
                recordedAtMs = t0 - 9_000_000L,
                statDayKey = "2026-12-09",
                statHourSlot = 10,
                status = "ok",
                httpStatus = 200,
                uploadBytes = 5_000L,
                downloadBytes = 9_000L,
                totalBytes = 50_000L,
            ),
        )
        store.takePendingSnapshots()
        store.ackPendingSnapshots()

        StatsSyncEngine.run(
            store = store,
            targetId = null,
            isManual = false,
            triggerSource = "workmanager",
            runAttemptCount = 0,
            clock = { nowMs },
            fetcher = { s, _ ->
                when (s.id) {
                    "s-missing" -> HeaderFetchResult(
                        requestedAtMs = nowMs - 10,
                        recordedAtMs = nowMs,
                        status = "missing_header",
                        httpStatus = 200,
                        parsedHeader = StatsHeaderParser.parse(null),
                        errorMessage = "Missing subscription-userinfo header",
                        isTransientFailure = false,
                    )
                    "s-invalid" -> HeaderFetchResult(
                        requestedAtMs = nowMs - 10,
                        recordedAtMs = nowMs,
                        status = "invalid_header",
                        httpStatus = 200,
                        parsedHeader = StatsHeaderParser.parse("upload=abc; download=-5"),
                        errorMessage = "Invalid subscription-userinfo header",
                        isTransientFailure = false,
                    )
                    "s-reset" -> okFetch(nowMs, upload = 200L, download = 400L)
                    else -> HeaderFetchResult(
                        requestedAtMs = nowMs - 10,
                        recordedAtMs = nowMs,
                        status = "http_error",
                        httpStatus = 403,
                        parsedHeader = null,
                        errorMessage = "HTTP 403",
                        isTransientFailure = false,
                    )
                }
            },
        )

        val pending = store.takePendingSnapshots()
        assertEquals(4, pending.size)
        val missingSnap = pending.first { it["subscriptionId"] == "s-missing" }
        assertNull(missingSnap["uploadBytes"])
        assertNull(missingSnap["downloadBytes"])

        val logs = store.readLogs()
        val events = logs.map { it["eventType"] as String }.toSet()
        assertTrue(events.contains("counter_reset_detected"))
        assertTrue(events.contains("header_invalid"))
        assertTrue(events.contains("http_failed"))
        assertTrue(events.contains("snapshot_saved"))

        // Verify unchanged detection on next cycle
        nowMs = t0 + 3_600_000L
        StatsSyncEngine.run(
            store = store,
            targetId = "s-reset",
            isManual = false,
            triggerSource = "workmanager",
            runAttemptCount = 0,
            clock = { nowMs },
            fetcher = { _, _ -> okFetch(nowMs, upload = 200L, download = 400L) },
        )
        assertTrue(store.readLogs().any { it["eventType"] == "snapshot_unchanged" })
        // Secret token MUST NEVER appear in any log message or details
        val serializedLogs = store.readLogs().joinToString("\n")
        assertFalse(serializedLogs.contains("supersecret123"))
    }

    @Test
    fun `concurrent worker runs serialize cleanly and dedup within 30 seconds`() = runTest {
        val store = StatsWorkerStore(tempFolder.root)
        val nowMs = 50_000_000L
        store.writeConfig(WorkerConfigPayload(subscriptions = listOf(sub())))
        val fetchCount = AtomicInteger(0)

        val job1 = async {
            StatsSyncEngine.run(
                store = store,
                targetId = null,
                isManual = false,
                triggerSource = "workmanager",
                runAttemptCount = 0,
                clock = { nowMs },
                fetcher = { _, _ ->
                    fetchCount.incrementAndGet()
                    Thread.sleep(20)
                    okFetch(nowMs)
                },
            )
        }
        delay(5)
        val job2 = async {
            StatsSyncEngine.run(
                store = store,
                targetId = null,
                isManual = false,
                triggerSource = "workmanager",
                runAttemptCount = 0,
                clock = { nowMs + 100 },
                fetcher = { _, _ ->
                    fetchCount.incrementAndGet()
                    okFetch(nowMs + 100)
                },
            )
        }
        job1.await()
        job2.await()

        assertEquals(1, fetchCount.get())
    }

    @Test
    fun `legacy stats_worker_state JSON without new fields deserializes cleanly`() {
        val store = StatsWorkerStore(tempFolder.root)
        File(tempFolder.root, "stats_worker_state.json").writeText(
            """{"sub-legacy":{"lastAttemptAtMs":12345,"lastOkAtMs":12000}}""",
        )
        val st = store.getSubState("sub-legacy")
        assertNotNull(st)
        assertEquals(12345L, st!!.lastAttemptAtMs)
        assertEquals(12000L, store.getEffectiveLastSuccessMs(sub(id = "sub-legacy")))
        assertFalse(st.retryPending)
    }

    @Test
    fun `formats push notification text cleanly and triggers only on background auto-sync when enabled`() = runTest {
        val store = StatsWorkerStore(tempFolder.root)
        val tPrev = 1_765_342_020_000L // UTC ms -> 12:47 UTC+7
        val tCurr = tPrev + 64 * 60_000L // +1h4m -> 13:51 UTC+7
        val subEnabled = sub(
            id = "s-notify",
            name = "Kitty Network",
            lastSuccessAtMs = tPrev,
        ).copy(notifyOnAutoSync = true)
        val subMuted = sub(
            id = "s-muted",
            name = "10 TB",
            lastSuccessAtMs = tPrev,
        ).copy(notifyOnAutoSync = false)

        store.writeConfig(
            WorkerConfigPayload(
                tzOffsetMinutes = 420,
                unitSystem = "binary1024",
                displayMode = "hybrid",
                subscriptions = listOf(subEnabled, subMuted),
            ),
        )
        store.appendPendingSnapshot(
            PendingSnapshotRecord(
                subscriptionId = "s-notify",
                requestedAtMs = tPrev - 10,
                recordedAtMs = tPrev,
                statDayKey = "2026-12-10",
                statHourSlot = 12,
                status = "ok",
                httpStatus = 200,
                uploadBytes = 100_000_000L,
                downloadBytes = 1_000_000_000L,
            ),
        )
        store.appendPendingSnapshot(
            PendingSnapshotRecord(
                subscriptionId = "s-muted",
                requestedAtMs = tPrev - 10,
                recordedAtMs = tPrev,
                statDayKey = "2026-12-10",
                statHourSlot = 12,
                status = "ok",
                httpStatus = 200,
                uploadBytes = 100_000_000L,
                downloadBytes = 1_000_000_000L,
            ),
        )
        store.takePendingSnapshots()
        store.ackPendingSnapshots()

        val notified = mutableListOf<String>()
        val deltaBytes = 1_567_663_063L // ~1.46 GiB
        StatsSyncEngine.run(
            store = store,
            targetId = null,
            isManual = false,
            triggerSource = "workmanager",
            runAttemptCount = 0,
            clock = { tCurr },
            fetcher = { s, _ ->
                if (s.id == "s-notify") {
                    okFetch(tCurr, upload = 100_000_000L + 50_000_000L, download = 1_000_000_000L + (deltaBytes - 50_000_000L))
                } else {
                    okFetch(tCurr, upload = 200_000_000L, download = 2_000_000_000L)
                }
            },
            onNotifyDelta = { _, d, prevMs, currMs, tz, cfg ->
                notified.add(
                    StatsNotifier.formatSyncNotificationBody(
                        deltaBytes = d,
                        prevMs = prevMs,
                        currMs = currMs,
                        tzOffsetMinutes = tz,
                        unitSystem = cfg.unitSystem,
                        displayMode = cfg.displayMode,
                    ),
                )
            },
        )

        assertEquals(1, notified.size)
        val msg = notified.first()
        assertEquals("11:47 -> 12:51, 1 tiếng 4 phút, +1.46 GB", msg)
    }

    @Test
    fun `triggers notification using Flutter baseline when worker state has no prior counters`() = runTest {
        val store = StatsWorkerStore(tempFolder.root)
        val tPrev = 1_765_342_020_000L // 12:47 UTC+7
        val tCurr = tPrev + 15 * 60_000L // 13:02 UTC+7
        val subWithFlutterBaseline = sub(
            id = "s-flutter-anchor",
            name = "10 TB",
            intervalMinutes = 15,
            lastSuccessAtMs = tPrev,
        ).copy(
            notifyOnAutoSync = true,
            lastUploadBytes = 50_000_000L,
            lastDownloadBytes = 200_000_000L,
        )

        store.writeConfig(
            WorkerConfigPayload(
                tzOffsetMinutes = 420,
                unitSystem = "binary1024",
                displayMode = "hybrid",
                subscriptions = listOf(subWithFlutterBaseline),
            ),
        )

        val notified = mutableListOf<String>()
        StatsSyncEngine.run(
            store = store,
            targetId = null,
            isManual = false,
            triggerSource = "alarm",
            runAttemptCount = 0,
            clock = { tCurr },
            fetcher = { _, _ ->
                okFetch(
                    tCurr,
                    upload = 50_000_000L,
                    download = 200_000_000L + 524_288_000L,
                )
            },
            onNotifyDelta = { _, d, prevMs, currMs, tz, cfg ->
                notified.add(
                    StatsNotifier.formatSyncNotificationBody(
                        deltaBytes = d,
                        prevMs = prevMs,
                        currMs = currMs,
                        tzOffsetMinutes = tz,
                        unitSystem = cfg.unitSystem,
                        displayMode = cfg.displayMode,
                    ),
                )
            },
        )

        assertEquals(1, notified.size)
        assertEquals("11:47 -> 12:02, 15 phút, +500 MB", notified.first())
        assertTrue(store.readLogs().any { it["source"] == "alarm" })
    }

    @Test
    fun `logs http_403_fallback on recovery and treats WAF 403 as transient`() = runTest {
        val store = StatsWorkerStore(tempFolder.root)
        val tCurr = 1_765_350_000_000L
        val subOk = sub(id = "s-403-ok", name = "Recovered Sub")
        val subWaf = sub(id = "s-403-waf", name = "WAF Blocked Sub")
        store.writeConfig(
            WorkerConfigPayload(
                retry403WithFallbackUa = true,
                subscriptions = listOf(subOk, subWaf),
            ),
        )

        val outcome = StatsSyncEngine.run(
            store = store,
            targetId = null,
            isManual = false,
            triggerSource = "workmanager",
            runAttemptCount = 0,
            clock = { tCurr },
            delayFn = { _ -> },
            fetcher = { target, _ ->
                if (target.id == "s-403-ok") {
                    okFetch(tCurr).copy(
                        usedFallbackUa = true,
                        effectiveUa = StatsHttpFetcher.FALLBACK_USER_AGENT_META,
                    )
                } else {
                    HeaderFetchResult(
                        requestedAtMs = tCurr - 100,
                        recordedAtMs = tCurr,
                        status = "http_error",
                        httpStatus = 403,
                        parsedHeader = null,
                        errorMessage = "HTTP 403 (WAF/Cloudflare)",
                        isTransientFailure = true,
                        wafDetected = true,
                        usedFallbackUa = true,
                        effectiveUa = StatsHttpFetcher.FALLBACK_USER_AGENT_META,
                    )
                }
            },
        )

        assertEquals(SyncRunOutcome.RETRY, outcome)
        val logs = store.readLogs()
        assertTrue(
            logs.any {
                it["eventType"] == "http_403_fallback" &&
                    it["subscriptionId"] == "s-403-ok" &&
                    it["level"] == "success"
            },
        )
        assertTrue(
            logs.any {
                it["eventType"] == "http_403_fallback" &&
                    it["subscriptionId"] == "s-403-waf" &&
                    it["level"] == "warning"
            },
        )
        assertTrue(store.getSubState("s-403-waf")?.retryPending == true)
    }

    @Test
    fun `respects quiet hours and dispatches smart alert and telegram reports including daily summary`() = runTest {
        val store = StatsWorkerStore(tempFolder.root)
        val gib = 1024L * 1024L * 1024L
        val cal = Calendar.getInstance(TimeZone.getTimeZone("UTC"))
        cal.set(2026, 11, 11, 16, 20, 0) // Dec 11 16:20 UTC == Dec 11 23:20 UTC+7
        cal.set(Calendar.MILLISECOND, 0)
        val tPrev = cal.timeInMillis
        val tQuiet = tPrev + 60 * 60_000L // Dec 12 00:20 UTC+7 (inside 23:00..07:00)

        val config = WorkerConfigPayload(
            tzOffsetMinutes = 420,
            autoSyncEnabled = true,
            smartAlertsEnabled = true,
            quotaAlertEnabled = true,
            quotaAlertThresholds = listOf(80, 90),
            quietHoursEnabled = true,
            quietHoursStartMinute = 23 * 60,
            quietHoursEndMinute = 7 * 60,
            quietHoursAllowCritical = true,
            telegramEnabled = true,
            telegramBotToken = "123456:FAKE_TOKEN_FOR_TEST",
            telegramChatId = "987654321",
            telegramOnAutoSync = true,
            telegramOnSmartAlert = true,
            telegramDailySummaryEnabled = true,
            subscriptions = listOf(
                sub(
                    id = "s-quiet",
                    name = "Quiet Sub",
                    intervalMinutes = 15,
                ).copy(notifyOnAutoSync = true),
            ),
        )
        store.writeConfig(config)

        val deltaNotifs = mutableListOf<String>()
        val smartAlerts = mutableListOf<SmartAlertEvent>()
        val telegramMessages = mutableListOf<String>()

        StatsSyncEngine.run(
            store = store,
            targetId = null,
            isManual = false,
            triggerSource = "workmanager",
            runAttemptCount = 0,
            clock = { tPrev },
            delayFn = { _ -> },
            fetcher = { _, _ ->
                okFetch(
                    atMs = tPrev,
                    upload = 0L,
                    download = 850L * gib,
                    total = 1000L * gib,
                )
            },
            telegramSender = { _, _, text ->
                telegramMessages.add(text)
                TelegramSendResult(ok = true, statusCode = 200)
            },
            onNotifyDelta = { sub, _, _, _, _, _ -> deltaNotifs.add(sub.name) },
            onSmartAlert = { _, alert -> smartAlerts.add(alert) },
        )

        deltaNotifs.clear()
        smartAlerts.clear()
        telegramMessages.clear()

        StatsSyncEngine.run(
            store = store,
            targetId = null,
            isManual = false,
            triggerSource = "workmanager",
            runAttemptCount = 0,
            clock = { tQuiet },
            delayFn = { _ -> },
            fetcher = { _, _ ->
                okFetch(
                    atMs = tQuiet,
                    upload = 0L,
                    download = 910L * gib,
                    total = 1000L * gib,
                )
            },
            telegramSender = { _, _, text ->
                telegramMessages.add(text)
                TelegramSendResult(ok = true, statusCode = 200)
            },
            onNotifyDelta = { sub, _, _, _, _, _ -> deltaNotifs.add(sub.name) },
            onSmartAlert = { _, alert -> smartAlerts.add(alert) },
        )

        assertTrue(deltaNotifs.isEmpty())
        assertEquals(1, smartAlerts.size)
        assertEquals(SmartAlertKind.QUOTA_THRESHOLD, smartAlerts.single().kind)
        assertEquals(3, telegramMessages.size)
        assertTrue(telegramMessages.any { it.contains("91.0%") })
        assertTrue(telegramMessages.any { it.contains("2026-12-11") })
        assertEquals(
            "HTTP 401 bot[REDACTED_TOKEN] failed",
            StatsTelegramSender.sanitizeTelegramError(
                "HTTP 401 bot123456:FAKE_TOKEN_FOR_TEST failed",
                "123456:FAKE_TOKEN_FOR_TEST",
            ),
        )
    }

    @Test
    fun `computeNextAlarmAtMs picks earliest clock-aligned boundary and honors disabled flag`() {
        val store = StatsWorkerStore(tempFolder.root)
        val cal = Calendar.getInstance(TimeZone.getTimeZone("UTC"))
        cal.set(2026, 11, 13, 11, 22, 0) // 18:22 UTC+7
        cal.set(Calendar.MILLISECOND, 0)
        val nowMs = cal.timeInMillis
        val sub60 = sub(id = "s60", intervalMinutes = 60, lastSuccessAtMs = nowMs - 10 * 60_000L)
        val sub15 = sub(id = "s15", intervalMinutes = 15, lastSuccessAtMs = nowMs - 5 * 60_000L)

        val disabledCfg = WorkerConfigPayload(
            tzOffsetMinutes = 420,
            autoSyncEnabled = true,
            exactAlarmEnabled = false,
            subscriptions = listOf(sub60, sub15),
        )
        assertNull(StatsAlarmScheduler.computeNextAlarmAtMs(disabledCfg, store, nowMs))

        val enabledCfg = disabledCfg.copy(exactAlarmEnabled = true)
        val nextAt = StatsAlarmScheduler.computeNextAlarmAtMs(enabledCfg, store, nowMs)
        // Next 15m boundary from 18:22 UTC+7 is 18:30 UTC+7 (+8 min)
        assertEquals(nowMs + 8 * 60_000L, nextAt)

        val only60Cfg = enabledCfg.copy(subscriptions = listOf(sub60))
        val next60 = StatsAlarmScheduler.computeNextAlarmAtMs(only60Cfg, store, nowMs)
        // Next 60m boundary from 18:22 UTC+7 is 19:00 UTC+7 (+38 min)
        assertEquals(nowMs + 38 * 60_000L, next60)
    }

    @Test
    fun `formatElapsedVi renders under-minute, minutes, hours, and hours+minutes cleanly`() {
        assertEquals("flclash_stats_alerts", StatsNotifier.CHANNEL_ID)
        assertEquals("Dưới 1 phút", StatsNotifier.formatElapsedVi(30_000L))
        assertEquals("15 phút", StatsNotifier.formatElapsedVi(15 * 60_000L))
        assertEquals("1 tiếng", StatsNotifier.formatElapsedVi(60 * 60_000L))
        assertEquals("2 tiếng 17 phút", StatsNotifier.formatElapsedVi(137 * 60_000L))
    }

    @Test
    fun `StatsTelegramSender normalizes token, builds escaped payload and supports custom proxy URL`() {
        assertEquals(
            "123456:ABC-DEF",
            StatsTelegramSender.normalizeBotToken("  bot123456:ABC-DEF  "),
        )
        assertEquals(
            "https://proxy.example.com/bot123456:ABC-DEF/sendMessage",
            StatsTelegramSender.buildEndpointUrl(
                botToken = "bot123456:ABC-DEF",
                apiBaseUrl = "https://proxy.example.com/",
            ),
        )
        val payload = StatsTelegramSender.buildSendMessagePayload(
            chatId = " 987654 ",
            text = "Dòng 1 \"nháy\" \\\nDòng 2",
        )
        assertTrue(payload.contains("\"chat_id\":\"987654\""))
        assertTrue(payload.contains("Dòng 1 \\\"nháy\\\" \\\\\\nDòng 2"))

        var seenUrl = ""
        val okRes = StatsTelegramSender.sendMessage(
            botToken = "bot123456:SECRET_TOK",
            chatId = "987654",
            text = "Xin chào",
            apiBaseUrl = "tg-proxy.example.org",
            transport = { url, _ ->
                seenUrl = url
                TelegramSendResult(ok = true, statusCode = 200)
            },
        )
        assertTrue(okRes.ok)
        assertEquals("https://tg-proxy.example.org/bot123456:SECRET_TOK/sendMessage", seenUrl)

        val errRes = StatsTelegramSender.sendMessage(
            botToken = "123456:SECRET_TOK",
            chatId = "987654",
            text = "test",
            transport = { _, _ -> throw RuntimeException("failed https://api.telegram.org/bot123456:SECRET_TOK/sendMessage") },
        )
        assertFalse(errRes.ok)
        assertNotNull(errRes.error)
        assertFalse(errRes.error!!.contains("SECRET_TOK"))
    }

    @Test
    fun `foreground trigger never runs early while manual sync mid-hour still runs at next aligned boundary`() = runTest {
        val store = StatsWorkerStore(tempFolder.root)
        val cal = Calendar.getInstance(TimeZone.getTimeZone("UTC"))
        cal.set(2026, 11, 13, 11, 0, 0) // 18:00 UTC+7
        cal.set(Calendar.MILLISECOND, 0)
        val tSlot18 = cal.timeInMillis
        store.writeConfig(
            WorkerConfigPayload(
                tzOffsetMinutes = 420,
                subscriptions = listOf(sub(intervalMinutes = 60, lastSuccessAtMs = tSlot18)),
            ),
        )

        val fgCalls = AtomicInteger(0)
        // App opened at 18:50 UTC+7 after 18:00 sync: foreground trigger must NOT run early.
        StatsSyncEngine.run(
            store = store,
            targetId = null,
            isManual = false,
            triggerSource = "foreground",
            runAttemptCount = 0,
            clock = { tSlot18 + 50 * 60_000L },
            fetcher = { _, _ ->
                fgCalls.incrementAndGet()
                okFetch(tSlot18 + 50 * 60_000L)
            },
        )
        assertEquals(0, fgCalls.get())

        // Manual sync at 18:35 UTC+7 -> plan aligns next boundary cleanly to 19:00 (+25m).
        val tManual = tSlot18 + 35 * 60_000L
        val updatedCfg = WorkerConfigPayload(
            tzOffsetMinutes = 420,
            subscriptions = listOf(
                sub(intervalMinutes = 60, lastSuccessAtMs = tManual, lastAttemptAtMs = tManual),
            ),
        )
        store.writeConfig(updatedCfg)
        store.reconcileManualAnchors(updatedCfg)

        val plan = StatsSchedulePlanner.plan(
            enabled = true,
            intervalMinutes = 60,
            existingActive = true,
            previousScheduledIntervalMinutes = 60,
            config = updatedCfg,
            store = store,
            nowMs = tManual,
            forceRescheduleDelay = true,
        )
        assertEquals(ScheduleAction.ENQUEUE_UPDATE, plan.action)
        assertEquals("manual_sync_reset", plan.reason)
        assertEquals(25L, plan.initialDelayMinutes)

        // Alarm fires at 19:00:02 UTC+7 -> MUST run even though manual sync was at 18:35!
        val tSlot19 = tSlot18 + 60 * 60_000L
        val alarmCalls = AtomicInteger(0)
        StatsSyncEngine.run(
            store = store,
            targetId = null,
            isManual = false,
            triggerSource = "alarm",
            runAttemptCount = 0,
            clock = { tSlot19 + 2_000L },
            fetcher = { _, _ ->
                alarmCalls.incrementAndGet()
                okFetch(tSlot19 + 2_000L)
            },
        )
        assertEquals(1, alarmCalls.get())

        // WorkManager wakes at 19:08 UTC+7 -> MUST skip because 19:00 slot already succeeded!
        StatsSyncEngine.run(
            store = store,
            targetId = null,
            isManual = false,
            triggerSource = "workmanager",
            runAttemptCount = 0,
            clock = { tSlot19 + 8 * 60_000L },
            fetcher = { _, _ ->
                alarmCalls.incrementAndGet()
                okFetch(tSlot19 + 8 * 60_000L)
            },
        )
        assertEquals(1, alarmCalls.get())
    }

    @Test
    fun `dispatches failure push notifications without leaking secrets and clears stale errors on recovery`() = runTest {
        val store = StatsWorkerStore(tempFolder.root)
        val t0 = DateTimeUtcMs(2026, 12, 13, 12, 0)
        store.writeConfig(
            WorkerConfigPayload(
                tzOffsetMinutes = 420,
                subscriptions = listOf(
                    sub(id = "s-http", name = "HTTP Fail").copy(notifyOnAutoSync = true),
                    sub(id = "s-hdr", name = "Missing Header").copy(notifyOnAutoSync = true),
                ),
            ),
        )

        val failures = mutableListOf<Pair<String, String>>()
        StatsSyncEngine.run(
            store = store,
            targetId = null,
            isManual = false,
            triggerSource = "alarm",
            runAttemptCount = 0,
            clock = { t0 },
            delayFn = { _ -> },
            fetcher = { target, _ ->
                if (target.id == "s-http") {
                    HeaderFetchResult(
                        requestedAtMs = t0 - 50,
                        recordedAtMs = t0,
                        status = "http_error",
                        httpStatus = 502,
                        parsedHeader = null,
                        errorMessage = "HTTP 502 ${target.url}",
                        isTransientFailure = true,
                    )
                } else {
                    HeaderFetchResult(
                        requestedAtMs = t0 - 50,
                        recordedAtMs = t0,
                        status = "missing_header",
                        httpStatus = 200,
                        parsedHeader = StatsHeaderParser.parse(null),
                        errorMessage = "Missing subscription-userinfo",
                        isTransientFailure = false,
                    )
                }
            },
            onNotifyFailure = { sub, reason, _, _, _ ->
                failures.add(sub.id to reason)
            },
        )
        assertEquals(2, failures.size)
        assertTrue(failures.any { it.first == "s-http" && it.second.contains("502") })
        assertTrue(failures.any { it.first == "s-hdr" && it.second.contains("Thiếu header") })
        assertFalse(failures.any { it.second.contains("supersecret123") })
        assertNotNull(store.getSubState("s-http")?.lastErrorMessage)
        assertNotNull(store.readRuntimeMeta().lastErrorMessage)

        // Recovery clears errors for both subs and global runtime meta.
        val t1 = t0 + 3_600_000L
        StatsSyncEngine.run(
            store = store,
            targetId = null,
            isManual = false,
            triggerSource = "alarm",
            runAttemptCount = 0,
            clock = { t1 },
            delayFn = { _ -> },
            fetcher = { _, _ -> okFetch(t1, upload = 100L, download = 200L) },
        )
        assertNull(store.getSubState("s-http")?.lastErrorMessage)
        assertNull(store.getSubState("s-http")?.lastErrorAtMs)
        assertNull(store.getSubState("s-hdr")?.lastErrorMessage)
        assertNull(store.readRuntimeMeta().lastErrorMessage)
        assertNull(store.readRuntimeMeta().lastErrorAtMs)
    }

    private fun DateTimeUtcMs(year: Int, month: Int, day: Int, hour: Int, minute: Int): Long {
        val cal = Calendar.getInstance(TimeZone.getTimeZone("UTC"))
        cal.set(year, month - 1, day, hour, minute, 0)
        cal.set(Calendar.MILLISECOND, 0)
        return cal.timeInMillis
    }

    @Test
    fun `StatsTelegramSender formats rich HTML sync, daily summary and alert messages safely`() {
        assertEquals("A &amp; B &lt;1TB&gt;", StatsTelegramSender.escapeHtml("A & B <1TB>"))
        assertEquals("█████░░░░░", StatsTelegramSender.buildProgressBar(0.5, 10))

        val htmlPayload = StatsTelegramSender.buildSendMessagePayload(
            chatId = "12345",
            text = "<b>Hi</b>",
            parseMode = "HTML",
        )
        assertTrue(htmlPayload.contains("\"parse_mode\":\"HTML\""))

        val gib = 1024L * 1024L * 1024L
        val currMs = 1_765_555_200_000L
        val syncMsg = StatsTelegramSender.formatAutoSyncMessage(
            subscriptionName = "Gói <VIP> & 1TB",
            deltaBytes = 2L * gib,
            upDeltaBytes = 512L * 1024L * 1024L,
            downDeltaBytes = 1536L * 1024L * 1024L,
            prevMs = currMs - 3_600_000L,
            currMs = currMs,
            todayTotalBytes = 5L * gib,
            usedTotalBytes = 250L * gib,
            quotaTotalBytes = 1000L * gib,
            expireEpochSec = null,
            resetDetected = false,
            tzOffsetMinutes = 480,
        )
        assertTrue(syncMsg.startsWith(StatsTelegramSender.MESSAGE_SEPARATOR))
        assertFalse(syncMsg.contains("█"))
        assertFalse(syncMsg.contains("░"))
        assertFalse(syncMsg.contains("📡"))
        assertTrue(syncMsg.contains("<b>Gói &lt;VIP&gt; &amp; 1TB</b>"))
        assertTrue(syncMsg.contains("Vĩnh viễn"))
        assertTrue(syncMsg.contains("25.0%"))

        val summaryMsg = StatsTelegramSender.formatDailySummaryMessage(
            dayKey = "2026-12-13",
            sources = listOf(
                TelegramDailySourceLine("Alpha", 3L * gib, 100L * gib, 1000L * gib, null),
                TelegramDailySourceLine("Beta", 7L * gib, 500L * gib, 1000L * gib, null),
            ),
            tzOffsetMinutes = 480,
        )
        assertTrue(summaryMsg.startsWith(StatsTelegramSender.MESSAGE_SEPARATOR))
        assertFalse(summaryMsg.contains("🌙"))
        assertTrue(summaryMsg.contains("2026-12-13"))
        assertTrue(summaryMsg.indexOf("Beta") < summaryMsg.indexOf("Alpha"))

        val alertMsg = StatsTelegramSender.formatSmartAlertMessage(
            subscriptionName = "Alpha",
            alert = SmartAlertEvent(
                kind = SmartAlertKind.QUOTA_THRESHOLD,
                title = "Alpha · Đã dùng 91.0%",
                body = "Đã vượt ngưỡng 90%",
                isCritical = true,
            ),
            currMs = currMs,
            tzOffsetMinutes = 480,
        )
        assertTrue(alertMsg.startsWith(StatsTelegramSender.MESSAGE_SEPARATOR))
        assertFalse(alertMsg.contains("🚨"))
        assertTrue(alertMsg.contains("91.0%"))
        assertTrue(alertMsg.contains("<b>Cảnh báo · Alpha · Đã dùng 91.0%</b>"))
    }

    @Test
    fun `skips push notification when delta is zero and logs notification_skipped`() = runTest {
        val store = StatsWorkerStore(tempFolder.root)
        val tPrev = 1_765_342_020_000L
        val tCurr = tPrev + 60 * 60_000L
        val subEnabled = sub(
            id = "s-zero",
            name = "Zero Delta Sub",
            intervalMinutes = 60,
            lastSuccessAtMs = tPrev,
        ).copy(
            notifyOnAutoSync = true,
            lastUploadBytes = 100_000_000L,
            lastDownloadBytes = 200_000_000L,
        )
        store.writeConfig(
            WorkerConfigPayload(
                tzOffsetMinutes = 420,
                subscriptions = listOf(subEnabled),
            ),
        )

        val notified = mutableListOf<String>()
        StatsSyncEngine.run(
            store = store,
            targetId = null,
            isManual = false,
            triggerSource = "alarm",
            runAttemptCount = 0,
            clock = { tCurr },
            fetcher = { _, _ ->
                okFetch(
                    tCurr,
                    upload = 100_000_000L,
                    download = 200_000_000L,
                )
            },
            onNotifyDelta = { s, _, _, _, _, _ -> notified.add(s.id) },
        )

        assertTrue(notified.isEmpty())
        assertTrue(
            store.readLogs().any {
                it["eventType"] == "notification_skipped" &&
                    it["subscriptionId"] == "s-zero" &&
                    it["level"] == "success"
            },
        )
    }
}
