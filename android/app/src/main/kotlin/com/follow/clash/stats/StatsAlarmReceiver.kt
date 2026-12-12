package com.follow.clash.stats

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.os.PowerManager
import com.follow.clash.common.GlobalState
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch

class StatsAlarmReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context?, intent: Intent?) {
        val appContext = context?.applicationContext ?: return
        if (intent?.action != StatsAlarmScheduler.ACTION_STATS_ALARM_SYNC) {
            return
        }
        val pendingResult = goAsync()
        val powerManager = appContext.getSystemService(PowerManager::class.java)
        val wakeLock = runCatching {
            powerManager?.newWakeLock(
                PowerManager.PARTIAL_WAKE_LOCK,
                "flclash_hg:stats_alarm_sync",
            )?.apply {
                setReferenceCounted(false)
                acquire(55_000L)
            }
        }.getOrNull()

        GlobalState.launch(Dispatchers.IO) {
            val store = StatsWorkerStore(appContext)
            try {
                store.appendLog(
                    SyncLogRecord(
                        eventType = "alarm_fired",
                        level = "success",
                        source = "alarm",
                        message = "Báo thức đồng bộ chính xác (AlarmManager) đã kích hoạt",
                    ),
                )
                StatsSyncEngine.run(
                    store = store,
                    targetId = null,
                    isManual = false,
                    triggerSource = "alarm",
                    runAttemptCount = 0,
                    onSnapshotSaved = { subId ->
                        SubscriptionStatsPlugin.notifySnapshotUpdated(subId)
                    },
                    onNotifyDelta = { sub, deltaBytes, prevMs, currMs, tzOffsetMinutes, config ->
                        StatsNotifier.notifyAutoSyncDelta(
                            context = appContext,
                            subscriptionId = sub.id,
                            subscriptionName = sub.name,
                            deltaBytes = deltaBytes,
                            prevMs = prevMs,
                            currMs = currMs,
                            tzOffsetMinutes = tzOffsetMinutes,
                            unitSystem = config.unitSystem,
                            displayMode = config.displayMode,
                            store = store,
                            source = "alarm",
                        )
                    },
                    onSmartAlert = { sub, alert ->
                        StatsNotifier.notifySmartAlert(
                            context = appContext,
                            subscriptionId = sub.id,
                            alert = alert,
                            store = store,
                            source = "alarm",
                        )
                    },
                )
            } finally {
                runCatching {
                    StatsAlarmScheduler.syncAlarm(appContext, store, reason = "post_alarm_reschedule")
                }
                runCatching {
                    if (wakeLock != null && wakeLock.isHeld) {
                        wakeLock.release()
                    }
                }
                runCatching { pendingResult.finish() }
            }
        }
    }
}
