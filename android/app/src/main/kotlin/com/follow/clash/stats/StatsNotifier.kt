package com.follow.clash.stats

import android.Manifest
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import com.follow.clash.MainActivity
import com.follow.clash.service.R as ServiceR
import java.util.Locale
import kotlin.math.pow
import kotlin.math.round

object StatsNotifier {
    private const val CHANNEL_ID = "flclash_stats_updates"
    private const val CHANNEL_NAME = "Subscription Traffic Sync"
    private val UNITS = arrayOf("B", "KB", "MB", "GB", "TB")

    fun notifyAutoSyncDelta(
        context: Context,
        subscriptionId: String,
        subscriptionName: String,
        deltaBytes: Long,
        prevMs: Long,
        currMs: Long,
        tzOffsetMinutes: Int,
        unitSystem: String,
        displayMode: String,
    ) {
        runCatching {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                val granted = context.checkSelfPermission(
                    Manifest.permission.POST_NOTIFICATIONS,
                ) == PackageManager.PERMISSION_GRANTED
                if (!granted) {
                    return
                }
            }
            val manager = context.getSystemService(NotificationManager::class.java) ?: return
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                val channel = NotificationChannel(
                    CHANNEL_ID,
                    CHANNEL_NAME,
                    NotificationManager.IMPORTANCE_DEFAULT,
                )
                manager.createNotificationChannel(channel)
            }

            val body = formatSyncNotificationText(
                subscriptionName = subscriptionName,
                deltaBytes = deltaBytes,
                prevMs = prevMs,
                currMs = currMs,
                tzOffsetMinutes = tzOffsetMinutes,
                unitSystem = unitSystem,
                displayMode = displayMode,
            )

            val launchIntent = Intent(context, MainActivity::class.java).apply {
                flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP
            }
            val pendingIntent = PendingIntent.getActivity(
                context,
                subscriptionId.hashCode(),
                launchIntent,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
            )

            val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                Notification.Builder(context, CHANNEL_ID)
            } else {
                @Suppress("DEPRECATION")
                Notification.Builder(context)
            }
            val notification = builder
                .setSmallIcon(ServiceR.drawable.ic)
                .setContentTitle(subscriptionName)
                .setContentText(body)
                .setStyle(Notification.BigTextStyle().bigText(body))
                .setAutoCancel(true)
                .setContentIntent(pendingIntent)
                .build()

            manager.notify(notificationIdFor(subscriptionId), notification)
        }
    }

    fun formatSyncNotificationText(
        subscriptionName: String,
        deltaBytes: Long,
        prevMs: Long,
        currMs: Long,
        tzOffsetMinutes: Int,
        unitSystem: String = "binary1024",
        displayMode: String = "hybrid",
    ): String {
        val safeDelta = deltaBytes.coerceAtLeast(0L)
        val formattedDelta = formatTraffic(
            bytes = safeDelta,
            unitSystem = unitSystem,
            displayMode = displayMode,
        )
        val prevClock = formatClock(prevMs, tzOffsetMinutes)
        val currClock = formatClock(currMs, tzOffsetMinutes)
        return "$subscriptionName, since last update $formattedDelta, $prevClock -> $currClock"
    }

    fun formatTraffic(
        bytes: Long,
        unitSystem: String = "binary1024",
        displayMode: String = "hybrid",
    ): String {
        if (bytes <= 0L) {
            return "0 B"
        }
        val step = if (unitSystem == "decimal1000") 1000.0 else 1024.0
        val maxUnitIndex = if (displayMode == "auto") UNITS.size - 1 else 3
        var value = bytes.toDouble()
        var unitIndex = 0
        while (value >= step && unitIndex < maxUnitIndex) {
            value /= step
            unitIndex++
        }
        if (unitIndex == 0) {
            return "${value.toLong()} ${UNITS[unitIndex]}"
        }
        val factor = 10.0.pow(2)
        val rounded = round(value * factor) / factor
        val text = String.format(Locale.US, "%.2f", rounded)
            .replace(Regex("0+$"), "")
            .replace(Regex("\\.$"), "")
        return "$text ${UNITS[unitIndex]}"
    }

    fun formatClock(utcMs: Long, tzOffsetMinutes: Int): String {
        val shiftedMinutes = Math.floorDiv(utcMs + tzOffsetMinutes * 60_000L, 60_000L)
        val minuteOfDay = Math.floorMod(shiftedMinutes, 1440L).toInt()
        val hh = minuteOfDay / 60
        val mm = minuteOfDay % 60
        return String.format(Locale.US, "%02d:%02d", hh, mm)
    }

    private fun notificationIdFor(subscriptionId: String): Int {
        return 40_000 + (subscriptionId.hashCode() and 0x7FFF)
    }
}
