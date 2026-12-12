enum SyncLogLevel {
  success,
  warning,
  error;

  String get storageValue => name;

  static SyncLogLevel fromStorageValue(String? raw) {
    return switch (raw) {
      'warning' => SyncLogLevel.warning,
      'error' => SyncLogLevel.error,
      _ => SyncLogLevel.success,
    };
  }
}

enum SyncLogEventType {
  schedulerInit('scheduler_init'),
  scheduleCreatedOrUpdated('schedule_created_or_updated'),
  scheduleCancelled('schedule_cancelled'),
  workerStarted('worker_started'),
  workerFinished('worker_finished'),
  workerRetry('worker_retry'),
  workerStoppedOrFailed('worker_stopped_or_failed'),
  workerSkippedNotDue('worker_skipped_not_due'),
  workerNoValidSubscriptions('worker_no_valid_subscriptions'),
  httpStarted('http_started'),
  httpSucceeded('http_succeeded'),
  httpFailed('http_failed'),
  headerValid('header_valid'),
  headerInvalid('header_invalid'),
  snapshotSaved('snapshot_saved'),
  snapshotUnchanged('snapshot_unchanged'),
  counterResetDetected('counter_reset_detected'),
  pendingDrained('pending_drained'),
  storageError('storage_error'),
  autoSyncToggled('auto_sync_toggled'),
  bootScheduleRestored('boot_schedule_restored'),
  alarmScheduled('alarm_scheduled'),
  alarmFired('alarm_fired'),
  alarmCancelled('alarm_cancelled'),
  notificationSent('notification_sent'),
  notificationSkipped('notification_skipped'),
  notificationFailed('notification_failed'),
  http403Fallback('http_403_fallback'),
  smartAlertTriggered('smart_alert_triggered'),
  telegramSent('telegram_sent'),
  telegramFailed('telegram_failed'),
  autoBackupSaved('auto_backup_saved'),
  anomaly('anomaly');

  const SyncLogEventType(this.storageValue);

  final String storageValue;

  static SyncLogEventType fromStorageValue(String? raw) {
    for (final value in values) {
      if (value.storageValue == raw) {
        return value;
      }
    }
    return SyncLogEventType.anomaly;
  }
}

class SyncLogEntry {
  const SyncLogEntry({
    required this.id,
    required this.timestampMs,
    required this.eventType,
    required this.level,
    required this.source,
    this.subscriptionId,
    this.subscriptionName,
    required this.message,
    this.details,
    this.durationMs,
  });

  factory SyncLogEntry.fromChannelMap(Map<String, Object?> map) {
    final ts = _toInt(map['timestampMs']) ?? 0;
    final event = SyncLogEventType.fromStorageValue(
      map['eventType'] as String?,
    );
    final rawId = map['id'] as String?;
    return SyncLogEntry(
      id: (rawId != null && rawId.isNotEmpty)
          ? rawId
          : 'native:$ts:${event.storageValue}:${map['subscriptionId'] ?? ''}',
      timestampMs: ts,
      eventType: event,
      level: SyncLogLevel.fromStorageValue(map['level'] as String?),
      source: (map['source'] as String?) ?? 'worker',
      subscriptionId: map['subscriptionId'] as String?,
      subscriptionName: map['subscriptionName'] as String?,
      message: (map['message'] as String?) ?? '',
      details: map['details'] as String?,
      durationMs: _toInt(map['durationMs']),
    );
  }

  factory SyncLogEntry.fromJson(Map<String, Object?> json) {
    return SyncLogEntry(
      id: json['id'] as String? ?? '',
      timestampMs: _toInt(json['timestampMs']) ?? 0,
      eventType: SyncLogEventType.fromStorageValue(
        json['eventType'] as String?,
      ),
      level: SyncLogLevel.fromStorageValue(json['level'] as String?),
      source: (json['source'] as String?) ?? 'flutter',
      subscriptionId: json['subscriptionId'] as String?,
      subscriptionName: json['subscriptionName'] as String?,
      message: (json['message'] as String?) ?? '',
      details: json['details'] as String?,
      durationMs: _toInt(json['durationMs']),
    );
  }

  final String id;
  final int timestampMs;
  final SyncLogEventType eventType;
  final SyncLogLevel level;
  final String source;
  final String? subscriptionId;
  final String? subscriptionName;
  final String message;
  final String? details;
  final int? durationMs;

  Map<String, Object?> toJson() {
    return <String, Object?>{
      'id': id,
      'timestampMs': timestampMs,
      'eventType': eventType.storageValue,
      'level': level.storageValue,
      'source': source,
      'subscriptionId': subscriptionId,
      'subscriptionName': subscriptionName,
      'message': message,
      'details': details,
      'durationMs': durationMs,
    };
  }

  static int? _toInt(Object? raw) {
    if (raw is int) return raw;
    if (raw is num) return raw.toInt();
    return null;
  }
}

class SyncStatusSnapshot {
  const SyncStatusSnapshot({
    required this.autoSyncEnabled,
    required this.intervalMinutes,
    required this.workManagerState,
    required this.trackedCount,
    required this.enabledCount,
    this.subscriptionId,
    this.subscriptionName,
    this.notifyOnAutoSync,
    this.lastWorkerStartAtMs,
    this.lastWorkerEndAtMs,
    this.lastWorkerResult,
    this.lastHttpSuccessAtMs,
    this.lastAttemptAtMs,
    this.lastSnapshotSavedAtMs,
    this.lastUiUpdatedAtMs,
    this.nextScheduleTimeMillis,
    this.nextScheduleIsEstimated = true,
    this.nextRetryAtMs,
    this.lastErrorMessage,
    this.lastErrorAtMs,
    this.lastBootRestoredAtMs,
    this.pendingCount = 0,
    this.batteryOptimizationIgnored,
    this.powerSaveMode,
    this.backgroundRestricted,
    this.exactAlarmActive,
    this.canScheduleExactAlarms,
  });

  final bool autoSyncEnabled;
  final int intervalMinutes;
  final String workManagerState;
  final int trackedCount;
  final int enabledCount;
  final String? subscriptionId;
  final String? subscriptionName;
  final bool? notifyOnAutoSync;
  final int? lastWorkerStartAtMs;
  final int? lastWorkerEndAtMs;
  final String? lastWorkerResult;
  final int? lastHttpSuccessAtMs;
  final int? lastAttemptAtMs;
  final int? lastSnapshotSavedAtMs;
  final int? lastUiUpdatedAtMs;
  final int? nextScheduleTimeMillis;
  final bool nextScheduleIsEstimated;
  final int? nextRetryAtMs;
  final String? lastErrorMessage;
  final int? lastErrorAtMs;
  final int? lastBootRestoredAtMs;
  final int pendingCount;
  final bool? batteryOptimizationIgnored;
  final bool? powerSaveMode;
  final bool? backgroundRestricted;
  final bool? exactAlarmActive;
  final bool? canScheduleExactAlarms;

  bool get hasBatteryOrBackgroundRisk =>
      batteryOptimizationIgnored == false ||
      backgroundRestricted == true ||
      powerSaveMode == true;
}
