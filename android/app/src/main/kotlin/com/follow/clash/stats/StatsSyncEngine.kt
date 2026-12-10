package com.follow.clash.stats

import kotlinx.coroutines.CancellationException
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

        if (existingActive && previousScheduledIntervalMinutes == clamped) {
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
            return SchedulePlan(
                action = ScheduleAction.ENQUEUE_UPDATE,
                clampedIntervalMinutes = clamped,
                initialDelayMinutes = initialDelayMinutes,
                reason = "interval_changed_${previousScheduledIntervalMinutes ?: 0}_to_$clamped",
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
            return clampedIntervalMinutes.toLong()
        }
        var earliestRemainingMs = clampedIntervalMinutes.toLong() * 60_000L
        for (sub in enabledSubs) {
            val st = store.getSubState(sub.id)
            if (st?.retryPending == true) {
                val retryWait = ((st.nextRetryAtMs ?: nowMs) - nowMs).coerceAtLeast(0L)
                earliestRemainingMs = minOf(earliestRemainingMs, retryWait)
                continue
            }
            val subIntervalMs = sub.intervalMinutes.coerceAtLeast(15).toLong() * 60_000L
            val lastSuccess = store.getEffectiveLastSuccessMs(sub)
            if (lastSuccess == null) {
                earliestRemainingMs = minOf(earliestRemainingMs, 1L * 60_000L)
            } else {
                val remainingMs = ((lastSuccess + subIntervalMs) - nowMs).coerceAtLeast(60_000L)
                earliestRemainingMs = minOf(earliestRemainingMs, remainingMs)
            }
        }
        val minutes = (earliestRemainingMs / 60_000L).coerceIn(1L, clampedIntervalMinutes.toLong())
        return minutes
    }
}

object StatsSyncEngine {
    const val DEDUP_WINDOW_MS = 30_000L
    const val MAX_RETRY_ATTEMPTS = 3
    private const val BASE_RETRY_BACKOFF_MS = 5 * 60_000L

    private val syncMutex = Mutex()

    fun dueLeewayMsFor(intervalMs: Long): Long {
        // Periodic WorkManager jobs can fire inside Android's flex/batching window up to 15 min early.
        return minOf(15 * 60_000L, intervalMs / 4L)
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
            )
        },
        clock: () -> Long = { System.currentTimeMillis() },
        onSnapshotSaved: (String) -> Unit = {},
        onNotifyDelta: (
            sub: WorkerSubConfig,
            deltaBytes: Long,
            prevMs: Long,
            currMs: Long,
            tzOffsetMinutes: Int,
            config: WorkerConfigPayload,
        ) -> Unit = { _, _, _, _, _, _ -> },
    ): SyncRunOutcome = syncMutex.withLock {
        val startMs = clock()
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
                source = if (isManual) "manual" else "worker",
                subscriptionId = targetId,
                message = "Worker bắt đầu chạy (${targets.size} mục tiêu)",
                details = "trigger=$triggerSource, attempt=$runAttemptCount, manual=$isManual",
            ),
        )

        var hasTransientFailure = false
        var anyError = false
        var processedCount = 0

        try {
            if (!isManual && !config.autoSyncEnabled) {
                store.appendLog(
                    SyncLogRecord(
                        timestampMs = clock(),
                        eventType = "worker_skipped_not_due",
                        level = "warning",
                        source = "worker",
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
                        source = if (isManual) "manual" else "worker",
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
                                source = "worker",
                                subscriptionId = sub.id,
                                subscriptionName = sub.name,
                                message = "Bỏ qua do mới cập nhật thành công dưới 30 giây trước",
                            ),
                            secretUrl = sub.url,
                        )
                        continue
                    }

                    val intervalMs = sub.intervalMinutes.coerceAtLeast(15).toLong() * 60_000L
                    val dueLeewayMs = dueLeewayMsFor(intervalMs)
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
                                    source = "worker",
                                    subscriptionId = sub.id,
                                    subscriptionName = sub.name,
                                    message = "Đang chờ mốc retry (còn khoảng $remainMin phút)",
                                ),
                                secretUrl = sub.url,
                            )
                            continue
                        }

                        val anchorMs = store.getEffectiveLastNonTransientMs(sub)
                        if (anchorMs != null && nowMs - anchorMs < intervalMs - dueLeewayMs) {
                            val remainMin = (((anchorMs + intervalMs) - nowMs) / 60_000L).coerceAtLeast(1L)
                            store.appendLog(
                                SyncLogRecord(
                                    timestampMs = nowMs,
                                    eventType = "worker_skipped_not_due",
                                    level = "warning",
                                    source = "worker",
                                    subscriptionId = sub.id,
                                    subscriptionName = sub.name,
                                    message = "Chưa đến chu kỳ kế tiếp (còn ~$remainMin phút)",
                                ),
                                secretUrl = sub.url,
                            )
                            continue
                        }
                    }
                }

                processedCount++
                store.appendLog(
                    SyncLogRecord(
                        timestampMs = nowMs,
                        eventType = "http_started",
                        level = "success",
                        source = if (isManual) "manual" else "worker",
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
                            source = if (isManual) "manual" else "worker",
                            subscriptionId = sub.id,
                            subscriptionName = sub.name,
                            message = failMsg,
                            details = result.errorMessage,
                            durationMs = elapsedMs,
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
                    )
                    onSnapshotSaved(sub.id)
                    continue
                }

                // HTTP 2xx succeeded
                store.appendLog(
                    SyncLogRecord(
                        timestampMs = result.recordedAtMs,
                        eventType = "http_succeeded",
                        level = "success",
                        source = if (isManual) "manual" else "worker",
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
                            source = if (isManual) "manual" else "worker",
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
                    continue
                }

                // Header has usable counters
                if (result.status == "partial_header") {
                    store.appendLog(
                        SyncLogRecord(
                            timestampMs = result.recordedAtMs,
                            eventType = "header_invalid",
                            level = "warning",
                            source = if (isManual) "manual" else "worker",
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
                            source = if (isManual) "manual" else "worker",
                            subscriptionId = sub.id,
                            subscriptionName = sub.name,
                            message = "Header subscription-userinfo hợp lệ",
                        ),
                        secretUrl = sub.url,
                    )
                }

                val newUp = parsed?.uploadBytes
                val newDown = parsed?.downloadBytes
                val newTotal = parsed?.totalBytes
                val newExpire = parsed?.expireEpochSec
                val prevUp = prevState?.lastUploadBytes
                val prevDown = prevState?.lastDownloadBytes
                val prevSuccessMs = store.getEffectiveLastSuccessMs(sub)

                val resetDetected = (prevUp != null && newUp != null && newUp < prevUp) ||
                    (prevDown != null && newDownload != null && newDown < prevDown)
                if (resetDetected) {
                    store.appendLog(
                        SyncLogRecord(
                            timestampMs = result.recordedAtMs,
                            eventType = "counter_reset_detected",
                            level = "warning",
                            source = if (isManual) "manual" else "worker",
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
                    newTotal == prevState.lastTotalBytes &&
                    newExpire == prevState.lastExpireEpochSec
                ) {
                    store.appendLog(
                        SyncLogRecord(
                            timestampMs = result.recordedAtMs,
                            eventType = "snapshot_unchanged",
                            level = "success",
                            source = if (isManual) "manual" else "worker",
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
                            source = if (isManual) "manual" else "worker",
                            subscriptionId = sub.id,
                            subscriptionName = sub.name,
                            message = "Gói subscription đã quá hạn theo trường expire từ header",
                        ),
                        secretUrl = sub.url,
                    )
                }

                val record = PendingSnapshotRecord(
                    subscriptionId = sub.id,
                    requestedAtMs = result.requestedAtMs,
                    recordedAtMs = result.recordedAtMs,
                    statDayKey = dayKey,
                    statHourSlot = hourSlot,
                    triggerSource = triggerSource,
                    status = result.status,
                    httpStatus = result.httpStatus,
                    rawHeader = parsed?.rawHeader,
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
                )
                store.appendLog(
                    SyncLogRecord(
                        timestampMs = clock(),
                        eventType = "snapshot_saved",
                        level = "success",
                        source = if (isManual) "manual" else "worker",
                        subscriptionId = sub.id,
                        subscriptionName = sub.name,
                        message = "Đã lưu snapshot chờ đồng bộ vào lịch sử (${result.status})",
                        durationMs = elapsedMs,
                    ),
                    secretUrl = sub.url,
                )
                onSnapshotSaved(sub.id)
                if (!isManual &&
                    sub.notifyOnAutoSync &&
                    prevSuccessMs != null &&
                    (prevUp != null || prevDown != null)
                ) {
                    val upDelta = if (prevUp != null && newUp != null) {
                        if (newUp >= prevUp) newUp - prevUp else newUp
                    } else {
                        0L
                    }
                    val downDelta = if (prevDown != null && newDown != null) {
                        if (newDown >= prevDown) newDown - prevDown else newDown
                    } else {
                        0L
                    }
                    onNotifyDelta(
                        sub,
                        upDelta + downDelta,
                        prevSuccessMs,
                        result.recordedAtMs,
                        tzOffset,
                        config,
                    )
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
                        source = if (isManual) "manual" else "worker",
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
                    source = if (isManual) "manual" else "worker",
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
                    source = if (isManual) "manual" else "worker",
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
                    source = if (isManual) "manual" else "worker",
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

    private fun finishMeta(store: StatsWorkerStore, endMs: Long, result: String) {
        store.updateRuntimeMeta {
            it.copy(
                lastWorkerEndAtMs = endMs,
                lastWorkerResult = result,
            )
        }
    }
}
