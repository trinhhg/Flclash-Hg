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
    this.notifyOnAutoSync = false,
    this.intervalMinutes = 60,
    this.tzOffsetMinutesOverride,
    this.dayStartMinuteOverride,
    this.retentionDays = 180,
  });

  factory TrackedSubscription.fromJson(Map<String, Object?> json) {
    final rawInterval = json['intervalMinutes'];
    final rawRetention = json['retentionDays'];
    final rawTz = json['tzOffsetMinutesOverride'];
    final rawDayStart = json['dayStartMinuteOverride'];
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
        other.updatedAtMs == updatedAtMs;
  }

  @override
  int get hashCode => Object.hash(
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
  );
}
