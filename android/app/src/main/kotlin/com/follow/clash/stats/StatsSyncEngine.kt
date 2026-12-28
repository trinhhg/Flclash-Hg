package com.follow.clash.stats

import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.delay
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock

enum class ScheduleAction {
    NOOP_ALREADY_CANCELLED,
    CANCEL_NEEDED,
    NOOP_KEEP_EXISTING,
    ENQUEUE_KEEP,
    ENQUEUE_UPDATE,
}

enum class SyncRunOutcome {
    SUCCESS,
    RETRY,
}

data class SchedulePlan(
    val action: ScheduleAction,
    val clampedIntervalMinutes: Int,
    val initialDelayMinutes: Long,
    val reason: String,
)

object StatsSchedulePlanner {
    fun plan(
        enabled: Boolean,
        intervalMinutes: Int,
        existingActive: Boolean,
        previousScheduledIntervalMinutes: Int?,
        config: WorkerConfigPayload,
        store: StatsWorkerStore,
        nowMs: Long = System.currentTimeMillis(),
        forceRescheduleDelay: Boolean = false,
    ): SchedulePlan {
        val clamped = intervalMinutes.coerceAtLeast(15)
        if (!enabled) {
            return if (existingActive) {
                SchedulePlan(
                    action = ScheduleAction.CANCEL_NEEDED,
                    clampedIntervalMinutes = clamped,
                    initialDelayMinutes = 0L,
                    reason = "auto_sync_disabled_or_no_subs",
                )
            } else {
                SchedulePlan(
                    action = ScheduleAction.NOOP_ALREADY_CANCELLED,
                    clampedIntervalMinutes = clamped,
                    initialDelayMinutes = 0L,
                    reason = "already_inactive",
                )
            }
        }

        if (existingActive && previousScheduledIntervalMinutes == clamped && !forceRescheduleDelay) {
            return SchedulePlan(
                action = ScheduleAction.NOOP_KEEP_EXISTING,
                clampedIntervalMinutes = clamped,
                initialDelayMinutes = 0L,
                reason = "schedule_unchanged",
            )
        }

        val initialDelayMinutes = computeInitialDelayMinutes(
            clampedIntervalMinutes = clamped,
            config = config,
            store = store,
            nowMs = nowMs,
        )

        if (existingActive) {
            val updateReason = if (forceRescheduleDelay) {
                "manual_sync_reset"
            } else {
                "interval_changed_${previousScheduledIntervalMinutes ?: 0}_to_$clamped"
            }
            return SchedulePlan(
                action = ScheduleAction.ENQUEUE_UPDATE,
                clampedIntervalMinutes = clamped,
                initialDelayMinutes = initialDelayMinutes,
                reason = updateReason,
            )
        }

        return SchedulePlan(
            action = ScheduleAction.ENQUEUE_KEEP,
            clampedIntervalMinutes = clamped,
            initialDelayMinutes = initialDelayMinutes,
            reason = "schedule_created",
        )
    }

    private fun computeInitialDelayMinutes(
        clampedIntervalMinutes: Int,
        config: WorkerConfigPayload,
        store: StatsWorkerStore,
        nowMs: Long,
    ): Long {
        val enabledSubs = config.subscriptions.filter { it.enabled }
        if (enabledSubs.isEmpty()) {
            val nextMs = StatsTimeMath.nextAlignedBoundaryUtcMs(
                utcEpochMs = nowMs,
                intervalMinutes = clampedIntervalMinutes,
                tzOffsetMinutes = config.tzOffsetMinutes,
                dayStartMinute = config.dayStartMinute,
                minLeadMs = 10_000L,
            )
            return kotlin.math.ceil((nextMs - nowMs) / 60_000.0)
                .toLong()
                .coerceIn(1L, clampedIntervalMinutes.toLong())
        }
        var earliestTargetMs = Long.MAX_VALUE
        for (sub in enabledSubs) {
            val st = store.getSubState(sub.id)
            val candidate = if (st?.retryPending == true) {
                maxOf(nowMs + 60_000L, st.nextRetryAtMs ?: nowMs + 60_000L)
            } else {
                val tz = sub.tzOffsetMinutesOverride ?: config.tzOffsetMinutes
                val dayStart = sub.dayStartMinuteOverride ?: config.dayStartMinute
                StatsTimeMath.nextAlignedBoundaryUtcMs(
                    utcEpochMs = nowMs,
                    intervalMinutes = sub.intervalMinutes,
                    tzOffsetMinutes = tz,
                    dayStartMinute = dayStart,
                    minLeadMs = 10_000L,
                )
            }
            if (candidate < earliestTargetMs) {
                earliestTargetMs = candidate
            }
        }
        val remainingMs = (earliestTargetMs - nowMs).coerceAtLeast(60_000L)
        return kotlin.math.ceil(remainingMs / 60_000.0)
            .toLong()
            .coerceIn(1L, clampedIntervalMinutes.toLong())
    }
}

object StatsSyncEngine {
    const val DEDUP_WINDOW_MS = 30_000L
    const val MAX_RETRY_ATTEMPTS = 3
    private const val BASE_RETRY_BACKOFF_MS = 5 * 60_000L

    private val syncMutex = Mutex()

    fun dueLeewayMsFor(
        intervalMs: Long,
        triggerSource: String = "workmanager",
    ): Long {
        return when (triggerSource) {
            "foreground" -> 0L
            "alarm" -> 60_000L
            else -> minOf(15 * 60_000L, intervalMs / 4L)
        }
    }

    suspend fun run(
        store: StatsWorkerStore,
        targetId: String?,
        isManual: Boolean,
        triggerSource: String,
        runAttemptCount: Int,
        fetcher: (WorkerSubConfig, WorkerConfigPayload) -> HeaderFetchResult = { sub, config ->
            StatsHttpFetcher.fetchHeader(
                rawUrl = sub.url,
                userAgent = sub.userAgent ?: config.defaultUserAgent,
                useLocalProxy = sub.useLocalProxy,
                localProxyPort = config.localProxyPort,
                retry403WithFallbackUa = config.retry403WithFallbackUa,
            )
        },
        clock: () -> Long = { System.currentTimeMillis() },
        delayFn: suspend (Long) -> Unit = { ms -> delay(ms) },
        telegramSender: ((String, String, String) -> TelegramSendResult)? = null,
        onSnapshotSaved: (String) -> Unit = {},
        onNotifyDelta: (
            sub: WorkerSubConfig,
            deltaBytes: Long,
            prevMs: Long,
            currMs: Long,
            tzOffsetMinutes: Int,
            config: WorkerConfigPayload,
        ) -> Unit = { _, _, _, _, _, _ -> },
        onNotifyFailure: (
            sub: WorkerSubConfig,
            reason: String,
            atMs: Long,
            tzOffsetMinutes: Int,
            config: WorkerConfigPayload,
        ) -> Unit = { _, _, _, _, _ -> },
        onSmartAlert: (
            sub: WorkerSubConfig,
            alert: SmartAlertEvent,
        ) -> Unit = { _, _ -> },
    ): SyncRunOutcome = syncMutex.withLock {
        val startMs = clock()
        val logSource = when {
            isManual -> "manual"
            triggerSource == "alarm" -> "alarm"
            else -> "worker"
        }
        store.updateRuntimeMeta { it.copy(lastWorkerStartAtMs = startMs) }

        val config = store.readConfig()
        val targets = if (targetId != null) {
            config.subscriptions.filter { it.id == targetId }
        } else {
            config.subscriptions.filter { it.enabled }
        }

        store.appendLog(
            SyncLogRecord(
                timestampMs = startMs,
                eventType = "worker_started",
                level = "success",
                source = logSource,
                subscriptionId = targetId,
                message = "Worker bắt đầu chạy (${targets.size} mục tiêu)",
                details = "trigger=$triggerSource, attempt=$runAttemptCount, manual=$isManual",
            ),
        )

        var hasTransientFailure = false
        var anyError = false
        var processedCount = 0
        val currentGlobalDayKey = StatsTimeMath.dayKeyFor(
            startMs,
            config.tzOffsetMinutes,
            config.dayStartMinute,
        )
        val rolledOverDaySummaries = mutableListOf<Pair<WorkerSubConfig, WorkerSubState>>()

        try {
            if (!isManual && !config.autoSyncEnabled) {
                store.appendLog(
                    SyncLogRecord(
                        timestampMs = clock(),
                        eventType = "worker_skipped_not_due",
                        level = "warning",
                        source = logSource,
                        message = "Tự động đồng bộ nền đang tắt, bỏ qua chu kỳ này",
                    ),
                )
                finishMeta(store, clock(), "SUCCESS")
                return@withLock SyncRunOutcome.SUCCESS
            }

            if (targets.isEmpty()) {
                store.appendLog(
                    SyncLogRecord(
                        timestampMs = clock(),
                        eventType = "worker_no_valid_subscriptions",
                        level = "warning",
                        source = logSource,
                        subscriptionId = targetId,
                        message = "Không có cấu hình nào đang bật để đồng bộ",
                    ),
                )
                finishMeta(store, clock(), "SUCCESS")
                return@withLock SyncRunOutcome.SUCCESS
            }

            for (sub in targets) {
                val nowMs = clock()
                val prevState = store.getSubState(sub.id)

                if (!isManual) {
                    if (store.hasRecentOkSnapshot(sub.id, withinMs = DEDUP_WINDOW_MS, nowMs = nowMs)) {
                        store.appendLog(
                            SyncLogRecord(
                                timestampMs = nowMs,
                                eventType = "worker_skipped_not_due",
                                level = "warning",
                                source = logSource,
                                subscriptionId = sub.id,
                                subscriptionName = sub.name,
                                message = "Bỏ qua do mới cập nhật thành công dưới 30 giây trước",
                            ),
                            secretUrl = sub.url,
                        )
                        continue
                    }

                    val intervalMs = sub.intervalMinutes.coerceAtLeast(15).toLong() * 60_000L
                    val slotToleranceMs = when (triggerSource) {
                        "foreground" -> 0L
                        "alarm" -> 2 * 60_000L
                        else -> minOf(10 * 60_000L, intervalMs / 4L)
                    }
                    val subTzOffset = sub.tzOffsetMinutesOverride ?: config.tzOffsetMinutes
                    val subDayStart = sub.dayStartMinuteOverride ?: config.dayStartMinute
                    val isRetryDue = prevState?.retryPending == true &&
                        (runAttemptCount > 0 ||
                            prevState.nextRetryAtMs == null ||
                            nowMs >= prevState.nextRetryAtMs)

                    if (!isRetryDue) {
                        if (prevState?.retryPending == true && prevState.nextRetryAtMs != null) {
                            val remainMin = ((prevState.nextRetryAtMs - nowMs) / 60_000L).coerceAtLeast(1L)
                            store.appendLog(
                                SyncLogRecord(
                                    timestampMs = nowMs,
                                    eventType = "worker_skipped_not_due",
                                    level = "warning",
                                    source = logSource,
                                    subscriptionId = sub.id,
                                    subscriptionName = sub.name,
                                    message = "Đang chờ mốc retry (còn khoảng $remainMin phút)",
                                ),
                                secretUrl = sub.url,
                            )
                            continue
                        }

                        val anchorMs = store.getEffectiveLastNonTransientMs(sub)
                        val activeSlotStartMs = StatsTimeMath.currentSlotBoundaryUtcMs(
                            utcEpochMs = nowMs + slotToleranceMs,
                            intervalMinutes = sub.intervalMinutes,
                            tzOffsetMinutes = subTzOffset,
                            dayStartMinute = subDayStart,
                        )
                        val alreadySatisfied = anchorMs != null &&
                            anchorMs >= activeSlotStartMs - 2 * 60_000L
                        if (alreadySatisfied) {
                            val nextSlotMs = StatsTimeMath.nextAlignedBoundaryUtcMs(
                                utcEpochMs = nowMs,
                                intervalMinutes = sub.intervalMinutes,
                                tzOffsetMinutes = subTzOffset,
                                dayStartMinute = subDayStart,
                                minLeadMs = 10_000L,
                            )
                            val remainMin = ((nextSlotMs - nowMs) / 60_000L).coerceAtLeast(1L)
                            store.appendLog(
                                SyncLogRecord(
                                    timestampMs = nowMs,
                                    eventType = "worker_skipped_not_due",
                                    level = "warning",
                                    source = logSource,
                                    subscriptionId = sub.id,
                                    subscriptionName = sub.name,
                                    message = "Đã đồng bộ trong mốc giờ này (mốc kế tiếp sau ~$remainMin phút)",
                                ),
                                secretUrl = sub.url,
                            )
                            continue
                        }
                    }
                }

                if (processedCount > 0 && config.interRequestDelayMs > 0L) {
                    delayFn(config.interRequestDelayMs)
                }
                processedCount++
                store.appendLog(
                    SyncLogRecord(
                        timestampMs = nowMs,
                        eventType = "http_started",
                        level = "success",
                        source = logSource,
                        subscriptionId = sub.id,
                        subscriptionName = sub.name,
                        message = "Bắt đầu gửi HTTP GET kiểm tra header",
                        details = "useLocalProxy=${sub.useLocalProxy}",
                    ),
                    secretUrl = sub.url,
                )

                val result = try {
                    fetcher(sub, config)
                } catch (ce: CancellationException) {
                    throw ce
                } catch (t: Throwable) {
                    val errTime = clock()
                    HeaderFetchResult(
                        requestedAtMs = nowMs,
                        recordedAtMs = errTime,
                        status = "network_error",
                        httpStatus = null,
                        parsedHeader = null,
                        errorMessage = StatsHeaderParser.sanitizeErrorMessage(
                            t.message ?: t.javaClass.simpleName,
                            secretUrl = sub.url,
                        ),
                        isTransientFailure = true,
                    )
                }

                val elapsedMs = (result.recordedAtMs - result.requestedAtMs).coerceAtLeast(0L)
                val tzOffset = sub.tzOffsetMinutesOverride ?: config.tzOffsetMinutes
                val dayStart = sub.dayStartMinuteOverride ?: config.dayStartMinute
                val dayKey = StatsTimeMath.dayKeyFor(result.recordedAtMs, tzOffset, dayStart)
                val hourSlot = StatsTimeMath.hourSlotFor(result.recordedAtMs, tzOffset, dayStart)
                val parsed = result.parsedHeader

                val isHttp2xx = result.httpStatus != null && result.httpStatus in 200..299
                if (result.usedFallbackUa) {
                    store.appendLog(
                        SyncLogRecord(
                            timestampMs = result.recordedAtMs,
                            eventType = "http_403_fallback",
                            level = if (isHttp2xx) "success" else "warning",
                            source = logSource,
                            subscriptionId = sub.id,
                            subscriptionName = sub.name,
                            message = if (isHttp2xx) {
                                "HTTP 403 đã tự động đổi User-Agent dự phòng và thành công"
                            } else {
                                "HTTP 403 dù đã thử User-Agent dự phòng"
                            },
                            details = "ua=${result.effectiveUa}, waf=${result.wafDetected}",
                        ),
                        secretUrl = sub.url,
                    )
                }

                val isCounterUsable = isHttp2xx &&
                    (result.status == "ok" || result.status == "partial_header") &&
                    (parsed?.uploadBytes != null || parsed?.downloadBytes != null)

                if (!isHttp2xx) {
                    anyError = true
                    val code = result.httpStatus
                    val isRevokedOrExpired = code == 401 || code == 403 || code == 404 || code == 410
                    val nextAttempt = if (result.isTransientFailure) {
                        (prevState?.retryAttemptCount ?: runAttemptCount) + 1
                    } else {
                        0
                    }
                    val canRetry = result.isTransientFailure &&
                        runAttemptCount < MAX_RETRY_ATTEMPTS &&
                        nextAttempt <= MAX_RETRY_ATTEMPTS
                    val nextRetryAt = if (canRetry) {
                        val shift = (nextAttempt - 1).coerceIn(0, 3)
                        result.recordedAtMs + (BASE_RETRY_BACKOFF_MS shl shift)
                    } else {
                        null
                    }
                    if (canRetry) {
                        hasTransientFailure = true
                    }

                    val failMsg = when {
                        code == 403 && result.wafDetected ->
                            "HTTP 403 — Bị WAF/Cloudflare chặn tạm thời${if (canRetry) " (sẽ thử lại)" else ""}"
                        code != null && isRevokedOrExpired ->
                            "HTTP $code — Subscription có thể đã hết hạn hoặc bị thu hồi"
                        code != null ->
                            "HTTP lỗi $code${if (canRetry) " (sẽ thử lại)" else ""}"
                        result.status == "timeout" ->
                            "Quá thời gian chờ kết nối HTTP${if (canRetry) " (sẽ thử lại)" else ""}"
                        else ->
                            "Lỗi mạng khi tải header${if (canRetry) " (sẽ thử lại)" else ""}"
                    }
                    store.appendLog(
                        SyncLogRecord(
                            timestampMs = result.recordedAtMs,
                            eventType = "http_failed",
                            level = "error",
                            source = logSource,
                            subscriptionId = sub.id,
                            subscriptionName = sub.name,
                            message = failMsg,
                            details = result.errorMessage,
                            durationMs = elapsedMs,
                        ),
                        secretUrl = sub.url,
                    )

                    val authEval = StatsAlertEvaluator.evaluateAuthFailure(
                        sub = sub,
                        prevState = prevState,
                        httpStatus = code,
                        wafDetected = result.wafDetected,
                        currMs = result.recordedAtMs,
                        currDayKey = dayKey,
                        config = config,
                    )

                    store.recordSubscriptionOutcome(
                        record = PendingSnapshotRecord(
                            subscriptionId = sub.id,
                            requestedAtMs = result.requestedAtMs,
                            recordedAtMs = result.recordedAtMs,
                            statDayKey = dayKey,
                            statHourSlot = hourSlot,
                            triggerSource = triggerSource,
                            status = result.status,
                            httpStatus = result.httpStatus,
                            rawHeader = null,
                            uploadBytes = null,
                            downloadBytes = null,
                            totalBytes = null,
                            expireEpochSec = null,
                            errorMessage = result.errorMessage,
                        ),
                        isHttpSuccess = false,
                        isCounterSuccess = false,
                        isTransientFailure = result.isTransientFailure,
                        retryPending = canRetry,
                        retryAttemptCount = nextAttempt,
                        nextRetryAtMs = nextRetryAt,
                        appendSnapshot = true,
                        alertEval = authEval,
                    )
                    onSnapshotSaved(sub.id)
                    if (!isManual && sub.notifyOnAutoSync) {
                        val failInQuiet = config.quietHoursEnabled &&
                            StatsAlertEvaluator.isInQuietHours(
                                result.recordedAtMs,
                                tzOffset,
                                config.quietHoursStartMinute,
                                config.quietHoursEndMinute,
                            )
                        if (!failInQuiet || config.quietHoursAllowCritical) {
                            onNotifyFailure(
                                sub,
                                failMsg,
                                result.recordedAtMs,
                                tzOffset,
                                config,
                            )
                        } else {
                            store.appendLog(
                                SyncLogRecord(
                                    timestampMs = result.recordedAtMs,
                                    eventType = "notification_skipped",
                                    level = "warning",
                                    source = logSource,
                                    subscriptionId = sub.id,
                                    subscriptionName = sub.name,
                                    message = "Bỏ qua thông báo lỗi đồng bộ do đang trong giờ yên tĩnh",
                                ),
                                secretUrl = sub.url,
                            )
                        }
                    }
                    dispatchSmartAlerts(
                        sub = sub,
                        alerts = authEval.alerts,
                        currMs = result.recordedAtMs,
                        tzOffsetMinutes = tzOffset,
                        config = config,
                        store = store,
                        logSource = logSource,
                        telegramSender = telegramSender,
                        onSmartAlert = onSmartAlert,
                    )
                    continue
                }

                // HTTP 2xx succeeded
                store.appendLog(
                    SyncLogRecord(
                        timestampMs = result.recordedAtMs,
                        eventType = "http_succeeded",
                        level = "success",
                        source = logSource,
                        subscriptionId = sub.id,
                        subscriptionName = sub.name,
                        message = "HTTP ${result.httpStatus} thành công",
                        durationMs = elapsedMs,
                    ),
                    secretUrl = sub.url,
                )

                if (!isCounterUsable) {
                    anyError = true
                    store.appendLog(
                        SyncLogRecord(
                            timestampMs = result.recordedAtMs,
                            eventType = "header_invalid",
                            level = if (result.status == "missing_header") "warning" else "error",
                            source = logSource,
                            subscriptionId = sub.id,
                            subscriptionName = sub.name,
                            message = if (result.status == "missing_header") {
                                "Thiếu header subscription-userinfo, không suy diễn thành 0"
                            } else {
                                "Header subscription-userinfo sai định dạng hoặc thiếu cả upload/download"
                            },
                            details = result.errorMessage,
                        ),
                        secretUrl = sub.url,
                    )
                    store.recordSubscriptionOutcome(
                        record = PendingSnapshotRecord(
                            subscriptionId = sub.id,
                            requestedAtMs = result.requestedAtMs,
                            recordedAtMs = result.recordedAtMs,
                            statDayKey = dayKey,
                            statHourSlot = hourSlot,
                            triggerSource = triggerSource,
                            status = result.status,
                            httpStatus = result.httpStatus,
                            rawHeader = null,
                            uploadBytes = null,
                            downloadBytes = null,
                            totalBytes = null,
                            expireEpochSec = parsed?.expireEpochSec,
                            errorMessage = result.errorMessage,
                        ),
                        isHttpSuccess = true,
                        isCounterSuccess = false,
                        isTransientFailure = false,
                        retryPending = false,
                        retryAttemptCount = 0,
                        nextRetryAtMs = null,
                        appendSnapshot = true,
                    )
                    onSnapshotSaved(sub.id)
                    if (!isManual && sub.notifyOnAutoSync) {
                        val headerFailReason = if (result.status == "missing_header") {
                            "Thiếu header subscription-userinfo"
                        } else {
                            "Header subscription-userinfo sai định dạng"
                        }
                        val failInQuiet = config.quietHoursEnabled &&
                            StatsAlertEvaluator.isInQuietHours(
                                result.recordedAtMs,
                                tzOffset,
                                config.quietHoursStartMinute,
                                config.quietHoursEndMinute,
                            )
                        if (!failInQuiet || config.quietHoursAllowCritical) {
                            onNotifyFailure(
                                sub,
                                headerFailReason,
                                result.recordedAtMs,
                                tzOffset,
                                config,
                            )
                        } else {
                            store.appendLog(
                                SyncLogRecord(
                                    timestampMs = result.recordedAtMs,
                                    eventType = "notification_skipped",
                                    level = "warning",
                                    source = logSource,
                                    subscriptionId = sub.id,
                                    subscriptionName = sub.name,
                                    message = "Bỏ qua thông báo lỗi header do đang trong giờ yên tĩnh",
                                ),
                                secretUrl = sub.url,
                            )
                        }
                    }
                    continue
                }

                // Header has usable counters
                if (result.status == "partial_header") {
                    store.appendLog(
                        SyncLogRecord(
                            timestampMs = result.recordedAtMs,
                            eventType = "header_invalid",
                            level = "warning",
                            source = logSource,
                            subscriptionId = sub.id,
                            subscriptionName = sub.name,
                            message = "Header chỉ có một phần trường (không ghi đè số liệu thiếu bằng 0)",
                            details = result.errorMessage,
                        ),
                        secretUrl = sub.url,
                    )
                } else {
                    store.appendLog(
                        SyncLogRecord(
                            timestampMs = result.recordedAtMs,
                            eventType = "header_valid",
                            level = "success",
                            source = logSource,
                            subscriptionId = sub.id,
                            subscriptionName = sub.name,
                            message = "Header subscription-userinfo hợp lệ",
                        ),
                        secretUrl = sub.url,
                    )
                }

                val newUp = parsed.uploadBytes
                val newDown = parsed.downloadBytes
                val newTotal = parsed.totalBytes
                val newExpire = parsed.expireEpochSec
                val prevUp = prevState?.lastUploadBytes ?: sub.lastUploadBytes
                val prevDown = prevState?.lastDownloadBytes ?: sub.lastDownloadBytes
                val prevSuccessMs = store.getEffectiveLastSuccessMs(sub)

                val resetDetected = (prevUp != null && newUp != null && newUp < prevUp) ||
                    (prevDown != null && newDown != null && newDown < prevDown)
                if (resetDetected) {
                    store.appendLog(
                        SyncLogRecord(
                            timestampMs = result.recordedAtMs,
                            eventType = "counter_reset_detected",
                            level = "warning",
                            source = logSource,
                            subscriptionId = sub.id,
                            subscriptionName = sub.name,
                            message = "Phát hiện bộ đếm nhà cung cấp reset (không tính delta âm)",
                        ),
                        secretUrl = sub.url,
                    )
                } else if (prevUp != null &&
                    prevDown != null &&
                    newUp == prevUp &&
                    newDown == prevDown &&
                    newTotal == prevState?.lastTotalBytes &&
                    newExpire == prevState?.lastExpireEpochSec
                ) {
                    store.appendLog(
                        SyncLogRecord(
                            timestampMs = result.recordedAtMs,
                            eventType = "snapshot_unchanged",
                            level = "success",
                            source = logSource,
                            subscriptionId = sub.id,
                            subscriptionName = sub.name,
                            message = "Dữ liệu counter từ nhà cung cấp không thay đổi so với lần trước",
                        ),
                        secretUrl = sub.url,
                    )
                }

                if (newExpire != null && newExpire > 0L && newExpire * 1000L <= result.recordedAtMs) {
                    store.appendLog(
                        SyncLogRecord(
                            timestampMs = result.recordedAtMs,
                            eventType = "anomaly",
                            level = "warning",
                            source = logSource,
                            subscriptionId = sub.id,
                            subscriptionName = sub.name,
                            message = "Gói subscription đã quá hạn theo trường expire từ header",
                        ),
                        secretUrl = sub.url,
                    )
                }

                val hasPriorCounter = prevSuccessMs != null && (prevUp != null || prevDown != null)
                val upDelta = if (hasPriorCounter && prevUp != null && newUp != null) {
                    if (newUp >= prevUp) newUp - prevUp else newUp
                } else {
                    0L
                }
                val downDelta = if (hasPriorCounter && prevDown != null && newDown != null) {
                    if (newDown >= prevDown) newDown - prevDown else newDown
                } else {
                    0L
                }
                val totalDelta = upDelta + downDelta

                val prevDayKeyStored = prevState?.dailyUsageDayKey
                if (!isManual &&
                    prevDayKeyStored != null &&
                    prevDayKeyStored != dayKey
                ) {
                    rolledOverDaySummaries.add(sub to prevState)
                }

                val alertEval = StatsAlertEvaluator.evaluateSuccess(
                    sub = sub,
                    prevState = prevState,
                    newUp = newUp,
                    newDown = newDown,
                    newTotal = newTotal,
                    newExpireEpochSec = newExpire,
                    prevSuccessMs = prevSuccessMs,
                    currMs = result.recordedAtMs,
                    currDayKey = dayKey,
                    resetDetected = resetDetected,
                    deltaBytes = totalDelta,
                    config = config,
                )

                val record = PendingSnapshotRecord(
                    subscriptionId = sub.id,
                    requestedAtMs = result.requestedAtMs,
                    recordedAtMs = result.recordedAtMs,
                    statDayKey = dayKey,
                    statHourSlot = hourSlot,
                    triggerSource = triggerSource,
                    status = result.status,
                    httpStatus = result.httpStatus,
                    rawHeader = parsed.rawHeader,
                    uploadBytes = newUp,
                    downloadBytes = newDown,
                    totalBytes = newTotal,
                    expireEpochSec = newExpire,
                    errorMessage = result.errorMessage,
                )
                store.recordSubscriptionOutcome(
                    record = record,
                    isHttpSuccess = true,
                    isCounterSuccess = true,
                    isTransientFailure = false,
                    retryPending = false,
                    retryAttemptCount = 0,
                    nextRetryAtMs = null,
                    appendSnapshot = true,
                    alertEval = alertEval,
                    dailyUsageDayKey = dayKey,
                    dailyUsageDeltaBytes = totalDelta,
                )
                store.appendLog(
                    SyncLogRecord(
                        timestampMs = clock(),
                        eventType = "snapshot_saved",
                        level = "success",
                        source = logSource,
                        subscriptionId = sub.id,
                        subscriptionName = sub.name,
                        message = "Đã lưu snapshot chờ đồng bộ vào lịch sử (${result.status})",
                        durationMs = elapsedMs,
                    ),
                    secretUrl = sub.url,
                )
                onSnapshotSaved(sub.id)

                val inQuietHours = config.quietHoursEnabled &&
                    StatsAlertEvaluator.isInQuietHours(
                        result.recordedAtMs,
                        tzOffset,
                        config.quietHoursStartMinute,
                        config.quietHoursEndMinute,
                    )

                if (!isManual && hasPriorCounter) {
                    if (sub.notifyOnAutoSync && totalDelta <= 0L) {
                        store.appendLog(
                            SyncLogRecord(
                                timestampMs = result.recordedAtMs,
                                eventType = "notification_skipped",
                                level = "success",
                                source = logSource,
                                subscriptionId = sub.id,
                                subscriptionName = sub.name,
                                message = "Bỏ qua thông báo đẩy vì lưu lượng không tăng (+0 B)",
                            ),
                            secretUrl = sub.url,
                        )
                    } else if (sub.notifyOnAutoSync && !inQuietHours) {
                        onNotifyDelta(
                            sub,
                            totalDelta,
                            prevSuccessMs!!,
                            result.recordedAtMs,
                            tzOffset,
                            config,
                        )
                    } else if (sub.notifyOnAutoSync && inQuietHours) {
                        store.appendLog(
                            SyncLogRecord(
                                timestampMs = result.recordedAtMs,
                                eventType = "notification_skipped",
                                level = "warning",
                                source = logSource,
                                subscriptionId = sub.id,
                                subscriptionName = sub.name,
                                message = "Bỏ qua thông báo đẩy do đang trong khung giờ yên tĩnh",
                            ),
                            secretUrl = sub.url,
                        )
                    }
                    if (config.telegramEnabled &&
                        config.telegramOnAutoSync &&
                        sub.telegramEnabled &&
                        config.telegramBotToken.isNotBlank() &&
                        config.telegramChatId.isNotBlank()
                    ) {
                        val afterState = store.getSubState(sub.id)
                        val todayTotal = afterState?.takeIf { it.dailyUsageDayKey == dayKey }?.dailyUsageBytes
                            ?: totalDelta
                        val usedTotal = if (newUp != null || newDown != null) {
                            (newUp ?: 0L) + (newDown ?: 0L)
                        } else {
                            null
                        }
                        val tgText = StatsTelegramSender.formatAutoSyncMessage(
                            subscriptionName = sub.name,
                            deltaBytes = totalDelta,
                            upDeltaBytes = upDelta,
                            downDeltaBytes = downDelta,
                            prevMs = prevSuccessMs!!,
                            currMs = result.recordedAtMs,
                            todayTotalBytes = todayTotal,
                            usedTotalBytes = usedTotal,
                            quotaTotalBytes = newTotal,
                            expireEpochSec = newExpire,
                            resetDetected = resetDetected,
                            tzOffsetMinutes = tzOffset,
                            dayStartMinute = dayStart,
                            unitSystem = config.unitSystem,
                            displayMode = config.displayMode,
                        )
                        sendTelegramWithLog(
                            token = config.telegramBotToken,
                            chatId = config.telegramChatId,
                            apiBaseUrl = config.telegramApiBaseUrl,
                            text = tgText,
                            sub = sub,
                            store = store,
                            logSource = logSource,
                            telegramSender = telegramSender,
                            parseMode = "HTML",
                        )
                    }
                }

                dispatchSmartAlerts(
                    sub = sub,
                    alerts = alertEval.alerts,
                    currMs = result.recordedAtMs,
                    tzOffsetMinutes = tzOffset,
                    config = config,
                    store = store,
                    logSource = logSource,
                    telegramSender = telegramSender,
                    onSmartAlert = onSmartAlert,
                )
            }

            if (!isManual &&
                config.telegramEnabled &&
                config.telegramDailySummaryEnabled &&
                config.telegramBotToken.isNotBlank() &&
                config.telegramChatId.isNotBlank() &&
                rolledOverDaySummaries.isNotEmpty()
            ) {
                val finishedDayKey = rolledOverDaySummaries
                    .mapNotNull { it.second.dailyUsageDayKey }
                    .firstOrNull()
                val runtimeMeta = store.readRuntimeMeta()
                if (finishedDayKey != null &&
                    finishedDayKey != currentGlobalDayKey &&
                    runtimeMeta.lastDailySummaryDayKey != finishedDayKey
                ) {
                    val allStates = store.getAllSubStates()
                    val eligibleSubs = config.subscriptions.filter { it.enabled && it.telegramEnabled }
                    if (eligibleSubs.isNotEmpty()) {
                        val summarySources = mutableListOf<TelegramDailySourceLine>()
                        for (s in eligibleSubs) {
                            val st = allStates[s.id]
                            val usedThatDay = if (st?.dailyUsageDayKey == finishedDayKey) {
                                st.dailyUsageBytes
                            } else {
                                rolledOverDaySummaries.firstOrNull { it.first.id == s.id }?.second?.dailyUsageBytes ?: 0L
                            }
                            val usedTotal = if (st?.lastUploadBytes != null || st?.lastDownloadBytes != null) {
                                (st.lastUploadBytes ?: 0L) + (st.lastDownloadBytes ?: 0L)
                            } else {
                                null
                            }
                            summarySources.add(
                                TelegramDailySourceLine(
                                    name = s.name,
                                    dayBytes = usedThatDay,
                                    usedTotalBytes = usedTotal,
                                    quotaTotalBytes = st?.lastTotalBytes,
                                    expireEpochSec = st?.lastExpireEpochSec,
                                ),
                            )
                        }
                        val summaryText = StatsTelegramSender.formatDailySummaryMessage(
                            dayKey = finishedDayKey,
                            sources = summarySources,
                            tzOffsetMinutes = config.tzOffsetMinutes,
                            dayStartMinute = config.dayStartMinute,
                            unitSystem = config.unitSystem,
                            displayMode = config.displayMode,
                        )
                        val res = sendTelegramWithLog(
                            token = config.telegramBotToken,
                            chatId = config.telegramChatId,
                            apiBaseUrl = config.telegramApiBaseUrl,
                            text = summaryText,
                            sub = null,
                            store = store,
                            logSource = logSource,
                            telegramSender = telegramSender,
                            parseMode = "HTML",
                        )
                        if (res.ok) {
                            store.updateRuntimeMeta { it.copy(lastDailySummaryDayKey = finishedDayKey) }
                        }
                    }
                }
            }

            val endMs = clock()
            val totalDuration = (endMs - startMs).coerceAtLeast(0L)
            if (hasTransientFailure && runAttemptCount < MAX_RETRY_ATTEMPTS) {
                store.appendLog(
                    SyncLogRecord(
                        timestampMs = endMs,
                        eventType = "worker_retry",
                        level = "warning",
                        source = logSource,
                        message = "Worker yêu cầu WorkManager thử lại (attempt ${runAttemptCount + 1}/$MAX_RETRY_ATTEMPTS)",
                        durationMs = totalDuration,
                    ),
                )
                finishMeta(store, endMs, "RETRY")
                return@withLock SyncRunOutcome.RETRY
            }

            store.appendLog(
                SyncLogRecord(
                    timestampMs = endMs,
                    eventType = "worker_finished",
                    level = if (anyError) "warning" else "success",
                    source = logSource,
                    message = "Worker hoàn tất ($processedCount/${targets.size} mục tiêu đã xử lý)",
                    durationMs = totalDuration,
                ),
            )
            finishMeta(store, endMs, "SUCCESS")
            return@withLock SyncRunOutcome.SUCCESS
        } catch (ce: CancellationException) {
            val stopMs = clock()
            store.appendLog(
                SyncLogRecord(
                    timestampMs = stopMs,
                    eventType = "worker_stopped_or_failed",
                    level = "warning",
                    source = logSource,
                    message = "Worker bị hệ thống Android dừng giữa chừng",
                    details = ce.javaClass.simpleName,
                ),
            )
            finishMeta(store, stopMs, "STOPPED")
            throw ce
        } catch (t: Throwable) {
            val errMs = clock()
            store.appendLog(
                SyncLogRecord(
                    timestampMs = errMs,
                    eventType = "worker_stopped_or_failed",
                    level = "error",
                    source = logSource,
                    message = "Worker gặp lỗi ngoại lệ không mong muốn",
                    details = t.message ?: t.javaClass.simpleName,
                ),
            )
            finishMeta(store, errMs, "FAILED")
            return@withLock if (runAttemptCount < MAX_RETRY_ATTEMPTS) {
                SyncRunOutcome.RETRY
            } else {
                SyncRunOutcome.SUCCESS
            }
        }
    }

    private fun dispatchSmartAlerts(
        sub: WorkerSubConfig,
        alerts: List<SmartAlertEvent>,
        currMs: Long,
        tzOffsetMinutes: Int,
        config: WorkerConfigPayload,
        store: StatsWorkerStore,
        logSource: String,
        telegramSender: ((String, String, String) -> TelegramSendResult)?,
        onSmartAlert: (WorkerSubConfig, SmartAlertEvent) -> Unit,
    ) {
        if (alerts.isEmpty()) return
        val inQuietHours = config.quietHoursEnabled &&
            StatsAlertEvaluator.isInQuietHours(
                currMs,
                tzOffsetMinutes,
                config.quietHoursStartMinute,
                config.quietHoursEndMinute,
            )
        for (alert in alerts) {
            store.appendLog(
                SyncLogRecord(
                    timestampMs = currMs,
                    eventType = "smart_alert_triggered",
                    level = if (alert.isCritical) "error" else "warning",
                    source = logSource,
                    subscriptionId = sub.id,
                    subscriptionName = sub.name,
                    message = "${alert.title} — ${alert.body}",
                ),
                secretUrl = sub.url,
            )
            val allowNotification = !inQuietHours || (config.quietHoursAllowCritical && alert.isCritical)
            if (allowNotification) {
                onSmartAlert(sub, alert)
            }
            if (config.telegramEnabled &&
                config.telegramOnSmartAlert &&
                sub.telegramEnabled &&
                config.telegramBotToken.isNotBlank() &&
                config.telegramChatId.isNotBlank()
            ) {
                val dayStart = sub.dayStartMinuteOverride ?: config.dayStartMinute
                val alertMsg = StatsTelegramSender.formatSmartAlertMessage(
                    subscriptionName = sub.name,
                    alert = alert,
                    currMs = currMs,
                    tzOffsetMinutes = tzOffsetMinutes,
                    dayStartMinute = dayStart,
                )
                sendTelegramWithLog(
                    token = config.telegramBotToken,
                    chatId = config.telegramChatId,
                    apiBaseUrl = config.telegramApiBaseUrl,
                    text = alertMsg,
                    sub = sub,
                    store = store,
                    logSource = logSource,
                    telegramSender = telegramSender,
                    parseMode = "HTML",
                )
            }
        }
    }

    private fun sendTelegramWithLog(
        token: String,
        chatId: String,
        apiBaseUrl: String,
        text: String,
        sub: WorkerSubConfig?,
        store: StatsWorkerStore,
        logSource: String,
        telegramSender: ((String, String, String) -> TelegramSendResult)?,
        parseMode: String? = "HTML",
    ): TelegramSendResult {
        val res = if (telegramSender != null) {
            telegramSender(token, chatId, text)
        } else {
            StatsTelegramSender.sendMessage(
                botToken = token,
                chatId = chatId,
                text = text,
                apiBaseUrl = apiBaseUrl,
                parseMode = parseMode,
            )
        }
        store.appendLog(
            SyncLogRecord(
                eventType = if (res.ok) "telegram_sent" else "telegram_failed",
                level = if (res.ok) "success" else "error",
                source = logSource,
                subscriptionId = sub?.id,
                subscriptionName = sub?.name,
                message = if (res.ok) {
                    "Đã gửi báo cáo Telegram"
                } else {
                    "Gửi Telegram thất bại: ${res.error ?: "không rõ lỗi"}"
                },
            ),
            secretUrl = sub?.url,
        )
        return res
    }

    private fun finishMeta(store: StatsWorkerStore, endMs: Long, result: String) {
        store.updateRuntimeMeta {
            it.copy(
                lastWorkerEndAtMs = endMs,
                lastWorkerResult = result,
            )
        }
    }
}
