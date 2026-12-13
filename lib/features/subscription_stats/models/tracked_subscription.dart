import 'package:flutter/foundation.dart' show listEquals;

import 'stats_global_settings.dart';
import 'stats_time_config.dart';

String normalizeSubscriptionUrl(String raw) {
  final trimmed = raw.trim();
  if (trimmed.isEmpty) {
    return '';
  }
  final parsed = Uri.tryParse(trimmed);
  if (parsed == null || parsed.host.isEmpty) {
    return trimmed;
  }
  final scheme = parsed.scheme.toLowerCase();
  final host = parsed.host.toLowerCase();
  final isDefaultPort =
      !parsed.hasPort ||
      (scheme == 'https' && parsed.port == 443) ||
      (scheme == 'http' && parsed.port == 80);
  final path = parsed.path == '/' ? '' : parsed.path;
  final rebuilt = Uri(
    scheme: scheme,
    userInfo: parsed.userInfo.isEmpty ? null : parsed.userInfo,
    host: host,
    port: isDefaultPort ? null : parsed.port,
    path: path,
    query: parsed.hasQuery ? parsed.query : null,
  );
  return rebuilt.toString();
}

enum TrackedSubscriptionSource {
  linkedProfile,
  standaloneUrl;

  String get storageValue => name;

  static TrackedSubscriptionSource fromStorageValue(String? value) {
    if (value == TrackedSubscriptionSource.linkedProfile.name) {
      return TrackedSubscriptionSource.linkedProfile;
    }
    return TrackedSubscriptionSource.standaloneUrl;
  }
}

class TrackedSubscription {
  const TrackedSubscription({
    required this.id,
    required this.source,
    required this.name,
    required this.url,
    required this.createdAtMs,
    required this.updatedAtMs,
    this.profileId,
    this.userAgent,
    this.useLocalProxy = false,
    this.enabled = true,
    this.notifyOnAutoSync = true,
    this.intervalMinutes = 60,
    this.tzOffsetMinutesOverride,
    this.dayStartMinuteOverride,
    this.retentionDays = 180,
    this.providerName,
    this.costAmount,
    this.costCurrency,
    this.billingCycleMonths,
    this.monthlyResetDay,
    this.notes,
    this.telegramEnabled = true,
    this.smartAlertsEnabled = true,
    this.quotaAlertThresholdsOverride,
    this.spikeAlertGbPerHourOverride,
  });

  factory TrackedSubscription.fromJson(Map<String, Object?> json) {
    final rawInterval = json['intervalMinutes'];
    final rawRetention = json['retentionDays'];
    final rawTz = json['tzOffsetMinutesOverride'];
    final rawDayStart = json['dayStartMinuteOverride'];
    final rawCost = json['costAmount'];
    final rawBillingMonths = json['billingCycleMonths'];
    final rawMonthlyResetDay = json['monthlyResetDay'];
    final rawSpike = json['spikeAlertGbPerHourOverride'];
    final rawThresholds = json['quotaAlertThresholdsOverride'];
    return TrackedSubscription(
      id: json['id'] as String,
      source: TrackedSubscriptionSource.fromStorageValue(
        json['source'] as String?,
      ),
      profileId: json['profileId'] as int?,
      name: json['name'] as String,
      url: json['url'] as String,
      userAgent: json['userAgent'] as String?,
      useLocalProxy: (json['useLocalProxy'] as bool?) ?? false,
      enabled: (json['enabled'] as bool?) ?? true,
      notifyOnAutoSync: (json['notifyOnAutoSync'] as bool?) ?? false,
      intervalMinutes: rawInterval is int && rawInterval >= 15
          ? rawInterval
          : 60,
      tzOffsetMinutesOverride: rawTz is int ? rawTz : null,
      dayStartMinuteOverride: rawDayStart is int ? rawDayStart : null,
      retentionDays: rawRetention is int && rawRetention >= 1
          ? rawRetention
          : 180,
      createdAtMs: json['createdAtMs'] as int,
      updatedAtMs: json['updatedAtMs'] as int,
      providerName: (json['providerName'] as String?)?.trim().isEmpty == true
          ? null
          : (json['providerName'] as String?)?.trim(),
      costAmount: rawCost is num ? rawCost.toDouble() : null,
      costCurrency: (json['costCurrency'] as String?)?.trim().isEmpty == true
          ? null
          : (json['costCurrency'] as String?)?.trim(),
      billingCycleMonths: rawBillingMonths is int && rawBillingMonths > 0
          ? rawBillingMonths
          : null,
      monthlyResetDay:
          rawMonthlyResetDay is int &&
              rawMonthlyResetDay >= 1 &&
              rawMonthlyResetDay <= 31
          ? rawMonthlyResetDay
          : null,
      notes: (json['notes'] as String?)?.trim().isEmpty == true
          ? null
          : (json['notes'] as String?)?.trim(),
      telegramEnabled: (json['telegramEnabled'] as bool?) ?? true,
      smartAlertsEnabled: (json['smartAlertsEnabled'] as bool?) ?? true,
      quotaAlertThresholdsOverride: rawThresholds == null
          ? null
          : StatsGlobalSettings.parseThresholds(rawThresholds),
      spikeAlertGbPerHourOverride: rawSpike is num && rawSpike > 0
          ? rawSpike.toDouble()
          : null,
    );
  }

  final String id;
  final TrackedSubscriptionSource source;
  final int? profileId;
  final String name;
  final String url;
  final String? userAgent;
  final bool useLocalProxy;
  final bool enabled;
  final bool notifyOnAutoSync;
  final int intervalMinutes;
  final int? tzOffsetMinutesOverride;
  final int? dayStartMinuteOverride;
  final int retentionDays;
  final int createdAtMs;
  final int updatedAtMs;
  final String? providerName;
  final double? costAmount;
  final String? costCurrency;
  final int? billingCycleMonths;
  final int? monthlyResetDay;
  final String? notes;
  final bool telegramEnabled;
  final bool smartAlertsEnabled;
  final List<int>? quotaAlertThresholdsOverride;
  final double? spikeAlertGbPerHourOverride;

  StatsTimeConfig resolveTimeConfig(StatsGlobalSettings global) {
    return StatsTimeConfig.validated(
      tzOffsetMinutes: tzOffsetMinutesOverride ?? global.tzOffsetMinutes,
      dayStartMinute: dayStartMinuteOverride ?? global.dayStartMinute,
    );
  }

  String get maskedUrl {
    final trimmed = url.trim();
    if (trimmed.isEmpty) {
      return '';
    }
    final uri = Uri.tryParse(trimmed);
    if (uri == null || !uri.hasAuthority) {
      return '***';
    }
    final portPart = uri.hasPort ? ':${uri.port}' : '';
    final schemePart = uri.scheme.isNotEmpty ? '${uri.scheme}://' : '';
    return '$schemePart${uri.host}$portPart/***';
  }

  TrackedSubscription copyWith({
    String? id,
    TrackedSubscriptionSource? source,
    int? profileId,
    bool clearProfileId = false,
    String? name,
    String? url,
    String? userAgent,
    bool clearUserAgent = false,
    bool? useLocalProxy,
    bool? enabled,
    bool? notifyOnAutoSync,
    int? intervalMinutes,
    int? tzOffsetMinutesOverride,
    bool clearTzOffsetOverride = false,
    int? dayStartMinuteOverride,
    bool clearDayStartOverride = false,
    int? retentionDays,
    int? createdAtMs,
    int? updatedAtMs,
    String? providerName,
    bool clearProviderName = false,
    double? costAmount,
    bool clearCostAmount = false,
    String? costCurrency,
    bool clearCostCurrency = false,
    int? billingCycleMonths,
    bool clearBillingCycleMonths = false,
    int? monthlyResetDay,
    bool clearMonthlyResetDay = false,
    String? notes,
    bool clearNotes = false,
    bool? telegramEnabled,
    bool? smartAlertsEnabled,
    List<int>? quotaAlertThresholdsOverride,
    bool clearQuotaAlertThresholdsOverride = false,
    double? spikeAlertGbPerHourOverride,
    bool clearSpikeAlertGbPerHourOverride = false,
  }) {
    final nextInterval = intervalMinutes ?? this.intervalMinutes;
    final nextRetention = retentionDays ?? this.retentionDays;
    return TrackedSubscription(
      id: id ?? this.id,
      source: source ?? this.source,
      profileId: clearProfileId ? null : (profileId ?? this.profileId),
      name: name ?? this.name,
      url: url ?? this.url,
      userAgent: clearUserAgent ? null : (userAgent ?? this.userAgent),
      useLocalProxy: useLocalProxy ?? this.useLocalProxy,
      enabled: enabled ?? this.enabled,
      notifyOnAutoSync: notifyOnAutoSync ?? this.notifyOnAutoSync,
      intervalMinutes: nextInterval < 15 ? 15 : nextInterval,
      tzOffsetMinutesOverride: clearTzOffsetOverride
          ? null
          : (tzOffsetMinutesOverride ?? this.tzOffsetMinutesOverride),
      dayStartMinuteOverride: clearDayStartOverride
          ? null
          : (dayStartMinuteOverride ?? this.dayStartMinuteOverride),
      retentionDays: nextRetention < 1 ? 1 : nextRetention,
      createdAtMs: createdAtMs ?? this.createdAtMs,
      updatedAtMs: updatedAtMs ?? this.updatedAtMs,
      providerName: clearProviderName
          ? null
          : (providerName ?? this.providerName),
      costAmount: clearCostAmount ? null : (costAmount ?? this.costAmount),
      costCurrency: clearCostCurrency
          ? null
          : (costCurrency ?? this.costCurrency),
      billingCycleMonths: clearBillingCycleMonths
          ? null
          : (billingCycleMonths ?? this.billingCycleMonths),
      monthlyResetDay: clearMonthlyResetDay
          ? null
          : (monthlyResetDay ?? this.monthlyResetDay),
      notes: clearNotes ? null : (notes ?? this.notes),
      telegramEnabled: telegramEnabled ?? this.telegramEnabled,
      smartAlertsEnabled: smartAlertsEnabled ?? this.smartAlertsEnabled,
      quotaAlertThresholdsOverride: clearQuotaAlertThresholdsOverride
          ? null
          : (quotaAlertThresholdsOverride ?? this.quotaAlertThresholdsOverride),
      spikeAlertGbPerHourOverride: clearSpikeAlertGbPerHourOverride
          ? null
          : (spikeAlertGbPerHourOverride ?? this.spikeAlertGbPerHourOverride),
    );
  }

  Map<String, Object?> toJson() {
    return <String, Object?>{
      'id': id,
      'source': source.storageValue,
      'profileId': profileId,
      'name': name,
      'url': url,
      'userAgent': userAgent,
      'useLocalProxy': useLocalProxy,
      'enabled': enabled,
      'notifyOnAutoSync': notifyOnAutoSync,
      'intervalMinutes': intervalMinutes,
      'tzOffsetMinutesOverride': tzOffsetMinutesOverride,
      'dayStartMinuteOverride': dayStartMinuteOverride,
      'retentionDays': retentionDays,
      'createdAtMs': createdAtMs,
      'updatedAtMs': updatedAtMs,
      'providerName': providerName,
      'costAmount': costAmount,
      'costCurrency': costCurrency,
      'billingCycleMonths': billingCycleMonths,
      'monthlyResetDay': monthlyResetDay,
      'notes': notes,
      'telegramEnabled': telegramEnabled,
      'smartAlertsEnabled': smartAlertsEnabled,
      'quotaAlertThresholdsOverride': quotaAlertThresholdsOverride,
      'spikeAlertGbPerHourOverride': spikeAlertGbPerHourOverride,
    };
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) {
      return true;
    }
    return other is TrackedSubscription &&
        other.id == id &&
        other.source == source &&
        other.profileId == profileId &&
        other.name == name &&
        other.url == url &&
        other.userAgent == userAgent &&
        other.useLocalProxy == useLocalProxy &&
        other.enabled == enabled &&
        other.notifyOnAutoSync == notifyOnAutoSync &&
        other.intervalMinutes == intervalMinutes &&
        other.tzOffsetMinutesOverride == tzOffsetMinutesOverride &&
        other.dayStartMinuteOverride == dayStartMinuteOverride &&
        other.retentionDays == retentionDays &&
        other.createdAtMs == createdAtMs &&
        other.updatedAtMs == updatedAtMs &&
        other.providerName == providerName &&
        other.costAmount == costAmount &&
        other.costCurrency == costCurrency &&
        other.billingCycleMonths == billingCycleMonths &&
        other.monthlyResetDay == monthlyResetDay &&
        other.notes == notes &&
        other.telegramEnabled == telegramEnabled &&
        other.smartAlertsEnabled == smartAlertsEnabled &&
        listEquals(
          other.quotaAlertThresholdsOverride,
          quotaAlertThresholdsOverride,
        ) &&
        other.spikeAlertGbPerHourOverride == spikeAlertGbPerHourOverride;
  }

  @override
  int get hashCode => Object.hashAll(<Object?>[
    id,
    source,
    profileId,
    name,
    url,
    userAgent,
    useLocalProxy,
    enabled,
    notifyOnAutoSync,
    intervalMinutes,
    tzOffsetMinutesOverride,
    dayStartMinuteOverride,
    retentionDays,
    createdAtMs,
    updatedAtMs,
    providerName,
    costAmount,
    costCurrency,
    billingCycleMonths,
    monthlyResetDay,
    notes,
    telegramEnabled,
    smartAlertsEnabled,
    quotaAlertThresholdsOverride == null
        ? null
        : Object.hashAll(quotaAlertThresholdsOverride!),
    spikeAlertGbPerHourOverride,
  ]);
}
