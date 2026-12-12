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
    Future<void> Function(Duration)? delayFn,
    this.requestTimeout = const Duration(seconds: 15),
  }) : _httpClientFactory = httpClientFactory ?? HttpClient.new,
       _userAgentProvider = userAgentProvider,
       _localProxyPortProvider = localProxyPortProvider,
       _nowUtcMsProvider = nowUtcMsProvider ?? _defaultNowMs,
       _delayFn = delayFn ?? Future<void>.delayed;

  final StatsDatabase database;
  final HttpClient Function() _httpClientFactory;
  final String Function()? _userAgentProvider;
  final int? Function()? _localProxyPortProvider;
  final int Function() _nowUtcMsProvider;
  final Future<void> Function(Duration) _delayFn;
  final Duration requestTimeout;

  final Map<String, Future<HeaderSnapshot>> _inFlight =
      <String, Future<HeaderSnapshot>>{};

  static const String fallbackMetaUserAgent = 'ClashMeta/1.19.0';
  static const int _dedupWindowMs = 30000;
  static const int _dueLeewayMs = 60000;
  static const Duration _fallback403Delay = Duration(milliseconds: 1200);

  int _logSeq = 0;

  static int _defaultNowMs() => DateTime.now().toUtc().millisecondsSinceEpoch;

  static String fallbackUserAgentFor(String primaryUa) {
    final lower = primaryUa.toLowerCase();
    if (lower.contains('verge') || lower.contains('flclash')) {
      return fallbackMetaUserAgent;
    }
    return StatsGlobalSettings.defaultCleanUserAgent;
  }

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
    bool autoResolveName = false,
  }) {
    final existing = _inFlight[subscription.id];
    if (existing != null) {
      return existing;
    }

    final future = _pollInternal(
      subscription,
      triggerSource: triggerSource,
      force: force,
      autoResolveName: autoResolveName,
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
    var requestIndex = 0;
    for (final subscription in subscriptions) {
      if (!force && !await _isDue(subscription)) {
        continue;
      }
      if (requestIndex > 0 && settings.interRequestDelayMs > 0) {
        await _delayFn(Duration(milliseconds: settings.interRequestDelayMs));
      }
      final snapshot = await pollSubscription(
        subscription,
        triggerSource: triggerSource,
        force: force,
      );
      results.add(snapshot);
      requestIndex++;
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
    bool autoResolveName = false,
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
    final fetched = await _fetchHeader(subscription, settings);
    var effectiveSub = subscription;
    if (autoResolveName &&
        fetched.resolvedName != null &&
        fetched.resolvedName!.trim().isNotEmpty &&
        fetched.resolvedName!.trim() != subscription.name) {
      effectiveSub = subscription.copyWith(
        name: fetched.resolvedName!.trim(),
        updatedAtMs: fetched.recordedAtMs,
      );
      await database.upsertSubscription(effectiveSub);
    }
    if (fetched.usedFallbackUa) {
      final ok =
          fetched.httpStatus != null &&
          fetched.httpStatus! >= 200 &&
          fetched.httpStatus! < 300;
      await _logEvent(
        eventType: SyncLogEventType.http403Fallback,
        level: ok ? SyncLogLevel.success : SyncLogLevel.warning,
        source: triggerSource.storageValue,
        subscription: subscription,
        message: ok
            ? 'HTTP 403 đã tự động thử lại bằng User-Agent dự phòng và thành công'
            : 'HTTP 403 dù đã thử User-Agent dự phòng',
        details:
            'fallbackUa=${fetched.effectiveUa}, waf=${fetched.wafDetected}',
        timestampMs: fetched.recordedAtMs,
      );
    }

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
      subscription: effectiveSub,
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
            ? (snapshot.errorMessage?.contains('WAF') == true
                  ? 'HTTP $code — Bị WAF/Cloudflare chặn tạm thời'
                  : 'HTTP $code — Subscription có thể đã hết hạn hoặc bị thu hồi')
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

  Future<_FetchOutcome> _fetchHeader(
    TrackedSubscription subscription,
    StatsGlobalSettings settings,
  ) async {
    final ua = (subscription.userAgent?.trim().isNotEmpty ?? false)
        ? subscription.userAgent!.trim()
        : (settings.defaultUserAgent.trim().isNotEmpty)
        ? settings.defaultUserAgent.trim()
        : (_userAgentProvider?.call().trim().isNotEmpty ?? false)
        ? _userAgentProvider!().trim()
        : StatsGlobalSettings.defaultCleanUserAgent;

    final first = await _fetchWithOptionalProxy(subscription, ua);
    if (first.httpStatus == 403 && settings.retry403WithFallbackUa) {
      final fallbackUa = fallbackUserAgentFor(ua);
      if (fallbackUa != ua) {
        await _delayFn(_fallback403Delay);
        final retried = await _fetchWithOptionalProxy(subscription, fallbackUa);
        return retried.copyWith(usedFallbackUa: true);
      }
    }
    return first;
  }

  Future<_FetchOutcome> _fetchWithOptionalProxy(
    TrackedSubscription subscription,
    String ua,
  ) async {
    final requestedAtMs = _nowUtcMsProvider();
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
      request.headers.set(HttpHeaders.acceptEncodingHeader, 'gzip');
      request.headers.set(HttpHeaders.connectionHeader, 'close');
      for (final entry in target.headers.entries) {
        request.headers.set(entry.key, entry.value);
      }

      final response = await request.close().timeout(requestTimeout);
      final recordedAtMs = _nowUtcMsProvider();
      final statusCode = response.statusCode;
      final serverHeader = response.headers.value('server');
      final wafDetected = _detectWaf(response.headers, serverHeader);

      if (statusCode < 200 || statusCode >= 300) {
        return _FetchOutcome(
          requestedAtMs: requestedAtMs,
          recordedAtMs: recordedAtMs,
          status: SnapshotStatus.httpError,
          httpStatus: statusCode,
          parsedHeader: null,
          errorMessage: (statusCode == 403 && wafDetected)
              ? 'HTTP 403 (WAF/Cloudflare)'
              : 'HTTP $statusCode',
          wafDetected: wafDetected,
          usedFallbackUa: false,
          effectiveUa: userAgent,
        );
      }

      final rawHeader = response.headers.value('subscription-userinfo');
      final parsed = SubscriptionHeaderParser.parse(rawHeader);
      final resolvedName =
          SubscriptionHeaderParser.extractSubscriptionNameFromHeaders(
            contentDisposition: response.headers.value('content-disposition'),
            profileTitle: response.headers.value('profile-title'),
            fallbackUrl: rawUrl,
          );
      return _FetchOutcome(
        requestedAtMs: requestedAtMs,
        recordedAtMs: recordedAtMs,
        status: parsed.status,
        httpStatus: statusCode,
        parsedHeader: parsed,
        errorMessage: _headerDiagnosticMessage(parsed),
        wafDetected: wafDetected,
        usedFallbackUa: false,
        effectiveUa: userAgent,
        resolvedName: resolvedName,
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
        wafDetected: false,
        usedFallbackUa: false,
        effectiveUa: userAgent,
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
        wafDetected: false,
        usedFallbackUa: false,
        effectiveUa: userAgent,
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
        wafDetected: false,
        usedFallbackUa: false,
        effectiveUa: userAgent,
      );
    } finally {
      client.close(force: true);
    }
  }

  bool _detectWaf(HttpHeaders headers, String? serverHeader) {
    if ((headers.value('cf-ray') ?? '').trim().isNotEmpty) return true;
    if ((headers.value('cf-mitigated') ?? '').trim().isNotEmpty) return true;
    if ((headers.value('x-waf-event-info') ?? '').trim().isNotEmpty) {
      return true;
    }
    final lower = (serverHeader ?? '').toLowerCase();
    return lower.contains('cloudflare') ||
        lower.contains('waf') ||
        lower.contains('ddos');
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
    required this.wafDetected,
    required this.usedFallbackUa,
    required this.effectiveUa,
    this.resolvedName,
  });

  final int requestedAtMs;
  final int recordedAtMs;
  final SnapshotStatus status;
  final int? httpStatus;
  final ParsedSubscriptionHeader? parsedHeader;
  final String? errorMessage;
  final bool wafDetected;
  final bool usedFallbackUa;
  final String effectiveUa;
  final String? resolvedName;

  _FetchOutcome copyWith({bool? usedFallbackUa}) {
    return _FetchOutcome(
      requestedAtMs: requestedAtMs,
      recordedAtMs: recordedAtMs,
      status: status,
      httpStatus: httpStatus,
      parsedHeader: parsedHeader,
      errorMessage: errorMessage,
      wafDetected: wafDetected,
      usedFallbackUa: usedFallbackUa ?? this.usedFallbackUa,
      effectiveUa: effectiveUa,
      resolvedName: resolvedName,
    );
  }
}
