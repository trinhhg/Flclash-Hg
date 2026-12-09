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
            val store = StatsSqliteStore(applicationContext)
            val globalSettings = store.readGlobalSettings()
            val prefs = applicationContext.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
            val defaultUa = prefs.getString(KEY_DEFAULT_UA, null)
            val localProxyPort = prefs.getInt(KEY_LOCAL_PROXY_PORT, -1).takeIf { it > 0 }

            val targetId = inputData.getString(KEY_SUBSCRIPTION_ID)
            val isManual = inputData.getBoolean(KEY_FORCE, false)
            val triggerSource = inputData.getString(KEY_TRIGGER_SOURCE) ?: "workmanager"

            if (!isManual && !globalSettings.autoSyncEnabled) {
                return@withLock Result.success()
            }

            val targets = if (targetId != null) {
                listOfNotNull(store.readSubscription(targetId))
            } else {
                store.readEnabledSubscriptions()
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
                    val lastAttemptMs = store.getLastAttemptAtMs(sub.id)
                    val intervalMs = sub.intervalMinutes.coerceAtLeast(15).toLong() * 60_000L
                    if (lastAttemptMs != null && nowMs - lastAttemptMs < intervalMs - DUE_LEEWAY_MS) {
                        continue
                    }
                }

                val result = StatsHttpFetcher.fetchHeader(
                    rawUrl = sub.url,
                    userAgent = sub.userAgent ?: defaultUa,
                    useLocalProxy = sub.useLocalProxy,
                    localProxyPort = localProxyPort,
                )

                val tzOffset = sub.tzOffsetMinutesOverride ?: globalSettings.tzOffsetMinutes
                val dayStart = sub.dayStartMinuteOverride ?: globalSettings.dayStartMinute
                val dayKey = StatsTimeMath.dayKeyFor(result.recordedAtMs, tzOffset, dayStart)
                val hourSlot = StatsTimeMath.hourSlotFor(result.recordedAtMs, tzOffset, dayStart)
                val parsed = result.parsedHeader

                store.insertSnapshot(
                    SnapshotInsertRow(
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

            val nowMs = System.currentTimeMillis()
            val lastPruneMs = prefs.getLong(KEY_LAST_PRUNE_MS, 0L)
            if (nowMs - lastPruneMs >= StatsTimeMath.MS_PER_DAY) {
                runCatching { store.pruneOldSnapshots(nowMs = nowMs) }
                prefs.edit().putLong(KEY_LAST_PRUNE_MS, nowMs).apply()
            }

            if (hasTransientFailure && runAttemptCount < MAX_RETRY_ATTEMPTS) {
                Result.retry()
            } else {
                Result.success()
            }
        }
    }

    companion object {
        private const val PREFS_NAME = "subscription_stats_prefs"
        private const val KEY_DEFAULT_UA = "default_ua"
        private const val KEY_LOCAL_PROXY_PORT = "local_proxy_port"
        private const val KEY_LAST_PRUNE_MS = "last_prune_ms"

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
            defaultUserAgent: String?,
            localProxyPort: Int?,
        ) {
            val prefs = context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
            prefs.edit().apply {
                if (defaultUserAgent != null) {
                    putString(KEY_DEFAULT_UA, defaultUserAgent)
                }
                putInt(KEY_LOCAL_PROXY_PORT, localProxyPort ?: -1)
            }.apply()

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
