import 'dart:io';

import 'package:fl_clash/features/subscription_stats/subscription_stats.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late StatsDatabase db;
  late HttpServer server;
  late int requestCount;
  String? nextHeaderValue;
  String? nextProfileTitle;
  String? nextContentDisposition;
  int nextStatusCode = 200;
  String? lastAuthHeader;
  String? lastUserAgent;

  setUp(() async {
    db = StatsDatabase.memory();
    requestCount = 0;
    nextHeaderValue =
        'upload=1024; download=2048; total=1048576; expire=1798732800';
    nextProfileTitle = null;
    nextContentDisposition = null;
    nextStatusCode = 200;
    lastAuthHeader = null;
    lastUserAgent = null;

    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((HttpRequest req) async {
      requestCount += 1;
      lastAuthHeader = req.headers.value(HttpHeaders.authorizationHeader);
      lastUserAgent = req.headers.value(HttpHeaders.userAgentHeader);
      req.response.statusCode = nextStatusCode;
      if (nextHeaderValue != null) {
        req.response.headers.set('subscription-userinfo', nextHeaderValue!);
      }
      if (nextProfileTitle != null) {
        req.response.headers.set('profile-title', nextProfileTitle!);
      }
      if (nextContentDisposition != null) {
        req.response.headers.set(
          'content-disposition',
          nextContentDisposition!,
        );
      }
      req.response.write('proxies:\n  - name: test');
      await req.response.close();
    });
  });

  tearDown(() async {
    await server.close(force: true);
    await db.close();
  });

  TrackedSubscription makeSub({
    String id = 'sub-1',
    int? profileId,
    String? url,
  }) {
    final now = DateTime.utc(2026, 12, 9, 0, 0).millisecondsSinceEpoch;
    return TrackedSubscription(
      id: id,
      source: profileId == null
          ? TrackedSubscriptionSource.standaloneUrl
          : TrackedSubscriptionSource.linkedProfile,
      profileId: profileId,
      name: 'Provider',
      url: url ?? 'http://127.0.0.1:${server.port}/sub?token=secret',
      createdAtMs: now,
      updatedAtMs: now,
    );
  }

  group('SubscriptionStatsPoller', () {
    test(
      'fetches valid subscription-userinfo header and persists snapshot',
      () async {
        final sub = makeSub();
        await db.upsertSubscription(sub);

        final poller = SubscriptionStatsPoller(
          database: db,
          userAgentProvider: () => 'FlclashHg/1.0',
          nowUtcMsProvider: () =>
              DateTime.utc(2026, 12, 8, 16, 30).millisecondsSinceEpoch,
        );

        final snap = await poller.pollSubscription(sub, force: true);
        expect(snap.id, isNotNull);
        expect(snap.status, SnapshotStatus.ok);
        expect(snap.uploadBytes, 1024);
        expect(snap.downloadBytes, 2048);
        expect(snap.totalBytes, 1048576);
        expect(snap.statDayKey, '2026-12-09');
        expect(snap.statHourSlot, 0);
        expect(lastUserAgent, 'clash-verge/v2.0.0');
      },
    );

    test(
      'handles missing header, partial header, and HTTP error safely',
      () async {
        final sub = makeSub();
        await db.upsertSubscription(sub);
        final poller = SubscriptionStatsPoller(database: db);

        nextHeaderValue = null;
        final missing = await poller.pollSubscription(sub, force: true);
        expect(missing.status, SnapshotStatus.missingHeader);
        expect(missing.uploadBytes, isNull);

        nextHeaderValue = 'download=4096';
        final partial = await poller.pollSubscription(sub, force: true);
        expect(partial.status, SnapshotStatus.partialHeader);
        expect(partial.uploadBytes, isNull);
        expect(partial.downloadBytes, 4096);

        nextStatusCode = 403;
        nextHeaderValue = null;
        final httpErr = await poller.pollSubscription(sub, force: true);
        expect(httpErr.status, SnapshotStatus.httpError);
        expect(httpErr.httpStatus, 403);
        expect(httpErr.errorMessage, 'HTTP 403');
      },
    );

    test(
      'extracts Basic auth from userInfo without leaking credentials',
      () async {
        final sub = makeSub(
          url:
              'http://user1:pass%40word@127.0.0.1:${server.port}/sub?token=abc',
        );
        await db.upsertSubscription(sub);

        final poller = SubscriptionStatsPoller(database: db);
        final snap = await poller.pollSubscription(sub, force: true);
        expect(snap.status, SnapshotStatus.ok);
        expect(lastAuthHeader, startsWith('Basic '));
      },
    );

    test(
      'deduplicates concurrent in-flight calls and 30s non-forced calls',
      () async {
        final sub = makeSub();
        await db.upsertSubscription(sub);

        var clockMs = DateTime.utc(2026, 12, 9, 1, 0).millisecondsSinceEpoch;
        final poller = SubscriptionStatsPoller(
          database: db,
          nowUtcMsProvider: () => clockMs,
        );

        final concurrent =
            await Future.wait<HeaderSnapshot>(<Future<HeaderSnapshot>>[
              poller.pollSubscription(sub, force: true),
              poller.pollSubscription(sub, force: true),
            ]);
        expect(requestCount, 1);
        expect(concurrent[0].id, concurrent[1].id);

        clockMs += 10000;
        await poller.pollSubscription(
          sub,
          triggerSource: SnapshotTriggerSource.foreground,
          force: false,
        );
        expect(requestCount, 1);

        await poller.pollSubscription(
          sub,
          triggerSource: SnapshotTriggerSource.manual,
          force: true,
        );
        expect(requestCount, 2);
      },
    );

    test(
      'records snapshot from manual profile update for linked profile',
      () async {
        final sub = makeSub(id: 'profile:42', profileId: 42);
        await db.upsertSubscription(sub);

        final poller = SubscriptionStatsPoller(
          database: db,
          nowUtcMsProvider: () =>
              DateTime.utc(2026, 12, 9, 2, 0).millisecondsSinceEpoch,
        );
        final recorded = await poller.recordFromProfileUpdate(
          profileId: 42,
          url: sub.url,
          rawHeader: 'upload=50; download=150; total=1000; expire=0',
        );
        expect(recorded, isNotNull);
        expect(recorded!.triggerSource, SnapshotTriggerSource.profileUpdate);
        expect(recorded.downloadBytes, 150);

        final unlinked = await poller.recordFromProfileUpdate(
          profileId: 999,
          url: sub.url,
          rawHeader: 'upload=50; download=150; total=1000; expire=0',
        );
        expect(unlinked, isNull);
      },
    );

    test(
      'records diagnostic logs for success, reset, unchanged, and HTTP failure without secret leaks',
      () async {
        final sub = makeSub();
        await db.upsertSubscription(sub);
        var nowMs = DateTime.utc(2026, 12, 10, 0, 0).millisecondsSinceEpoch;
        final poller = SubscriptionStatsPoller(
          database: db,
          nowUtcMsProvider: () => nowMs,
          delayFn: (_) async {},
        );

        nextHeaderValue = 'upload=1000; download=2000; total=10000; expire=0';
        await poller.pollSubscription(sub, force: true);

        nowMs += 60000;
        await poller.pollSubscription(sub, force: true);

        nowMs += 60000;
        nextHeaderValue = 'upload=100; download=200; total=10000; expire=0';
        await poller.pollSubscription(sub, force: true);

        nowMs += 60000;
        nextStatusCode = 403;
        nextHeaderValue = null;
        await poller.pollSubscription(sub, force: true);

        final logs = await db.getSyncLogs();
        final eventTypes = logs.map((e) => e.eventType).toSet();
        expect(eventTypes, contains(SyncLogEventType.httpStarted));
        expect(eventTypes, contains(SyncLogEventType.httpSucceeded));
        expect(eventTypes, contains(SyncLogEventType.snapshotSaved));
        expect(eventTypes, contains(SyncLogEventType.snapshotUnchanged));
        expect(eventTypes, contains(SyncLogEventType.counterResetDetected));
        expect(eventTypes, contains(SyncLogEventType.httpFailed));
        for (final entry in logs) {
          expect(entry.message, isNot(contains('token=secret')));
        }
      },
    );

    test(
      'uses clean User-Agent without cache-busting headers and recovers HTTP 403 via fallback UA',
      () async {
        var reqIndex = 0;
        final seenUserAgents = <String>[];
        final seenHeaders = <HttpHeaders>[];
        final delays = <Duration>[];

        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(server.close);
        server.listen((req) async {
          seenUserAgents.add(
            req.headers.value(HttpHeaders.userAgentHeader) ?? '',
          );
          seenHeaders.add(req.headers);
          if (reqIndex == 0) {
            req.response.statusCode = 403;
            req.response.headers.set('server', 'cloudflare');
            req.response.headers.set('cf-ray', 'abc123');
          } else {
            req.response.statusCode = 200;
            req.response.headers.set(
              'subscription-userinfo',
              'upload=1024; download=2048; total=10240; expire=0',
            );
          }
          reqIndex++;
          await req.response.close();
        });

        final sub1 = makeSub(
          id: 'sub-403-ok',
        ).copyWith(url: 'http://127.0.0.1:${server.port}/sub1');
        final sub2 = makeSub(id: 'sub-403-paced').copyWith(
          name: 'Sub Two',
          url: 'http://127.0.0.1:${server.port}/sub2',
        );
        await db.upsertSubscription(sub1);
        await db.upsertSubscription(sub2);
        await db.saveGlobalSettings(
          const StatsGlobalSettings(
            retry403WithFallbackUa: true,
            interRequestDelayMs: 650,
          ),
        );

        final poller = SubscriptionStatsPoller(
          database: db,
          delayFn: (d) async => delays.add(d),
        );
        final results = await poller.pollAllEnabled(force: true);
        expect(results.length, 2);
        expect(results.first.status, SnapshotStatus.ok);
        expect(results.first.downloadBytes, 2048);
        expect(seenUserAgents, <String>[
          'clash-verge/v2.0.0',
          'ClashMeta/1.19.0',
          'clash-verge/v2.0.0',
        ]);
        expect(seenHeaders.first.value('pragma'), isNull);
        expect(seenHeaders.first.value('cache-control'), isNull);
        expect(delays, contains(const Duration(milliseconds: 1200)));
        expect(delays, contains(const Duration(milliseconds: 650)));

        final logs = await db.getSyncLogs();
        expect(
          logs.any((l) => l.eventType == SyncLogEventType.http403Fallback),
          isTrue,
        );
      },
    );

    test(
      'autoResolveName updates subscription name from headers while manual mode keeps custom name',
      () async {
        final subAuto = makeSub(
          id: 'sub-auto-name',
        ).copyWith(name: '127.0.0.1');
        final subManual = makeSub(
          id: 'sub-manual-name',
        ).copyWith(name: 'Custom Name');
        await db.upsertSubscription(subAuto);
        await db.upsertSubscription(subManual);

        nextProfileTitle = 'base64:S2l0dHkgTmV0d29yaw==';
        nextContentDisposition = 'attachment; filename="fallback.yaml"';

        final poller = SubscriptionStatsPoller(database: db);
        await poller.pollSubscription(
          subAuto,
          force: true,
          autoResolveName: true,
        );
        await poller.pollSubscription(
          subManual,
          force: true,
          autoResolveName: false,
        );

        expect(
          (await db.getSubscription('sub-auto-name'))?.name,
          'Kitty Network',
        );
        expect(
          (await db.getSubscription('sub-manual-name'))?.name,
          'Custom Name',
        );
      },
    );
  });
}
