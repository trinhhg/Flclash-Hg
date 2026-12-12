package com.follow.clash.stats

import android.Manifest
import android.content.Context
import android.content.pm.PackageManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import com.follow.clash.common.Components
import com.follow.clash.common.GlobalState
import com.follow.clash.common.PendingCallback
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.embedding.engine.plugins.activity.ActivityAware
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.PluginRegistry
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch

class SubscriptionStatsPlugin :
    FlutterPlugin,
    MethodChannel.MethodCallHandler,
    EventChannel.StreamHandler,
    ActivityAware {

    private lateinit var context: Context
    private lateinit var methodChannel: MethodChannel
    private lateinit var eventChannel: EventChannel
    private var activityBinding: ActivityPluginBinding? = null
    private val pendingPermission = PendingCallback<Boolean>()

    private val permissionListener =
        PluginRegistry.RequestPermissionsResultListener { requestCode, _, grantResults ->
            if (requestCode != PERMISSION_REQUEST_CODE) {
                return@RequestPermissionsResultListener false
            }
            val granted = grantResults.isNotEmpty() &&
                grantResults[0] == PackageManager.PERMISSION_GRANTED
            pendingPermission.resolve(granted)
            true
        }

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        context = binding.applicationContext
        StatsNotifier.ensureChannel(context)
        methodChannel = MethodChannel(
            binding.binaryMessenger,
            "${Components.PACKAGE_NAME}/subscription_stats",
        )
        methodChannel.setMethodCallHandler(this)

        eventChannel = EventChannel(
            binding.binaryMessenger,
            "${Components.PACKAGE_NAME}/subscription_stats/events",
        )
        eventChannel.setStreamHandler(this)
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        methodChannel.setMethodCallHandler(null)
        eventChannel.setStreamHandler(null)
        activeSink = null
        pendingPermission.resolve(false)
    }

    override fun onAttachedToActivity(binding: ActivityPluginBinding) {
        activityBinding = binding
        binding.addRequestPermissionsResultListener(permissionListener)
    }

    override fun onDetachedFromActivityForConfigChanges() {
        detachFromActivity()
    }

    override fun onReattachedToActivityForConfigChanges(binding: ActivityPluginBinding) {
        onAttachedToActivity(binding)
    }

    override fun onDetachedFromActivity() {
        detachFromActivity()
        pendingPermission.resolve(false)
    }

    private fun detachFromActivity() {
        activityBinding?.removeRequestPermissionsResultListener(permissionListener)
        activityBinding = null
    }

    private fun requestNotificationPermission(result: MethodChannel.Result) {
        StatsNotifier.ensureChannel(context)
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) {
            result.success(true)
            return
        }
        if (context.checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) ==
            PackageManager.PERMISSION_GRANTED
        ) {
            result.success(true)
            return
        }
        val activity = activityBinding?.activity
        if (activity == null) {
            result.success(false)
            return
        }
        pendingPermission.replace({ granted -> mainHandler.post { result.success(granted) } }, false)
        activity.requestPermissions(
            arrayOf(Manifest.permission.POST_NOTIFICATIONS),
            PERMISSION_REQUEST_CODE,
        )
    }

    override fun onListen(arguments: Any?, sink: EventChannel.EventSink) {
        activeSink = sink
    }

    override fun onCancel(arguments: Any?) {
        activeSink = null
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "syncSchedule" -> {
                val enabled = call.argument<Boolean>("enabled") ?: true
                val intervalMinutes = call.argument<Int>("intervalMinutes") ?: 60
                val configJson = call.argument<String>("configJson")
                val reason = call.argument<String>("reason") ?: "flutter_sync"
                GlobalState.launch(Dispatchers.IO) {
                    runCatching {
                        StatsSyncWorker.syncPeriodicSchedule(
                            context = context,
                            enabled = enabled,
                            intervalMinutes = intervalMinutes,
                            configJson = configJson,
                            reason = reason,
                        )
                    }.onSuccess {
                        mainHandler.post { result.success(null) }
                    }.onFailure { err ->
                        mainHandler.post {
                            result.error("SYNC_SCHEDULE_ERROR", err.message, null)
                        }
                    }
                }
            }

            "triggerImmediateSync" -> {
                val subscriptionId = call.argument<String>("subscriptionId")
                val force = call.argument<Boolean>("force") ?: true
                GlobalState.launch(Dispatchers.IO) {
                    runCatching {
                        StatsSyncWorker.enqueueImmediateSync(
                            context = context,
                            subscriptionId = subscriptionId,
                            force = force,
                        )
                    }.onSuccess {
                        mainHandler.post { result.success(null) }
                    }.onFailure { err ->
                        mainHandler.post {
                            result.error("IMMEDIATE_SYNC_ERROR", err.message, null)
                        }
                    }
                }
            }

            "getScheduleStatus" -> {
                GlobalState.launch(Dispatchers.IO) {
                    runCatching {
                        StatsSyncWorker.getScheduleStatus(context)
                    }.onSuccess { status ->
                        mainHandler.post { result.success(status) }
                    }.onFailure { err ->
                        mainHandler.post {
                            result.error("SCHEDULE_STATUS_ERROR", err.message, null)
                        }
                    }
                }
            }

            "takePendingSnapshots" -> {
                GlobalState.launch(Dispatchers.IO) {
                    runCatching {
                        StatsWorkerStore(context).takePendingSnapshots()
                    }.onSuccess { records ->
                        mainHandler.post { result.success(records) }
                    }.onFailure { err ->
                        mainHandler.post {
                            result.error("TAKE_PENDING_ERROR", err.message, null)
                        }
                    }
                }
            }

            "ackPendingSnapshots" -> {
                GlobalState.launch(Dispatchers.IO) {
                    runCatching {
                        StatsWorkerStore(context).ackPendingSnapshots()
                    }.onSuccess {
                        mainHandler.post { result.success(null) }
                    }.onFailure { err ->
                        mainHandler.post {
                            result.error("ACK_PENDING_ERROR", err.message, null)
                        }
                    }
                }
            }

            "takeSyncLogs" -> {
                GlobalState.launch(Dispatchers.IO) {
                    runCatching {
                        StatsWorkerStore(context).takeLogs(nowMs = System.currentTimeMillis())
                    }.onSuccess { logs ->
                        mainHandler.post { result.success(logs) }
                    }.onFailure { err ->
                        mainHandler.post {
                            result.error("TAKE_LOGS_ERROR", err.message, null)
                        }
                    }
                }
            }

            "ackSyncLogs" -> {
                GlobalState.launch(Dispatchers.IO) {
                    runCatching {
                        StatsWorkerStore(context).ackLogs()
                    }.onSuccess {
                        mainHandler.post { result.success(null) }
                    }.onFailure { err ->
                        mainHandler.post {
                            result.error("ACK_LOGS_ERROR", err.message, null)
                        }
                    }
                }
            }

            "clearSyncLogs" -> {
                GlobalState.launch(Dispatchers.IO) {
                    runCatching {
                        StatsWorkerStore(context).clearLogs()
                    }.onSuccess {
                        mainHandler.post { result.success(null) }
                    }.onFailure { err ->
                        mainHandler.post {
                            result.error("CLEAR_LOGS_ERROR", err.message, null)
                        }
                    }
                }
            }

            "requestNotificationPermission" -> requestNotificationPermission(result)

            "requestExactAlarmPermission" -> {
                val opened = StatsAlarmScheduler.openExactAlarmSettings(context)
                result.success(opened)
            }

            "sendTestNotification" -> {
                GlobalState.launch(Dispatchers.IO) {
                    runCatching {
                        val res = StatsNotifier.sendTestNotification(context, StatsWorkerStore(context))
                        mapOf(
                            "sent" to res.sent,
                            "status" to res.status,
                            "reason" to res.reason,
                        )
                    }.onSuccess { payload ->
                        mainHandler.post { result.success(payload) }
                    }.onFailure { err ->
                        mainHandler.post {
                            result.error("TEST_NOTIFICATION_ERROR", err.message, null)
                        }
                    }
                }
            }

            "sendTestTelegram" -> {
                val botToken = call.argument<String>("botToken").orEmpty()
                val chatId = call.argument<String>("chatId").orEmpty()
                val apiBaseUrl = call.argument<String>("apiBaseUrl").orEmpty()
                GlobalState.launch(Dispatchers.IO) {
                    runCatching {
                        val res = StatsTelegramSender.sendTestMessage(
                            botToken = botToken,
                            chatId = chatId,
                            apiBaseUrl = apiBaseUrl,
                        )
                        StatsWorkerStore(context).appendLog(
                            SyncLogRecord(
                                eventType = if (res.ok) "telegram_sent" else "telegram_failed",
                                level = if (res.ok) "success" else "error",
                                source = "manual",
                                message = if (res.ok) {
                                    "Gửi thử tin nhắn Telegram thành công"
                                } else {
                                    "Gửi thử Telegram thất bại: ${res.error ?: "không rõ lỗi"}"
                                },
                            ),
                        )
                        mapOf(
                            "ok" to res.ok,
                            "statusCode" to res.statusCode,
                            "error" to res.error,
                        )
                    }.onSuccess { payload ->
                        mainHandler.post { result.success(payload) }
                    }.onFailure { err ->
                        mainHandler.post {
                            result.error(
                                "TEST_TELEGRAM_ERROR",
                                StatsTelegramSender.sanitizeTelegramError(err.message ?: err.javaClass.simpleName, botToken),
                                null,
                            )
                        }
                    }
                }
            }

            else -> result.notImplemented()
        }
    }

    companion object {
        private const val PERMISSION_REQUEST_CODE = 1006
        private val mainHandler = Handler(Looper.getMainLooper())

        @Volatile
        private var activeSink: EventChannel.EventSink? = null

        fun notifySnapshotUpdated(subscriptionId: String) {
            val sink = activeSink ?: return
            mainHandler.post {
                runCatching { sink.success(subscriptionId) }
            }
        }
    }
}
