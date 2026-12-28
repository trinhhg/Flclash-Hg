import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:fl_clash/plugins/battery.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../engine/traffic_calculator.dart';
import '../models/header_snapshot.dart';
import '../models/stats_global_settings.dart';
import '../models/stats_time_config.dart';
import '../models/sync_log_entry.dart';
import '../models/tracked_subscription.dart';
import '../models/traffic_report.dart';
import '../parser/subscription_header_parser.dart';
import '../plugins/stats_scheduler.dart';
import '../service/stats_auto_backup.dart';
import '../service/stats_poller.dart';
import '../storage/stats_database.dart';

final statsDatabaseProvider = Provider<StatsDatabase>((ref) {
  final db = StatsDatabase();
  ref.onDispose(() {
    unawaited(db.close());
  });
  return db;
});

final statsCalculatorProvider = Provider<TrafficCalculator>((ref) {
  return const TrafficCalculator();
});

final statsAutoBackupProvider = Provider<StatsAutoBackupService>((ref) {
  return StatsAutoBackupService();
});

final statsPollerProvider = Provider<SubscriptionStatsPoller>((ref) {
  return SubscriptionStatsPoller(
    database: ref.watch(statsDatabaseProvider),
    userAgentProvider: () => StatsGlobalSettings.defaultCleanUserAgent,
  );
});

class SubscriptionStatsState {
  const SubscriptionStatsState({
    this.isLoading = true,
    this.isSyncing = false,
    this.settings = const StatsGlobalSettings(),
    this.subscriptions = const <TrackedSubscription>[],
    this.selectedSubscriptionId,
    this.snapshotsBySubId = const <String, List<HeaderSnapshot>>{},
    this.reportsBySubId = const <String, TrafficReport>{},
    this.portfolioSummary,
    this.autoBackups = const <AutoBackupFileInfo>[],
    this.scheduleStatus = const <String, Object?>{},
    this.syncLogs = const <SyncLogEntry>[],
    this.lastUiRefreshedAtMs,
    this.batteryOptimizationIgnored,
    this.lastError,
  });

  final bool isLoading;
  final bool isSyncing;
  final StatsGlobalSettings settings;
  final List<TrackedSubscription> subscriptions;
  final String? selectedSubscriptionId;
  final Map<String, List<HeaderSnapshot>> snapshotsBySubId;
  final Map<String, TrafficReport> reportsBySubId;
  final PortfolioSummary? portfolioSummary;
  final List<AutoBackupFileInfo> autoBackups;
  final Map<String, Object?> scheduleStatus;
  final List<SyncLogEntry> syncLogs;
  final int? lastUiRefreshedAtMs;
  final bool? batteryOptimizationIgnored;
  final String? lastError;

  SyncStatusSnapshot get syncStatus {
    final enabledCount = subscriptions.where((s) => s.enabled).length;
    var minInterval = settings.defaultIntervalMinutes;
    for (final sub in subscriptions) {
      if (sub.enabled && sub.intervalMinutes < minInterval) {
        minInterval = sub.intervalMinutes;
      }
    }
    final clampedInterval = math.max(15, minInterval);
    final rawNext = _mapInt(scheduleStatus['nextScheduleTimeMillis']);
    final nextAlarmAtMs = _mapInt(scheduleStatus['nextAlarmAtMs']);
    final exactAlarmActive = scheduleStatus['exactAlarmActive'] as bool?;
    final canExactAlarms = scheduleStatus['canScheduleExactAlarms'] as bool?;
    final lastHttpFromWorker = _mapInt(scheduleStatus['lastHttpSuccessAtMs']);
    final lastAttemptFromWorker = _mapInt(scheduleStatus['lastAttemptAtMs']);
    final lastSavedFromWorker = _mapInt(
      scheduleStatus['lastSnapshotSavedAtMs'],
    );
    final lastHttpLocal = _latestHttpSuccessFromReports();
    final lastAttemptLocal = _latestAttemptFromSnapshots();
    final lastHttp = _maxNullable(lastHttpFromWorker, lastHttpLocal);
    final lastAttempt = _maxNullable(lastAttemptFromWorker, lastAttemptLocal);
    final lastSaved = _maxNullable(lastSavedFromWorker, lastHttpLocal);

    final bool useAlarmSchedule =
        settings.exactAlarmEnabled &&
        nextAlarmAtMs != null &&
        nextAlarmAtMs > 0 &&
        (rawNext == null || rawNext <= 0 || nextAlarmAtMs <= rawNext);
    final bool hasExactNext =
        useAlarmSchedule || (rawNext != null && rawNext > 0);
    final int? nextScheduleMs;
    final bool nextIsEstimated;
    final nowUtcMs = DateTime.now().toUtc().millisecondsSinceEpoch;
    if (useAlarmSchedule) {
      nextScheduleMs = nextAlarmAtMs;
      nextIsEstimated = exactAlarmActive != true;
    } else if (hasExactNext) {
      nextScheduleMs = rawNext;
      nextIsEstimated = false;
    } else if (settings.autoSyncEnabled && enabledCount > 0) {
      nextScheduleMs = settings.timeConfig.nextAlignedBoundaryUtcMs(
        nowUtcMs,
        clampedInterval,
      );
      nextIsEstimated = true;
    } else {
      nextScheduleMs = null;
      nextIsEstimated = true;
    }

    final workerErrAt = _mapInt(scheduleStatus['lastErrorAtMs']);
    final workerErrMsg = (scheduleStatus['lastErrorMessage'] as String?)
        ?.trim();
    final anyActiveReportError = subscriptions.any(
      (s) =>
          s.enabled && (reportsBySubId[s.id]?.health.hasRecentError ?? false),
    );
    final workerErrIsCurrent =
        workerErrMsg != null &&
        workerErrMsg.isNotEmpty &&
        (anyActiveReportError ||
            lastHttp == null ||
            (workerErrAt != null && workerErrAt >= lastHttp));
    final effectiveError = workerErrIsCurrent ? workerErrMsg : lastError;
    final effectiveErrorAt = workerErrIsCurrent ? workerErrAt : null;

    return SyncStatusSnapshot(
      autoSyncEnabled: settings.autoSyncEnabled,
      intervalMinutes: clampedInterval,
      workManagerState: (scheduleStatus['state'] as String?) ?? 'UNKNOWN',
      trackedCount: subscriptions.length,
      enabledCount: enabledCount,
      lastWorkerStartAtMs: _mapInt(scheduleStatus['lastWorkerStartAtMs']),
      lastWorkerEndAtMs: _mapInt(scheduleStatus['lastWorkerEndAtMs']),
      lastWorkerResult: scheduleStatus['lastWorkerResult'] as String?,
      lastHttpSuccessAtMs: lastHttp,
      lastAttemptAtMs: lastAttempt,
      lastSnapshotSavedAtMs: lastSaved,
      lastUiUpdatedAtMs: lastUiRefreshedAtMs,
      nextScheduleTimeMillis: nextScheduleMs,
      nextScheduleIsEstimated: nextIsEstimated,
      nextRetryAtMs: _mapInt(scheduleStatus['nextRetryAtMs']),
      lastErrorMessage: effectiveError,
      lastErrorAtMs: effectiveErrorAt,
      lastBootRestoredAtMs: _mapInt(scheduleStatus['lastBootRestoredAtMs']),
      pendingCount: _mapInt(scheduleStatus['pendingCount']) ?? 0,
      batteryOptimizationIgnored:
          batteryOptimizationIgnored ??
          (scheduleStatus['batteryOptimizationIgnored'] as bool?),
      powerSaveMode: scheduleStatus['powerSaveMode'] as bool?,
      backgroundRestricted: scheduleStatus['backgroundRestricted'] as bool?,
      exactAlarmActive: exactAlarmActive,
      canScheduleExactAlarms: canExactAlarms,
    );
  }

  SyncStatusSnapshot syncStatusFor(TrackedSubscription sub) {
    final enabledCount = subscriptions.where((s) => s.enabled).length;
    final clampedInterval = math.max(15, sub.intervalMinutes);
    final rawSubStates = scheduleStatus['subStates'];
    Map<String, Object?>? subState;
    if (rawSubStates is Map && rawSubStates[sub.id] is Map) {
      subState = Map<String, Object?>.from(rawSubStates[sub.id] as Map);
    }

    final subReport = reportsBySubId[sub.id];
    final subSnapshots = snapshotsBySubId[sub.id] ?? const <HeaderSnapshot>[];
    final lastHttp = _maxNullable(
      _mapInt(subState?['lastSuccessAtMs']),
      subReport?.health.lastSuccessAtMs,
    );

    int? latestSnapMs;
    HeaderSnapshot? latestSnap;
    int? latestValidSnapMs;
    int? latestBgSnapMs;
    String? latestSnapStatus;
    for (final s in subSnapshots) {
      if (latestSnapMs == null || s.recordedAtMs >= latestSnapMs) {
        latestSnapMs = s.recordedAtMs;
        latestSnap = s;
        latestSnapStatus = s.status.storageValue.toUpperCase();
      }
      if (s.isUsableForTraffic) {
        latestValidSnapMs = _maxNullable(latestValidSnapMs, s.recordedAtMs);
      }
      if (s.triggerSource == SnapshotTriggerSource.workmanager ||
          s.triggerSource == SnapshotTriggerSource.alarm) {
        latestBgSnapMs = _maxNullable(latestBgSnapMs, s.recordedAtMs);
      }
    }

    int? latestBgLogMs;
    for (final entry in syncLogs) {
      if (entry.subscriptionId == sub.id &&
          (entry.source == 'worker' || entry.source == 'alarm')) {
        latestBgLogMs = _maxNullable(latestBgLogMs, entry.timestampMs);
      }
    }

    final lastAttempt = _maxNullable(
      _mapInt(subState?['lastAttemptAtMs']),
      latestSnapMs,
    );
    final lastSaved = _maxNullable(
      _mapInt(subState?['lastSuccessAtMs']),
      latestValidSnapMs,
    );
    final lastWorkerStart = _maxNullable(
      _maxNullable(latestBgLogMs, latestBgSnapMs),
      _mapInt(subState?['lastAttemptAtMs']),
    );
    final stateStatus = (subState?['lastStatus'] as String?)
        ?.trim()
        .toUpperCase();
    final lastWorkerResult = (stateStatus != null && stateStatus.isNotEmpty)
        ? stateStatus
        : latestSnapStatus;

    final retryPending = subState?['retryPending'] == true;
    final nextRetryAt = retryPending
        ? _mapInt(subState?['nextRetryAtMs'])
        : null;
    final stateErr = (subState?['lastErrorMessage'] as String?)?.trim();
    final stateErrAt = _mapInt(subState?['lastErrorAtMs']);
    final stateErrActive =
        stateErr != null &&
        stateErr.isNotEmpty &&
        stateStatus != 'OK' &&
        stateStatus != 'PARTIAL_HEADER' &&
        (lastHttp == null || (stateErrAt != null && stateErrAt >= lastHttp)) &&
        (latestSnap == null ||
            !latestSnap.isSuccess ||
            (stateErrAt != null && stateErrAt > latestSnap.recordedAtMs));
    final reportHasRecentError = subReport?.health.hasRecentError ?? false;
    final String? effectiveError;
    final int? effectiveErrorAt;
    if (stateErrActive) {
      effectiveError = stateErr;
      effectiveErrorAt = stateErrAt;
    } else if (reportHasRecentError) {
      effectiveError =
          subReport?.health.lastErrorMessage ??
          subReport?.health.lastErrorStatus?.storageValue;
      effectiveErrorAt = subReport?.health.lastErrorAtMs;
    } else {
      effectiveError = null;
      effectiveErrorAt = null;
    }

    final nextAlarmAtMs = _mapInt(scheduleStatus['nextAlarmAtMs']);
    final rawNext = _mapInt(scheduleStatus['nextScheduleTimeMillis']);
    final exactAlarmActive = scheduleStatus['exactAlarmActive'] as bool?;
    final canExactAlarms = scheduleStatus['canScheduleExactAlarms'] as bool?;
    final isSubAutoActive = settings.autoSyncEnabled && sub.enabled;

    int? nextScheduleMs;
    bool nextIsEstimated = true;
    if (isSubAutoActive) {
      if (nextRetryAt != null && nextRetryAt > 0) {
        nextScheduleMs = nextRetryAt;
        nextIsEstimated = exactAlarmActive != true;
      } else {
        final nowUtcMs = DateTime.now().toUtc().millisecondsSinceEpoch;
        final alignedNext = sub
            .resolveTimeConfig(settings)
            .nextAlignedBoundaryUtcMs(nowUtcMs, clampedInterval);
        if (settings.exactAlarmEnabled &&
            exactAlarmActive == true &&
            nextAlarmAtMs != null &&
            nextAlarmAtMs > 0 &&
            (nextAlarmAtMs - alignedNext).abs() <=
                2 * StatsTimeConfig.msPerMinute) {
          nextScheduleMs = nextAlarmAtMs;
          nextIsEstimated = false;
        } else {
          nextScheduleMs = alignedNext;
          nextIsEstimated =
              !(settings.exactAlarmEnabled && exactAlarmActive == true);
        }
        if (nextScheduleMs <= 0 && rawNext != null && rawNext > 0) {
          nextScheduleMs = rawNext;
          nextIsEstimated = false;
        }
      }
    }

    return SyncStatusSnapshot(
      autoSyncEnabled: isSubAutoActive,
      intervalMinutes: clampedInterval,
      workManagerState: (scheduleStatus['state'] as String?) ?? 'UNKNOWN',
      trackedCount: subscriptions.length,
      enabledCount: enabledCount,
      subscriptionId: sub.id,
      subscriptionName: sub.name,
      notifyOnAutoSync: sub.notifyOnAutoSync,
      lastWorkerStartAtMs: lastWorkerStart,
      lastWorkerEndAtMs: lastWorkerStart,
      lastWorkerResult: lastWorkerResult,
      lastHttpSuccessAtMs: lastHttp,
      lastAttemptAtMs: lastAttempt,
      lastSnapshotSavedAtMs: lastSaved,
      lastUiUpdatedAtMs: lastUiRefreshedAtMs,
      nextScheduleTimeMillis: nextScheduleMs,
      nextScheduleIsEstimated: nextIsEstimated,
      nextRetryAtMs: nextRetryAt,
      lastErrorMessage: effectiveError,
      lastErrorAtMs: effectiveErrorAt,
      lastBootRestoredAtMs: _mapInt(scheduleStatus['lastBootRestoredAtMs']),
      pendingCount: _mapInt(scheduleStatus['pendingCount']) ?? 0,
      batteryOptimizationIgnored:
          batteryOptimizationIgnored ??
          (scheduleStatus['batteryOptimizationIgnored'] as bool?),
      powerSaveMode: scheduleStatus['powerSaveMode'] as bool?,
      backgroundRestricted: scheduleStatus['backgroundRestricted'] as bool?,
      exactAlarmActive: exactAlarmActive,
      canScheduleExactAlarms: canExactAlarms,
    );
  }

  SyncStatusSnapshot get selectedSyncStatus {
    final selected = selectedSubscription;
    if (selected == null) {
      return syncStatus;
    }
    return syncStatusFor(selected);
  }

  List<SyncLogEntry> syncLogsFor(String? subscriptionId) {
    if (subscriptionId == null) {
      return syncLogs;
    }
    return syncLogs
        .where((entry) => entry.subscriptionId == subscriptionId)
        .toList(growable: false);
  }

  int? _latestHttpSuccessFromReports() {
    int? maxMs;
    for (final report in reportsBySubId.values) {
      final ts = report.health.lastSuccessAtMs;
      maxMs = _maxNullable(maxMs, ts);
    }
    return maxMs;
  }

  int? _latestAttemptFromSnapshots() {
    int? maxMs;
    for (final list in snapshotsBySubId.values) {
      for (final s in list) {
        maxMs = _maxNullable(maxMs, s.recordedAtMs);
      }
    }
    return maxMs;
  }

  static int? _maxNullable(int? a, int? b) {
    if (a != null && b != null) return a > b ? a : b;
    return a ?? b;
  }

  static int? _mapInt(Object? raw) {
    if (raw is int) return raw;
    if (raw is num) return raw.toInt();
    return null;
  }

  TrackedSubscription? get selectedSubscription {
    if (subscriptions.isEmpty) {
      return null;
    }
    for (final sub in subscriptions) {
      if (sub.id == selectedSubscriptionId) {
        return sub;
      }
    }
    return subscriptions.first;
  }

  TrafficReport? get selectedReport {
    final selected = selectedSubscription;
    if (selected == null) {
      return null;
    }
    return reportsBySubId[selected.id];
  }

  List<HeaderSnapshot> get selectedSnapshots {
    final selected = selectedSubscription;
    if (selected == null) {
      return const <HeaderSnapshot>[];
    }
    return snapshotsBySubId[selected.id] ?? const <HeaderSnapshot>[];
  }

  SubscriptionStatsState copyWith({
    bool? isLoading,
    bool? isSyncing,
    StatsGlobalSettings? settings,
    List<TrackedSubscription>? subscriptions,
    String? selectedSubscriptionId,
    bool clearSelected = false,
    Map<String, List<HeaderSnapshot>>? snapshotsBySubId,
    Map<String, TrafficReport>? reportsBySubId,
    PortfolioSummary? portfolioSummary,
    List<AutoBackupFileInfo>? autoBackups,
    Map<String, Object?>? scheduleStatus,
    List<SyncLogEntry>? syncLogs,
    int? lastUiRefreshedAtMs,
    bool? batteryOptimizationIgnored,
    String? lastError,
    bool clearError = false,
  }) {
    return SubscriptionStatsState(
      isLoading: isLoading ?? this.isLoading,
      isSyncing: isSyncing ?? this.isSyncing,
      settings: settings ?? this.settings,
      subscriptions: subscriptions ?? this.subscriptions,
      selectedSubscriptionId: clearSelected
          ? null
          : (selectedSubscriptionId ?? this.selectedSubscriptionId),
      snapshotsBySubId: snapshotsBySubId ?? this.snapshotsBySubId,
      reportsBySubId: reportsBySubId ?? this.reportsBySubId,
      portfolioSummary: portfolioSummary ?? this.portfolioSummary,
      autoBackups: autoBackups ?? this.autoBackups,
      scheduleStatus: scheduleStatus ?? this.scheduleStatus,
      syncLogs: syncLogs ?? this.syncLogs,
      lastUiRefreshedAtMs: lastUiRefreshedAtMs ?? this.lastUiRefreshedAtMs,
      batteryOptimizationIgnored:
          batteryOptimizationIgnored ?? this.batteryOptimizationIgnored,
      lastError: clearError ? null : (lastError ?? this.lastError),
    );
  }
}

class SubscriptionStatsController extends Notifier<SubscriptionStatsState> {
  StreamSubscription<String>? _snapshotEventSub;
  StreamSubscription<bool>? _batterySub;
  Future<void>? _draining;
  bool _initialized = false;
  bool _disposed = false;

  @override
  SubscriptionStatsState build() {
    _disposed = false;
    ref.onDispose(() {
      _disposed = true;
      unawaited(_snapshotEventSub?.cancel());
      unawaited(_batterySub?.cancel());
      _snapshotEventSub = null;
      _batterySub = null;
    });
    _attachStreams();
    unawaited(initialize());
    return const SubscriptionStatsState();
  }

  StatsDatabase get _db => ref.read(statsDatabaseProvider);

  TrafficCalculator get _calculator => ref.read(statsCalculatorProvider);

  SubscriptionStatsPoller get _poller => ref.read(statsPollerProvider);

  StatsAutoBackupService get _autoBackup => ref.read(statsAutoBackupProvider);

  void _attachStreams() {
    if (_snapshotEventSub == null && subscriptionStatsScheduler != null) {
      _snapshotEventSub = subscriptionStatsScheduler!.onSnapshotUpdated.listen(
        (_) => unawaited(reload()),
      );
    }
    if (_batterySub == null && batteryOptimization != null) {
      _batterySub = batteryOptimization!.onChanged.listen((ignored) {
        if (_disposed) {
          return;
        }
        state = state.copyWith(batteryOptimizationIgnored: ignored);
      });
    }
  }

  Future<void> _recordFlutterLog({
    required SyncLogEventType eventType,
    required SyncLogLevel level,
    required String message,
    String? details,
    String? subscriptionId,
    String? subscriptionName,
  }) {
    final nowMs = DateTime.now().toUtc().millisecondsSinceEpoch;
    return _db.insertSyncLog(
      SyncLogEntry(
        id: 'app:$nowMs:${eventType.storageValue}:${subscriptionId ?? ''}',
        timestampMs: nowMs,
        eventType: eventType,
        level: level,
        source: 'flutter',
        subscriptionId: subscriptionId,
        subscriptionName: subscriptionName,
        message: message,
        details: details,
      ),
    );
  }

  Future<void> initialize() async {
    if (_initialized) {
      return;
    }
    _initialized = true;
    await _recordFlutterLog(
      eventType: SyncLogEventType.schedulerInit,
      level: SyncLogLevel.success,
      message: 'Khởi tạo bộ lập lịch và tải trạng thái thống kê',
    );
    await reload();
    if (_disposed) {
      return;
    }
    try {
      final nowMs = DateTime.now().toUtc().millisecondsSinceEpoch;
      final lastPrune = await _db.getLastPruneAtMs();
      if (lastPrune == null || nowMs - lastPrune >= StatsTimeConfig.msPerDay) {
        await _db.pruneOldSnapshots(nowMs: nowMs);
        await _db.setLastPruneAtMs(nowMs);
      }
      await _db.pruneSyncLogs(
        nowMs: nowMs,
        retentionHours: state.settings.syncLogRetentionHours,
      );
      await _maybeRunDailyAutoBackup(nowMs: nowMs);
    } catch (_) {}
    if (_disposed) {
      return;
    }
    await _syncScheduler(reason: 'app_init');
    await reload();
    if (_disposed) {
      return;
    }
    if (state.settings.autoSyncEnabled &&
        state.subscriptions.any((sub) => sub.enabled)) {
      unawaited(_catchUpDueSubscriptions());
    }
  }

  Future<void> onAppResumed() async {
    if (_disposed) {
      return;
    }
    await reload();
    if (_disposed) {
      return;
    }
    try {
      await _maybeRunDailyAutoBackup(
        nowMs: DateTime.now().toUtc().millisecondsSinceEpoch,
      );
    } catch (_) {}
    if (state.settings.autoSyncEnabled &&
        state.subscriptions.any((sub) => sub.enabled)) {
      unawaited(_catchUpDueSubscriptions());
    }
  }

  Future<void> _maybeRunDailyAutoBackup({required int nowMs}) async {
    final settings = await _db.getGlobalSettings();
    if (!settings.autoBackupEnabled) {
      return;
    }
    final subs = await _db.getAllSubscriptions();
    if (subs.isEmpty) {
      return;
    }
    final todayKey = settings.timeConfig.dayKeyFor(nowMs);
    final lastDay = await _db.getLastAutoBackupDayKey();
    if (lastDay == todayKey) {
      return;
    }
    final jsonString = await exportBackupJson();
    final info = await _autoBackup.writeDailyBackup(
      jsonString,
      dayKey: todayKey,
      keepCount: settings.autoBackupKeepCount,
    );
    await _db.setLastAutoBackupDayKey(todayKey);
    await _recordFlutterLog(
      eventType: SyncLogEventType.autoBackupSaved,
      level: SyncLogLevel.success,
      message: 'Đã tự động sao lưu dữ liệu ngày $todayKey (${info.name})',
    );
  }

  Future<void> _drainPendingSnapshots() async {
    final ongoing = _draining;
    if (ongoing != null) {
      return ongoing;
    }
    final task = _drainPendingSnapshotsInternal();
    _draining = task;
    try {
      await task;
    } finally {
      if (identical(_draining, task)) {
        _draining = null;
      }
    }
  }

  Future<void> _drainPendingSnapshotsInternal() async {
    final scheduler = subscriptionStatsScheduler;
    if (scheduler == null) {
      return;
    }
    final rawRecords = await scheduler.takePendingSnapshots();
    if (rawRecords.isEmpty) {
      return;
    }
    final settings = await _db.getGlobalSettings();
    final subscriptions = await _db.getAllSubscriptions();
    final subsById = <String, TrackedSubscription>{
      for (final sub in subscriptions) sub.id: sub,
    };

    final parsed = <HeaderSnapshot>[];
    for (final raw in rawRecords) {
      final subId = raw['subscriptionId'];
      if (subId is! String || subId.trim().isEmpty) {
        continue;
      }
      final requestedAtMs = _asInt(raw['requestedAtMs']);
      final recordedAtMs = _asInt(raw['recordedAtMs']);
      if (requestedAtMs == null || recordedAtMs == null) {
        continue;
      }
      final timeConfig =
          subsById[subId]?.resolveTimeConfig(settings) ?? settings.timeConfig;
      final rawDayKey = raw['statDayKey'] as String?;
      final rawHourSlot = _asInt(raw['statHourSlot']);
      final dayKey = (rawDayKey != null && rawDayKey.isNotEmpty)
          ? rawDayKey
          : timeConfig.dayKeyFor(recordedAtMs);
      final hourSlot =
          (rawHourSlot != null && rawHourSlot >= 0 && rawHourSlot <= 23)
          ? rawHourSlot
          : timeConfig.hourSlotFor(recordedAtMs);

      parsed.add(
        HeaderSnapshot(
          subscriptionId: subId,
          requestedAtMs: requestedAtMs,
          recordedAtMs: recordedAtMs,
          statDayKey: dayKey,
          statHourSlot: hourSlot,
          triggerSource: SnapshotTriggerSource.fromStorageValue(
            raw['triggerSource'] as String?,
          ),
          status: SnapshotStatus.fromStorageValue(raw['status'] as String?),
          httpStatus: _asInt(raw['httpStatus']),
          rawHeader: raw['rawHeader'] as String?,
          uploadBytes: _asInt(raw['uploadBytes']),
          downloadBytes: _asInt(raw['downloadBytes']),
          totalBytes: _asInt(raw['totalBytes']),
          expireEpochSec: _asInt(raw['expireEpochSec']),
          errorMessage: raw['errorMessage'] as String?,
        ),
      );
    }

    var inserted = 0;
    try {
      if (parsed.isNotEmpty) {
        inserted = await _db.insertPendingSnapshots(parsed);
      }
      await scheduler.ackPendingSnapshots();
      await _recordFlutterLog(
        eventType: SyncLogEventType.pendingDrained,
        level: SyncLogLevel.success,
        message:
            'Đã nạp $inserted/${parsed.length} pending snapshot từ nền vào lịch sử',
      );
    } catch (e) {
      await _recordFlutterLog(
        eventType: SyncLogEventType.storageError,
        level: SyncLogLevel.error,
        message: 'Lỗi xử lý pending snapshot vào SQLite',
        details: SubscriptionHeaderParser.sanitizeErrorMessage(e.toString()),
      );
    }
  }

  Future<void> _drainNativeSyncLogs() async {
    final scheduler = subscriptionStatsScheduler;
    if (scheduler == null) {
      return;
    }
    try {
      final rawLogs = await scheduler.takeSyncLogs();
      if (rawLogs.isEmpty) {
        return;
      }
      final entries = rawLogs
          .map(SyncLogEntry.fromChannelMap)
          .where((e) => e.message.isNotEmpty)
          .toList(growable: false);
      if (entries.isNotEmpty) {
        await _db.insertSyncLogsBatch(entries);
      }
      await scheduler.ackSyncLogs();
    } catch (_) {}
  }

  int? _asInt(Object? value) {
    if (value is int) {
      return value;
    }
    if (value is num) {
      return value.toInt();
    }
    return null;
  }

  Future<void> _catchUpDueSubscriptions() async {
    try {
      final scheduler = subscriptionStatsScheduler;
      if (scheduler != null) {
        await scheduler.triggerImmediateSync(force: false);
        return;
      }
      final results = await _poller.pollAllEnabled(
        triggerSource: SnapshotTriggerSource.foreground,
        force: false,
      );
      if (results.isNotEmpty && !_disposed) {
        await reload();
      }
    } catch (_) {}
  }

  Future<void> reload() async {
    try {
      await _drainPendingSnapshots();
      await _drainNativeSyncLogs();
      final settings = await _db.getGlobalSettings();
      await _db.pruneSyncLogs(retentionHours: settings.syncLogRetentionHours);
      final subscriptions = await _db.getAllSubscriptions();
      final snapshotsBySubId = <String, List<HeaderSnapshot>>{};
      final reportsBySubId = <String, TrafficReport>{};
      final nowMs = DateTime.now().toUtc().millisecondsSinceEpoch;

      for (final sub in subscriptions) {
        final snapshots = await _db.getSnapshots(sub.id);
        snapshotsBySubId[sub.id] = snapshots;
        reportsBySubId[sub.id] = _calculator.buildReport(
          subscriptionId: sub.id,
          snapshots: snapshots,
          timeConfig: sub.resolveTimeConfig(settings),
          unitSystem: settings.unitSystem,
          rolloverGraceMinutes: 15,
          nowUtcMs: nowMs,
        );
      }

      final portfolioSummary = _calculator.buildPortfolioSummary(
        subscriptions: subscriptions,
        reportsBySubId: reportsBySubId,
        settings: settings,
        nowUtcMs: nowMs,
      );
      final autoBackups = await _autoBackup.listBackups().catchError(
        (_) => const <AutoBackupFileInfo>[],
      );
      final syncLogs = await _db.getSyncLogs();
      final scheduleStatus =
          await subscriptionStatsScheduler?.getScheduleStatus() ??
          const <String, Object?>{};

      if (_disposed) {
        return;
      }

      String? selectedId = state.selectedSubscriptionId;
      if (selectedId == null ||
          !subscriptions.any((sub) => sub.id == selectedId)) {
        selectedId = subscriptions.isEmpty ? null : subscriptions.first.id;
      }

      state = state.copyWith(
        isLoading: false,
        settings: settings,
        subscriptions: subscriptions,
        selectedSubscriptionId: selectedId,
        clearSelected: selectedId == null,
        snapshotsBySubId: snapshotsBySubId,
        reportsBySubId: reportsBySubId,
        portfolioSummary: portfolioSummary,
        autoBackups: autoBackups,
        scheduleStatus: scheduleStatus,
        syncLogs: syncLogs,
        lastUiRefreshedAtMs: nowMs,
        clearError: true,
      );
    } catch (e) {
      await _recordFlutterLog(
        eventType: SyncLogEventType.storageError,
        level: SyncLogLevel.error,
        message: 'Lỗi tải dữ liệu thống kê',
        details: SubscriptionHeaderParser.sanitizeErrorMessage(e.toString()),
      );
      if (_disposed) {
        return;
      }
      state = state.copyWith(
        isLoading: false,
        lastError: SubscriptionHeaderParser.sanitizeErrorMessage(e.toString()),
      );
    }
  }

  void selectSubscription(String id) {
    if (state.selectedSubscriptionId == id) {
      return;
    }
    state = state.copyWith(selectedSubscriptionId: id);
  }

  Future<TrackedSubscription> addStandaloneSubscription({
    required String name,
    required String url,
    String? userAgent,
    bool useLocalProxy = false,
    bool enabled = true,
    bool notifyOnAutoSync = true,
    int? intervalMinutes,
    int? tzOffsetMinutesOverride,
    int? dayStartMinuteOverride,
    String? providerName,
    double? costAmount,
    String? costCurrency,
    int? billingCycleMonths,
    int? monthlyResetDay,
    String? notes,
    bool telegramEnabled = true,
    bool smartAlertsEnabled = true,
    List<int>? quotaAlertThresholdsOverride,
    double? spikeAlertGbPerHourOverride,
    bool syncImmediately = true,
  }) async {
    final nowMs = DateTime.now().toUtc().millisecondsSinceEpoch;
    final trimmedUrl = url.trim();
    final existing = await _db.findSubscriptionByNormalizedUrl(trimmedUrl);
    final autoResolveName = name.trim().isEmpty;
    final cleanName = !autoResolveName
        ? name.trim()
        : (SubscriptionHeaderParser.extractNameFromUrlFragment(trimmedUrl) ??
              Uri.tryParse(trimmedUrl)?.host ??
              'Subscription');
    final sub = existing != null
        ? existing.copyWith(
            name: cleanName,
            url: trimmedUrl,
            userAgent: userAgent?.trim().isEmpty == true
                ? null
                : (userAgent?.trim() ?? existing.userAgent),
            clearUserAgent: userAgent != null && userAgent.trim().isEmpty,
            useLocalProxy: useLocalProxy,
            enabled: enabled,
            notifyOnAutoSync: notifyOnAutoSync,
            intervalMinutes: math.max(
              15,
              intervalMinutes ?? existing.intervalMinutes,
            ),
            tzOffsetMinutesOverride:
                tzOffsetMinutesOverride ?? existing.tzOffsetMinutesOverride,
            dayStartMinuteOverride:
                dayStartMinuteOverride ?? existing.dayStartMinuteOverride,
            providerName: providerName ?? existing.providerName,
            costAmount: costAmount ?? existing.costAmount,
            costCurrency: costCurrency ?? existing.costCurrency,
            billingCycleMonths:
                billingCycleMonths ?? existing.billingCycleMonths,
            monthlyResetDay: monthlyResetDay ?? existing.monthlyResetDay,
            notes: notes ?? existing.notes,
            telegramEnabled: telegramEnabled,
            smartAlertsEnabled: smartAlertsEnabled,
            quotaAlertThresholdsOverride:
                quotaAlertThresholdsOverride ??
                existing.quotaAlertThresholdsOverride,
            spikeAlertGbPerHourOverride:
                spikeAlertGbPerHourOverride ??
                existing.spikeAlertGbPerHourOverride,
            updatedAtMs: nowMs,
          )
        : TrackedSubscription(
            id: 'url:${DateTime.now().microsecondsSinceEpoch}',
            source: TrackedSubscriptionSource.standaloneUrl,
            name: cleanName,
            url: trimmedUrl,
            userAgent: userAgent?.trim().isEmpty == true
                ? null
                : userAgent?.trim(),
            useLocalProxy: useLocalProxy,
            enabled: enabled,
            notifyOnAutoSync: notifyOnAutoSync,
            intervalMinutes: math.max(
              15,
              intervalMinutes ?? state.settings.defaultIntervalMinutes,
            ),
            tzOffsetMinutesOverride: tzOffsetMinutesOverride,
            dayStartMinuteOverride: dayStartMinuteOverride,
            retentionDays: state.settings.defaultRetentionDays,
            createdAtMs: nowMs,
            updatedAtMs: nowMs,
            providerName: providerName?.trim().isEmpty == true
                ? null
                : providerName?.trim(),
            costAmount: costAmount,
            costCurrency: costCurrency?.trim().isEmpty == true
                ? null
                : costCurrency?.trim(),
            billingCycleMonths: billingCycleMonths,
            monthlyResetDay: monthlyResetDay,
            notes: notes?.trim().isEmpty == true ? null : notes?.trim(),
            telegramEnabled: telegramEnabled,
            smartAlertsEnabled: smartAlertsEnabled,
            quotaAlertThresholdsOverride: quotaAlertThresholdsOverride,
            spikeAlertGbPerHourOverride: spikeAlertGbPerHourOverride,
          );
    await _db.upsertSubscription(sub);
    if (_disposed) {
      return sub;
    }
    state = state.copyWith(selectedSubscriptionId: sub.id);
    await reload();
    await _syncScheduler(reason: 'sub_added');
    if (syncImmediately) {
      await syncNow(subscriptionId: sub.id, autoResolveName: autoResolveName);
      final refreshed = await _db.getSubscription(sub.id);
      if (refreshed != null && refreshed.name != sub.name) {
        await _syncScheduler(reason: 'sub_renamed');
        await reload();
        return refreshed;
      }
      if (refreshed != null) {
        return refreshed;
      }
    }
    return sub;
  }

  Future<({int addedCount, int skippedCount})> addSubscriptionsBatch(
    List<({String name, String url})> entries,
  ) async {
    if (entries.isEmpty) {
      return (addedCount: 0, skippedCount: 0);
    }
    final existingSubs = await _db.getAllSubscriptions();
    final existingUrls = <String>{
      for (final sub in existingSubs)
        if (normalizeSubscriptionUrl(sub.url).isNotEmpty)
          normalizeSubscriptionUrl(sub.url),
    };
    final nowMs = DateTime.now().toUtc().millisecondsSinceEpoch;
    final newlyCreated = <({TrackedSubscription sub, bool autoResolve})>[];
    var skipped = 0;

    for (var i = 0; i < entries.length; i++) {
      final entry = entries[i];
      final rawUrl = entry.url.trim();
      final uri = Uri.tryParse(rawUrl);
      if (rawUrl.isEmpty ||
          uri == null ||
          !(uri.isScheme('http') || uri.isScheme('https')) ||
          uri.host.isEmpty) {
        skipped++;
        continue;
      }
      final norm = normalizeSubscriptionUrl(rawUrl);
      if (norm.isNotEmpty && !existingUrls.add(norm)) {
        skipped++;
        continue;
      }
      final autoName = entry.name.trim().isEmpty;
      final cleanName = !autoName
          ? entry.name.trim()
          : (SubscriptionHeaderParser.extractNameFromUrlFragment(rawUrl) ??
                uri.host);
      final sub = TrackedSubscription(
        id: 'url:${DateTime.now().microsecondsSinceEpoch}_$i',
        source: TrackedSubscriptionSource.standaloneUrl,
        name: cleanName,
        url: rawUrl,
        enabled: true,
        notifyOnAutoSync: true,
        intervalMinutes: math.max(15, state.settings.defaultIntervalMinutes),
        retentionDays: state.settings.defaultRetentionDays,
        createdAtMs: nowMs + i,
        updatedAtMs: nowMs + i,
      );
      await _db.upsertSubscription(sub);
      newlyCreated.add((sub: sub, autoResolve: autoName));
    }

    if (newlyCreated.isNotEmpty && !_disposed) {
      state = state.copyWith(selectedSubscriptionId: newlyCreated.first.sub.id);
      await reload();
      await _syncScheduler(reason: 'batch_added');
      var renamedAny = false;
      for (final item in newlyCreated) {
        await syncNow(
          subscriptionId: item.sub.id,
          autoResolveName: item.autoResolve,
        );
        if (item.autoResolve) {
          final updated = await _db.getSubscription(item.sub.id);
          if (updated != null && updated.name != item.sub.name) {
            renamedAny = true;
          }
        }
      }
      if (renamedAny) {
        await _syncScheduler(reason: 'batch_renamed');
        await reload();
      }
    }
    return (addedCount: newlyCreated.length, skippedCount: skipped);
  }

  Future<void> updateSubscription(TrackedSubscription updated) async {
    final previous = await _db.getSubscription(updated.id);
    final stamped = updated.copyWith(
      updatedAtMs: DateTime.now().toUtc().millisecondsSinceEpoch,
    );
    await _db.upsertSubscription(stamped);
    final settings = await _db.getGlobalSettings();
    if (previous == null ||
        previous.tzOffsetMinutesOverride != stamped.tzOffsetMinutesOverride ||
        previous.dayStartMinuteOverride != stamped.dayStartMinuteOverride) {
      await _db.recomputeStatKeys(
        stamped.id,
        stamped.resolveTimeConfig(settings),
      );
    }
    await _syncScheduler(reason: 'subscription_updated');
    await reload();
  }

  Future<void> updateAllSubscriptions(
    TrackedSubscription Function(TrackedSubscription sub) transform, {
    bool recomputeStatKeys = false,
    String reason = 'subscriptions_batch_updated',
  }) async {
    final currentSubs = await _db.getAllSubscriptions();
    if (currentSubs.isEmpty) {
      return;
    }
    final nowMs = DateTime.now().toUtc().millisecondsSinceEpoch;
    final settings = await _db.getGlobalSettings();
    for (final sub in currentSubs) {
      final updated = transform(sub).copyWith(updatedAtMs: nowMs);
      await _db.upsertSubscription(updated);
      if (recomputeStatKeys) {
        await _db.recomputeStatKeys(
          updated.id,
          updated.resolveTimeConfig(settings),
        );
      }
    }
    await _syncScheduler(reason: reason);
    await reload();
  }

  Future<void> deleteSubscription(String id) async {
    await _db.deleteSubscription(id);
    await _syncScheduler(reason: 'subscription_deleted');
    await reload();
  }

  Future<void> updateGlobalSettings(StatsGlobalSettings nextSettings) async {
    final previous = state.settings;
    await _db.saveGlobalSettings(nextSettings);
    if (previous.autoSyncEnabled != nextSettings.autoSyncEnabled) {
      await _recordFlutterLog(
        eventType: SyncLogEventType.autoSyncToggled,
        level: nextSettings.autoSyncEnabled
            ? SyncLogLevel.success
            : SyncLogLevel.warning,
        message: nextSettings.autoSyncEnabled
            ? 'Người dùng đã bật tự động đồng bộ nền'
            : 'Người dùng đã tắt tự động đồng bộ nền',
      );
    }
    if (previous.tzOffsetMinutes != nextSettings.tzOffsetMinutes ||
        previous.dayStartMinute != nextSettings.dayStartMinute) {
      await _db.recomputeAllStatKeys(nextSettings);
    }
    if (previous.syncLogRetentionHours != nextSettings.syncLogRetentionHours) {
      await _db.pruneSyncLogs(
        retentionHours: nextSettings.syncLogRetentionHours,
      );
    }
    final reason = previous.autoSyncEnabled != nextSettings.autoSyncEnabled
        ? 'auto_sync_toggled'
        : previous.defaultIntervalMinutes != nextSettings.defaultIntervalMinutes
        ? 'interval_changed'
        : 'settings_updated';
    await _syncScheduler(overrideSettings: nextSettings, reason: reason);
    await reload();
  }

  Future<void> clearSyncLogs({String? subscriptionId}) async {
    if (subscriptionId != null) {
      await _drainNativeSyncLogs();
    }
    await _db.clearSyncLogs(subscriptionId: subscriptionId);
    if (subscriptionId == null) {
      await subscriptionStatsScheduler?.clearSyncLogs();
    }
    await reload();
  }

  String formatSyncLogsForCopy({
    String? subscriptionId,
    SyncLogLevel? levelFilter,
  }) {
    final filteredBySub = subscriptionId == null
        ? state.syncLogs
        : state.syncLogsFor(subscriptionId);
    final filtered = levelFilter == null
        ? filteredBySub
        : filteredBySub.where((e) => e.level == levelFilter).toList();
    final buffer = StringBuffer();
    TrackedSubscription? targetSub;
    if (subscriptionId != null) {
      for (final s in state.subscriptions) {
        if (s.id == subscriptionId) {
          targetSub = s;
          break;
        }
      }
    }
    final status = targetSub != null
        ? state.syncStatusFor(targetSub)
        : state.syncStatus;
    final scopeHeader = targetSub != null ? 'Sub=${targetSub.name} | ' : '';
    buffer.writeln(
      '${scopeHeader}WorkManager=${status.workManagerState} | AutoSync=${status.autoSyncEnabled} '
      '| Interval=${status.intervalMinutes}m',
    );
    buffer.writeln('--- Sync Logs (${filtered.length}) ---');
    for (final entry in filtered) {
      final dt = DateTime.fromMillisecondsSinceEpoch(
        entry.timestampMs +
            state.settings.tzOffsetMinutes * StatsTimeConfig.msPerMinute,
        isUtc: true,
      );
      final ts =
          '${dt.year}-${dt.month.toString().padLeft(2, '0')}-${dt.day.toString().padLeft(2, '0')} '
          '${dt.hour.toString().padLeft(2, '0')}:${dt.minute.toString().padLeft(2, '0')}:${dt.second.toString().padLeft(2, '0')}';
      final subPart = entry.subscriptionName != null
          ? ' [${entry.subscriptionName}]'
          : '';
      final durPart = entry.durationMs != null
          ? ' (${entry.durationMs}ms)'
          : '';
      final detailsPart =
          (entry.details != null && entry.details!.trim().isNotEmpty)
          ? ' | ${entry.details}'
          : '';
      buffer.writeln(
        '$ts [${entry.level.storageValue.toUpperCase()}] [${entry.eventType.storageValue}]$subPart '
        '${entry.message}$durPart$detailsPart',
      );
    }
    return buffer.toString();
  }

  String buildQuickReportText() {
    final summary =
        state.portfolioSummary ??
        _calculator.buildPortfolioSummary(
          subscriptions: state.subscriptions,
          reportsBySubId: state.reportsBySubId,
          settings: state.settings,
        );
    return _calculator.formatQuickPortfolioReport(
      summary: summary,
      settings: state.settings,
    );
  }

  Future<HeaderSnapshot?> syncNow({
    String? subscriptionId,
    bool autoResolveName = false,
  }) async {
    if (_disposed) {
      return null;
    }
    state = state.copyWith(isSyncing: true, clearError: true);
    HeaderSnapshot? latest;
    try {
      if (subscriptionId != null) {
        final target = await _db.getSubscription(subscriptionId);
        if (target != null) {
          latest = await _poller.pollSubscription(
            target,
            triggerSource: SnapshotTriggerSource.manual,
            force: true,
            autoResolveName: autoResolveName,
          );
        }
      } else {
        final results = await _poller.pollAllEnabled(
          triggerSource: SnapshotTriggerSource.manual,
          force: true,
        );
        if (results.isNotEmpty) {
          latest = results.last;
        }
      }
    } catch (e) {
      if (!_disposed) {
        state = state.copyWith(
          lastError: SubscriptionHeaderParser.sanitizeErrorMessage(
            e.toString(),
          ),
        );
      }
    } finally {
      if (!_disposed) {
        state = state.copyWith(isSyncing: false);
      }
    }
    await _syncScheduler(reason: 'manual_sync');
    await reload();
    return latest;
  }

  Future<void> recordFromProfileUpdate({
    required int profileId,
    required String url,
    required String? rawHeader,
    int? httpStatus,
  }) async {
    final recorded = await _poller.recordFromProfileUpdate(
      profileId: profileId,
      url: url,
      rawHeader: rawHeader,
      httpStatus: httpStatus,
    );
    if (recorded != null && !_disposed) {
      await reload();
    }
  }

  Future<String> exportBackupJson() async {
    final payload = await _db.exportToJson();
    return jsonEncode(payload);
  }

  Future<int> importBackupJson(String jsonString) async {
    final decoded = jsonDecode(jsonString);
    if (decoded is! Map) {
      throw const FormatException('Invalid backup JSON');
    }
    final count = await _db.importFromJson(Map<String, Object?>.from(decoded));
    await _syncScheduler(reason: 'backup_imported');
    await reload();
    return count;
  }

  Future<AutoBackupFileInfo> runAutoBackupNow() async {
    final nowMs = DateTime.now().toUtc().millisecondsSinceEpoch;
    final settings = await _db.getGlobalSettings();
    final todayKey = settings.timeConfig.dayKeyFor(nowMs);
    final jsonString = await exportBackupJson();
    final info = await _autoBackup.writeDailyBackup(
      jsonString,
      dayKey: todayKey,
      keepCount: settings.autoBackupKeepCount,
    );
    await _db.setLastAutoBackupDayKey(todayKey);
    await _recordFlutterLog(
      eventType: SyncLogEventType.autoBackupSaved,
      level: SyncLogLevel.success,
      message: 'Đã lưu bản sao lưu thủ công (${info.name})',
    );
    await reload();
    return info;
  }

  Future<int> importAutoBackupFile(String path) async {
    final raw = await _autoBackup.readBackup(path);
    return importBackupJson(raw.trim());
  }

  Future<bool> deleteAutoBackupFile(String path) async {
    final deleted = await _autoBackup.deleteBackup(path);
    if (deleted && !_disposed) {
      await reload();
    }
    return deleted;
  }

  Future<int> clearAllAutoBackups() async {
    final count = await _autoBackup.deleteAllBackups();
    if (count > 0 && !_disposed) {
      await reload();
    }
    return count;
  }

  Future<void> requestIgnoreBatteryOptimizations() async {
    await batteryOptimization?.requestIgnore();
  }

  Future<bool> requestNotificationPermission() async {
    return await subscriptionStatsScheduler?.requestNotificationPermission() ??
        false;
  }

  Future<bool> requestExactAlarmPermission() async {
    return await subscriptionStatsScheduler?.requestExactAlarmPermission() ??
        false;
  }

  Future<Map<String, Object?>> sendTestNotification() async {
    final result = await subscriptionStatsScheduler?.sendTestNotification();
    if (!_disposed) {
      await reload();
    }
    return result ??
        const <String, Object?>{'sent': false, 'status': 'skipped'};
  }

  Future<Map<String, Object?>> sendTestTelegram({
    required String botToken,
    required String chatId,
    String apiBaseUrl = '',
  }) async {
    try {
      final result = await subscriptionStatsScheduler?.sendTestTelegram(
        botToken: botToken,
        chatId: chatId,
        apiBaseUrl: apiBaseUrl,
      );
      if (!_disposed) {
        await reload();
      }
      return result ?? const <String, Object?>{'ok': false, 'error': 'failed'};
    } catch (e) {
      return <String, Object?>{
        'ok': false,
        'error': SubscriptionHeaderParser.sanitizeErrorMessage(e.toString()),
      };
    }
  }

  Future<void> _syncScheduler({
    StatsGlobalSettings? overrideSettings,
    String reason = 'flutter_sync',
  }) async {
    final scheduler = subscriptionStatsScheduler;
    if (scheduler == null) {
      return;
    }
    final settings = overrideSettings ?? await _db.getGlobalSettings();
    final enabledSubs = await _db.getEnabledSubscriptions();
    final active = settings.autoSyncEnabled && enabledSubs.isNotEmpty;
    var minInterval = settings.defaultIntervalMinutes;
    for (final sub in enabledSubs) {
      if (sub.intervalMinutes < minInterval) {
        minInterval = sub.intervalMinutes;
      }
    }

    final latestAttempts = <String, int>{};
    final latestSuccesses = <String, int>{};
    final latestUploads = <String, int>{};
    final latestDownloads = <String, int>{};
    for (final sub in enabledSubs) {
      final latest = await _db.getLatestSnapshot(sub.id);
      if (latest != null) {
        latestAttempts[sub.id] = latest.recordedAtMs;
      }
      final latestValid = await _db.getLatestValidSnapshot(sub.id);
      if (latestValid != null) {
        latestSuccesses[sub.id] = latestValid.recordedAtMs;
        if (latestValid.uploadBytes != null) {
          latestUploads[sub.id] = latestValid.uploadBytes!;
        }
        if (latestValid.downloadBytes != null) {
          latestDownloads[sub.id] = latestValid.downloadBytes!;
        }
      }
    }

    final payload = <String, Object?>{
      'autoSyncEnabled': settings.autoSyncEnabled,
      'exactAlarmEnabled': settings.exactAlarmEnabled,
      'defaultIntervalMinutes': settings.defaultIntervalMinutes < 15
          ? 15
          : settings.defaultIntervalMinutes,
      'tzOffsetMinutes': settings.tzOffsetMinutes,
      'dayStartMinute': settings.dayStartMinute,
      'syncLogRetentionHours': settings.syncLogRetentionHours,
      'unitSystem': settings.unitSystem.storageValue,
      'displayMode': settings.displayMode.storageValue,
      'defaultUserAgent': settings.defaultUserAgent,
      'localProxyPort': null,
      'retry403WithFallbackUa': settings.retry403WithFallbackUa,
      'interRequestDelayMs': settings.interRequestDelayMs,
      'smartAlertsEnabled': settings.smartAlertsEnabled,
      'quotaAlertEnabled': settings.quotaAlertEnabled,
      'quotaAlertThresholds': settings.quotaAlertThresholds,
      'expiryAlertEnabled': settings.expiryAlertEnabled,
      'expiryAlertDays': settings.expiryAlertDays,
      'spikeAlertEnabled': settings.spikeAlertEnabled,
      'spikeAlertGbPerHour': settings.spikeAlertGbPerHour,
      'revokedAlertEnabled': settings.revokedAlertEnabled,
      'quietHoursEnabled': settings.quietHoursEnabled,
      'quietHoursStartMinute': settings.quietHoursStartMinute,
      'quietHoursEndMinute': settings.quietHoursEndMinute,
      'quietHoursAllowCritical': settings.quietHoursAllowCritical,
      'telegramEnabled': settings.telegramEnabled,
      'telegramBotToken': settings.telegramBotToken,
      'telegramChatId': settings.telegramChatId,
      'telegramApiBaseUrl': settings.telegramApiBaseUrl,
      'telegramOnAutoSync': settings.telegramOnAutoSync,
      'telegramOnSmartAlert': settings.telegramOnSmartAlert,
      'telegramDailySummaryEnabled': settings.telegramDailySummaryEnabled,
      'subscriptions': <Map<String, Object?>>[
        for (final sub in enabledSubs)
          <String, Object?>{
            'id': sub.id,
            'name': sub.name,
            'url': sub.url,
            'userAgent': sub.userAgent,
            'useLocalProxy': sub.useLocalProxy,
            'enabled': sub.enabled,
            'notifyOnAutoSync': sub.notifyOnAutoSync,
            'telegramEnabled': sub.telegramEnabled,
            'smartAlertsEnabled': sub.smartAlertsEnabled,
            'quotaAlertThresholdsOverride': sub.quotaAlertThresholdsOverride,
            'spikeAlertGbPerHourOverride': sub.spikeAlertGbPerHourOverride,
            'intervalMinutes': sub.intervalMinutes,
            'tzOffsetMinutesOverride': sub.tzOffsetMinutesOverride,
            'dayStartMinuteOverride': sub.dayStartMinuteOverride,
            'lastAttemptAtMs': latestAttempts[sub.id],
            'lastSuccessAtMs': latestSuccesses[sub.id],
            'lastUploadBytes': latestUploads[sub.id],
            'lastDownloadBytes': latestDownloads[sub.id],
          },
      ],
    };

    await scheduler.syncSchedule(
      enabled: active,
      intervalMinutes: math.max(15, minInterval),
      configJson: jsonEncode(payload),
      reason: reason,
    );
  }
}

final subscriptionStatsProvider =
    NotifierProvider<SubscriptionStatsController, SubscriptionStatsState>(
      SubscriptionStatsController.new,
    );
