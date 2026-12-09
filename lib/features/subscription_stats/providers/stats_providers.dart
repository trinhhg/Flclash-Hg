import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:fl_clash/models/profile.dart';
import 'package:fl_clash/plugins/battery.dart';
import 'package:fl_clash/providers/config.dart';
import 'package:fl_clash/state.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../engine/traffic_calculator.dart';
import '../models/header_snapshot.dart';
import '../models/stats_global_settings.dart';
import '../models/tracked_subscription.dart';
import '../models/traffic_report.dart';
import '../plugins/stats_scheduler.dart';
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

final statsPollerProvider = Provider<SubscriptionStatsPoller>((ref) {
  return SubscriptionStatsPoller(
    database: ref.watch(statsDatabaseProvider),
    userAgentProvider: () {
      try {
        return globalState.ua;
      } catch (_) {
        return 'FlclashHg/0.9.5';
      }
    },
    localProxyPortProvider: () {
      try {
        return ref.read(patchClashConfigProvider).mixedPort;
      } catch (_) {
        return null;
      }
    },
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
    this.scheduleStatus = const <String, Object?>{},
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
  final Map<String, Object?> scheduleStatus;
  final bool? batteryOptimizationIgnored;
  final String? lastError;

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
    Map<String, Object?>? scheduleStatus,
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
      scheduleStatus: scheduleStatus ?? this.scheduleStatus,
      batteryOptimizationIgnored:
          batteryOptimizationIgnored ?? this.batteryOptimizationIgnored,
      lastError: clearError ? null : (lastError ?? this.lastError),
    );
  }
}

class SubscriptionStatsController extends Notifier<SubscriptionStatsState> {
  StreamSubscription<String>? _snapshotEventSub;
  StreamSubscription<bool>? _batterySub;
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

  Future<void> initialize() async {
    if (_initialized) {
      return;
    }
    _initialized = true;
    await reload();
    if (_disposed) {
      return;
    }
    await _syncScheduler();
    if (_disposed) {
      return;
    }
    if (state.settings.autoSyncEnabled &&
        state.subscriptions.any((sub) => sub.enabled)) {
      unawaited(_catchUpDueSubscriptions());
    }
  }

  Future<void> _catchUpDueSubscriptions() async {
    try {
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
      final settings = await _db.getGlobalSettings();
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
          nowUtcMs: nowMs,
        );
      }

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
        scheduleStatus: scheduleStatus,
        clearError: true,
      );
    } catch (e) {
      if (_disposed) {
        return;
      }
      state = state.copyWith(isLoading: false, lastError: e.toString());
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
    int? intervalMinutes,
    int? tzOffsetMinutesOverride,
    int? dayStartMinuteOverride,
  }) async {
    final nowMs = DateTime.now().toUtc().millisecondsSinceEpoch;
    final sub = TrackedSubscription(
      id: 'url:${DateTime.now().microsecondsSinceEpoch}',
      source: TrackedSubscriptionSource.standaloneUrl,
      name: name.trim(),
      url: url.trim(),
      userAgent: userAgent?.trim().isEmpty == true ? null : userAgent?.trim(),
      useLocalProxy: useLocalProxy,
      enabled: true,
      intervalMinutes: math.max(
        15,
        intervalMinutes ?? state.settings.defaultIntervalMinutes,
      ),
      tzOffsetMinutesOverride: tzOffsetMinutesOverride,
      dayStartMinuteOverride: dayStartMinuteOverride,
      retentionDays: state.settings.defaultRetentionDays,
      createdAtMs: nowMs,
      updatedAtMs: nowMs,
    );
    await _db.upsertSubscription(sub);
    if (_disposed) {
      return sub;
    }
    state = state.copyWith(selectedSubscriptionId: sub.id);
    await _syncScheduler();
    await syncNow(subscriptionId: sub.id);
    return sub;
  }

  Future<TrackedSubscription> linkProfile(
    Profile profile, {
    int? intervalMinutes,
    bool useLocalProxy = false,
  }) async {
    final nowMs = DateTime.now().toUtc().millisecondsSinceEpoch;
    final id = 'profile:${profile.id}';
    final sub = TrackedSubscription(
      id: id,
      source: TrackedSubscriptionSource.linkedProfile,
      profileId: profile.id,
      name: profile.realLabel,
      url: profile.url.trim(),
      useLocalProxy: useLocalProxy,
      enabled: true,
      intervalMinutes: math.max(
        15,
        intervalMinutes ?? state.settings.defaultIntervalMinutes,
      ),
      retentionDays: state.settings.defaultRetentionDays,
      createdAtMs: nowMs,
      updatedAtMs: nowMs,
    );
    await _db.upsertSubscription(sub);
    if (_disposed) {
      return sub;
    }
    state = state.copyWith(selectedSubscriptionId: id);
    await _syncScheduler();
    await syncNow(subscriptionId: id);
    return sub;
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
    await _syncScheduler();
    await reload();
  }

  Future<void> deleteSubscription(String id) async {
    await _db.deleteSubscription(id);
    await _syncScheduler();
    await reload();
  }

  Future<void> updateGlobalSettings(StatsGlobalSettings nextSettings) async {
    final previous = state.settings;
    await _db.saveGlobalSettings(nextSettings);
    if (previous.tzOffsetMinutes != nextSettings.tzOffsetMinutes ||
        previous.dayStartMinute != nextSettings.dayStartMinute) {
      await _db.recomputeAllStatKeys(nextSettings);
    }
    await _syncScheduler(overrideSettings: nextSettings);
    await reload();
  }

  Future<HeaderSnapshot?> syncNow({String? subscriptionId}) async {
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
        state = state.copyWith(lastError: e.toString());
      }
    } finally {
      if (!_disposed) {
        state = state.copyWith(isSyncing: false);
      }
    }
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
    await _syncScheduler();
    await reload();
    return count;
  }

  Future<void> requestIgnoreBatteryOptimizations() async {
    await batteryOptimization?.requestIgnore();
  }

  Future<void> _syncScheduler({StatsGlobalSettings? overrideSettings}) async {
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
    String? ua;
    int? proxyPort;
    try {
      ua = globalState.ua;
    } catch (_) {}
    try {
      proxyPort = ref.read(patchClashConfigProvider).mixedPort;
    } catch (_) {}

    await scheduler.syncSchedule(
      enabled: active,
      intervalMinutes: math.max(15, minInterval),
      defaultUserAgent: ua,
      localProxyPort: proxyPort,
    );
  }
}

final subscriptionStatsProvider =
    NotifierProvider<SubscriptionStatsController, SubscriptionStatsState>(
      SubscriptionStatsController.new,
    );
