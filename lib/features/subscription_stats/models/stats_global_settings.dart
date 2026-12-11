import 'stats_time_config.dart';

class StatsGlobalSettings {
  const StatsGlobalSettings({
    this.autoSyncEnabled = true,
    this.exactAlarmEnabled = true,
    this.defaultIntervalMinutes = 60,
    this.tzOffsetMinutes = StatsTimeConfig.defaultTzOffsetMinutes,
    this.dayStartMinute = StatsTimeConfig.defaultDayStartMinute,
    this.unitSystem = TrafficUnitSystem.binary1024,
    this.displayMode = TrafficDisplayMode.hybrid,
    this.defaultRetentionDays = 180,
    this.syncLogRetentionHours = defaultLogRetentionHours,
  });

  factory StatsGlobalSettings.fromJson(Map<String, Object?> json) {
    final rawInterval = json['defaultIntervalMinutes'];
    final rawTz = json['tzOffsetMinutes'];
    final rawDayStart = json['dayStartMinute'];
    final rawRetention = json['defaultRetentionDays'];
    final rawLogRetentionHours = json['syncLogRetentionHours'];
    final rawAutoSync = json['autoSyncEnabled'];
    final rawExactAlarm = json['exactAlarmEnabled'];
    final rawUnit = json['unitSystem'];
    final rawDisplayMode = json['displayMode'];

    final interval = rawInterval is int && rawInterval >= minIntervalMinutes
        ? rawInterval
        : 60;
    final retention = rawRetention is int && rawRetention >= 1
        ? rawRetention
        : 180;
    final logRetention =
        rawLogRetentionHours is int && rawLogRetentionHours >= 1
        ? rawLogRetentionHours
        : defaultLogRetentionHours;
    final tz =
        rawTz is int &&
            rawTz >= StatsTimeConfig.minTzOffsetMinutes &&
            rawTz <= StatsTimeConfig.maxTzOffsetMinutes
        ? rawTz
        : StatsTimeConfig.defaultTzOffsetMinutes;
    final dayStart =
        rawDayStart is int &&
            rawDayStart >= StatsTimeConfig.minDayStartMinute &&
            rawDayStart <= StatsTimeConfig.maxDayStartMinute
        ? rawDayStart
        : StatsTimeConfig.defaultDayStartMinute;

    return StatsGlobalSettings(
      autoSyncEnabled: rawAutoSync is bool ? rawAutoSync : true,
      exactAlarmEnabled: rawExactAlarm is bool ? rawExactAlarm : true,
      defaultIntervalMinutes: interval,
      tzOffsetMinutes: tz,
      dayStartMinute: dayStart,
      unitSystem: TrafficUnitSystem.fromStorageValue(
        rawUnit is String ? rawUnit : null,
      ),
      displayMode: rawDisplayMode is String
          ? TrafficDisplayMode.fromStorageValue(rawDisplayMode)
          : TrafficDisplayMode.hybrid,
      defaultRetentionDays: retention,
      syncLogRetentionHours: logRetention,
    );
  }

  static const int minIntervalMinutes = 15;
  static const int defaultLogRetentionHours = 168;

  final bool autoSyncEnabled;
  final bool exactAlarmEnabled;
  final int defaultIntervalMinutes;
  final int tzOffsetMinutes;
  final int dayStartMinute;
  final TrafficUnitSystem unitSystem;
  final TrafficDisplayMode displayMode;
  final int defaultRetentionDays;
  final int syncLogRetentionHours;

  StatsTimeConfig get timeConfig {
    return StatsTimeConfig.validated(
      tzOffsetMinutes: tzOffsetMinutes,
      dayStartMinute: dayStartMinute,
    );
  }

  StatsGlobalSettings copyWith({
    bool? autoSyncEnabled,
    bool? exactAlarmEnabled,
    int? defaultIntervalMinutes,
    int? tzOffsetMinutes,
    int? dayStartMinute,
    TrafficUnitSystem? unitSystem,
    TrafficDisplayMode? displayMode,
    int? defaultRetentionDays,
    int? syncLogRetentionHours,
  }) {
    final nextInterval = defaultIntervalMinutes ?? this.defaultIntervalMinutes;
    final nextRetention = defaultRetentionDays ?? this.defaultRetentionDays;
    final nextLogHours = syncLogRetentionHours ?? this.syncLogRetentionHours;
    final nextTime = StatsTimeConfig.validated(
      tzOffsetMinutes: tzOffsetMinutes ?? this.tzOffsetMinutes,
      dayStartMinute: dayStartMinute ?? this.dayStartMinute,
    );
    return StatsGlobalSettings(
      autoSyncEnabled: autoSyncEnabled ?? this.autoSyncEnabled,
      exactAlarmEnabled: exactAlarmEnabled ?? this.exactAlarmEnabled,
      defaultIntervalMinutes: nextInterval < minIntervalMinutes
          ? minIntervalMinutes
          : nextInterval,
      tzOffsetMinutes: nextTime.tzOffsetMinutes,
      dayStartMinute: nextTime.dayStartMinute,
      unitSystem: unitSystem ?? this.unitSystem,
      displayMode: displayMode ?? this.displayMode,
      defaultRetentionDays: nextRetention < 1 ? 1 : nextRetention,
      syncLogRetentionHours: nextLogHours < 1 ? 1 : nextLogHours,
    );
  }

  Map<String, Object?> toJson() {
    return <String, Object?>{
      'autoSyncEnabled': autoSyncEnabled,
      'exactAlarmEnabled': exactAlarmEnabled,
      'defaultIntervalMinutes': defaultIntervalMinutes,
      'tzOffsetMinutes': tzOffsetMinutes,
      'dayStartMinute': dayStartMinute,
      'unitSystem': unitSystem.storageValue,
      'displayMode': displayMode.storageValue,
      'defaultRetentionDays': defaultRetentionDays,
      'syncLogRetentionHours': syncLogRetentionHours,
    };
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) {
      return true;
    }
    return other is StatsGlobalSettings &&
        other.autoSyncEnabled == autoSyncEnabled &&
        other.exactAlarmEnabled == exactAlarmEnabled &&
        other.defaultIntervalMinutes == defaultIntervalMinutes &&
        other.tzOffsetMinutes == tzOffsetMinutes &&
        other.dayStartMinute == dayStartMinute &&
        other.unitSystem == unitSystem &&
        other.displayMode == displayMode &&
        other.defaultRetentionDays == defaultRetentionDays &&
        other.syncLogRetentionHours == syncLogRetentionHours;
  }

  @override
  int get hashCode => Object.hash(
    autoSyncEnabled,
    exactAlarmEnabled,
    defaultIntervalMinutes,
    tzOffsetMinutes,
    dayStartMinute,
    unitSystem,
    displayMode,
    defaultRetentionDays,
    syncLogRetentionHours,
  );
}
