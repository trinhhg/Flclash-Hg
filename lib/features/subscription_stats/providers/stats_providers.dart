import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:fl_clash/models/profile.dart';
import 'package:fl_clash/plugins/battery.dart';
import 'package:fl_clash/providers/config.dart';
import 'package:fl_clash/providers/database.dart';
import 'package:fl_clash/state.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../engine/traffic_calculator.dart';
import '../models/header_snapshot.dart';
import '../models/stats_global_settings.dart';
import '../models/stats_time_config.dart';
import '../models/tracked_subscription.dart';
import '../models/traffic_report.dart';
import '../parser/subscription_header_parser.dart';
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
    try {
      final nowMs = DateTime.now().toUtc().millisecondsSinceEpoch;
      final lastPrune = await _db.getLastPruneAtMs();
      if (lastPrune == null || nowMs - lastPrune >= StatsTimeConfig.msPerDay) {
        await _db.pruneOldSnapshots(nowMs: nowMs);
        await _db.setLastPruneAtMs(nowMs);
      }
    } catch (_) {}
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

    if (parsed.isNotEmpty) {
      await _db.insertPendingSnapshots(parsed);
    }
    await scheduler.ackPendingSnapshots();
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
      final results = await _poller.pollAllEnabled(
        triggerSource: SnapshotTriggerSource.foreground,
        force: false,
      );
      if (results.isNotEmpty && !_disposed) {
        await reload();
      }
    } catch (_) {}
  }

  List<Profile> _readAppProfilesSafely() {
    try {
      return ref.read(profilesProvider);
    } catch (_) {
      return const <Profile>[];
    }
  }

  Future<void> _syncLinkedProfilesWithAppProfiles() async {
    final appProfiles = _readAppProfilesSafely();
    if (appProfiles.isEmpty) {
      return;
    }
    final profilesById = <int, Profile>{
      for (final profile in appProfiles) profile.id: profile,
    };
    final tracked = await _db.getAllSubscriptions();
    final nowMs = DateTime.now().toUtc().millisecondsSinceEpoch;
    for (final sub in tracked) {
      final profileId = sub.profileId;
      if (profileId == null) {
        continue;
      }
      final profile = profilesById[profileId];
      if (profile == null) {
        continue;
      }
      final nextName = profile.realLabel.trim().isNotEmpty
          ? profile.realLabel.trim()
          : sub.name;
      final nextUrl = profile.url.trim().isNotEmpty
          ? profile.url.trim()
          : sub.url;
      if (nextName != sub.name || nextUrl != sub.url) {
        await _db.upsertSubscription(
          sub.copyWith(name: nextName, url: nextUrl, updatedAtMs: nowMs),
        );
      }
    }
  }

  Future<void> reload() async {
    try {
      await _drainPendingSnapshots();
      await _syncLinkedProfilesWithAppProfiles();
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
    await reload();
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
    await reload();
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
      await _syncLinkedProfilesWithAppProfiles();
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

    final latestAttempts = <String, int>{};
    for (final sub in enabledSubs) {
      final latest = await _db.getLatestSnapshot(sub.id);
      if (latest != null) {
        latestAttempts[sub.id] = latest.recordedAtMs;
      }
    }

    final payload = <String, Object?>{
      'autoSyncEnabled': settings.autoSyncEnabled,
      'defaultIntervalMinutes': settings.defaultIntervalMinutes < 15
          ? 15
          : settings.defaultIntervalMinutes,
      'tzOffsetMinutes': settings.tzOffsetMinutes,
      'dayStartMinute': settings.dayStartMinute,
      'defaultUserAgent': ua,
      'localProxyPort': proxyPort,
      'subscriptions': <Map<String, Object?>>[
        for (final sub in enabledSubs)
          <String, Object?>{
            'id': sub.id,
            'name': sub.name,
            'url': sub.url,
            'userAgent': sub.userAgent,
            'useLocalProxy': sub.useLocalProxy,
            'enabled': sub.enabled,
            'intervalMinutes': sub.intervalMinutes,
            'tzOffsetMinutesOverride': sub.tzOffsetMinutesOverride,
            'dayStartMinuteOverride': sub.dayStartMinuteOverride,
            'lastAttemptAtMs': latestAttempts[sub.id],
          },
      ],
    };

    await scheduler.syncSchedule(
      enabled: active,
      intervalMinutes: math.max(15, minInterval),
      configJson: jsonEncode(payload),
    );
  }
}

final subscriptionStatsProvider =
    NotifierProvider<SubscriptionStatsController, SubscriptionStatsState>(
      SubscriptionStatsController.new,
    );
