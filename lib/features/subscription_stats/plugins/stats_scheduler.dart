import 'dart:io';

import 'package:fl_clash/common/constant.dart';
import 'package:flutter/services.dart';

class SubscriptionStatsScheduler {
  SubscriptionStatsScheduler._();

  static final SubscriptionStatsScheduler instance =
      SubscriptionStatsScheduler._();

  static const MethodChannel _methodChannel = MethodChannel(
    '$packageName/subscription_stats',
  );
  static const EventChannel _eventChannel = EventChannel(
    '$packageName/subscription_stats/events',
  );

  late final Stream<String> onSnapshotUpdated = Platform.isAndroid
      ? _eventChannel
            .receiveBroadcastStream()
            .where((event) => event is String)
            .cast<String>()
      : const Stream<String>.empty();

  Future<void> syncSchedule({
    required bool enabled,
    required int intervalMinutes,
    required String configJson,
    String reason = 'flutter_sync',
  }) async {
    if (!Platform.isAndroid) {
      return;
    }
    await _methodChannel.invokeMethod<void>('syncSchedule', <String, Object?>{
      'enabled': enabled,
      'intervalMinutes': intervalMinutes < 15 ? 15 : intervalMinutes,
      'configJson': configJson,
      'reason': reason,
    });
  }

  Future<List<Map<String, Object?>>> takePendingSnapshots() async {
    if (!Platform.isAndroid) {
      return const <Map<String, Object?>>[];
    }
    final raw = await _methodChannel.invokeListMethod<dynamic>(
      'takePendingSnapshots',
    );
    if (raw == null || raw.isEmpty) {
      return const <Map<String, Object?>>[];
    }
    return <Map<String, Object?>>[
      for (final item in raw)
        if (item is Map) Map<String, Object?>.from(item),
    ];
  }

  Future<void> ackPendingSnapshots() async {
    if (!Platform.isAndroid) {
      return;
    }
    await _methodChannel.invokeMethod<void>('ackPendingSnapshots');
  }

  Future<void> triggerImmediateSync({
    String? subscriptionId,
    bool force = true,
  }) async {
    if (!Platform.isAndroid) {
      return;
    }
    await _methodChannel.invokeMethod<void>(
      'triggerImmediateSync',
      <String, Object?>{'subscriptionId': subscriptionId, 'force': force},
    );
  }

  Future<Map<String, Object?>> getScheduleStatus() async {
    if (!Platform.isAndroid) {
      return const <String, Object?>{
        'scheduled': false,
        'state': 'UNSUPPORTED',
      };
    }
    final result = await _methodChannel.invokeMapMethod<String, Object?>(
      'getScheduleStatus',
    );
    return result ?? const <String, Object?>{};
  }

  Future<List<Map<String, Object?>>> takeSyncLogs() async {
    if (!Platform.isAndroid) {
      return const <Map<String, Object?>>[];
    }
    final raw = await _methodChannel.invokeListMethod<dynamic>('takeSyncLogs');
    if (raw == null || raw.isEmpty) {
      return const <Map<String, Object?>>[];
    }
    return <Map<String, Object?>>[
      for (final item in raw)
        if (item is Map) Map<String, Object?>.from(item),
    ];
  }

  Future<void> ackSyncLogs() async {
    if (!Platform.isAndroid) {
      return;
    }
    await _methodChannel.invokeMethod<void>('ackSyncLogs');
  }

  Future<void> clearSyncLogs() async {
    if (!Platform.isAndroid) {
      return;
    }
    await _methodChannel.invokeMethod<void>('clearSyncLogs');
  }

  Future<bool> requestNotificationPermission() async {
    if (!Platform.isAndroid) {
      return false;
    }
    final granted = await _methodChannel.invokeMethod<bool>(
      'requestNotificationPermission',
    );
    return granted ?? false;
  }

  Future<bool> requestExactAlarmPermission() async {
    if (!Platform.isAndroid) {
      return false;
    }
    final opened = await _methodChannel.invokeMethod<bool>(
      'requestExactAlarmPermission',
    );
    return opened ?? false;
  }

  Future<Map<String, Object?>> sendTestNotification() async {
    if (!Platform.isAndroid) {
      return const <String, Object?>{
        'sent': false,
        'status': 'skipped',
        'reason': 'Unsupported platform',
      };
    }
    final result = await _methodChannel.invokeMapMethod<String, Object?>(
      'sendTestNotification',
    );
    return result ?? const <String, Object?>{'sent': false, 'status': 'failed'};
  }

  Future<Map<String, Object?>> sendTestTelegram({
    required String botToken,
    required String chatId,
    String apiBaseUrl = '',
  }) async {
    if (!Platform.isAndroid) {
      return const <String, Object?>{
        'ok': false,
        'error': 'Unsupported platform',
      };
    }
    final result = await _methodChannel.invokeMapMethod<String, Object?>(
      'sendTestTelegram',
      <String, Object?>{
        'botToken': botToken,
        'chatId': chatId,
        'apiBaseUrl': apiBaseUrl,
      },
    );
    return result ?? const <String, Object?>{'ok': false, 'error': 'failed'};
  }
}

final SubscriptionStatsScheduler? subscriptionStatsScheduler =
    Platform.isAndroid ? SubscriptionStatsScheduler.instance : null;
