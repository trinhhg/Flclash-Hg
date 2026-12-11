package com.follow.clash.stats

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import com.follow.clash.common.GlobalState
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch

class StatsBootReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context?, intent: Intent?) {
        val appContext = context?.applicationContext ?: return
        val action = intent?.action ?: return
        val shortAction = when (action) {
            Intent.ACTION_BOOT_COMPLETED -> "BOOT_COMPLETED"
            Intent.ACTION_MY_PACKAGE_REPLACED -> "PACKAGE_REPLACED"
            Intent.ACTION_TIME_CHANGED -> "TIME_SET"
            Intent.ACTION_TIMEZONE_CHANGED -> "TIMEZONE_CHANGED"
            "android.app.action.SCHEDULE_EXACT_ALARM_PERMISSION_STATE_CHANGED" -> "EXACT_ALARM_PERMISSION"
            else -> return
        }
        val pendingResult = goAsync()
        GlobalState.launch(Dispatchers.IO) {
            try {
                runCatching {
                    StatsSyncWorker.ensurePeriodicScheduleAfterBoot(appContext, shortAction)
                }
            } finally {
                runCatching { pendingResult.finish() }
            }
        }
    }
}
