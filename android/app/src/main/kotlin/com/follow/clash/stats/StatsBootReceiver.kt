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
        if (action != Intent.ACTION_BOOT_COMPLETED && action != Intent.ACTION_MY_PACKAGE_REPLACED) {
            return
        }
        val pendingResult = goAsync()
        GlobalState.launch(Dispatchers.IO) {
            try {
                runCatching {
                    val shortAction = if (action == Intent.ACTION_BOOT_COMPLETED) {
                        "BOOT_COMPLETED"
                    } else {
                        "PACKAGE_REPLACED"
                    }
                    StatsSyncWorker.ensurePeriodicScheduleAfterBoot(appContext, shortAction)
                }
            } finally {
                runCatching { pendingResult.finish() }
            }
        }
    }
}
