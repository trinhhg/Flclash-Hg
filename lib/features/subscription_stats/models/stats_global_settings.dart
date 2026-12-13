import 'package:flutter/foundation.dart' show listEquals;

import 'stats_time_config.dart';

enum PortfolioSortMode {
  urgency,
  remainingDays,
  todayUsage,
  name;

  String get storageValue => switch (this) {
    PortfolioSortMode.urgency => 'urgency',
    PortfolioSortMode.remainingDays => 'remainingDays',
    PortfolioSortMode.todayUsage => 'todayUsage',
    PortfolioSortMode.name => 'name',
  };

  static PortfolioSortMode fromStorageValue(String? raw) {
    for (final mode in values) {
      if (mode.name == raw) {
        return mode;
      }
    }
    return PortfolioSortMode.todayUsage;
  }
}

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
    this.defaultUserAgent = defaultCleanUserAgent,
    this.retry403WithFallbackUa = true,
    this.interRequestDelayMs = 800,
    this.showPortfolioForecast = true,
    this.forecastWindowDays = 7,
    this.portfolioSortMode = PortfolioSortMode.todayUsage,
    this.showMiniBarChart = true,
    this.showCostInfo = true,
    this.defaultCurrency = 'VND',
    this.smartAlertsEnabled = true,
    this.quotaAlertEnabled = true,
    this.quotaAlertThresholds = defaultQuotaThresholds,
    this.expiryAlertEnabled = true,
    this.expiryAlertDays = 7,
    this.spikeAlertEnabled = false,
    this.spikeAlertGbPerHour = 10.0,
    this.revokedAlertEnabled = true,
    this.quietHoursEnabled = false,
    this.quietHoursStartMinute = 23 * 60,
    this.quietHoursEndMinute = 7 * 60,
    this.quietHoursAllowCritical = true,
    this.telegramEnabled = false,
    this.telegramBotToken = '',
    this.telegramChatId = '',
    this.telegramApiBaseUrl = '',
    this.telegramOnAutoSync = false,
    this.telegramOnSmartAlert = true,
    this.telegramDailySummaryEnabled = true,
    this.autoBackupEnabled = true,
    this.autoBackupKeepCount = 7,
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

    final rawUa = json['defaultUserAgent'];
    final effectiveUa = rawUa is String && rawUa.trim().isNotEmpty
        ? rawUa.trim()
        : defaultCleanUserAgent;
    final rawDelay = json['interRequestDelayMs'];
    final rawWindow = json['forecastWindowDays'];
    final rawCurrency = json['defaultCurrency'];
    final rawExpiryDays = json['expiryAlertDays'];
    final rawSpike = json['spikeAlertGbPerHour'];
    final rawQuietStart = json['quietHoursStartMinute'];
    final rawQuietEnd = json['quietHoursEndMinute'];
    final rawKeepCount = json['autoBackupKeepCount'];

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
      defaultUserAgent: effectiveUa,
      retry403WithFallbackUa: json['retry403WithFallbackUa'] is bool
          ? json['retry403WithFallbackUa']! as bool
          : true,
      interRequestDelayMs: rawDelay is int && rawDelay >= 0 && rawDelay <= 10000
          ? rawDelay
          : 800,
      showPortfolioForecast: json['showPortfolioForecast'] is bool
          ? json['showPortfolioForecast']! as bool
          : true,
      forecastWindowDays: rawWindow is int && rawWindow >= 1 && rawWindow <= 90
          ? rawWindow
          : 7,
      portfolioSortMode: PortfolioSortMode.fromStorageValue(
        json['portfolioSortMode'] as String?,
      ),
      showMiniBarChart: json['showMiniBarChart'] is bool
          ? json['showMiniBarChart']! as bool
          : true,
      showCostInfo: json['showCostInfo'] is bool
          ? json['showCostInfo']! as bool
          : true,
      defaultCurrency: rawCurrency is String && rawCurrency.trim().isNotEmpty
          ? rawCurrency.trim()
          : 'VND',
      smartAlertsEnabled: json['smartAlertsEnabled'] is bool
          ? json['smartAlertsEnabled']! as bool
          : true,
      quotaAlertEnabled: json['quotaAlertEnabled'] is bool
          ? json['quotaAlertEnabled']! as bool
          : true,
      quotaAlertThresholds: parseThresholds(json['quotaAlertThresholds']),
      expiryAlertEnabled: json['expiryAlertEnabled'] is bool
          ? json['expiryAlertEnabled']! as bool
          : true,
      expiryAlertDays:
          rawExpiryDays is int && rawExpiryDays >= 1 && rawExpiryDays <= 90
          ? rawExpiryDays
          : 7,
      spikeAlertEnabled: json['spikeAlertEnabled'] is bool
          ? json['spikeAlertEnabled']! as bool
          : false,
      spikeAlertGbPerHour: rawSpike is num && rawSpike > 0
          ? rawSpike.toDouble()
          : 10.0,
      revokedAlertEnabled: json['revokedAlertEnabled'] is bool
          ? json['revokedAlertEnabled']! as bool
          : true,
      quietHoursEnabled: json['quietHoursEnabled'] is bool
          ? json['quietHoursEnabled']! as bool
          : false,
      quietHoursStartMinute:
          rawQuietStart is int && rawQuietStart >= 0 && rawQuietStart <= 1439
          ? rawQuietStart
          : 23 * 60,
      quietHoursEndMinute:
          rawQuietEnd is int && rawQuietEnd >= 0 && rawQuietEnd <= 1439
          ? rawQuietEnd
          : 7 * 60,
      quietHoursAllowCritical: json['quietHoursAllowCritical'] is bool
          ? json['quietHoursAllowCritical']! as bool
          : true,
      telegramEnabled: json['telegramEnabled'] is bool
          ? json['telegramEnabled']! as bool
          : false,
      telegramBotToken: (json['telegramBotToken'] as String?)?.trim() ?? '',
      telegramChatId: (json['telegramChatId'] as String?)?.trim() ?? '',
      telegramApiBaseUrl: (json['telegramApiBaseUrl'] as String?)?.trim() ?? '',
      telegramOnAutoSync: json['telegramOnAutoSync'] is bool
          ? json['telegramOnAutoSync']! as bool
          : false,
      telegramOnSmartAlert: json['telegramOnSmartAlert'] is bool
          ? json['telegramOnSmartAlert']! as bool
          : true,
      telegramDailySummaryEnabled: json['telegramDailySummaryEnabled'] is bool
          ? json['telegramDailySummaryEnabled']! as bool
          : true,
      autoBackupEnabled: json['autoBackupEnabled'] is bool
          ? json['autoBackupEnabled']! as bool
          : true,
      autoBackupKeepCount:
          rawKeepCount is int && rawKeepCount >= 1 && rawKeepCount <= 90
          ? rawKeepCount
          : 7,
    );
  }

  static const int minIntervalMinutes = 15;
  static const int defaultLogRetentionHours = 168;
  static const String defaultCleanUserAgent = 'clash-verge/v2.0.0';
  static const List<int> defaultQuotaThresholds = <int>[80, 90, 95];
  static const List<String> userAgentPresets = <String>[
    'clash-verge/v2.0.0',
    'ClashMeta/1.19.0',
    'mihomo/1.19.0',
    'FlClash/0.9.5',
    'Shadowrocket/2.2',
  ];

  static List<int> parseThresholds(Object? raw) {
    final values = <int>{};
    if (raw is List) {
      for (final item in raw) {
        if (item is int && item >= 1 && item <= 100) {
          values.add(item);
        }
      }
    } else if (raw is String) {
      for (final part in raw.split(',')) {
        final parsed = int.tryParse(part.trim());
        if (parsed != null && parsed >= 1 && parsed <= 100) {
          values.add(parsed);
        }
      }
    }
    if (values.isEmpty) {
      return defaultQuotaThresholds;
    }
    final list = values.toList()..sort();
    return List<int>.unmodifiable(list);
  }

  final bool autoSyncEnabled;
  final bool exactAlarmEnabled;
  final int defaultIntervalMinutes;
  final int tzOffsetMinutes;
  final int dayStartMinute;
  final TrafficUnitSystem unitSystem;
  final TrafficDisplayMode displayMode;
  final int defaultRetentionDays;
  final int syncLogRetentionHours;
  final String defaultUserAgent;
  final bool retry403WithFallbackUa;
  final int interRequestDelayMs;
  final bool showPortfolioForecast;
  final int forecastWindowDays;
  final PortfolioSortMode portfolioSortMode;
  final bool showMiniBarChart;
  final bool showCostInfo;
  final String defaultCurrency;
  final bool smartAlertsEnabled;
  final bool quotaAlertEnabled;
  final List<int> quotaAlertThresholds;
  final bool expiryAlertEnabled;
  final int expiryAlertDays;
  final bool spikeAlertEnabled;
  final double spikeAlertGbPerHour;
  final bool revokedAlertEnabled;
  final bool quietHoursEnabled;
  final int quietHoursStartMinute;
  final int quietHoursEndMinute;
  final bool quietHoursAllowCritical;
  final bool telegramEnabled;
  final String telegramBotToken;
  final String telegramChatId;
  final String telegramApiBaseUrl;
  final bool telegramOnAutoSync;
  final bool telegramOnSmartAlert;
  final bool telegramDailySummaryEnabled;
  final bool autoBackupEnabled;
  final int autoBackupKeepCount;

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
    String? defaultUserAgent,
    bool? retry403WithFallbackUa,
    int? interRequestDelayMs,
    bool? showPortfolioForecast,
    int? forecastWindowDays,
    PortfolioSortMode? portfolioSortMode,
    bool? showMiniBarChart,
    bool? showCostInfo,
    String? defaultCurrency,
    bool? smartAlertsEnabled,
    bool? quotaAlertEnabled,
    List<int>? quotaAlertThresholds,
    bool? expiryAlertEnabled,
    int? expiryAlertDays,
    bool? spikeAlertEnabled,
    double? spikeAlertGbPerHour,
    bool? revokedAlertEnabled,
    bool? quietHoursEnabled,
    int? quietHoursStartMinute,
    int? quietHoursEndMinute,
    bool? quietHoursAllowCritical,
    bool? telegramEnabled,
    String? telegramBotToken,
    String? telegramChatId,
    String? telegramApiBaseUrl,
    bool? telegramOnAutoSync,
    bool? telegramOnSmartAlert,
    bool? telegramDailySummaryEnabled,
    bool? autoBackupEnabled,
    int? autoBackupKeepCount,
  }) {
    final nextInterval = defaultIntervalMinutes ?? this.defaultIntervalMinutes;
    final nextRetention = defaultRetentionDays ?? this.defaultRetentionDays;
    final nextLogHours = syncLogRetentionHours ?? this.syncLogRetentionHours;
    final nextTime = StatsTimeConfig.validated(
      tzOffsetMinutes: tzOffsetMinutes ?? this.tzOffsetMinutes,
      dayStartMinute: dayStartMinute ?? this.dayStartMinute,
    );
    final nextUa = (defaultUserAgent ?? this.defaultUserAgent).trim();
    final nextDelay = interRequestDelayMs ?? this.interRequestDelayMs;
    final nextWindow = forecastWindowDays ?? this.forecastWindowDays;
    final nextExpiryDays = expiryAlertDays ?? this.expiryAlertDays;
    final nextSpike = spikeAlertGbPerHour ?? this.spikeAlertGbPerHour;
    final nextQuietStart = quietHoursStartMinute ?? this.quietHoursStartMinute;
    final nextQuietEnd = quietHoursEndMinute ?? this.quietHoursEndMinute;
    final nextKeep = autoBackupKeepCount ?? this.autoBackupKeepCount;
    final nextCurrency = (defaultCurrency ?? this.defaultCurrency).trim();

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
      defaultUserAgent: nextUa.isEmpty ? defaultCleanUserAgent : nextUa,
      retry403WithFallbackUa:
          retry403WithFallbackUa ?? this.retry403WithFallbackUa,
      interRequestDelayMs: nextDelay.clamp(0, 10000),
      showPortfolioForecast:
          showPortfolioForecast ?? this.showPortfolioForecast,
      forecastWindowDays: nextWindow.clamp(1, 90),
      portfolioSortMode: portfolioSortMode ?? this.portfolioSortMode,
      showMiniBarChart: showMiniBarChart ?? this.showMiniBarChart,
      showCostInfo: showCostInfo ?? this.showCostInfo,
      defaultCurrency: nextCurrency.isEmpty ? 'VND' : nextCurrency,
      smartAlertsEnabled: smartAlertsEnabled ?? this.smartAlertsEnabled,
      quotaAlertEnabled: quotaAlertEnabled ?? this.quotaAlertEnabled,
      quotaAlertThresholds: quotaAlertThresholds != null
          ? parseThresholds(quotaAlertThresholds)
          : this.quotaAlertThresholds,
      expiryAlertEnabled: expiryAlertEnabled ?? this.expiryAlertEnabled,
      expiryAlertDays: nextExpiryDays.clamp(1, 90),
      spikeAlertEnabled: spikeAlertEnabled ?? this.spikeAlertEnabled,
      spikeAlertGbPerHour: nextSpike <= 0 ? 10.0 : nextSpike,
      revokedAlertEnabled: revokedAlertEnabled ?? this.revokedAlertEnabled,
      quietHoursEnabled: quietHoursEnabled ?? this.quietHoursEnabled,
      quietHoursStartMinute: nextQuietStart.clamp(0, 1439),
      quietHoursEndMinute: nextQuietEnd.clamp(0, 1439),
      quietHoursAllowCritical:
          quietHoursAllowCritical ?? this.quietHoursAllowCritical,
      telegramEnabled: telegramEnabled ?? this.telegramEnabled,
      telegramBotToken: (telegramBotToken ?? this.telegramBotToken).trim(),
      telegramChatId: (telegramChatId ?? this.telegramChatId).trim(),
      telegramApiBaseUrl: (telegramApiBaseUrl ?? this.telegramApiBaseUrl)
          .trim(),
      telegramOnAutoSync: telegramOnAutoSync ?? this.telegramOnAutoSync,
      telegramOnSmartAlert: telegramOnSmartAlert ?? this.telegramOnSmartAlert,
      telegramDailySummaryEnabled:
          telegramDailySummaryEnabled ?? this.telegramDailySummaryEnabled,
      autoBackupEnabled: autoBackupEnabled ?? this.autoBackupEnabled,
      autoBackupKeepCount: nextKeep.clamp(1, 90),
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
      'defaultUserAgent': defaultUserAgent,
      'retry403WithFallbackUa': retry403WithFallbackUa,
      'interRequestDelayMs': interRequestDelayMs,
      'showPortfolioForecast': showPortfolioForecast,
      'forecastWindowDays': forecastWindowDays,
      'portfolioSortMode': portfolioSortMode.storageValue,
      'showMiniBarChart': showMiniBarChart,
      'showCostInfo': showCostInfo,
      'defaultCurrency': defaultCurrency,
      'smartAlertsEnabled': smartAlertsEnabled,
      'quotaAlertEnabled': quotaAlertEnabled,
      'quotaAlertThresholds': quotaAlertThresholds,
      'expiryAlertEnabled': expiryAlertEnabled,
      'expiryAlertDays': expiryAlertDays,
      'spikeAlertEnabled': spikeAlertEnabled,
      'spikeAlertGbPerHour': spikeAlertGbPerHour,
      'revokedAlertEnabled': revokedAlertEnabled,
      'quietHoursEnabled': quietHoursEnabled,
      'quietHoursStartMinute': quietHoursStartMinute,
      'quietHoursEndMinute': quietHoursEndMinute,
      'quietHoursAllowCritical': quietHoursAllowCritical,
      'telegramEnabled': telegramEnabled,
      'telegramBotToken': telegramBotToken,
      'telegramChatId': telegramChatId,
      'telegramApiBaseUrl': telegramApiBaseUrl,
      'telegramOnAutoSync': telegramOnAutoSync,
      'telegramOnSmartAlert': telegramOnSmartAlert,
      'telegramDailySummaryEnabled': telegramDailySummaryEnabled,
      'autoBackupEnabled': autoBackupEnabled,
      'autoBackupKeepCount': autoBackupKeepCount,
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
        other.syncLogRetentionHours == syncLogRetentionHours &&
        other.defaultUserAgent == defaultUserAgent &&
        other.retry403WithFallbackUa == retry403WithFallbackUa &&
        other.interRequestDelayMs == interRequestDelayMs &&
        other.showPortfolioForecast == showPortfolioForecast &&
        other.forecastWindowDays == forecastWindowDays &&
        other.portfolioSortMode == portfolioSortMode &&
        other.showMiniBarChart == showMiniBarChart &&
        other.showCostInfo == showCostInfo &&
        other.defaultCurrency == defaultCurrency &&
        other.smartAlertsEnabled == smartAlertsEnabled &&
        other.quotaAlertEnabled == quotaAlertEnabled &&
        listEquals(other.quotaAlertThresholds, quotaAlertThresholds) &&
        other.expiryAlertEnabled == expiryAlertEnabled &&
        other.expiryAlertDays == expiryAlertDays &&
        other.spikeAlertEnabled == spikeAlertEnabled &&
        other.spikeAlertGbPerHour == spikeAlertGbPerHour &&
        other.revokedAlertEnabled == revokedAlertEnabled &&
        other.quietHoursEnabled == quietHoursEnabled &&
        other.quietHoursStartMinute == quietHoursStartMinute &&
        other.quietHoursEndMinute == quietHoursEndMinute &&
        other.quietHoursAllowCritical == quietHoursAllowCritical &&
        other.telegramEnabled == telegramEnabled &&
        other.telegramBotToken == telegramBotToken &&
        other.telegramChatId == telegramChatId &&
        other.telegramApiBaseUrl == telegramApiBaseUrl &&
        other.telegramOnAutoSync == telegramOnAutoSync &&
        other.telegramOnSmartAlert == telegramOnSmartAlert &&
        other.telegramDailySummaryEnabled == telegramDailySummaryEnabled &&
        other.autoBackupEnabled == autoBackupEnabled &&
        other.autoBackupKeepCount == autoBackupKeepCount;
  }

  @override
  int get hashCode => Object.hashAll(<Object?>[
    autoSyncEnabled,
    exactAlarmEnabled,
    defaultIntervalMinutes,
    tzOffsetMinutes,
    dayStartMinute,
    unitSystem,
    displayMode,
    defaultRetentionDays,
    syncLogRetentionHours,
    defaultUserAgent,
    retry403WithFallbackUa,
    interRequestDelayMs,
    showPortfolioForecast,
    forecastWindowDays,
    portfolioSortMode,
    showMiniBarChart,
    showCostInfo,
    defaultCurrency,
    smartAlertsEnabled,
    quotaAlertEnabled,
    Object.hashAll(quotaAlertThresholds),
    expiryAlertEnabled,
    expiryAlertDays,
    spikeAlertEnabled,
    spikeAlertGbPerHour,
    revokedAlertEnabled,
    quietHoursEnabled,
    quietHoursStartMinute,
    quietHoursEndMinute,
    quietHoursAllowCritical,
    telegramEnabled,
    telegramBotToken,
    telegramChatId,
    telegramApiBaseUrl,
    telegramOnAutoSync,
    telegramOnSmartAlert,
    telegramDailySummaryEnabled,
    autoBackupEnabled,
    autoBackupKeepCount,
  ]);
}
