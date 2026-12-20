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
import androidx.core.app.NotificationCompat
import com.follow.clash.MainActivity
import com.follow.clash.R
import java.util.Locale
import kotlin.math.pow
import kotlin.math.round

data class NotificationDispatchResult(
    val sent: Boolean,
    val status: String,
    val reason: String? = null,
)

object StatsNotifier {
    const val CHANNEL_ID = "flclash_stats_alerts"
    private const val LEGACY_CHANNEL_ID = "flclash_stats_updates"
    private const val CHANNEL_NAME = "Subscription Traffic Sync"
    private val UNITS = arrayOf("B", "KB", "MB", "GB", "TB")

    fun ensureChannel(context: Context) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) {
            return
        }
        val manager = context.getSystemService(NotificationManager::class.java) ?: return
        runCatching { manager.deleteNotificationChannel(LEGACY_CHANNEL_ID) }
        val existing = manager.getNotificationChannel(CHANNEL_ID)
        if (existing != null) {
            return
        }
        val channel = NotificationChannel(
            CHANNEL_ID,
            CHANNEL_NAME,
            NotificationManager.IMPORTANCE_HIGH,
        ).apply {
            lockscreenVisibility = Notification.VISIBILITY_PUBLIC
            enableVibration(true)
        }
        manager.createNotificationChannel(channel)
    }

    fun areNotificationsEnabled(context: Context): Boolean {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            val granted = context.checkSelfPermission(
                Manifest.permission.POST_NOTIFICATIONS,
            ) == PackageManager.PERMISSION_GRANTED
            if (!granted) {
                return false
            }
        }
        val manager = context.getSystemService(NotificationManager::class.java) ?: return false
        return manager.areNotificationsEnabled()
    }

    fun isChannelEnabled(context: Context): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) {
            return true
        }
        ensureChannel(context)
        val manager = context.getSystemService(NotificationManager::class.java) ?: return false
        val channel = manager.getNotificationChannel(CHANNEL_ID) ?: return true
        return channel.importance != NotificationManager.IMPORTANCE_NONE
    }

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
        store: StatsWorkerStore? = null,
        source: String = "worker",
    ): NotificationDispatchResult {
        val body = formatSyncNotificationBody(
            deltaBytes = deltaBytes,
            prevMs = prevMs,
            currMs = currMs,
            tzOffsetMinutes = tzOffsetMinutes,
            unitSystem = unitSystem,
            displayMode = displayMode,
        )
        return dispatchNotification(
            context = context,
            notificationId = notificationIdFor(subscriptionId),
            subscriptionId = subscriptionId,
            title = subscriptionName,
            body = body,
            store = store,
            source = source,
        )
    }

    fun notifySyncFailure(
        context: Context,
        subscriptionId: String,
        subscriptionName: String,
        reason: String,
        atMs: Long,
        tzOffsetMinutes: Int,
        store: StatsWorkerStore? = null,
        source: String = "worker",
    ): NotificationDispatchResult {
        val safeReason = StatsHeaderParser.sanitizeErrorMessage(reason, maxLength = 140)
        val body = "${formatClock(atMs, tzOffsetMinutes)} · $safeReason"
        return dispatchNotification(
            context = context,
            notificationId = 42_000 + (subscriptionId.hashCode() and 0x7FFF),
            subscriptionId = subscriptionId,
            title = "$subscriptionName · Đồng bộ lỗi",
            body = body,
            store = store,
            source = source,
        )
    }

    fun notifySmartAlert(
        context: Context,
        subscriptionId: String,
        alert: SmartAlertEvent,
        store: StatsWorkerStore? = null,
        source: String = "worker",
    ): NotificationDispatchResult {
        val baseId = 45_000 + ((subscriptionId.hashCode() * 31 + alert.kind.ordinal) and 0x7FFF)
        return dispatchNotification(
            context = context,
            notificationId = baseId,
            subscriptionId = subscriptionId,
            title = alert.title,
            body = alert.body,
            store = store,
            source = source,
        )
    }

    fun sendTestNotification(
        context: Context,
        store: StatsWorkerStore,
    ): NotificationDispatchResult {
        val nowMs = System.currentTimeMillis()
        val prevMs = nowMs - 3_600_000L
        val config = store.readConfig()
        val body = formatSyncNotificationBody(
            deltaBytes = 1_342_177_280L,
            prevMs = prevMs,
            currMs = nowMs,
            tzOffsetMinutes = config.tzOffsetMinutes,
            unitSystem = config.unitSystem,
            displayMode = config.displayMode,
        )
        return dispatchNotification(
            context = context,
            notificationId = 49_999,
            subscriptionId = null,
            title = "Flclash Hg · Thử thông báo",
            body = body,
            store = store,
            source = "manual",
        )
    }

    private fun dispatchNotification(
        context: Context,
        notificationId: Int,
        subscriptionId: String?,
        title: String,
        body: String,
        store: StatsWorkerStore?,
        source: String,
    ): NotificationDispatchResult {
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                val granted = context.checkSelfPermission(
                    Manifest.permission.POST_NOTIFICATIONS,
                ) == PackageManager.PERMISSION_GRANTED
                if (!granted) {
                    val res = NotificationDispatchResult(false, "skipped", "Thiếu quyền POST_NOTIFICATIONS")
                    logDispatch(store, res, subscriptionId, title, body, source)
                    return res
                }
            }
            val manager = context.getSystemService(NotificationManager::class.java)
            if (manager == null) {
                val res = NotificationDispatchResult(false, "failed", "NotificationManager không khả dụng")
                logDispatch(store, res, subscriptionId, title, body, source)
                return res
            }
            if (!manager.areNotificationsEnabled()) {
                val res = NotificationDispatchResult(false, "skipped", "Hệ thống đang tắt thông báo cho ứng dụng")
                logDispatch(store, res, subscriptionId, title, body, source)
                return res
            }
            ensureChannel(context)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                val channel = manager.getNotificationChannel(CHANNEL_ID)
                if (channel != null && channel.importance == NotificationManager.IMPORTANCE_NONE) {
                    val res = NotificationDispatchResult(false, "skipped", "Kênh thông báo đồng bộ đang bị tắt")
                    logDispatch(store, res, subscriptionId, title, body, source)
                    return res
                }
            }

            val launchIntent = Intent(context, MainActivity::class.java).apply {
                flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP
            }
            val pendingIntent = PendingIntent.getActivity(
                context,
                notificationId,
                launchIntent,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
            )

            val notification = NotificationCompat.Builder(context, CHANNEL_ID)
                .setSmallIcon(R.drawable.ic_service)
                .setContentTitle(title)
                .setContentText(body)
                .setStyle(NotificationCompat.BigTextStyle().bigText(body))
                .setPriority(NotificationCompat.PRIORITY_HIGH)
                .setCategory(NotificationCompat.CATEGORY_REMINDER)
                .setDefaults(NotificationCompat.DEFAULT_ALL)
                .setOnlyAlertOnce(false)
                .setShowWhen(true)
                .setWhen(System.currentTimeMillis())
                .setVisibility(NotificationCompat.VISIBILITY_PUBLIC)
                .setAutoCancel(true)
                .setContentIntent(pendingIntent)
                .build()

            manager.notify(notificationId, notification)
            val res = NotificationDispatchResult(true, "sent", null)
            logDispatch(store, res, subscriptionId, title, body, source)
            return res
        } catch (t: Throwable) {
            val res = NotificationDispatchResult(
                sent = false,
                status = "failed",
                reason = t.message ?: t.javaClass.simpleName,
            )
            logDispatch(store, res, subscriptionId, title, body, source)
            return res
        }
    }

    private fun logDispatch(
        store: StatsWorkerStore?,
        result: NotificationDispatchResult,
        subscriptionId: String?,
        title: String,
        body: String,
        source: String,
    ) {
        if (store == null) return
        val record = when (result.status) {
            "sent" -> SyncLogRecord(
                eventType = "notification_sent",
                level = "success",
                source = source,
                subscriptionId = subscriptionId,
                subscriptionName = if (subscriptionId != null) title else null,
                message = "Đã gửi thông báo đẩy: $body",
            )
            "skipped" -> SyncLogRecord(
                eventType = "notification_skipped",
                level = "warning",
                source = source,
                subscriptionId = subscriptionId,
                subscriptionName = if (subscriptionId != null) title else null,
                message = "Không thể gửi thông báo đẩy: ${result.reason ?: "bị chặn"}",
            )
            else -> SyncLogRecord(
                eventType = "notification_failed",
                level = "error",
                source = source,
                subscriptionId = subscriptionId,
                subscriptionName = if (subscriptionId != null) title else null,
                message = "Lỗi gửi thông báo đẩy",
                details = result.reason,
            )
        }
        store.appendLog(record)
    }

    fun formatSyncNotificationBody(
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
        val signedDelta = if (safeDelta > 0L) "+$formattedDelta" else formattedDelta
        val prevClock = formatClock(prevMs, tzOffsetMinutes)
        val currClock = formatClock(currMs, tzOffsetMinutes)
        val elapsedText = formatElapsedVi((currMs - prevMs).coerceAtLeast(0L))
        return "$prevClock -> $currClock, $elapsedText, $signedDelta"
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
        val body = formatSyncNotificationBody(
            deltaBytes = deltaBytes,
            prevMs = prevMs,
            currMs = currMs,
            tzOffsetMinutes = tzOffsetMinutes,
            unitSystem = unitSystem,
            displayMode = displayMode,
        )
        return "$subscriptionName: $body"
    }

    fun formatElapsedVi(elapsedMs: Long): String {
        if (elapsedMs < 60_000L) {
            return "Dưới 1 phút"
        }
        val totalMinutes = (elapsedMs / 60_000L).toInt()
        val hours = totalMinutes / 60
        val minutes = totalMinutes % 60
        return when {
            hours == 0 -> "$minutes phút"
            minutes == 0 -> "$hours tiếng"
            else -> "$hours tiếng $minutes phút"
        }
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
