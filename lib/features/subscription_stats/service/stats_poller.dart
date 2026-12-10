import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../models/header_snapshot.dart';
import '../models/stats_global_settings.dart';
import '../models/sync_log_entry.dart';
import '../models/tracked_subscription.dart';
import '../parser/subscription_header_parser.dart';
import '../storage/stats_database.dart';

class SubscriptionStatsPoller {
  SubscriptionStatsPoller({
    required this.database,
    HttpClient Function()? httpClientFactory,
    String Function()? userAgentProvider,
    int? Function()? localProxyPortProvider,
    int Function()? nowUtcMsProvider,
    this.requestTimeout = const Duration(seconds: 15),
  }) : _httpClientFactory = httpClientFactory ?? HttpClient.new,
       _userAgentProvider = userAgentProvider,
       _localProxyPortProvider = localProxyPortProvider,
       _nowUtcMsProvider = nowUtcMsProvider ?? _defaultNowMs;

  final StatsDatabase database;
  final HttpClient Function() _httpClientFactory;
  final String Function()? _userAgentProvider;
  final int? Function()? _localProxyPortProvider;
  final int Function() _nowUtcMsProvider;
  final Duration requestTimeout;

  final Map<String, Future<HeaderSnapshot>> _inFlight =
      <String, Future<HeaderSnapshot>>{};

  static const String _fallbackUserAgent = 'FlClash/0.9.5 clash-verge';
  static const int _dedupWindowMs = 30000;
  static const int _dueLeewayMs = 60000;

  int _logSeq = 0;

  static int _defaultNowMs() => DateTime.now().toUtc().millisecondsSinceEpoch;

  Future<void> _logEvent({
    required SyncLogEventType eventType,
    required SyncLogLevel level,
    required String source,
    TrackedSubscription? subscription,
    required String message,
    String? details,
    int? durationMs,
    int? timestampMs,
  }) {
    final ts = timestampMs ?? _nowUtcMsProvider();
    final seq = ++_logSeq;
    return database.insertSyncLog(
      SyncLogEntry(
        id: 'dart:$ts:$seq:${eventType.storageValue}',
        timestampMs: ts,
        eventType: eventType,
        level: level,
        source: source,
        subscriptionId: subscription?.id,
        subscriptionName: subscription?.name,
        message: message,
        details: details,
        durationMs: durationMs,
      ),
      secretUrl: subscription?.url,
    );
  }

  Future<HeaderSnapshot> pollSubscription(
    TrackedSubscription subscription, {
    SnapshotTriggerSource triggerSource = SnapshotTriggerSource.manual,
    bool force = false,
  }) {
    final existing = _inFlight[subscription.id];
    if (existing != null) {
      return existing;
    }

    final future = _pollInternal(
      subscription,
      triggerSource: triggerSource,
      force: force,
    );
    _inFlight[subscription.id] = future;
    future.whenComplete(() => _inFlight.remove(subscription.id));
    return future;
  }

  Future<List<HeaderSnapshot>> pollAllEnabled({
    SnapshotTriggerSource triggerSource = SnapshotTriggerSource.foreground,
    bool force = false,
  }) async {
    final settings = await database.getGlobalSettings();
    if (!force && !settings.autoSyncEnabled) {
      return const <HeaderSnapshot>[];
    }

    final subscriptions = await database.getEnabledSubscriptions();
    final results = <HeaderSnapshot>[];
    for (final subscription in subscriptions) {
      if (!force && !await _isDue(subscription)) {
        continue;
      }
      final snapshot = await pollSubscription(
        subscription,
        triggerSource: triggerSource,
        force: force,
      );
      results.add(snapshot);
    }
    return results;
  }

  Future<HeaderSnapshot?> recordFromProfileUpdate({
    required int profileId,
    required String url,
    required String? rawHeader,
    int? httpStatus = 200,
    int? requestedAtMs,
    int? recordedAtMs,
  }) async {
    final subscriptions = await database.getAllSubscriptions();
    TrackedSubscription? linked;
    for (final sub in subscriptions) {
      if (sub.profileId == profileId) {
        linked = sub;
        break;
      }
    }
    if (linked == null) {
      return null;
    }

    final settings = await database.getGlobalSettings();
    final timeConfig = linked.resolveTimeConfig(settings);
    final nowMs = recordedAtMs ?? _nowUtcMsProvider();
    final reqMs = requestedAtMs ?? nowMs;
    final parsed = SubscriptionHeaderParser.parse(rawHeader);

    final snapshot = HeaderSnapshot(
      subscriptionId: linked.id,
      requestedAtMs: reqMs,
      recordedAtMs: nowMs,
      statDayKey: timeConfig.dayKeyFor(nowMs),
      statHourSlot: timeConfig.hourSlotFor(nowMs),
      triggerSource: SnapshotTriggerSource.profileUpdate,
      status: parsed.status,
      httpStatus: httpStatus,
      rawHeader: parsed.rawHeader,
      uploadBytes: parsed.uploadBytes,
      downloadBytes: parsed.downloadBytes,
      totalBytes: parsed.totalBytes,
      expireEpochSec: parsed.expireEpochSec,
      errorMessage: _headerDiagnosticMessage(parsed),
    );
    final previousValid = await database.getLatestValidSnapshot(linked.id);
    final insertedId = await database.insertSnapshot(snapshot);
    await _recordHeaderDiagnosticLogs(
      subscription: linked,
      snapshot: snapshot,
      previousValid: previousValid,
      source: 'profile_update',
      durationMs: (nowMs - reqMs).clamp(0, 600000),
    );
    return snapshot.copyWith(id: insertedId);
  }

  Future<bool> _isDue(TrackedSubscription subscription) async {
    final nowMs = _nowUtcMsProvider();
    if (await database.hasRecentOkSnapshot(
      subscription.id,
      withinMs: _dedupWindowMs,
      nowMs: nowMs,
    )) {
      return false;
    }
    final latest = await database.getLatestSnapshot(subscription.id);
    if (latest == null) {
      return true;
    }
    final intervalMs =
        (subscription.intervalMinutes < 15
            ? 15
            : subscription.intervalMinutes) *
        60 *
        1000;
    return nowMs - latest.recordedAtMs >= intervalMs - _dueLeewayMs;
  }

  Future<HeaderSnapshot> _pollInternal(
    TrackedSubscription subscription, {
    required SnapshotTriggerSource triggerSource,
    required bool force,
  }) async {
    final nowMs = _nowUtcMsProvider();
    if (!force &&
        await database.hasRecentOkSnapshot(
          subscription.id,
          withinMs: _dedupWindowMs,
          nowMs: nowMs,
        )) {
      final latest = await database.getLatestSnapshot(subscription.id);
      if (latest != null) {
        return latest;
      }
    }

    final settings = await database.getGlobalSettings();
    final previousValid = await database.getLatestValidSnapshot(
      subscription.id,
    );
    await _logEvent(
      eventType: SyncLogEventType.httpStarted,
      level: SyncLogLevel.success,
      source: triggerSource.storageValue,
      subscription: subscription,
      message: 'Bắt đầu tải header subscription-userinfo',
      details: 'useLocalProxy=${subscription.useLocalProxy}',
      timestampMs: nowMs,
    );
    final fetched = await _fetchHeader(subscription);
    final snapshot = _buildSnapshot(
      subscription: subscription,
      settings: settings,
      triggerSource: triggerSource,
      fetched: fetched,
    );
    final insertedId = await database.insertSnapshot(snapshot);
    final durationMs = (snapshot.recordedAtMs - snapshot.requestedAtMs).clamp(
      0,
      600000,
    );
    await _recordHeaderDiagnosticLogs(
      subscription: subscription,
      snapshot: snapshot,
      previousValid: previousValid,
      source: triggerSource.storageValue,
      durationMs: durationMs,
    );
    return snapshot.copyWith(id: insertedId);
  }

  Future<void> _recordHeaderDiagnosticLogs({
    required TrackedSubscription subscription,
    required HeaderSnapshot snapshot,
    required HeaderSnapshot? previousValid,
    required String source,
    required int durationMs,
  }) async {
    final code = snapshot.httpStatus;
    final isHttp2xx = code != null && code >= 200 && code < 300;
    if (!isHttp2xx &&
        (snapshot.status == SnapshotStatus.httpError ||
            snapshot.status == SnapshotStatus.networkError ||
            snapshot.status == SnapshotStatus.timeout)) {
      final isRevoked =
          code == 401 || code == 403 || code == 404 || code == 410;
      await _logEvent(
        eventType: SyncLogEventType.httpFailed,
        level: SyncLogLevel.error,
        source: source,
        subscription: subscription,
        message: isRevoked
            ? 'HTTP $code — Subscription có thể đã hết hạn hoặc bị thu hồi'
            : (snapshot.errorMessage ?? 'Yêu cầu HTTP thất bại'),
        durationMs: durationMs,
        timestampMs: snapshot.recordedAtMs,
      );
      return;
    }

    if (isHttp2xx) {
      await _logEvent(
        eventType: SyncLogEventType.httpSucceeded,
        level: SyncLogLevel.success,
        source: source,
        subscription: subscription,
        message: 'HTTP $code thành công',
        durationMs: durationMs,
        timestampMs: snapshot.recordedAtMs,
      );
    }

    if (snapshot.status == SnapshotStatus.missingHeader ||
        snapshot.status == SnapshotStatus.invalidHeader) {
      await _logEvent(
        eventType: SyncLogEventType.headerInvalid,
        level: snapshot.status == SnapshotStatus.missingHeader
            ? SyncLogLevel.warning
            : SyncLogLevel.error,
        source: source,
        subscription: subscription,
        message: snapshot.status == SnapshotStatus.missingHeader
            ? 'Thiếu header subscription-userinfo, không suy diễn thành 0'
            : 'Header subscription-userinfo sai định dạng',
        details: snapshot.errorMessage,
        timestampMs: snapshot.recordedAtMs,
      );
      return;
    }

    if (snapshot.status == SnapshotStatus.partialHeader) {
      await _logEvent(
        eventType: SyncLogEventType.headerInvalid,
        level: SyncLogLevel.warning,
        source: source,
        subscription: subscription,
        message: 'Header thiếu một số trường, chỉ giữ giá trị đọc được',
        details: snapshot.errorMessage,
        timestampMs: snapshot.recordedAtMs,
      );
    } else {
      await _logEvent(
        eventType: SyncLogEventType.headerValid,
        level: SyncLogLevel.success,
        source: source,
        subscription: subscription,
        message: 'Header subscription-userinfo hợp lệ',
        timestampMs: snapshot.recordedAtMs,
      );
    }

    if (previousValid != null) {
      final resetUp =
          previousValid.uploadBytes != null &&
          snapshot.uploadBytes != null &&
          snapshot.uploadBytes! < previousValid.uploadBytes!;
      final resetDown =
          previousValid.downloadBytes != null &&
          snapshot.downloadBytes != null &&
          snapshot.downloadBytes! < previousValid.downloadBytes!;
      if (resetUp || resetDown) {
        await _logEvent(
          eventType: SyncLogEventType.counterResetDetected,
          level: SyncLogLevel.warning,
          source: source,
          subscription: subscription,
          message: 'Phát hiện bộ đếm nhà cung cấp reset (không tính delta âm)',
          timestampMs: snapshot.recordedAtMs,
        );
      } else if (previousValid.uploadBytes == snapshot.uploadBytes &&
          previousValid.downloadBytes == snapshot.downloadBytes &&
          previousValid.totalBytes == snapshot.totalBytes &&
          previousValid.expireEpochSec == snapshot.expireEpochSec) {
        await _logEvent(
          eventType: SyncLogEventType.snapshotUnchanged,
          level: SyncLogLevel.success,
          source: source,
          subscription: subscription,
          message: 'Số liệu counter không thay đổi so với lần trước',
          timestampMs: snapshot.recordedAtMs,
        );
      }
    }

    if (snapshot.expireEpochSec != null &&
        snapshot.expireEpochSec! > 0 &&
        snapshot.expireEpochSec! * 1000 <= snapshot.recordedAtMs) {
      await _logEvent(
        eventType: SyncLogEventType.anomaly,
        level: SyncLogLevel.warning,
        source: source,
        subscription: subscription,
        message: 'Subscription đã quá hạn theo trường expire từ header',
        timestampMs: snapshot.recordedAtMs,
      );
    }

    if (snapshot.isUsableForTraffic) {
      await _logEvent(
        eventType: SyncLogEventType.snapshotSaved,
        level: SyncLogLevel.success,
        source: source,
        subscription: subscription,
        message:
            'Đã lưu snapshot vào lịch sử (${snapshot.status.storageValue})',
        durationMs: durationMs,
        timestampMs: snapshot.recordedAtMs,
      );
    }
  }

  Future<_FetchOutcome> _fetchHeader(TrackedSubscription subscription) async {
    final requestedAtMs = _nowUtcMsProvider();
    final ua = (subscription.userAgent?.trim().isNotEmpty ?? false)
        ? subscription.userAgent!.trim()
        : (_userAgentProvider?.call().trim().isNotEmpty ?? false)
        ? _userAgentProvider!().trim()
        : _fallbackUserAgent;

    final proxyPort = subscription.useLocalProxy
        ? _localProxyPortProvider?.call()
        : null;

    if (proxyPort != null && proxyPort > 0) {
      final proxied = await _attemptHttpGet(
        rawUrl: subscription.url,
        userAgent: ua,
        requestedAtMs: requestedAtMs,
        proxyString: 'PROXY 127.0.0.1:$proxyPort; DIRECT',
      );
      if (proxied.status != SnapshotStatus.networkError &&
          proxied.status != SnapshotStatus.timeout) {
        return proxied;
      }
    }

    return _attemptHttpGet(
      rawUrl: subscription.url,
      userAgent: ua,
      requestedAtMs: requestedAtMs,
      proxyString: 'DIRECT',
    );
  }

  Future<_FetchOutcome> _attemptHttpGet({
    required String rawUrl,
    required String userAgent,
    required int requestedAtMs,
    required String proxyString,
  }) async {
    final client = _httpClientFactory();
    client.connectionTimeout = requestTimeout;
    client.userAgent = userAgent;
    client.findProxy = (_) => proxyString;

    try {
      final target = _extractBasicAuth(rawUrl);
      final request = await client.getUrl(target.uri).timeout(requestTimeout);
      request.headers.set(HttpHeaders.userAgentHeader, userAgent);
      request.headers.set(HttpHeaders.acceptHeader, '*/*');
      request.headers.set(HttpHeaders.cacheControlHeader, 'no-cache, no-store');
      request.headers.set('Pragma', 'no-cache');
      request.headers.set(HttpHeaders.connectionHeader, 'close');
      for (final entry in target.headers.entries) {
        request.headers.set(entry.key, entry.value);
      }

      final response = await request.close().timeout(requestTimeout);
      final recordedAtMs = _nowUtcMsProvider();
      final statusCode = response.statusCode;

      if (statusCode < 200 || statusCode >= 300) {
        return _FetchOutcome(
          requestedAtMs: requestedAtMs,
          recordedAtMs: recordedAtMs,
          status: SnapshotStatus.httpError,
          httpStatus: statusCode,
          parsedHeader: null,
          errorMessage: 'HTTP $statusCode',
        );
      }

      final rawHeader = response.headers.value('subscription-userinfo');
      final parsed = SubscriptionHeaderParser.parse(rawHeader);
      return _FetchOutcome(
        requestedAtMs: requestedAtMs,
        recordedAtMs: recordedAtMs,
        status: parsed.status,
        httpStatus: statusCode,
        parsedHeader: parsed,
        errorMessage: _headerDiagnosticMessage(parsed),
      );
    } on TimeoutException catch (e) {
      return _FetchOutcome(
        requestedAtMs: requestedAtMs,
        recordedAtMs: _nowUtcMsProvider(),
        status: SnapshotStatus.timeout,
        httpStatus: null,
        parsedHeader: null,
        errorMessage: SubscriptionHeaderParser.sanitizeErrorMessage(
          e.message ?? 'Request timed out',
          secretUrl: rawUrl,
        ),
      );
    } on SocketException catch (e) {
      return _FetchOutcome(
        requestedAtMs: requestedAtMs,
        recordedAtMs: _nowUtcMsProvider(),
        status: SnapshotStatus.networkError,
        httpStatus: null,
        parsedHeader: null,
        errorMessage: SubscriptionHeaderParser.sanitizeErrorMessage(
          e.message,
          secretUrl: rawUrl,
        ),
      );
    } catch (e) {
      return _FetchOutcome(
        requestedAtMs: requestedAtMs,
        recordedAtMs: _nowUtcMsProvider(),
        status: SnapshotStatus.networkError,
        httpStatus: null,
        parsedHeader: null,
        errorMessage: SubscriptionHeaderParser.sanitizeErrorMessage(
          e.toString(),
          secretUrl: rawUrl,
        ),
      );
    } finally {
      client.close(force: true);
    }
  }

  HeaderSnapshot _buildSnapshot({
    required TrackedSubscription subscription,
    required StatsGlobalSettings settings,
    required SnapshotTriggerSource triggerSource,
    required _FetchOutcome fetched,
  }) {
    final timeConfig = subscription.resolveTimeConfig(settings);
    final parsed = fetched.parsedHeader;
    return HeaderSnapshot(
      subscriptionId: subscription.id,
      requestedAtMs: fetched.requestedAtMs,
      recordedAtMs: fetched.recordedAtMs,
      statDayKey: timeConfig.dayKeyFor(fetched.recordedAtMs),
      statHourSlot: timeConfig.hourSlotFor(fetched.recordedAtMs),
      triggerSource: triggerSource,
      status: fetched.status,
      httpStatus: fetched.httpStatus,
      rawHeader: parsed?.rawHeader,
      uploadBytes: parsed?.uploadBytes,
      downloadBytes: parsed?.downloadBytes,
      totalBytes: parsed?.totalBytes,
      expireEpochSec: parsed?.expireEpochSec,
      errorMessage: fetched.errorMessage,
    );
  }

  String? _headerDiagnosticMessage(ParsedSubscriptionHeader parsed) {
    return switch (parsed.status) {
      SnapshotStatus.missingHeader => 'Missing subscription-userinfo header',
      SnapshotStatus.partialHeader =>
        'Partial header: missing=${parsed.missingFields.join(',')}, '
            'invalid=${parsed.invalidFields.join(',')}',
      SnapshotStatus.invalidHeader => 'Invalid subscription-userinfo header',
      _ => null,
    };
  }

  ({Uri uri, Map<String, String> headers}) _extractBasicAuth(String rawUrl) {
    final uri = Uri.parse(rawUrl.trim());
    if (uri.userInfo.isEmpty) {
      return (uri: uri, headers: const <String, String>{});
    }
    final credentials = uri.userInfo
        .split(':')
        .map((part) {
          try {
            return Uri.decodeComponent(part);
          } on ArgumentError {
            return part;
          }
        })
        .join(':');
    return (
      uri: uri.replace(userInfo: ''),
      headers: <String, String>{
        HttpHeaders.authorizationHeader:
            'Basic ${base64.encode(utf8.encode(credentials))}',
      },
    );
  }
}

class _FetchOutcome {
  const _FetchOutcome({
    required this.requestedAtMs,
    required this.recordedAtMs,
    required this.status,
    required this.httpStatus,
    required this.parsedHeader,
    required this.errorMessage,
  });

  final int requestedAtMs;
  final int recordedAtMs;
  final SnapshotStatus status;
  final int? httpStatus;
  final ParsedSubscriptionHeader? parsedHeader;
  final String? errorMessage;
}
