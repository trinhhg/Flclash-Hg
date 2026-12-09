package com.follow.clash.stats

import android.content.ContentValues
import android.content.Context
import android.database.sqlite.SQLiteDatabase
import java.io.File

data class GlobalSettingsRow(
    val autoSyncEnabled: Boolean = true,
    val defaultIntervalMinutes: Int = 60,
    val tzOffsetMinutes: Int = StatsTimeMath.DEFAULT_TZ_OFFSET_MINUTES,
    val dayStartMinute: Int = StatsTimeMath.DEFAULT_DAY_START_MINUTE,
    val defaultRetentionDays: Int = 180,
)

data class TrackedSubRow(
    val id: String,
    val name: String,
    val url: String,
    val userAgent: String?,
    val useLocalProxy: Boolean,
    val enabled: Boolean,
    val intervalMinutes: Int,
    val tzOffsetMinutesOverride: Int?,
    val dayStartMinuteOverride: Int?,
    val retentionDays: Int,
)

data class SnapshotInsertRow(
    val subscriptionId: String,
    val requestedAtMs: Long,
    val recordedAtMs: Long,
    val statDayKey: String,
    val statHourSlot: Int,
    val triggerSource: String,
    val status: String,
    val httpStatus: Int?,
    val rawHeader: String?,
    val uploadBytes: Long?,
    val downloadBytes: Long?,
    val totalBytes: Long?,
    val expireEpochSec: Long?,
    val errorMessage: String?,
)

class StatsSqliteStore(context: Context) {
    private val dbFile = File(context.filesDir, DATABASE_FILE_NAME)

    fun readGlobalSettings(): GlobalSettingsRow = withDatabase { db ->
        val map = mutableMapOf<String, String>()
        db.rawQuery("SELECT key, value FROM stats_settings", null).use { cursor ->
            while (cursor.moveToNext()) {
                map[cursor.getString(0)] = cursor.getString(1)
            }
        }
        val defaults = GlobalSettingsRow()
        val autoSync = map["auto_sync_enabled"]?.let { it == "1" } ?: defaults.autoSyncEnabled
        val interval = map["default_interval_minutes"]?.toIntOrNull()?.coerceAtLeast(15)
            ?: defaults.defaultIntervalMinutes
        val tz = map["tz_offset_minutes"]?.toIntOrNull()
            ?.takeIf {
                it in StatsTimeMath.MIN_TZ_OFFSET_MINUTES..StatsTimeMath.MAX_TZ_OFFSET_MINUTES
            }
            ?: defaults.tzOffsetMinutes
        val dayStart = map["day_start_minute"]?.toIntOrNull()
            ?.takeIf { it in 0..1439 }
            ?: defaults.dayStartMinute
        val retention = map["default_retention_days"]?.toIntOrNull()?.coerceAtLeast(1)
            ?: defaults.defaultRetentionDays
        GlobalSettingsRow(
            autoSyncEnabled = autoSync,
            defaultIntervalMinutes = interval,
            tzOffsetMinutes = tz,
            dayStartMinute = dayStart,
            defaultRetentionDays = retention,
        )
    }

    fun readEnabledSubscriptions(): List<TrackedSubRow> = withDatabase { db ->
        val list = mutableListOf<TrackedSubRow>()
        db.rawQuery(
            "SELECT id, name, url, user_agent, use_local_proxy, enabled, " +
                "interval_minutes, tz_offset_minutes_override, " +
                "day_start_minute_override, retention_days " +
                "FROM tracked_subscriptions WHERE enabled = 1 " +
                "ORDER BY created_at_ms ASC, id ASC",
            null,
        ).use { cursor ->
            while (cursor.moveToNext()) {
                list.add(
                    TrackedSubRow(
                        id = cursor.getString(0),
                        name = cursor.getString(1),
                        url = cursor.getString(2),
                        userAgent = if (cursor.isNull(3)) null else cursor.getString(3),
                        useLocalProxy = cursor.getInt(4) == 1,
                        enabled = cursor.getInt(5) == 1,
                        intervalMinutes = cursor.getInt(6).coerceAtLeast(15),
                        tzOffsetMinutesOverride = if (cursor.isNull(7)) null else cursor.getInt(7),
                        dayStartMinuteOverride = if (cursor.isNull(8)) null else cursor.getInt(8),
                        retentionDays = cursor.getInt(9).coerceAtLeast(1),
                    ),
                )
            }
        }
        list
    }

    fun readSubscription(id: String): TrackedSubRow? = withDatabase { db ->
        db.rawQuery(
            "SELECT id, name, url, user_agent, use_local_proxy, enabled, " +
                "interval_minutes, tz_offset_minutes_override, " +
                "day_start_minute_override, retention_days " +
                "FROM tracked_subscriptions WHERE id = ? LIMIT 1",
            arrayOf(id),
        ).use { cursor ->
            if (!cursor.moveToFirst()) return@withDatabase null
            TrackedSubRow(
                id = cursor.getString(0),
                name = cursor.getString(1),
                url = cursor.getString(2),
                userAgent = if (cursor.isNull(3)) null else cursor.getString(3),
                useLocalProxy = cursor.getInt(4) == 1,
                enabled = cursor.getInt(5) == 1,
                intervalMinutes = cursor.getInt(6).coerceAtLeast(15),
                tzOffsetMinutesOverride = if (cursor.isNull(7)) null else cursor.getInt(7),
                dayStartMinuteOverride = if (cursor.isNull(8)) null else cursor.getInt(8),
                retentionDays = cursor.getInt(9).coerceAtLeast(1),
            )
        }
    }

    fun getLastAttemptAtMs(subscriptionId: String): Long? = withDatabase { db ->
        db.rawQuery(
            "SELECT recorded_at_ms FROM header_snapshots " +
                "WHERE subscription_id = ? ORDER BY recorded_at_ms DESC, id DESC LIMIT 1",
            arrayOf(subscriptionId),
        ).use { cursor ->
            if (cursor.moveToFirst()) cursor.getLong(0) else null
        }
    }

    fun hasRecentOkSnapshot(
        subscriptionId: String,
        withinMs: Long = 30_000L,
        nowMs: Long = System.currentTimeMillis(),
    ): Boolean = withDatabase { db ->
        val cutoff = nowMs - withinMs
        db.rawQuery(
            "SELECT 1 FROM header_snapshots " +
                "WHERE subscription_id = ? " +
                "AND status IN ('ok', 'partial_header') " +
                "AND recorded_at_ms >= ? LIMIT 1",
            arrayOf(subscriptionId, cutoff.toString()),
        ).use { cursor ->
            cursor.moveToFirst()
        }
    }

    fun insertSnapshot(row: SnapshotInsertRow): Long = withDatabase { db ->
        db.beginTransaction()
        try {
            val values = ContentValues().apply {
                put("subscription_id", row.subscriptionId)
                put("requested_at_ms", row.requestedAtMs)
                put("recorded_at_ms", row.recordedAtMs)
                put("stat_day_key", row.statDayKey)
                put("stat_hour_slot", row.statHourSlot)
                put("trigger_source", row.triggerSource)
                put("status", row.status)
                if (row.httpStatus != null) put("http_status", row.httpStatus) else putNull("http_status")
                if (row.rawHeader != null) put("raw_header", row.rawHeader) else putNull("raw_header")
                if (row.uploadBytes != null) put("upload_bytes", row.uploadBytes) else putNull("upload_bytes")
                if (row.downloadBytes != null) put("download_bytes", row.downloadBytes) else putNull("download_bytes")
                if (row.totalBytes != null) put("total_bytes", row.totalBytes) else putNull("total_bytes")
                if (row.expireEpochSec != null) put("expire_epoch_sec", row.expireEpochSec) else putNull("expire_epoch_sec")
                if (row.errorMessage != null) put("error_message", row.errorMessage) else putNull("error_message")
            }
            val insertedId = db.insertOrThrow("header_snapshots", null, values)
            db.setTransactionSuccessful()
            insertedId
        } finally {
            db.endTransaction()
        }
    }

    fun pruneOldSnapshots(
        nowMs: Long = System.currentTimeMillis(),
        errorRetentionDays: Int = 30,
    ): Int = withDatabase { db ->
        val errorCutoff = nowMs - errorRetentionDays.toLong() * StatsTimeMath.MS_PER_DAY
        val subs = mutableListOf<Pair<String, Int>>()
        db.rawQuery("SELECT id, retention_days FROM tracked_subscriptions", null).use { cursor ->
            while (cursor.moveToNext()) {
                subs.add(cursor.getString(0) to cursor.getInt(1).coerceAtLeast(1))
            }
        }

        var deleted = 0
        db.beginTransaction()
        try {
            for ((subId, retentionDays) in subs) {
                val anchorId = db.rawQuery(
                    "SELECT id FROM header_snapshots " +
                        "WHERE subscription_id = ? " +
                        "AND status IN ('ok', 'partial_header') " +
                        "AND (upload_bytes IS NOT NULL OR download_bytes IS NOT NULL) " +
                        "ORDER BY recorded_at_ms DESC, id DESC LIMIT 1",
                    arrayOf(subId),
                ).use { cursor ->
                    if (cursor.moveToFirst()) cursor.getLong(0) else null
                }

                val retentionCutoff = nowMs - retentionDays.toLong() * StatsTimeMath.MS_PER_DAY
                val whereClause: String
                val args: Array<String>
                if (anchorId != null) {
                    whereClause = "subscription_id = ? AND id != ? AND (" +
                        "recorded_at_ms < ? OR " +
                        "(status NOT IN ('ok', 'partial_header') AND recorded_at_ms < ?)" +
                        ")"
                    args = arrayOf(
                        subId,
                        anchorId.toString(),
                        retentionCutoff.toString(),
                        errorCutoff.toString(),
                    )
                } else {
                    whereClause = "subscription_id = ? AND (" +
                        "recorded_at_ms < ? OR " +
                        "(status NOT IN ('ok', 'partial_header') AND recorded_at_ms < ?)" +
                        ")"
                    args = arrayOf(
                        subId,
                        retentionCutoff.toString(),
                        errorCutoff.toString(),
                    )
                }
                deleted += db.delete("header_snapshots", whereClause, args)
            }
            db.setTransactionSuccessful()
        } finally {
            db.endTransaction()
        }
        deleted
    }

    private fun <T> withDatabase(block: (SQLiteDatabase) -> T): T {
        dbFile.parentFile?.mkdirs()
        val db = SQLiteDatabase.openOrCreateDatabase(dbFile, null)
        return try {
            db.enableWriteAheadLogging()
            db.rawQuery("PRAGMA busy_timeout = 5000", null).use { }
            db.execSQL("PRAGMA foreign_keys = ON")
            ensureSchema(db)
            block(db)
        } finally {
            db.close()
        }
    }

    private fun ensureSchema(db: SQLiteDatabase) {
        db.execSQL(
            "CREATE TABLE IF NOT EXISTS stats_settings (" +
                "key TEXT PRIMARY KEY, " +
                "value TEXT NOT NULL" +
                ")",
        )
        db.execSQL(
            "CREATE TABLE IF NOT EXISTS tracked_subscriptions (" +
                "id TEXT PRIMARY KEY, " +
                "source TEXT NOT NULL, " +
                "profile_id INTEGER NULL, " +
                "name TEXT NOT NULL, " +
                "url TEXT NOT NULL, " +
                "user_agent TEXT NULL, " +
                "use_local_proxy INTEGER NOT NULL DEFAULT 0, " +
                "enabled INTEGER NOT NULL DEFAULT 1, " +
                "interval_minutes INTEGER NOT NULL DEFAULT 60, " +
                "tz_offset_minutes_override INTEGER NULL, " +
                "day_start_minute_override INTEGER NULL, " +
                "retention_days INTEGER NOT NULL DEFAULT 180, " +
                "created_at_ms INTEGER NOT NULL, " +
                "updated_at_ms INTEGER NOT NULL" +
                ")",
        )
        db.execSQL(
            "CREATE TABLE IF NOT EXISTS header_snapshots (" +
                "id INTEGER PRIMARY KEY AUTOINCREMENT, " +
                "subscription_id TEXT NOT NULL " +
                "REFERENCES tracked_subscriptions(id) ON DELETE CASCADE, " +
                "requested_at_ms INTEGER NOT NULL, " +
                "recorded_at_ms INTEGER NOT NULL, " +
                "stat_day_key TEXT NOT NULL, " +
                "stat_hour_slot INTEGER NOT NULL, " +
                "trigger_source TEXT NOT NULL, " +
                "status TEXT NOT NULL, " +
                "http_status INTEGER NULL, " +
                "raw_header TEXT NULL, " +
                "upload_bytes INTEGER NULL, " +
                "download_bytes INTEGER NULL, " +
                "total_bytes INTEGER NULL, " +
                "expire_epoch_sec INTEGER NULL, " +
                "error_message TEXT NULL" +
                ")",
        )
        db.execSQL(
            "CREATE INDEX IF NOT EXISTS idx_snapshots_sub_time " +
                "ON header_snapshots(subscription_id, recorded_at_ms DESC)",
        )
        db.execSQL(
            "CREATE INDEX IF NOT EXISTS idx_snapshots_sub_day " +
                "ON header_snapshots(subscription_id, stat_day_key, recorded_at_ms ASC)",
        )
        if (db.version == 0) {
            db.version = 1
        }
    }

    companion object {
        const val DATABASE_FILE_NAME = "subscription_stats.sqlite"
    }
}
