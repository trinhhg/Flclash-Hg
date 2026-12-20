package com.follow.clash.stats

import android.app.AlarmManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.provider.Settings
import kotlin.math.abs

object StatsAlarmScheduler {
    const val ACTION_STATS_ALARM_SYNC = "com.follow.clash.stats.ACTION_STATS_ALARM_SYNC"
    private const val ALARM_REQUEST_CODE = 42_901
    private const val MIN_ALARM_DELAY_MS = 60_000L

    fun computeNextAlarmAtMs(
        config: WorkerConfigPayload,
        store: StatsWorkerStore,
        nowMs: Long = System.currentTimeMillis(),
        minLeadMs: Long = MIN_ALARM_DELAY_MS,
    ): Long? {
        if (!config.autoSyncEnabled || !config.exactAlarmEnabled) {
            return null
        }
        val enabledSubs = config.subscriptions.filter { it.enabled }
        if (enabledSubs.isEmpty()) {
            return null
        }
        var earliest = Long.MAX_VALUE
        for (sub in enabledSubs) {
            val st = store.getSubState(sub.id)
            val candidate = if (st?.retryPending == true && st.nextRetryAtMs != null) {
                maxOf(nowMs + MIN_ALARM_DELAY_MS, st.nextRetryAtMs)
            } else {
                val tz = sub.tzOffsetMinutesOverride ?: config.tzOffsetMinutes
                val dayStart = sub.dayStartMinuteOverride ?: config.dayStartMinute
                StatsTimeMath.nextAlignedBoundaryUtcMs(
                    utcEpochMs = nowMs,
                    intervalMinutes = sub.intervalMinutes,
                    tzOffsetMinutes = tz,
                    dayStartMinute = dayStart,
                    minLeadMs = minLeadMs,
                )
            }
            if (candidate < earliest) {
                earliest = candidate
            }
        }
        return if (earliest == Long.MAX_VALUE) null else earliest
    }

    fun canScheduleExactAlarms(context: Context): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.S) {
            return true
        }
        val alarmManager = context.getSystemService(AlarmManager::class.java) ?: return false
        return alarmManager.canScheduleExactAlarms()
    }

    fun openExactAlarmSettings(context: Context): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.S) {
            return true
        }
        return runCatching {
            val intent = Intent(
                Settings.ACTION_REQUEST_SCHEDULE_EXACT_ALARM,
                Uri.parse("package:${context.packageName}"),
            ).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            context.startActivity(intent)
            true
        }.getOrDefault(false)
    }

    fun syncAlarm(
        context: Context,
        store: StatsWorkerStore = StatsWorkerStore(context),
        reason: String = "sync_schedule",
        minLeadMs: Long = MIN_ALARM_DELAY_MS,
    ) {
        val alarmManager = context.getSystemService(AlarmManager::class.java) ?: return
        val config = store.readConfig()
        val nowMs = System.currentTimeMillis()
        val nextAtMs = computeNextAlarmAtMs(config, store, nowMs, minLeadMs = minLeadMs)
        val pendingIntent = buildPendingIntent(context)
        val prevMeta = store.readRuntimeMeta()

        if (nextAtMs == null) {
            runCatching { alarmManager.cancel(pendingIntent) }
            val wasActive = prevMeta.nextAlarmAtMs != null || prevMeta.exactAlarmActive == true
            store.updateRuntimeMeta {
                it.copy(
                    nextAlarmAtMs = null,
                    exactAlarmActive = false,
                )
            }
            if (wasActive) {
                store.appendLog(
                    SyncLogRecord(
                        timestampMs = nowMs,
                        eventType = "alarm_cancelled",
                        level = "warning",
                        source = "scheduler",
                        message = "Đã hủy báo thức đồng bộ chính xác ($reason)",
                    ),
                )
            }
            return
        }

        val canExact = canScheduleExactAlarms(context)
        var usedExact = false
        if (canExact) {
            usedExact = runCatching {
                alarmManager.setExactAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, nextAtMs, pendingIntent)
                true
            }.getOrDefault(false)
        }
        if (!usedExact) {
            runCatching {
                alarmManager.setAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, nextAtMs, pendingIntent)
            }
        }

        store.updateRuntimeMeta {
            it.copy(
                nextAlarmAtMs = nextAtMs,
                exactAlarmActive = usedExact,
            )
        }

        val prevAt = prevMeta.nextAlarmAtMs
        val shifted = prevAt == null || abs(prevAt - nextAtMs) > 30_000L || prevMeta.exactAlarmActive != usedExact
        if (shifted) {
            val deltaMin = ((nextAtMs - nowMs) / 60_000L).coerceAtLeast(1L)
            store.appendLog(
                SyncLogRecord(
                    timestampMs = nowMs,
                    eventType = "alarm_scheduled",
                    level = if (usedExact) "success" else "warning",
                    source = "scheduler",
                    message = if (usedExact) {
                        "Đã đặt AlarmManager chính xác sau khoảng $deltaMin phút"
                    } else {
                        "Chưa cấp quyền Báo thức chính xác, dùng chế độ linh hoạt sau ~$deltaMin phút"
                    },
                    details = "exact=$usedExact, reason=$reason",
                ),
            )
        }
    }

    private fun buildPendingIntent(context: Context): PendingIntent {
        val intent = Intent(context, StatsAlarmReceiver::class.java).apply {
            action = ACTION_STATS_ALARM_SYNC
        }
        return PendingIntent.getBroadcast(
            context,
            ALARM_REQUEST_CODE,
            intent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
    }
}
