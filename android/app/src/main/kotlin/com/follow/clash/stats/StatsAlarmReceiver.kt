package com.follow.clash.stats

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent

class StatsAlarmReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context?, intent: Intent?) {
        val appContext = context?.applicationContext ?: return
        if (intent?.action != StatsAlarmScheduler.ACTION_STATS_ALARM_SYNC) {
            return
        }
        val pendingResult = goAsync()
        Thread {
            try {
                val store = StatsWorkerStore(appContext)
                store.appendLog(
                    SyncLogRecord(
                        eventType = "alarm_fired",
                        level = "success",
                        source = "alarm",
                        message = "Báo thức đồng bộ chính xác (AlarmManager) đã kích hoạt",
                    ),
                )
                runCatching {
                    StatsAlarmScheduler.syncAlarm(
                        context = appContext,
                        store = store,
                        reason = "alarm_pre_reschedule",
                        minLeadMs = 90_000L,
                    )
                }
                runCatching {
                    StatsSyncWorker.enqueueAlarmSync(appContext)
                }.onFailure { err ->
                    store.appendLog(
                        SyncLogRecord(
                            eventType = "worker_stopped_or_failed",
                            level = "error",
                            source = "alarm",
                            message = "Không thể xếp hàng Worker sau khi báo thức kích hoạt",
                            details = err.message ?: err.javaClass.simpleName,
                        ),
                    )
                }
            } finally {
                runCatching { pendingResult.finish() }
            }
        }.start()
    }
}
