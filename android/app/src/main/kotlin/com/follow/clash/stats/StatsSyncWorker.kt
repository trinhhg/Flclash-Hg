package com.follow.clash.stats

import android.app.ActivityManager
import android.content.Context
import android.os.Build
import android.os.PowerManager
import androidx.work.BackoffPolicy
import androidx.work.Constraints
import androidx.work.CoroutineWorker
import androidx.work.Data
import androidx.work.ExistingPeriodicWorkPolicy
import androidx.work.ExistingWorkPolicy
import androidx.work.NetworkType
import androidx.work.OneTimeWorkRequestBuilder
import androidx.work.OutOfQuotaPolicy
import androidx.work.PeriodicWorkRequestBuilder
import androidx.work.WorkInfo
import androidx.work.WorkManager
import androidx.work.WorkerParameters
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import java.util.concurrent.TimeUnit

class StatsSyncWorker(
    appContext: Context,
    params: WorkerParameters,
) : CoroutineWorker(appContext, params) {

    override suspend fun doWork(): Result = withContext(Dispatchers.IO) {
        val store = StatsWorkerStore(applicationContext)
        try {
            val outcome = StatsSyncEngine.run(
                store = store,
                targetId = inputData.getString(KEY_SUBSCRIPTION_ID),
                isManual = inputData.getBoolean(KEY_FORCE, false),
                triggerSource = inputData.getString(KEY_TRIGGER_SOURCE) ?: "workmanager",
                runAttemptCount = runAttemptCount,
                onSnapshotSaved = { subId ->
                    SubscriptionStatsPlugin.notifySnapshotUpdated(subId)
                },
                onNotifyDelta = { sub, deltaBytes, prevMs, currMs, tzOffsetMinutes, config ->
                    StatsNotifier.notifyAutoSyncDelta(
                        context = applicationContext,
                        subscriptionId = sub.id,
                        subscriptionName = sub.name,
                        deltaBytes = deltaBytes,
                        prevMs = prevMs,
                        currMs = currMs,
                        tzOffsetMinutes = tzOffsetMinutes,
                        unitSystem = config.unitSystem,
                        displayMode = config.displayMode,
                        store = store,
                        source = "worker",
                    )
                },
                onNotifyFailure = { sub, reason, atMs, tzOffsetMinutes, _ ->
                    StatsNotifier.notifySyncFailure(
                        context = applicationContext,
                        subscriptionId = sub.id,
                        subscriptionName = sub.name,
                        reason = reason,
                        atMs = atMs,
                        tzOffsetMinutes = tzOffsetMinutes,
                        store = store,
                        source = "worker",
                    )
                },
                onSmartAlert = { sub, alert ->
                    StatsNotifier.notifySmartAlert(
                        context = applicationContext,
                        subscriptionId = sub.id,
                        alert = alert,
                        store = store,
                        source = "worker",
                    )
                },
            )
            when (outcome) {
                SyncRunOutcome.RETRY -> Result.retry()
                SyncRunOutcome.SUCCESS -> Result.success()
            }
        } finally {
            runCatching {
                StatsAlarmScheduler.syncAlarm(applicationContext, store, reason = "post_worker_reschedule")
            }
        }
    }

    companion object {
        private const val PERIODIC_WORK_NAME = "flclash_hg_stats_periodic_sync"
        private const val IMMEDIATE_WORK_NAME = "flclash_hg_stats_immediate_sync"
        private const val ALARM_WORK_NAME = "flclash_hg_stats_alarm_sync"

        private const val KEY_SUBSCRIPTION_ID = "subscription_id"
        private const val KEY_FORCE = "force"
        private const val KEY_TRIGGER_SOURCE = "trigger_source"

        fun syncPeriodicSchedule(
            context: Context,
            enabled: Boolean,
            intervalMinutes: Int,
            configJson: String? = null,
            reason: String = "sync_schedule",
        ) {
            val store = StatsWorkerStore(context)
            if (!configJson.isNullOrBlank()) {
                runCatching {
                    store.writeConfigJson(configJson)
                }.onFailure { err ->
                    store.appendLog(
                        SyncLogRecord(
                            eventType = "storage_error",
                            level = "error",
                            source = "scheduler",
                            message = "Không thể ghi cấu hình cho WorkManager",
                            details = err.message ?: err.javaClass.simpleName,
                        ),
                    )
                }
            }

            val config = store.readConfig()
            runCatching { store.reconcileManualAnchors(config) }
            val workManager = WorkManager.getInstance(context)
            val infos = runCatching {
                workManager.getWorkInfosForUniqueWork(PERIODIC_WORK_NAME).get()
            }.getOrDefault(emptyList())
            val activeInfo = infos.firstOrNull { !it.state.isFinished }
            val existingActive = activeInfo != null && activeInfo.state != WorkInfo.State.CANCELLED
            val runtime = store.readRuntimeMeta()

            val plan = StatsSchedulePlanner.plan(
                enabled = enabled,
                intervalMinutes = intervalMinutes,
                existingActive = existingActive,
                previousScheduledIntervalMinutes = runtime.scheduledIntervalMinutes,
                config = config,
                store = store,
                forceRescheduleDelay = (reason == "manual_sync"),
            )

            when (plan.action) {
                ScheduleAction.NOOP_ALREADY_CANCELLED -> Unit
                ScheduleAction.CANCEL_NEEDED -> {
                    workManager.cancelUniqueWork(PERIODIC_WORK_NAME)
                    store.updateRuntimeMeta {
                        it.copy(
                            scheduledEnabled = false,
                            scheduledIntervalMinutes = null,
                            lastScheduledAtMs = System.currentTimeMillis(),
                        )
                    }
                    store.appendLog(
                        SyncLogRecord(
                            eventType = "schedule_cancelled",
                            level = "warning",
                            source = "scheduler",
                            message = "Đã hủy lịch WorkManager định kỳ ($reason)",
                            details = "reason=$reason",
                        ),
                    )
                }
                ScheduleAction.NOOP_KEEP_EXISTING -> {
                    store.updateRuntimeMeta {
                        it.copy(scheduledEnabled = true)
                    }
                }
                ScheduleAction.ENQUEUE_KEEP, ScheduleAction.ENQUEUE_UPDATE -> {
                    val clampedMinutes = plan.clampedIntervalMinutes.toLong()
                    val policy = if (plan.action == ScheduleAction.ENQUEUE_UPDATE) {
                        ExistingPeriodicWorkPolicy.UPDATE
                    } else {
                        ExistingPeriodicWorkPolicy.KEEP
                    }
                    val constraints = Constraints.Builder()
                        .setRequiredNetworkType(NetworkType.CONNECTED)
                        .build()
                    val input = Data.Builder()
                        .putString(KEY_TRIGGER_SOURCE, "workmanager")
                        .putBoolean(KEY_FORCE, false)
                        .build()
                    val request = PeriodicWorkRequestBuilder<StatsSyncWorker>(
                        clampedMinutes,
                        TimeUnit.MINUTES,
                    )
                        .setInitialDelay(plan.initialDelayMinutes, TimeUnit.MINUTES)
                        .setConstraints(constraints)
                        .setInputData(input)
                        .setBackoffCriteria(BackoffPolicy.EXPONENTIAL, 5, TimeUnit.MINUTES)
                        .build()

                    workManager.enqueueUniquePeriodicWork(PERIODIC_WORK_NAME, policy, request)
                    val now = System.currentTimeMillis()
                    store.updateRuntimeMeta {
                        it.copy(
                            scheduledEnabled = true,
                            scheduledIntervalMinutes = plan.clampedIntervalMinutes,
                            lastScheduledAtMs = now,
                        )
                    }
                    store.appendLog(
                        SyncLogRecord(
                            timestampMs = now,
                            eventType = "schedule_created_or_updated",
                            level = "success",
                            source = "scheduler",
                            message = if (policy == ExistingPeriodicWorkPolicy.UPDATE) {
                                "Đã cập nhật lịch WorkManager thành mỗi ${plan.clampedIntervalMinutes} phút"
                            } else {
                                "Đã tạo lịch WorkManager mỗi ${plan.clampedIntervalMinutes} phút (chờ ${plan.initialDelayMinutes} phút)"
                            },
                            details = "policy=${policy.name}, reason=$reason, plan=${plan.reason}",
                        ),
                    )
                }
            }
            StatsAlarmScheduler.syncAlarm(context, store, reason = reason)
        }

        fun ensurePeriodicScheduleAfterBoot(context: Context, triggerAction: String) {
            val store = StatsWorkerStore(context)
            val config = store.readConfig()
            val enabledSubs = config.subscriptions.filter { it.enabled }
            val active = config.autoSyncEnabled && enabledSubs.isNotEmpty()
            val minInterval = enabledSubs.minOfOrNull { it.intervalMinutes }
                ?.coerceAtLeast(15)
                ?: config.defaultIntervalMinutes.coerceAtLeast(15)

            val now = System.currentTimeMillis()
            store.updateRuntimeMeta { it.copy(lastBootRestoredAtMs = now) }

            if (!active) {
                StatsAlarmScheduler.syncAlarm(context, store, reason = "boot_$triggerAction")
                store.appendLog(
                    SyncLogRecord(
                        timestampMs = now,
                        eventType = "boot_schedule_restored",
                        level = "warning",
                        source = "boot",
                        message = "Thiết bị vừa thay đổi trạng thái ($triggerAction); tự động đồng bộ đang tắt",
                    ),
                )
                return
            }

            syncPeriodicSchedule(
                context = context,
                enabled = true,
                intervalMinutes = minInterval,
                configJson = null,
                reason = "boot_$triggerAction",
            )
            store.appendLog(
                SyncLogRecord(
                    timestampMs = now,
                    eventType = "boot_schedule_restored",
                    level = "success",
                    source = "boot",
                    message = "Đã kiểm tra và đảm bảo lịch WorkManager sau $triggerAction (${minInterval} phút)",
                ),
            )
        }

        fun enqueueImmediateSync(
            context: Context,
            subscriptionId: String?,
            force: Boolean,
        ) {
            val constraints = Constraints.Builder()
                .setRequiredNetworkType(NetworkType.CONNECTED)
                .build()

            val input = Data.Builder()
                .apply {
                    if (subscriptionId != null) {
                        putString(KEY_SUBSCRIPTION_ID, subscriptionId)
                    }
                }
                .putBoolean(KEY_FORCE, force)
                .putString(KEY_TRIGGER_SOURCE, if (force) "manual" else "foreground")
                .build()

            val request = OneTimeWorkRequestBuilder<StatsSyncWorker>()
                .setConstraints(constraints)
                .setInputData(input)
                .build()

            val uniqueName = if (subscriptionId != null) {
                "${IMMEDIATE_WORK_NAME}_$subscriptionId"
            } else {
                IMMEDIATE_WORK_NAME
            }
            WorkManager.getInstance(context).enqueueUniqueWork(
                uniqueName,
                if (force) ExistingWorkPolicy.REPLACE else ExistingWorkPolicy.KEEP,
                request,
            )
        }

        fun enqueueAlarmSync(context: Context) {
            val constraints = Constraints.Builder()
                .setRequiredNetworkType(NetworkType.CONNECTED)
                .build()
            val input = Data.Builder()
                .putBoolean(KEY_FORCE, false)
                .putString(KEY_TRIGGER_SOURCE, "alarm")
                .build()
            val builder = OneTimeWorkRequestBuilder<StatsSyncWorker>()
                .setConstraints(constraints)
                .setInputData(input)
                .setBackoffCriteria(BackoffPolicy.EXPONENTIAL, 5, TimeUnit.MINUTES)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                builder.setExpedited(OutOfQuotaPolicy.RUN_AS_NON_EXPEDITED_WORK_REQUEST)
            }
            WorkManager.getInstance(context).enqueueUniqueWork(
                ALARM_WORK_NAME,
                ExistingWorkPolicy.REPLACE,
                builder.build(),
            )
        }

        fun getScheduleStatus(context: Context): Map<String, Any?> {
            val store = StatsWorkerStore(context)
            val infos = runCatching {
                WorkManager.getInstance(context)
                    .getWorkInfosForUniqueWork(PERIODIC_WORK_NAME)
                    .get()
            }.getOrDefault(emptyList())
            val active = infos.firstOrNull { !it.state.isFinished } ?: infos.firstOrNull()
            val runtime = store.readRuntimeMeta()
            val rawNext = active?.nextScheduleTimeMillis
            val validNext = if (rawNext != null && rawNext > 0L && rawNext < Long.MAX_VALUE / 2) {
                rawNext
            } else {
                null
            }

            val powerManager = context.getSystemService(PowerManager::class.java)
            val batteryIgnored = powerManager?.isIgnoringBatteryOptimizations(context.packageName)
            val powerSaveMode = powerManager?.isPowerSaveMode
            val backgroundRestricted = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                context.getSystemService(ActivityManager::class.java)?.isBackgroundRestricted
            } else {
                null
            }

            val config = store.readConfig()
            return mapOf(
                "scheduled" to (active != null && active.state != WorkInfo.State.CANCELLED),
                "state" to (active?.state?.name ?: "NONE"),
                "runAttemptCount" to (active?.runAttemptCount ?: 0),
                "nextScheduleTimeMillis" to validNext,
                "lastWorkerStartAtMs" to runtime.lastWorkerStartAtMs,
                "lastWorkerEndAtMs" to runtime.lastWorkerEndAtMs,
                "lastWorkerResult" to runtime.lastWorkerResult,
                "lastHttpSuccessAtMs" to runtime.lastHttpSuccessAtMs,
                "lastAttemptAtMs" to runtime.lastAttemptAtMs,
                "lastSnapshotSavedAtMs" to runtime.lastSnapshotSavedAtMs,
                "lastErrorMessage" to runtime.lastErrorMessage,
                "lastErrorAtMs" to runtime.lastErrorAtMs,
                "lastBootRestoredAtMs" to runtime.lastBootRestoredAtMs,
                "nextRetryAtMs" to store.getNextRetryAtMs(),
                "pendingCount" to store.getPendingCount(),
                "batteryOptimizationIgnored" to batteryIgnored,
                "powerSaveMode" to powerSaveMode,
                "backgroundRestricted" to backgroundRestricted,
                "exactAlarmEnabled" to config.exactAlarmEnabled,
                "canScheduleExactAlarms" to StatsAlarmScheduler.canScheduleExactAlarms(context),
                "nextAlarmAtMs" to runtime.nextAlarmAtMs,
                "exactAlarmActive" to runtime.exactAlarmActive,
                "notificationsEnabled" to StatsNotifier.areNotificationsEnabled(context),
                "notificationChannelEnabled" to StatsNotifier.isChannelEnabled(context),
                "subStates" to store.getAllSubStates().mapValues { (_, st) ->
                    mapOf(
                        "lastAttemptAtMs" to st.lastAttemptAtMs,
                        "lastSuccessAtMs" to (st.lastSuccessAtMs ?: st.lastOkAtMs),
                        "lastStatus" to st.lastStatus,
                        "lastErrorMessage" to st.lastErrorMessage,
                        "lastErrorAtMs" to st.lastErrorAtMs,
                        "retryPending" to st.retryPending,
                        "nextRetryAtMs" to st.nextRetryAtMs,
                    )
                },
            )
        }
    }
}
