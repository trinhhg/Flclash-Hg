package com.follow.clash.stats

import android.content.Context
import android.os.Handler
import android.os.Looper
import com.follow.clash.common.Components
import com.follow.clash.common.GlobalState
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch

class SubscriptionStatsPlugin :
    FlutterPlugin,
    MethodChannel.MethodCallHandler,
    EventChannel.StreamHandler {

    private lateinit var context: Context
    private lateinit var methodChannel: MethodChannel
    private lateinit var eventChannel: EventChannel

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        context = binding.applicationContext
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
                        StatsWorkerStore(context).takeLogs()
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

            else -> result.notImplemented()
        }
    }

    companion object {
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
