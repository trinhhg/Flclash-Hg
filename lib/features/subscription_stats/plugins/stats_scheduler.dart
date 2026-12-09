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
    String? defaultUserAgent,
    int? localProxyPort,
  }) async {
    if (!Platform.isAndroid) {
      return;
    }
    await _methodChannel.invokeMethod<void>('syncSchedule', <String, Object?>{
      'enabled': enabled,
      'intervalMinutes': intervalMinutes < 15 ? 15 : intervalMinutes,
      'defaultUserAgent': defaultUserAgent,
      'localProxyPort': localProxyPort,
    });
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
}

final SubscriptionStatsScheduler? subscriptionStatsScheduler =
    Platform.isAndroid ? SubscriptionStatsScheduler.instance : null;
