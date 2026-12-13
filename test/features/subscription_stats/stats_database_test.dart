import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:fl_clash/features/subscription_stats/subscription_stats.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  late StatsDatabase db;

  setUp(() {
    db = StatsDatabase.memory();
  });

  tearDown(() async {
    await db.close();
  });

  TrackedSubscription makeSub({
    String id = 'sub-1',
    int retentionDays = 30,
    int? billingCycleMonths,
    int? monthlyResetDay,
  }) {
    return TrackedSubscription(
      id: id,
      source: TrackedSubscriptionSource.standaloneUrl,
      name: 'Origin Node',
      url: 'https://provider.example.com/sub?token=secret123',
      retentionDays: retentionDays,
      billingCycleMonths: billingCycleMonths,
      monthlyResetDay: monthlyResetDay,
      createdAtMs: 1000,
      updatedAtMs: 1000,
    );
  }

  HeaderSnapshot makeSnapshot({
    String subscriptionId = 'sub-1',
    required int recordedAtMs,
    SnapshotStatus status = SnapshotStatus.ok,
    SnapshotTriggerSource triggerSource = SnapshotTriggerSource.workmanager,
    int? upload = 100,
    int? download = 200,
  }) {
    const config = StatsTimeConfig();
    return HeaderSnapshot(
      subscriptionId: subscriptionId,
      requestedAtMs: recordedAtMs - 50,
      recordedAtMs: recordedAtMs,
      statDayKey: config.dayKeyFor(recordedAtMs),
      statHourSlot: config.hourSlotFor(recordedAtMs),
      triggerSource: triggerSource,
      status: status,
      httpStatus: status == SnapshotStatus.ok ? 200 : 502,
      uploadBytes: upload,
      downloadBytes: download,
      totalBytes: 100000,
      expireEpochSec: 0,
    );
  }

  group('StatsDatabase', () {
    test('persists and loads admin-configurable global settings', () async {
      final defaults = await db.getGlobalSettings();
      expect(defaults.tzOffsetMinutes, 480);
      expect(defaults.defaultIntervalMinutes, 60);

      final updated = defaults.copyWith(
        tzOffsetMinutes: 420,
        dayStartMinute: 30,
        defaultIntervalMinutes: 30,
        unitSystem: TrafficUnitSystem.decimal1000,
        displayMode: TrafficDisplayMode.gbOnly,
      );
      await db.saveGlobalSettings(updated);

      final loaded = await db.getGlobalSettings();
      expect(loaded, updated);
      expect(loaded.displayMode, TrafficDisplayMode.gbOnly);
    });

    test('supports subscription CRUD, masking, and cascade delete', () async {
      final sub = makeSub();
      await db.upsertSubscription(sub);
      expect(sub.maskedUrl, 'https://provider.example.com/***');

      final fetched = await db.getSubscription('sub-1');
      expect(fetched, sub);

      await db.insertSnapshot(makeSnapshot(recordedAtMs: 10000));
      expect((await db.getSnapshots('sub-1')).length, 1);

      await db.deleteSubscription('sub-1');
      expect(await db.getSubscription('sub-1'), isNull);
      expect(await db.getSnapshots('sub-1'), isEmpty);
    });

    test('detects recent ok snapshot for 30s dedup window', () async {
      await db.upsertSubscription(makeSub());
      await db.insertSnapshot(makeSnapshot(recordedAtMs: 100000));

      expect(
        await db.hasRecentOkSnapshot('sub-1', withinMs: 30000, nowMs: 120000),
        isTrue,
      );
      expect(
        await db.hasRecentOkSnapshot('sub-1', withinMs: 30000, nowMs: 135000),
        isFalse,
      );
    });

    test(
      'prunes expired snapshots while preserving latest valid anchor',
      () async {
        await db.upsertSubscription(makeSub(retentionDays: 7));
        final now = DateTime.utc(2026, 12, 9, 0, 0).millisecondsSinceEpoch;
        final veryOld = now - 60 * StatsTimeConfig.msPerDay;

        // Only one very old valid snapshot exists -> must NOT be deleted (anchor).
        final anchorId = await db.insertSnapshot(
          makeSnapshot(recordedAtMs: veryOld, upload: 500, download: 900),
        );
        // Old error snapshot -> should be deleted.
        await db.insertSnapshot(
          makeSnapshot(
            recordedAtMs: veryOld + 1000,
            status: SnapshotStatus.httpError,
            upload: null,
            download: null,
          ),
        );

        final deleted = await db.pruneOldSnapshots(nowMs: now);
        expect(deleted, 1);
        final remaining = await db.getSnapshots('sub-1');
        expect(remaining.length, 1);
        expect(remaining.first.id, anchorId);
      },
    );

    test(
      'recomputes stat keys cleanly when admin changes UTC offset',
      () async {
        await db.upsertSubscription(makeSub());
        final t = DateTime.utc(2026, 12, 8, 16, 30).millisecondsSinceEpoch;
        await db.insertSnapshot(makeSnapshot(recordedAtMs: t));

        final initial = (await db.getSnapshots('sub-1')).single;
        expect(initial.statDayKey, '2026-12-09');
        expect(initial.statHourSlot, 0);

        final settingsUtc7 = const StatsGlobalSettings().copyWith(
          tzOffsetMinutes: 420,
        );
        final changed = await db.recomputeAllStatKeys(settingsUtc7);
        expect(changed, 1);

        final updated = (await db.getSnapshots('sub-1')).single;
        expect(updated.statDayKey, '2026-12-08');
        expect(updated.statHourSlot, 23);
      },
    );

    test('exports and imports JSON without duplicating snapshots', () async {
      await db.upsertSubscription(
        makeSub(billingCycleMonths: 12, monthlyResetDay: 15),
      );
      await db.insertSnapshot(makeSnapshot(recordedAtMs: 50000));
      final payload = await db.exportToJson();

      final targetDb = StatsDatabase.memory();
      addTearDown(targetDb.close);

      final firstImport = await targetDb.importFromJson(payload);
      final secondImport = await targetDb.importFromJson(payload);
      expect(firstImport, 1);
      expect(secondImport, 0);
      expect((await targetDb.getSnapshots('sub-1')).length, 1);
      final imported = await targetDb.getSubscription('sub-1');
      expect(imported?.billingCycleMonths, 12);
      expect(imported?.monthlyResetDay, 15);
    });

    test(
      'inserts pending snapshots idempotently and skips deleted subscriptions',
      () async {
        await db.upsertSubscription(makeSub(id: 'sub-1'));
        final s1 = makeSnapshot(subscriptionId: 'sub-1', recordedAtMs: 50000);
        final deletedSubSnap = makeSnapshot(
          subscriptionId: 'sub-deleted',
          recordedAtMs: 51000,
        );

        final first = await db.insertPendingSnapshots(<HeaderSnapshot>[
          s1,
          deletedSubSnap,
        ]);
        final second = await db.insertPendingSnapshots(<HeaderSnapshot>[s1]);
        expect(first, 1);
        expect(second, 0);
        expect((await db.getSnapshots('sub-1')).length, 1);
        expect(await db.getSnapshots('sub-deleted'), isEmpty);
      },
    );

    test('persists last prune timestamp', () async {
      expect(await db.getLastPruneAtMs(), isNull);
      await db.setLastPruneAtMs(123456789);
      expect(await db.getLastPruneAtMs(), 123456789);
    });

    test(
      'recovers automatically when database file on disk is corrupt',
      () async {
        driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
        final tempDir = await Directory.systemTemp.createTemp(
          'flclash_stats_corrupt_',
        );
        addTearDown(() async {
          if (await tempDir.exists()) {
            await tempDir.delete(recursive: true);
          }
        });

        final dbFile = File(p.join(tempDir.path, 'subscription_stats.sqlite'));
        await dbFile.writeAsString('not-a-valid-sqlite-database-file');
        await File('${dbFile.path}-wal').writeAsString('corrupt-wal');
        await File('${dbFile.path}-shm').writeAsString('corrupt-shm');

        final fileDb = StatsDatabase.onFile(dbFile);
        addTearDown(fileDb.close);

        final sub = makeSub(id: 'recovered-1');
        await fileDb.upsertSubscription(sub);
        final loaded = await fileDb.getAllSubscriptions();
        expect(loaded, <TrackedSubscription>[sub]);
      },
    );

    test(
      'preserves valid database across reopen without wiping data',
      () async {
        driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
        final tempDir = await Directory.systemTemp.createTemp(
          'flclash_stats_persist_',
        );
        addTearDown(() async {
          if (await tempDir.exists()) {
            await tempDir.delete(recursive: true);
          }
        });

        final dbFile = File(p.join(tempDir.path, 'subscription_stats.sqlite'));
        final db1 = StatsDatabase.onFile(dbFile);
        final sub = makeSub(id: 'persist-1');
        await db1.upsertSubscription(sub);
        await db1.insertSnapshot(
          makeSnapshot(subscriptionId: 'persist-1', recordedAtMs: 20000),
        );
        await db1.close();

        final db2 = StatsDatabase.onFile(dbFile);
        addTearDown(db2.close);
        expect(await db2.getAllSubscriptions(), <TrackedSubscription>[sub]);
        expect((await db2.getSnapshots('persist-1')).length, 1);
      },
    );

    test(
      'persists sync_logs across reopen, enforces 300 cap, sanitizes URLs, and clearSyncLogs preserves snapshots',
      () async {
        driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
        final tempDir = await Directory.systemTemp.createTemp(
          'flclash_stats_logs_',
        );
        addTearDown(() async {
          if (await tempDir.exists()) {
            await tempDir.delete(recursive: true);
          }
        });

        final dbFile = File(p.join(tempDir.path, 'subscription_stats.sqlite'));
        final db1 = StatsDatabase.onFile(dbFile);
        final sub = makeSub(id: 'sub-logs');
        await db1.upsertSubscription(sub);
        await db1.insertSnapshot(
          makeSnapshot(subscriptionId: 'sub-logs', recordedAtMs: 25000),
        );

        final batch = <SyncLogEntry>[
          for (var i = 1; i <= StatsDatabase.maxSyncLogs + 25; i++)
            SyncLogEntry(
              id: 'id-$i',
              timestampMs: 1000 + i,
              eventType: SyncLogEventType.httpSucceeded,
              level: SyncLogLevel.success,
              source: 'worker',
              subscriptionId: 'sub-logs',
              subscriptionName: 'Origin Node',
              message:
                  'Sync #$i https://provider.example.com/sub?token=secret123',
            ),
        ];
        await db1.insertSyncLogsBatch(
          batch,
          secretUrl: 'https://provider.example.com/sub?token=secret123',
        );
        await db1.close();

        final db2 = StatsDatabase.onFile(dbFile);
        addTearDown(db2.close);
        final logs = await db2.getSyncLogs();
        expect(logs.length, StatsDatabase.maxSyncLogs);
        expect(logs.first.timestampMs, 1000 + StatsDatabase.maxSyncLogs + 25);
        expect(logs.first.message, isNot(contains('secret123')));

        await db2.clearSyncLogs();
        expect(await db2.getSyncLogs(), isEmpty);
        expect((await db2.getSnapshots('sub-logs')).length, 1);
      },
    );

    test(
      'persists syncLogRetentionHours & notifyOnAutoSync, prunes stale logs, and exports/imports settings',
      () async {
        driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
        final tempDir = await Directory.systemTemp.createTemp(
          'flclash_stats_v3_',
        );
        addTearDown(() async {
          if (await tempDir.exists()) {
            await tempDir.delete(recursive: true);
          }
        });

        final dbFile = File(p.join(tempDir.path, 'subscription_stats.sqlite'));
        final db1 = StatsDatabase.onFile(dbFile);
        expect((await db.getGlobalSettings()).exactAlarmEnabled, isTrue);
        const settings = StatsGlobalSettings(
          exactAlarmEnabled: false,
          tzOffsetMinutes: 420,
          syncLogRetentionHours: 48,
        );
        await db1.saveGlobalSettings(settings);
        final sub = makeSub(id: 'sub-notify').copyWith(notifyOnAutoSync: true);
        await db1.upsertSubscription(sub);
        await db1.insertSnapshot(
          makeSnapshot(subscriptionId: 'sub-notify', recordedAtMs: 50000),
        );

        final nowMs = DateTime.utc(2026, 12, 10, 12, 0).millisecondsSinceEpoch;
        final staleMs = nowMs - 49 * StatsTimeConfig.msPerHour;
        final freshMs = nowMs - 2 * StatsTimeConfig.msPerHour;
        await db1.insertSyncLogsBatch(<SyncLogEntry>[
          SyncLogEntry(
            id: 'old-log',
            timestampMs: staleMs,
            eventType: SyncLogEventType.workerFinished,
            level: SyncLogLevel.success,
            source: 'worker',
            message: 'Old log',
          ),
          SyncLogEntry(
            id: 'new-log',
            timestampMs: freshMs,
            eventType: SyncLogEventType.workerFinished,
            level: SyncLogLevel.success,
            source: 'worker',
            message: 'Recent log',
          ),
        ]);
        await db1.pruneSyncLogs(nowMs: nowMs);

        final remainingLogs = await db1.getSyncLogs();
        expect(remainingLogs.map((e) => e.id).toList(), <String>['new-log']);
        expect((await db1.getSnapshots('sub-notify')).length, 1);

        final exported = await db1.exportToJson();
        await db1.close();

        final dbImport = StatsDatabase.memory();
        addTearDown(dbImport.close);
        final importedCount = await dbImport.importFromJson(exported);
        expect(importedCount, 1);
        final restoredSettings = await dbImport.getGlobalSettings();
        expect(restoredSettings.exactAlarmEnabled, isFalse);
        expect(restoredSettings.tzOffsetMinutes, 420);
        expect(restoredSettings.syncLogRetentionHours, 48);
        final restoredSubs = await dbImport.getAllSubscriptions();
        expect(restoredSubs.single.notifyOnAutoSync, isTrue);

        // Verify legacy DB missing notify_on_auto_sync upgrades cleanly on reopen.
        final legacyDb = StatsDatabase.onFile(dbFile);
        await legacyDb.customStatement(
          'ALTER TABLE tracked_subscriptions DROP COLUMN notify_on_auto_sync',
        );
        await legacyDb.close();

        final upgradedDb = StatsDatabase.onFile(dbFile);
        addTearDown(upgradedDb.close);
        final upgradedSubs = await upgradedDb.getAllSubscriptions();
        expect(upgradedSubs.single.id, 'sub-notify');
        expect(upgradedSubs.single.notifyOnAutoSync, isFalse);
      },
    );

    test(
      'normalizeSubscriptionUrl, legacy v1 JSON import deduplication by URL, and per-sub clearSyncLogs',
      () async {
        expect(
          normalizeSubscriptionUrl(
            'HTTPS://Provider.Example.COM:443/api/v1/sub?OwO=AbC123#frag',
          ),
          'https://provider.example.com/api/v1/sub?OwO=AbC123',
        );

        await db.upsertSubscription(
          const TrackedSubscription(
            id: 'profile:100',
            source: TrackedSubscriptionSource.linkedProfile,
            profileId: 100,
            name: 'Old Local Name',
            url: 'https://panel.example.net/api/v1/owo?OwO=CaseToken123',
            createdAtMs: 1000,
            updatedAtMs: 1000,
          ),
        );

        // Legacy v1 payload (without newer keys such as exactAlarmEnabled)
        final legacyV1Payload = <String, Object?>{
          'version': 1,
          'exportedAtMs': 1796962728121,
          'settings': <String, Object?>{
            'autoSyncEnabled': true,
            'defaultIntervalMinutes': 60,
            'tzOffsetMinutes': 420,
            'dayStartMinute': 0,
            'unitSystem': 'binary1024',
            'displayMode': 'hybrid',
            'defaultRetentionDays': 180,
            'syncLogRetentionHours': 168,
          },
          'subscriptions': <Map<String, Object?>>[
            <String, Object?>{
              'id': 'profile:999',
              'source': 'linkedProfile',
              'profileId': 999,
              'name': 'Renamed Backup Name',
              'url': 'https://panel.example.net/api/v1/owo?OwO=CaseToken123',
              'userAgent': null,
              'useLocalProxy': false,
              'enabled': true,
              'notifyOnAutoSync': true,
              'intervalMinutes': 60,
              'tzOffsetMinutesOverride': null,
              'dayStartMinuteOverride': null,
              'retentionDays': 180,
              'createdAtMs': 1796895797523,
              'updatedAtMs': 1796960596373,
            },
          ],
          'snapshots': <Map<String, Object?>>[
            <String, Object?>{
              'id': 1,
              'subscriptionId': 'profile:999',
              'requestedAtMs': 1796895797575,
              'recordedAtMs': 1796895797976,
              'statDayKey': '2026-12-10',
              'statHourSlot': 16,
              'triggerSource': 'manual',
              'status': 'partial_header',
              'httpStatus': 200,
              'rawHeader':
                  'upload=1046344707988; download=10779762205522; total=21990232555520; expire=',
              'uploadBytes': 1046344707988,
              'downloadBytes': 10779762205522,
              'totalBytes': 21990232555520,
              'expireEpochSec': null,
              'errorMessage': 'Partial header: missing=, invalid=expire',
            },
          ],
        };

        final imported = await db.importFromJson(legacyV1Payload);
        expect(imported, 1);
        final allSubs = await db.getAllSubscriptions();
        expect(allSubs.length, 1);
        expect(allSubs.single.id, 'profile:100');
        expect(allSubs.single.name, 'Renamed Backup Name');
        expect(allSubs.single.notifyOnAutoSync, isTrue);
        final snaps = await db.getSnapshots('profile:100');
        expect(snaps.length, 1);
        expect(snaps.single.uploadBytes, 1046344707988);

        await db.insertSyncLogsBatch(<SyncLogEntry>[
          const SyncLogEntry(
            id: 'l-a',
            timestampMs: 1000,
            eventType: SyncLogEventType.httpSucceeded,
            level: SyncLogLevel.success,
            source: 'worker',
            subscriptionId: 'profile:100',
            subscriptionName: 'Sub A',
            message: 'Log for Sub A',
          ),
          const SyncLogEntry(
            id: 'l-b',
            timestampMs: 2000,
            eventType: SyncLogEventType.httpSucceeded,
            level: SyncLogLevel.success,
            source: 'worker',
            subscriptionId: 'profile:200',
            subscriptionName: 'Sub B',
            message: 'Log for Sub B',
          ),
        ]);
        await db.clearSyncLogs(subscriptionId: 'profile:100');
        final remaining = await db.getSyncLogs();
        expect(remaining.map((e) => e.id).toList(), <String>['l-b']);
        expect((await db.getSnapshots('profile:100')).length, 1);
      },
    );

    test(
      'persists v0.9.5 hg 3 settings, reseller subscription fields, and auto backup retention',
      () async {
        const settings = StatsGlobalSettings(
          autoSyncEnabled: true,
          defaultIntervalMinutes: 30,
          defaultUserAgent: 'ClashMeta/1.19.0',
          retry403WithFallbackUa: false,
          interRequestDelayMs: 500,
          showPortfolioForecast: true,
          forecastWindowDays: 14,
          portfolioSortMode: PortfolioSortMode.remainingDays,
          showMiniBarChart: false,
          showCostInfo: true,
          defaultCurrency: 'USD',
          smartAlertsEnabled: true,
          quotaAlertEnabled: true,
          quotaAlertThresholds: <int>[70, 90, 98],
          expiryAlertEnabled: true,
          expiryAlertDays: 5,
          spikeAlertEnabled: true,
          spikeAlertGbPerHour: 12.5,
          revokedAlertEnabled: false,
          quietHoursEnabled: true,
          quietHoursStartMinute: 23 * 60,
          quietHoursEndMinute: 7 * 60 + 30,
          quietHoursAllowCritical: false,
          telegramEnabled: true,
          telegramBotToken: '123456:TEST_TOKEN_SYNTHETIC',
          telegramChatId: '-1001234567890',
          telegramOnAutoSync: true,
          telegramOnSmartAlert: true,
          telegramDailySummaryEnabled: true,
          autoBackupEnabled: true,
          autoBackupKeepCount: 2,
        );
        await db.saveGlobalSettings(settings);

        final loadedSettings = await db.getGlobalSettings();
        expect(loadedSettings.defaultUserAgent, 'ClashMeta/1.19.0');
        expect(loadedSettings.retry403WithFallbackUa, isFalse);
        expect(loadedSettings.interRequestDelayMs, 500);
        expect(loadedSettings.forecastWindowDays, 14);
        expect(
          loadedSettings.portfolioSortMode,
          PortfolioSortMode.remainingDays,
        );
        expect(loadedSettings.showMiniBarChart, isFalse);
        expect(loadedSettings.defaultCurrency, 'USD');
        expect(loadedSettings.quotaAlertThresholds, const <int>[70, 90, 98]);
        expect(loadedSettings.expiryAlertDays, 5);
        expect(loadedSettings.spikeAlertGbPerHour, 12.5);
        expect(loadedSettings.revokedAlertEnabled, isFalse);
        expect(loadedSettings.quietHoursEnabled, isTrue);
        expect(loadedSettings.quietHoursStartMinute, 23 * 60);
        expect(loadedSettings.quietHoursEndMinute, 7 * 60 + 30);
        expect(loadedSettings.quietHoursAllowCritical, isFalse);
        expect(loadedSettings.telegramEnabled, isTrue);
        expect(loadedSettings.telegramBotToken, '123456:TEST_TOKEN_SYNTHETIC');
        expect(loadedSettings.telegramChatId, '-1001234567890');
        expect(loadedSettings.telegramOnAutoSync, isTrue);
        expect(loadedSettings.telegramDailySummaryEnabled, isTrue);
        expect(loadedSettings.autoBackupKeepCount, 2);

        final sub = makeSub(id: 'sub-reseller').copyWith(
          providerName: 'Vendor Alpha',
          costAmount: 250000,
          costCurrency: 'VND',
          notes: 'Reseller origin pool A',
          telegramEnabled: false,
          smartAlertsEnabled: false,
          quotaAlertThresholdsOverride: const <int>[85, 95],
          spikeAlertGbPerHourOverride: 20.0,
        );
        await db.upsertSubscription(sub);

        final loadedSub = await db.getSubscription('sub-reseller');
        expect(loadedSub, isNotNull);
        expect(loadedSub!.providerName, 'Vendor Alpha');
        expect(loadedSub.costAmount, 250000);
        expect(loadedSub.costCurrency, 'VND');
        expect(loadedSub.notes, 'Reseller origin pool A');
        expect(loadedSub.telegramEnabled, isFalse);
        expect(loadedSub.smartAlertsEnabled, isFalse);
        expect(loadedSub.quotaAlertThresholdsOverride, const <int>[85, 95]);
        expect(loadedSub.spikeAlertGbPerHourOverride, 20.0);

        expect(await db.getLastAutoBackupDayKey(), isNull);
        await db.setLastAutoBackupDayKey('2026-12-12');
        expect(await db.getLastAutoBackupDayKey(), '2026-12-12');

        final backupDir = await Directory.systemTemp.createTemp(
          'flclash_auto_backup_test_',
        );
        addTearDown(() async {
          if (await backupDir.exists()) {
            await backupDir.delete(recursive: true);
          }
        });
        final backupService = StatsAutoBackupService(
          directoryPathProvider: () async => backupDir.path,
        );
        final json = jsonEncode(await db.exportToJson());
        await backupService.writeDailyBackup(
          json,
          dayKey: '2026-12-10',
          keepCount: 2,
        );
        await backupService.writeDailyBackup(
          json,
          dayKey: '2026-12-11',
          keepCount: 2,
        );
        await backupService.writeDailyBackup(
          json,
          dayKey: '2026-12-12',
          keepCount: 2,
        );

        final files = await backupService.listBackups();
        expect(files.map((e) => e.name).toList(), <String>[
          'flclash_hg_auto_2026-12-12.json',
          'flclash_hg_auto_2026-12-11.json',
        ]);

        expect(makeSub(id: 'sub-default-notif').notifyOnAutoSync, isTrue);

        final outsideFile = File(
          p.join(backupDir.parent.path, 'outside_keep.json'),
        );
        await outsideFile.writeAsString('{}');
        addTearDown(() async {
          if (await outsideFile.exists()) {
            await outsideFile.delete();
          }
        });
        expect(await backupService.deleteBackup(outsideFile.path), isFalse);
        expect(await outsideFile.exists(), isTrue);

        expect(await backupService.deleteBackup(files.first.path), isTrue);
        expect((await backupService.listBackups()).length, 1);
        expect(await backupService.deleteAllBackups(), 1);
        expect(await backupService.listBackups(), isEmpty);

        final withProxy = (await db.getGlobalSettings()).copyWith(
          telegramApiBaseUrl: 'https://tg.example.com',
        );
        await db.saveGlobalSettings(withProxy);
        expect(
          (await db.getGlobalSettings()).telegramApiBaseUrl,
          'https://tg.example.com',
        );
        final legacySettings = StatsGlobalSettings.fromJson(
          const <String, Object?>{},
        );
        expect(legacySettings.telegramApiBaseUrl, '');
      },
    );
  });
}
