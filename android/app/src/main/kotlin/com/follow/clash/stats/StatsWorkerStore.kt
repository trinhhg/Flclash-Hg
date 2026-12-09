package com.follow.clash.stats

import android.content.Context
import com.google.gson.Gson
import com.google.gson.reflect.TypeToken
import java.io.File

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
)

data class WorkerConfigPayload(
    val autoSyncEnabled: Boolean = true,
    val defaultIntervalMinutes: Int = 60,
    val tzOffsetMinutes: Int = StatsTimeMath.DEFAULT_TZ_OFFSET_MINUTES,
    val dayStartMinute: Int = StatsTimeMath.DEFAULT_DAY_START_MINUTE,
    val defaultUserAgent: String? = null,
    val localProxyPort: Int? = null,
    val subscriptions: List<WorkerSubConfig> = emptyList(),
)

data class WorkerSubState(
    val lastAttemptAtMs: Long? = null,
    val lastOkAtMs: Long? = null,
)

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

class StatsWorkerStore(private val baseDir: File) {
    constructor(context: Context) : this(context.filesDir)

    private val configFile = File(baseDir, CONFIG_FILE_NAME)
    private val stateFile = File(baseDir, STATE_FILE_NAME)
    private val pendingFile = File(baseDir, PENDING_FILE_NAME)
    private val inflightFile = File(baseDir, INFLIGHT_FILE_NAME)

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

    fun readConfig(): WorkerConfigPayload = synchronized(storeLock) {
        if (!configFile.exists()) {
            return@synchronized WorkerConfigPayload()
        }
        return@synchronized runCatching {
            gson.fromJson(configFile.readText(Charsets.UTF_8), WorkerConfigPayload::class.java)
        }.getOrNull() ?: WorkerConfigPayload()
    }

    fun getEffectiveLastAttemptMs(sub: WorkerSubConfig): Long? = synchronized(storeLock) {
        val stateMap = readStateLocked()
        val stateAttempt = stateMap[sub.id]?.lastAttemptAtMs
        val configAttempt = sub.lastAttemptAtMs
        return@synchronized when {
            stateAttempt != null && configAttempt != null -> maxOf(stateAttempt, configAttempt)
            stateAttempt != null -> stateAttempt
            else -> configAttempt
        }
    }

    fun hasRecentOkSnapshot(
        subscriptionId: String,
        withinMs: Long = 30_000L,
        nowMs: Long = System.currentTimeMillis(),
    ): Boolean = synchronized(storeLock) {
        val lastOk = readStateLocked()[subscriptionId]?.lastOkAtMs ?: return@synchronized false
        return@synchronized (nowMs - lastOk) <= withinMs && lastOk <= nowMs + 5_000L
    }

    fun appendPendingSnapshot(record: PendingSnapshotRecord) {
        synchronized(storeLock) {
            baseDir.mkdirs()
            val line = gson.toJson(record) + "\n"
            pendingFile.appendText(line, Charsets.UTF_8)

            val stateMap = readStateLocked().toMutableMap()
            val prev = stateMap[record.subscriptionId]
            val isOk = record.status == "ok" || record.status == "partial_header"
            val nextAttempt = maxNullable(prev?.lastAttemptAtMs, record.recordedAtMs)
            val nextOk = if (isOk) maxNullable(prev?.lastOkAtMs, record.recordedAtMs) else prev?.lastOkAtMs
            stateMap[record.subscriptionId] = WorkerSubState(
                lastAttemptAtMs = nextAttempt,
                lastOkAtMs = nextOk,
            )
            atomicWriteText(stateFile, gson.toJson(stateMap))
        }
    }

    fun takePendingSnapshots(): List<Map<String, Any?>> = synchronized(storeLock) {
        if (pendingFile.exists()) {
            val newLines = runCatching { pendingFile.readText(Charsets.UTF_8) }.getOrNull().orEmpty()
            if (newLines.isNotBlank()) {
                baseDir.mkdirs()
                if (!inflightFile.exists()) {
                    if (!pendingFile.renameTo(inflightFile)) {
                        inflightFile.appendText(newLines, Charsets.UTF_8)
                        pendingFile.delete()
                    }
                } else {
                    inflightFile.appendText(newLines, Charsets.UTF_8)
                    pendingFile.delete()
                }
            } else {
                pendingFile.delete()
            }
        }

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

    private fun readStateLocked(): Map<String, WorkerSubState> {
        if (!stateFile.exists()) {
            return emptyMap()
        }
        return runCatching {
            val text = stateFile.readText(Charsets.UTF_8)
            gson.fromJson<Map<String, WorkerSubState>>(text, stateMapType) ?: emptyMap()
        }.getOrDefault(emptyMap())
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

    private fun maxNullable(a: Long?, b: Long): Long {
        return if (a != null) maxOf(a, b) else b
    }

    companion object {
        private const val CONFIG_FILE_NAME = "stats_worker_config.json"
        private const val STATE_FILE_NAME = "stats_worker_state.json"
        private const val PENDING_FILE_NAME = "stats_pending_snapshots.jsonl"
        private const val INFLIGHT_FILE_NAME = "stats_pending_inflight.jsonl"

        private val storeLock = Any()
        private val gson = Gson()
        private val stateMapType = object : TypeToken<Map<String, WorkerSubState>>() {}.type
    }
}
