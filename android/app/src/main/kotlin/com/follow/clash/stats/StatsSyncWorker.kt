package com.follow.clash.stats

import android.content.Context
import androidx.work.BackoffPolicy
import androidx.work.Constraints
import androidx.work.CoroutineWorker
import androidx.work.Data
import androidx.work.ExistingPeriodicWorkPolicy
import androidx.work.ExistingWorkPolicy
import androidx.work.NetworkType
import androidx.work.OneTimeWorkRequestBuilder
import androidx.work.PeriodicWorkRequestBuilder
import androidx.work.WorkInfo
import androidx.work.WorkManager
import androidx.work.WorkerParameters
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import java.util.concurrent.TimeUnit

class StatsSyncWorker(
    appContext: Context,
    params: WorkerParameters,
) : CoroutineWorker(appContext, params) {

    override suspend fun doWork(): Result = withContext(Dispatchers.IO) {
        syncMutex.withLock {
            val store = StatsWorkerStore(applicationContext)
            val config = store.readConfig()

            val targetId = inputData.getString(KEY_SUBSCRIPTION_ID)
            val isManual = inputData.getBoolean(KEY_FORCE, false)
            val triggerSource = inputData.getString(KEY_TRIGGER_SOURCE) ?: "workmanager"

            if (!isManual && !config.autoSyncEnabled) {
                return@withLock Result.success()
            }

            val targets = if (targetId != null) {
                config.subscriptions.filter { it.id == targetId }
            } else {
                config.subscriptions.filter { it.enabled }
            }

            if (targets.isEmpty()) {
                return@withLock Result.success()
            }

            var hasTransientFailure = false
            for (sub in targets) {
                val nowMs = System.currentTimeMillis()
                if (!isManual) {
                    if (store.hasRecentOkSnapshot(sub.id, withinMs = DEDUP_WINDOW_MS, nowMs = nowMs)) {
                        continue
                    }
                    val lastAttemptMs = store.getEffectiveLastAttemptMs(sub)
                    val intervalMs = sub.intervalMinutes.coerceAtLeast(15).toLong() * 60_000L
                    if (lastAttemptMs != null && nowMs - lastAttemptMs < intervalMs - DUE_LEEWAY_MS) {
                        continue
                    }
                }

                val result = StatsHttpFetcher.fetchHeader(
                    rawUrl = sub.url,
                    userAgent = sub.userAgent ?: config.defaultUserAgent,
                    useLocalProxy = sub.useLocalProxy,
                    localProxyPort = config.localProxyPort,
                )

                val tzOffset = sub.tzOffsetMinutesOverride ?: config.tzOffsetMinutes
                val dayStart = sub.dayStartMinuteOverride ?: config.dayStartMinute
                val dayKey = StatsTimeMath.dayKeyFor(result.recordedAtMs, tzOffset, dayStart)
                val hourSlot = StatsTimeMath.hourSlotFor(result.recordedAtMs, tzOffset, dayStart)
                val parsed = result.parsedHeader

                store.appendPendingSnapshot(
                    PendingSnapshotRecord(
                        subscriptionId = sub.id,
                        requestedAtMs = result.requestedAtMs,
                        recordedAtMs = result.recordedAtMs,
                        statDayKey = dayKey,
                        statHourSlot = hourSlot,
                        triggerSource = triggerSource,
                        status = result.status,
                        httpStatus = result.httpStatus,
                        rawHeader = parsed?.rawHeader,
                        uploadBytes = parsed?.uploadBytes,
                        downloadBytes = parsed?.downloadBytes,
                        totalBytes = parsed?.totalBytes,
                        expireEpochSec = parsed?.expireEpochSec,
                        errorMessage = result.errorMessage,
                    ),
                )

                SubscriptionStatsPlugin.notifySnapshotUpdated(sub.id)

                if (result.isTransientFailure) {
                    hasTransientFailure = true
                }
            }

            if (hasTransientFailure && runAttemptCount < MAX_RETRY_ATTEMPTS) {
                Result.retry()
            } else {
                Result.success()
            }
        }
    }

    companion object {
        private const val PERIODIC_WORK_NAME = "flclash_hg_stats_periodic_sync"
        private const val IMMEDIATE_WORK_NAME = "flclash_hg_stats_immediate_sync"

        private const val KEY_SUBSCRIPTION_ID = "subscription_id"
        private const val KEY_FORCE = "force"
        private const val KEY_TRIGGER_SOURCE = "trigger_source"

        private const val DEDUP_WINDOW_MS = 30_000L
        private const val DUE_LEEWAY_MS = 60_000L
        private const val MAX_RETRY_ATTEMPTS = 3

        private val syncMutex = Mutex()

        fun syncPeriodicSchedule(
            context: Context,
            enabled: Boolean,
            intervalMinutes: Int,
            configJson: String? = null,
        ) {
            if (!configJson.isNullOrBlank()) {
                StatsWorkerStore(context).writeConfigJson(configJson)
            }

            val workManager = WorkManager.getInstance(context)
            if (!enabled) {
                workManager.cancelUniqueWork(PERIODIC_WORK_NAME)
                return
            }

            val clampedMinutes = intervalMinutes.coerceAtLeast(15).toLong()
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
                .setInitialDelay(clampedMinutes, TimeUnit.MINUTES)
                .setConstraints(constraints)
                .setInputData(input)
                .setBackoffCriteria(BackoffPolicy.EXPONENTIAL, 5, TimeUnit.MINUTES)
                .build()

            workManager.enqueueUniquePeriodicWork(
                PERIODIC_WORK_NAME,
                ExistingPeriodicWorkPolicy.UPDATE,
                request,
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
                .putString(KEY_TRIGGER_SOURCE, if (force) "manual" else "workmanager")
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

        fun getScheduleStatus(context: Context): Map<String, Any?> {
            val infos = WorkManager.getInstance(context)
                .getWorkInfosForUniqueWork(PERIODIC_WORK_NAME)
                .get()
            val active = infos.firstOrNull { !it.state.isFinished } ?: infos.firstOrNull()
            return mapOf(
                "scheduled" to (active != null && active.state != WorkInfo.State.CANCELLED),
                "state" to (active?.state?.name ?: "NONE"),
                "runAttemptCount" to (active?.runAttemptCount ?: 0),
                "nextScheduleTimeMillis" to active?.nextScheduleTimeMillis,
            )
        }
    }
}
