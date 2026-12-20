package com.follow.clash.stats

import android.content.Context
import com.google.gson.Gson
import com.google.gson.reflect.TypeToken
import java.io.File
import java.util.UUID

data class WorkerSubConfig(
    val id: String = "",
    val name: String = "",
    val url: String = "",
    val userAgent: String? = null,
    val useLocalProxy: Boolean = false,
    val enabled: Boolean = true,
    val intervalMinutes: Int = 60,
    val tzOffsetMinutesOverride: Int? = null,
    val dayStartMinuteOverride: Int? = null,
    val lastAttemptAtMs: Long? = null,
    val lastSuccessAtMs: Long? = null,
    val lastUploadBytes: Long? = null,
    val lastDownloadBytes: Long? = null,
    val notifyOnAutoSync: Boolean = true,
    val telegramEnabled: Boolean = true,
    val smartAlertsEnabled: Boolean = true,
    val quotaAlertThresholdsOverride: List<Int>? = null,
    val spikeAlertGbPerHourOverride: Double? = null,
)

data class WorkerConfigPayload(
    val autoSyncEnabled: Boolean = true,
    val exactAlarmEnabled: Boolean = true,
    val defaultIntervalMinutes: Int = 60,
    val tzOffsetMinutes: Int = StatsTimeMath.DEFAULT_TZ_OFFSET_MINUTES,
    val dayStartMinute: Int = StatsTimeMath.DEFAULT_DAY_START_MINUTE,
    val syncLogRetentionHours: Int = 168,
    val unitSystem: String = "binary1024",
    val displayMode: String = "hybrid",
    val defaultUserAgent: String? = null,
    val localProxyPort: Int? = null,
    val retry403WithFallbackUa: Boolean = true,
    val interRequestDelayMs: Long = 800L,
    val smartAlertsEnabled: Boolean = true,
    val quotaAlertEnabled: Boolean = true,
    val quotaAlertThresholds: List<Int> = listOf(80, 90, 95),
    val expiryAlertEnabled: Boolean = true,
    val expiryAlertDays: Int = 7,
    val spikeAlertEnabled: Boolean = false,
    val spikeAlertGbPerHour: Double = 10.0,
    val revokedAlertEnabled: Boolean = true,
    val quietHoursEnabled: Boolean = false,
    val quietHoursStartMinute: Int = 23 * 60,
    val quietHoursEndMinute: Int = 7 * 60,
    val quietHoursAllowCritical: Boolean = true,
    val telegramEnabled: Boolean = false,
    val telegramBotToken: String = "",
    val telegramChatId: String = "",
    val telegramApiBaseUrl: String = "",
    val telegramOnAutoSync: Boolean = false,
    val telegramOnSmartAlert: Boolean = true,
    val telegramDailySummaryEnabled: Boolean = true,
    val subscriptions: List<WorkerSubConfig> = emptyList(),
)

data class WorkerSubState(
    val lastAttemptAtMs: Long? = null,
    val lastOkAtMs: Long? = null,
    val lastSuccessAtMs: Long? = null,
    val lastNonTransientAtMs: Long? = null,
    val lastHttpStatus: Int? = null,
    val lastStatus: String? = null,
    val lastErrorMessage: String? = null,
    val lastErrorAtMs: Long? = null,
    val retryPending: Boolean = false,
    val retryAttemptCount: Int = 0,
    val nextRetryAtMs: Long? = null,
    val lastUploadBytes: Long? = null,
    val lastDownloadBytes: Long? = null,
    val lastTotalBytes: Long? = null,
    val lastExpireEpochSec: Long? = null,
    val lastAlertedQuotaThreshold: Int? = null,
    val lastExpiryAlertDayKey: String? = null,
    val lastSpikeAlertAtMs: Long? = null,
    val consecutiveAuthErrors: Int = 0,
    val lastRevokedAlertDayKey: String? = null,
    val dailyUsageDayKey: String? = null,
    val dailyUsageBytes: Long = 0L,
)

data class WorkerRuntimeMeta(
    val scheduledIntervalMinutes: Int? = null,
    val scheduledEnabled: Boolean? = null,
    val lastScheduledAtMs: Long? = null,
    val lastWorkerStartAtMs: Long? = null,
    val lastWorkerEndAtMs: Long? = null,
    val lastWorkerResult: String? = null,
    val lastHttpSuccessAtMs: Long? = null,
    val lastAttemptAtMs: Long? = null,
    val lastSnapshotSavedAtMs: Long? = null,
    val lastErrorMessage: String? = null,
    val lastErrorAtMs: Long? = null,
    val lastBootRestoredAtMs: Long? = null,
    val nextAlarmAtMs: Long? = null,
    val exactAlarmActive: Boolean? = null,
    val lastDailySummaryDayKey: String? = null,
)

data class SyncLogRecord(
    val id: String = UUID.randomUUID().toString(),
    val timestampMs: Long = System.currentTimeMillis(),
    val eventType: String = "anomaly",
    val level: String = "success",
    val source: String = "worker",
    val subscriptionId: String? = null,
    val subscriptionName: String? = null,
    val message: String = "",
    val details: String? = null,
    val durationMs: Long? = null,
) {
    fun toChannelMap(): Map<String, Any?> = mapOf(
        "id" to id,
        "timestampMs" to timestampMs,
        "eventType" to eventType,
        "level" to level,
        "source" to source,
        "subscriptionId" to subscriptionId,
        "subscriptionName" to subscriptionName,
        "message" to message,
        "details" to details,
        "durationMs" to durationMs,
    )
}

data class PendingSnapshotRecord(
    val subscriptionId: String = "",
    val requestedAtMs: Long = 0L,
    val recordedAtMs: Long = 0L,
    val statDayKey: String = "",
    val statHourSlot: Int = 0,
    val triggerSource: String = "workmanager",
    val status: String = "network_error",
    val httpStatus: Int? = null,
    val rawHeader: String? = null,
    val uploadBytes: Long? = null,
    val downloadBytes: Long? = null,
    val totalBytes: Long? = null,
    val expireEpochSec: Long? = null,
    val errorMessage: String? = null,
) {
    fun toChannelMap(): Map<String, Any?> = mapOf(
        "subscriptionId" to subscriptionId,
        "requestedAtMs" to requestedAtMs,
        "recordedAtMs" to recordedAtMs,
        "statDayKey" to statDayKey,
        "statHourSlot" to statHourSlot,
        "triggerSource" to triggerSource,
        "status" to status,
        "httpStatus" to httpStatus,
        "rawHeader" to rawHeader,
        "uploadBytes" to uploadBytes,
        "downloadBytes" to downloadBytes,
        "totalBytes" to totalBytes,
        "expireEpochSec" to expireEpochSec,
        "errorMessage" to errorMessage,
    )
}

class StatsWorkerStore(
    private val baseDir: File,
    private val logDir: File = baseDir,
) {
    constructor(context: Context) : this(baseDir = context.filesDir, logDir = context.cacheDir)

    private val configFile = File(baseDir, CONFIG_FILE_NAME)
    private val stateFile = File(baseDir, STATE_FILE_NAME)
    private val runtimeFile = File(baseDir, RUNTIME_FILE_NAME)
    private val pendingFile = File(baseDir, PENDING_FILE_NAME)
    private val inflightFile = File(baseDir, INFLIGHT_FILE_NAME)
    private val logFile = File(logDir, SYNC_LOGS_FILE_NAME)
    private val logInflightFile = File(logDir, SYNC_LOGS_INFLIGHT_FILE_NAME)

    fun writeConfig(config: WorkerConfigPayload) {
        synchronized(storeLock) {
            atomicWriteText(configFile, gson.toJson(config))
        }
    }

    fun writeConfigJson(configJson: String) {
        val parsed = gson.fromJson(configJson, WorkerConfigPayload::class.java)
            ?: WorkerConfigPayload()
        writeConfig(parsed)
    }

    fun reconcileManualAnchors(config: WorkerConfigPayload) {
        synchronized(storeLock) {
            val stateMap = readStateLocked().toMutableMap()
            var changed = false
            for (sub in config.subscriptions) {
                val cfgSuccess = sub.lastSuccessAtMs ?: continue
                val prev = stateMap[sub.id]
                val prevSuccess = maxNullableOrNull(prev?.lastSuccessAtMs, prev?.lastOkAtMs)
                val clearsNewerAttemptError = cfgSuccess >= (prev?.lastAttemptAtMs ?: 0L) &&
                    !prev?.lastErrorMessage.isNullOrBlank()
                if (prevSuccess == null || cfgSuccess > prevSuccess || clearsNewerAttemptError) {
                    val base = prev ?: WorkerSubState()
                    stateMap[sub.id] = base.copy(
                        lastAttemptAtMs = maxNullable(base.lastAttemptAtMs, sub.lastAttemptAtMs ?: cfgSuccess),
                        lastOkAtMs = maxNullable(prevSuccess, cfgSuccess),
                        lastSuccessAtMs = maxNullable(prevSuccess, cfgSuccess),
                        lastNonTransientAtMs = maxNullable(base.lastNonTransientAtMs, cfgSuccess),
                        lastStatus = "ok",
                        lastErrorMessage = null,
                        lastErrorAtMs = null,
                        retryPending = false,
                        retryAttemptCount = 0,
                        nextRetryAtMs = null,
                        lastUploadBytes = sub.lastUploadBytes ?: base.lastUploadBytes,
                        lastDownloadBytes = sub.lastDownloadBytes ?: base.lastDownloadBytes,
                    )
                    changed = true
                }
            }
            if (changed) {
                atomicWriteText(stateFile, gson.toJson(stateMap))
                val meta = readRuntimeMetaLocked()
                val remainingErrSub = remainingLatestError(stateMap, config)
                if (meta.lastErrorMessage != remainingErrSub?.lastErrorMessage ||
                    meta.lastErrorAtMs != remainingErrSub?.lastErrorAtMs
                ) {
                    atomicWriteText(
                        runtimeFile,
                        gson.toJson(
                            meta.copy(
                                lastErrorMessage = remainingErrSub?.lastErrorMessage,
                                lastErrorAtMs = remainingErrSub?.lastErrorAtMs,
                            ),
                        ),
                    )
                }
            }
        }
    }

    fun readConfig(): WorkerConfigPayload = synchronized(storeLock) {
        if (!configFile.exists()) {
            return@synchronized WorkerConfigPayload()
        }
        return@synchronized runCatching {
            gson.fromJson(configFile.readText(Charsets.UTF_8), WorkerConfigPayload::class.java)
        }.getOrNull() ?: WorkerConfigPayload()
    }

    fun readRuntimeMeta(): WorkerRuntimeMeta = synchronized(storeLock) {
        if (!runtimeFile.exists()) {
            return@synchronized WorkerRuntimeMeta()
        }
        return@synchronized runCatching {
            gson.fromJson(runtimeFile.readText(Charsets.UTF_8), WorkerRuntimeMeta::class.java)
        }.getOrNull() ?: WorkerRuntimeMeta()
    }

    fun updateRuntimeMeta(transform: (WorkerRuntimeMeta) -> WorkerRuntimeMeta): WorkerRuntimeMeta {
        return synchronized(storeLock) {
            val next = transform(readRuntimeMetaLocked())
            runCatching {
                atomicWriteText(runtimeFile, gson.toJson(next))
            }
            next
        }
    }

    fun getSubState(id: String): WorkerSubState? = synchronized(storeLock) {
        readStateLocked()[id]
    }

    fun getAllSubStates(): Map<String, WorkerSubState> = synchronized(storeLock) {
        readStateLocked()
    }

    fun getEffectiveLastAttemptMs(sub: WorkerSubConfig): Long? = synchronized(storeLock) {
        val stateAttempt = readStateLocked()[sub.id]?.lastAttemptAtMs
        return@synchronized maxNullableOrNull(stateAttempt, sub.lastAttemptAtMs)
    }

    fun getEffectiveLastSuccessMs(sub: WorkerSubConfig): Long? = synchronized(storeLock) {
        val st = readStateLocked()[sub.id]
        val fromState = maxNullableOrNull(st?.lastSuccessAtMs, st?.lastOkAtMs)
        return@synchronized maxNullableOrNull(fromState, sub.lastSuccessAtMs)
    }

    fun getEffectiveLastNonTransientMs(sub: WorkerSubConfig): Long? = synchronized(storeLock) {
        val st = readStateLocked()[sub.id]
        val fromSuccess = getEffectiveLastSuccessMs(sub)
        return@synchronized maxNullableOrNull(st?.lastNonTransientAtMs, fromSuccess)
    }

    fun getNextRetryAtMs(): Long? = synchronized(storeLock) {
        readStateLocked().values
            .filter { it.retryPending && it.nextRetryAtMs != null }
            .minOfOrNull { it.nextRetryAtMs!! }
    }

    fun getPendingCount(): Int = synchronized(storeLock) {
        countNonBlankLines(pendingFile) + countNonBlankLines(inflightFile)
    }

    fun hasRecentOkSnapshot(
        subscriptionId: String,
        withinMs: Long = 30_000L,
        nowMs: Long = System.currentTimeMillis(),
    ): Boolean = synchronized(storeLock) {
        val st = readStateLocked()[subscriptionId] ?: return@synchronized false
        val lastOk = maxNullableOrNull(st.lastSuccessAtMs, st.lastOkAtMs)
            ?: return@synchronized false
        return@synchronized (nowMs - lastOk) <= withinMs && lastOk <= nowMs + 5_000L
    }

    fun appendPendingSnapshot(record: PendingSnapshotRecord) {
        val isHttpOk = record.status == "ok" || record.status == "partial_header"
        val isTransient = record.status == "network_error" ||
            record.status == "timeout" ||
            (record.status == "http_error" &&
                (record.httpStatus == 408 || record.httpStatus == 429 || (record.httpStatus ?: 0) >= 500))
        recordSubscriptionOutcome(
            record = record,
            isHttpSuccess = record.httpStatus in 200..299,
            isCounterSuccess = isHttpOk,
            isTransientFailure = isTransient,
            retryPending = false,
            retryAttemptCount = 0,
            nextRetryAtMs = null,
            appendSnapshot = true,
        )
    }

    fun recordSubscriptionOutcome(
        record: PendingSnapshotRecord,
        isHttpSuccess: Boolean,
        isCounterSuccess: Boolean,
        isTransientFailure: Boolean,
        retryPending: Boolean,
        retryAttemptCount: Int,
        nextRetryAtMs: Long?,
        appendSnapshot: Boolean = true,
        alertEval: AlertEvaluationOutput? = null,
        dailyUsageDayKey: String? = null,
        dailyUsageDeltaBytes: Long = 0L,
    ) {
        synchronized(storeLock) {
            baseDir.mkdirs()
            if (appendSnapshot) {
                val line = gson.toJson(record) + "\n"
                pendingFile.appendText(line, Charsets.UTF_8)
            }

            val stateMap = readStateLocked().toMutableMap()
            val prev = stateMap[record.subscriptionId]
            val nextAttempt = maxNullable(prev?.lastAttemptAtMs, record.recordedAtMs)
            val prevSuccess = maxNullableOrNull(prev?.lastSuccessAtMs, prev?.lastOkAtMs)
            val nextSuccess = if (isCounterSuccess) {
                maxNullable(prevSuccess, record.recordedAtMs)
            } else {
                prevSuccess
            }
            val nextNonTransient = if (!isTransientFailure) {
                maxNullable(prev?.lastNonTransientAtMs, record.recordedAtMs)
            } else {
                prev?.lastNonTransientAtMs
            }

            val effDayKey = dailyUsageDayKey ?: record.statDayKey
            val nextDailyBytes = if (isCounterSuccess) {
                if (prev?.dailyUsageDayKey == effDayKey) {
                    (prev.dailyUsageBytes + dailyUsageDeltaBytes.coerceAtLeast(0L)).coerceAtLeast(0L)
                } else {
                    dailyUsageDeltaBytes.coerceAtLeast(0L)
                }
            } else {
                prev?.dailyUsageBytes ?: 0L
            }
            val nextDailyDayKey = if (isCounterSuccess) effDayKey else prev?.dailyUsageDayKey

            val nextErrorMsg = if (isCounterSuccess) {
                null
            } else {
                record.errorMessage?.takeIf { it.isNotBlank() } ?: record.status
            }
            val nextErrorAtMs = if (isCounterSuccess) null else record.recordedAtMs

            stateMap[record.subscriptionId] = WorkerSubState(
                lastAttemptAtMs = nextAttempt,
                lastOkAtMs = nextSuccess,
                lastSuccessAtMs = nextSuccess,
                lastNonTransientAtMs = nextNonTransient,
                lastHttpStatus = record.httpStatus,
                lastStatus = record.status,
                lastErrorMessage = nextErrorMsg,
                lastErrorAtMs = nextErrorAtMs,
                retryPending = retryPending,
                retryAttemptCount = retryAttemptCount,
                nextRetryAtMs = nextRetryAtMs,
                lastUploadBytes = if (record.uploadBytes != null) record.uploadBytes else prev?.lastUploadBytes,
                lastDownloadBytes = if (record.downloadBytes != null) record.downloadBytes else prev?.lastDownloadBytes,
                lastTotalBytes = if (record.totalBytes != null) record.totalBytes else prev?.lastTotalBytes,
                lastExpireEpochSec = if (record.expireEpochSec != null) record.expireEpochSec else prev?.lastExpireEpochSec,
                lastAlertedQuotaThreshold = alertEval?.nextAlertedQuotaThreshold ?: prev?.lastAlertedQuotaThreshold,
                lastExpiryAlertDayKey = alertEval?.nextExpiryAlertDayKey ?: prev?.lastExpiryAlertDayKey,
                lastSpikeAlertAtMs = alertEval?.nextSpikeAlertAtMs ?: prev?.lastSpikeAlertAtMs,
                consecutiveAuthErrors = alertEval?.nextConsecutiveAuthErrors ?: prev?.consecutiveAuthErrors ?: 0,
                lastRevokedAlertDayKey = alertEval?.nextRevokedAlertDayKey ?: prev?.lastRevokedAlertDayKey,
                dailyUsageDayKey = nextDailyDayKey,
                dailyUsageBytes = nextDailyBytes,
            )
            atomicWriteText(stateFile, gson.toJson(stateMap))

            val meta = readRuntimeMetaLocked()
            val configOpt = if (configFile.exists()) {
                runCatching {
                    gson.fromJson(configFile.readText(Charsets.UTF_8), WorkerConfigPayload::class.java)
                }.getOrNull()
            } else {
                null
            }
            val remainingErrSub = remainingLatestError(stateMap, configOpt)
            val nextMeta = meta.copy(
                lastAttemptAtMs = maxNullable(meta.lastAttemptAtMs, record.recordedAtMs),
                lastHttpSuccessAtMs = if (isHttpSuccess) {
                    maxNullable(meta.lastHttpSuccessAtMs, record.recordedAtMs)
                } else {
                    meta.lastHttpSuccessAtMs
                },
                lastSnapshotSavedAtMs = if (appendSnapshot && isCounterSuccess) {
                    maxNullable(meta.lastSnapshotSavedAtMs, record.recordedAtMs)
                } else {
                    meta.lastSnapshotSavedAtMs
                },
                lastErrorMessage = remainingErrSub?.lastErrorMessage,
                lastErrorAtMs = remainingErrSub?.lastErrorAtMs,
            )
            atomicWriteText(runtimeFile, gson.toJson(nextMeta))
        }
    }

    fun takePendingSnapshots(): List<Map<String, Any?>> = synchronized(storeLock) {
        drainJsonlIntoInflight(pendingFile, inflightFile)
        if (!inflightFile.exists()) {
            return@synchronized emptyList()
        }

        val records = mutableListOf<Map<String, Any?>>()
        val lines = runCatching { inflightFile.readLines(Charsets.UTF_8) }.getOrDefault(emptyList())
        for (line in lines) {
            if (line.isBlank()) continue
            val parsed = runCatching {
                gson.fromJson(line, PendingSnapshotRecord::class.java)
            }.getOrNull() ?: continue
            if (parsed.subscriptionId.isNotBlank()) {
                records.add(parsed.toChannelMap())
            }
        }
        return@synchronized records
    }

    fun ackPendingSnapshots() {
        synchronized(storeLock) {
            if (inflightFile.exists()) {
                inflightFile.delete()
            }
        }
    }

    fun appendLog(record: SyncLogRecord, secretUrl: String? = null) {
        runCatching {
            synchronized(storeLock) {
                logDir.mkdirs()
                val safeMsg = StatsHeaderParser.sanitizeErrorMessage(
                    record.message,
                    secretUrl = secretUrl,
                    maxLength = 260,
                )
                val safeDetails = record.details?.let {
                    StatsHeaderParser.sanitizeErrorMessage(
                        it,
                        secretUrl = secretUrl,
                        maxLength = 400,
                    )
                }
                val sanitized = record.copy(
                    message = safeMsg,
                    details = safeDetails,
                )
                logFile.appendText(gson.toJson(sanitized) + "\n", Charsets.UTF_8)
                trimLogsIfNeededLocked(record.timestampMs)
            }
        }
    }

    fun readLogs(nowMs: Long? = null): List<Map<String, Any?>> = synchronized(storeLock) {
        val cutoffMs = nowMs?.let { it - readRetentionHoursLocked() * 3_600_000L }
        val all = mutableListOf<SyncLogRecord>()
        for (file in listOf(logInflightFile, logFile)) {
            if (!file.exists()) continue
            val lines = runCatching { file.readLines(Charsets.UTF_8) }.getOrDefault(emptyList())
            for (line in lines) {
                if (line.isBlank()) continue
                val rec = runCatching { gson.fromJson(line, SyncLogRecord::class.java) }.getOrNull() ?: continue
                if (cutoffMs == null || rec.timestampMs >= cutoffMs) {
                    all.add(rec)
                }
            }
        }
        return@synchronized all.sortedBy { it.timestampMs }.map { it.toChannelMap() }
    }

    fun takeLogs(nowMs: Long? = null): List<Map<String, Any?>> = synchronized(storeLock) {
        drainJsonlIntoInflight(logFile, logInflightFile)
        if (!logInflightFile.exists()) {
            return@synchronized emptyList()
        }
        val cutoffMs = nowMs?.let { it - readRetentionHoursLocked() * 3_600_000L }
        val records = mutableListOf<Map<String, Any?>>()
        val lines = runCatching { logInflightFile.readLines(Charsets.UTF_8) }.getOrDefault(emptyList())
        for (line in lines) {
            if (line.isBlank()) continue
            val parsed = runCatching {
                gson.fromJson(line, SyncLogRecord::class.java)
            }.getOrNull() ?: continue
            if (cutoffMs == null || parsed.timestampMs >= cutoffMs) {
                records.add(parsed.toChannelMap())
            }
        }
        return@synchronized records
    }

    fun ackLogs() {
        synchronized(storeLock) {
            if (logInflightFile.exists()) {
                logInflightFile.delete()
            }
        }
    }

    fun clearLogs() {
        synchronized(storeLock) {
            runCatching {
                if (logFile.exists()) logFile.delete()
                if (logInflightFile.exists()) logInflightFile.delete()
            }
        }
    }

    private fun readRetentionHoursLocked(): Long {
        val cfg = if (!configFile.exists()) {
            null
        } else {
            runCatching {
                gson.fromJson(configFile.readText(Charsets.UTF_8), WorkerConfigPayload::class.java)
            }.getOrNull()
        }
        return (cfg?.syncLogRetentionHours ?: 168).coerceAtLeast(1).toLong()
    }

    private fun trimLogsIfNeededLocked(nowMs: Long = System.currentTimeMillis()) {
        if (!logFile.exists()) return
        val cutoffMs = nowMs - readRetentionHoursLocked() * 3_600_000L
        val length = logFile.length()
        val lines = runCatching { logFile.readLines(Charsets.UTF_8) }
            .getOrDefault(emptyList())
            .filter { it.isNotBlank() }
        val filtered = lines.filter { line ->
            val ts = runCatching {
                gson.fromJson(line, SyncLogRecord::class.java)?.timestampMs
            }.getOrNull()
            ts == null || ts >= cutoffMs
        }
        if (filtered.size == lines.size && filtered.size <= MAX_LOG_ENTRIES && length <= MAX_LOG_BYTES) {
            return
        }
        val keep = filtered.takeLast(TRIM_TARGET_ENTRIES)
        atomicWriteText(logFile, if (keep.isEmpty()) "" else keep.joinToString("\n") + "\n")
    }

    private fun drainJsonlIntoInflight(source: File, inflight: File) {
        if (!source.exists()) return
        val newLines = runCatching { source.readText(Charsets.UTF_8) }.getOrNull().orEmpty()
        if (newLines.isNotBlank()) {
            baseDir.mkdirs()
            if (!inflight.exists()) {
                if (!source.renameTo(inflight)) {
                    inflight.appendText(newLines, Charsets.UTF_8)
                    source.delete()
                }
            } else {
                inflight.appendText(newLines, Charsets.UTF_8)
                source.delete()
            }
        } else {
            source.delete()
        }
    }

    private fun countNonBlankLines(file: File): Int {
        if (!file.exists()) return 0
        return runCatching {
            file.readLines(Charsets.UTF_8).count { it.isNotBlank() }
        }.getOrDefault(0)
    }

    private fun readStateLocked(): Map<String, WorkerSubState> {
        if (!stateFile.exists()) {
            return emptyMap()
        }
        return runCatching {
            val text = stateFile.readText(Charsets.UTF_8)
            gson.fromJson<Map<String, WorkerSubState>>(text, stateMapType) ?: emptyMap()
        }.getOrDefault(emptyMap())
    }

    private fun readRuntimeMetaLocked(): WorkerRuntimeMeta {
        if (!runtimeFile.exists()) {
            return WorkerRuntimeMeta()
        }
        return runCatching {
            gson.fromJson(runtimeFile.readText(Charsets.UTF_8), WorkerRuntimeMeta::class.java)
        }.getOrNull() ?: WorkerRuntimeMeta()
    }

    private fun atomicWriteText(target: File, content: String) {
        target.parentFile?.mkdirs()
        val tmp = File(target.parentFile, "${target.name}.tmp")
        tmp.writeText(content, Charsets.UTF_8)
        if (!tmp.renameTo(target)) {
            tmp.copyTo(target, overwrite = true)
            tmp.delete()
        }
    }

    private fun remainingLatestError(
        stateMap: Map<String, WorkerSubState>,
        config: WorkerConfigPayload?,
    ): WorkerSubState? {
        val enabledIds = config?.subscriptions?.filter { it.enabled }?.map { it.id }?.toSet()
        return stateMap.entries
            .filter { (id, st) ->
                (enabledIds == null || enabledIds.isEmpty() || id in enabledIds) &&
                    !st.lastErrorMessage.isNullOrBlank()
            }
            .map { it.value }
            .maxByOrNull { it.lastErrorAtMs ?: it.lastAttemptAtMs ?: 0L }
    }

    private fun maxNullable(a: Long?, b: Long): Long {
        return if (a != null) maxOf(a, b) else b
    }

    private fun maxNullableOrNull(a: Long?, b: Long?): Long? {
        return when {
            a != null && b != null -> maxOf(a, b)
            a != null -> a
            else -> b
        }
    }

    companion object {
        private const val CONFIG_FILE_NAME = "stats_worker_config.json"
        private const val STATE_FILE_NAME = "stats_worker_state.json"
        private const val RUNTIME_FILE_NAME = "stats_worker_runtime.json"
        private const val PENDING_FILE_NAME = "stats_pending_snapshots.jsonl"
        private const val INFLIGHT_FILE_NAME = "stats_pending_inflight.jsonl"
        private const val SYNC_LOGS_FILE_NAME = "stats_sync_logs.jsonl"
        private const val SYNC_LOGS_INFLIGHT_FILE_NAME = "stats_sync_logs_inflight.jsonl"

        const val MAX_LOG_ENTRIES = 250
        const val TRIM_TARGET_ENTRIES = 200
        const val MAX_LOG_BYTES = 262_144L

        private val storeLock = Any()
        private val gson = Gson()
        private val stateMapType = object : TypeToken<Map<String, WorkerSubState>>() {}.type
    }
}
