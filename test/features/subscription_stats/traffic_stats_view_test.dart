import 'dart:convert';

import 'package:fl_clash/features/subscription_stats/subscription_stats.dart';
import 'package:fl_clash/features/subscription_stats/views/http_connection_settings_view.dart';
import 'package:fl_clash/features/subscription_stats/views/portfolio_overview_view.dart';
import 'package:fl_clash/features/subscription_stats/views/push_notifications_settings_view.dart';
import 'package:fl_clash/features/subscription_stats/views/smart_alerts_settings_view.dart';
import 'package:fl_clash/features/subscription_stats/views/sources_and_settings_view.dart';
import 'package:fl_clash/features/subscription_stats/views/subscription_editor_sheet.dart';
import 'package:fl_clash/features/subscription_stats/views/sync_history_logs_view.dart';
import 'package:fl_clash/features/subscription_stats/views/sync_schedule_settings_view.dart';
import 'package:fl_clash/features/subscription_stats/views/telegram_settings_view.dart';
import 'package:fl_clash/features/subscription_stats/views/timezone_settings_view.dart';
import 'package:fl_clash/features/subscription_stats/views/traffic_stats_view.dart';
import 'package:fl_clash/features/subscription_stats/views/traffic_usage_view.dart';
import 'package:fl_clash/features/subscription_stats/widgets/interval_timeline_card.dart';
import 'package:fl_clash/l10n/l10n.dart';
import 'package:fl_clash/ui/ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../helpers/test_app.dart';

class _FakeAutoBackupService extends StatsAutoBackupService {
  @override
  Future<List<AutoBackupFileInfo>> listBackups() async =>
      const <AutoBackupFileInfo>[];

  @override
  Future<AutoBackupFileInfo> writeDailyBackup(
    String jsonContent, {
    required String dayKey,
    int keepCount = 7,
  }) async {
    final name = StatsAutoBackupService.fileNameForDay(dayKey);
    return AutoBackupFileInfo(
      name: name,
      path: name,
      sizeBytes: jsonContent.length,
      modifiedAtMs: 0,
    );
  }

  @override
  Future<int> pruneOldBackups({int keepCount = 7}) async => 0;

  @override
  Future<bool> deleteBackup(String path) async => false;

  @override
  Future<int> deleteAllBackups() async => 0;
}

void main() {
  StatsAutoBackupService createTempBackupService() => _FakeAutoBackupService();

  Future<StatsDatabase> createSeededDb({
    int tzOffsetMinutes = 480,
    bool includeError = false,
  }) async {
    final db = StatsDatabase.memory();
    await db.saveGlobalSettings(
      StatsGlobalSettings(
        autoSyncEnabled: false,
        tzOffsetMinutes: tzOffsetMinutes,
      ),
    );
    final nowMs = DateTime.now().toUtc().millisecondsSinceEpoch;
    final t1 = nowMs - 2 * StatsTimeConfig.msPerHour;
    final t2 = nowMs - 1 * StatsTimeConfig.msPerHour;
    final timeConfig = StatsTimeConfig.validated(
      tzOffsetMinutes: tzOffsetMinutes,
    );

    await db.upsertSubscription(
      TrackedSubscription(
        id: 'profile:1001',
        source: TrackedSubscriptionSource.linkedProfile,
        profileId: 1001,
        name: 'Origin Liangxin',
        url: 'https://sub.example.com/api/v1/subscribe?token=secret999',
        createdAtMs: t1,
        updatedAtMs: t2,
      ),
    );
    await db.insertSnapshot(
      HeaderSnapshot(
        subscriptionId: 'profile:1001',
        requestedAtMs: t1 - 100,
        recordedAtMs: t1,
        statDayKey: timeConfig.dayKeyFor(t1),
        statHourSlot: timeConfig.hourSlotFor(t1),
        triggerSource: SnapshotTriggerSource.workmanager,
        status: SnapshotStatus.ok,
        httpStatus: 200,
        uploadBytes: 1024 * 1024 * 1024,
        downloadBytes: 2 * 1024 * 1024 * 1024,
        totalBytes: 100 * 1024 * 1024 * 1024,
        expireEpochSec: 0,
      ),
    );
    await db.insertSnapshot(
      HeaderSnapshot(
        subscriptionId: 'profile:1001',
        requestedAtMs: t2 - 100,
        recordedAtMs: t2,
        statDayKey: timeConfig.dayKeyFor(t2),
        statHourSlot: timeConfig.hourSlotFor(t2),
        triggerSource: SnapshotTriggerSource.workmanager,
        status: SnapshotStatus.ok,
        httpStatus: 200,
        uploadBytes: 2 * 1024 * 1024 * 1024,
        downloadBytes: 5 * 1024 * 1024 * 1024,
        totalBytes: 100 * 1024 * 1024 * 1024,
        expireEpochSec: 0,
      ),
    );
    if (includeError) {
      await db.insertSnapshot(
        HeaderSnapshot(
          subscriptionId: 'profile:1001',
          requestedAtMs: nowMs - 50,
          recordedAtMs: nowMs,
          statDayKey: timeConfig.dayKeyFor(nowMs),
          statHourSlot: timeConfig.hourSlotFor(nowMs),
          triggerSource: SnapshotTriggerSource.manual,
          status: SnapshotStatus.httpError,
          httpStatus: 502,
          errorMessage: 'HTTP 502',
        ),
      );
    }
    return db;
  }

  group('TrafficStatsView', () {
    testWidgets(
      'renders empty state cleanly in Vietnamese with create-source action',
      (tester) async {
        final db = StatsDatabase.memory();
        addTearDown(db.close);

        await tester.pumpWidget(
          TestApp(
            locale: const Locale('vi'),
            themeMode: ThemeMode.light,
            overrides: [
              statsDatabaseProvider.overrideWithValue(db),
              statsAutoBackupProvider.overrideWithValue(
                createTempBackupService(),
              ),
            ],
            child: const TrafficStatsView(),
          ),
        );
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
        final l10n = lookupAppLocalizations(const Locale('vi'));
        expect(find.text(l10n.trafficStats), findsOneWidget);
        expect(find.text(l10n.trafficStatsEmptyTitle), findsOneWidget);
        expect(find.text(l10n.trafficStatsQuickAddLink), findsOneWidget);
      },
    );

    testWidgets(
      'renders delta block, daily block, weekly/monthly avg and hides URL',
      (tester) async {
        final db = await createSeededDb(tzOffsetMinutes: 480);
        addTearDown(db.close);
        final tNow = DateTime.now().toUtc().millisecondsSinceEpoch;
        await db.upsertSubscription(
          TrackedSubscription(
            id: 'url:cycle',
            source: TrackedSubscriptionSource.standaloneUrl,
            name: 'Annual Monthly Reset',
            url: 'https://sub.example.com/annual',
            billingCycleMonths: 12,
            monthlyResetDay: 20,
            costAmount: 900000,
            costCurrency: 'VND',
            createdAtMs: tNow,
            updatedAtMs: tNow,
          ),
        );
        await db.insertSnapshot(
          HeaderSnapshot(
            subscriptionId: 'url:cycle',
            requestedAtMs: tNow - 100,
            recordedAtMs: tNow - 50,
            statDayKey: const StatsTimeConfig().dayKeyFor(tNow),
            statHourSlot: const StatsTimeConfig().hourSlotFor(tNow),
            triggerSource: SnapshotTriggerSource.workmanager,
            status: SnapshotStatus.ok,
            httpStatus: 200,
            uploadBytes: 0,
            downloadBytes: 200 * 1024 * 1024 * 1024,
            totalBytes: 1000 * 1024 * 1024 * 1024,
            expireEpochSec: (tNow ~/ 1000) + 300 * 86400,
          ),
        );

        await tester.pumpWidget(
          TestApp(
            locale: const Locale('en'),
            themeMode: ThemeMode.dark,
            overrides: [
              statsDatabaseProvider.overrideWithValue(db),
              statsAutoBackupProvider.overrideWithValue(
                createTempBackupService(),
              ),
            ],
            child: const TrafficStatsView(),
          ),
        );
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
        expect(find.text('Origin Liangxin'), findsOneWidget);
        expect(find.textContaining('sub.example.com'), findsNothing);
        expect(find.textContaining('secret999'), findsNothing);
        expect(find.text('Since last update'), findsOneWidget);
        expect(find.text('+4 GB'), findsWidgets);
        expect(find.text('4 GB'), findsWidgets);
        expect(find.textContaining('UTC+8'), findsWidgets);
        expect(find.byTooltip('Sync now'), findsOneWidget);
        expect(find.byTooltip('Select subscription'), findsOneWidget);

        await tester.scrollUntilVisible(
          find.text('Weekly avg'),
          250,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.pumpAndSettle();

        expect(find.text('Weekly avg'), findsOneWidget);
        expect(find.text('Monthly avg'), findsOneWidget);
        expect(find.text('Daily'), findsOneWidget);
        expect(find.text('Weekly'), findsOneWidget);
        expect(find.text('Monthly'), findsOneWidget);

        await tester.tap(find.text('Weekly'));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets('displays error banner without leaking secret URL token', (
      tester,
    ) async {
      final db = await createSeededDb(tzOffsetMinutes: 420, includeError: true);
      addTearDown(db.close);

      await tester.pumpWidget(
        TestApp(
          locale: const Locale('en'),
          overrides: [
            statsDatabaseProvider.overrideWithValue(db),
            statsAutoBackupProvider.overrideWithValue(
              createTempBackupService(),
            ),
          ],
          child: const TrafficStatsView(),
        ),
      );
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(find.textContaining('UTC+7'), findsWidgets);
      expect(find.textContaining('HTTP 502'), findsOneWidget);
      expect(find.textContaining('secret999'), findsNothing);
    });

    testWidgets(
      'displays hybrid GB consumed with TB quota and permanent expiry in Vietnamese',
      (tester) async {
        final db = StatsDatabase.memory();
        addTearDown(db.close);
        await db.saveGlobalSettings(
          const StatsGlobalSettings(
            autoSyncEnabled: false,
            displayMode: TrafficDisplayMode.hybrid,
          ),
        );
        const gib = 1024 * 1024 * 1024;
        final nowMs = DateTime.now().toUtc().millisecondsSinceEpoch;
        final t1 = nowMs - 2 * StatsTimeConfig.msPerHour;
        final t2 = nowMs - 1 * StatsTimeConfig.msPerHour;
        const config = StatsTimeConfig();

        await db.upsertSubscription(
          TrackedSubscription(
            id: 'profile:2002',
            source: TrackedSubscriptionSource.linkedProfile,
            profileId: 2002,
            name: '10 TB',
            url: 'https://sub.example.com/10tb',
            createdAtMs: t1,
            updatedAtMs: t2,
          ),
        );
        await db.insertSnapshot(
          HeaderSnapshot(
            subscriptionId: 'profile:2002',
            requestedAtMs: t1 - 100,
            recordedAtMs: t1,
            statDayKey: config.dayKeyFor(t1),
            statHourSlot: config.hourSlotFor(t1),
            triggerSource: SnapshotTriggerSource.workmanager,
            status: SnapshotStatus.ok,
            httpStatus: 200,
            uploadBytes: 500 * gib,
            downloadBytes: 1500 * gib,
            totalBytes: 10 * 1024 * gib,
            expireEpochSec: null,
          ),
        );
        await db.insertSnapshot(
          HeaderSnapshot(
            subscriptionId: 'profile:2002',
            requestedAtMs: t2 - 100,
            recordedAtMs: t2,
            statDayKey: config.dayKeyFor(t2),
            statHourSlot: config.hourSlotFor(t2),
            triggerSource: SnapshotTriggerSource.workmanager,
            status: SnapshotStatus.ok,
            httpStatus: 200,
            uploadBytes: 502 * gib,
            downloadBytes: 1510 * gib,
            totalBytes: 10 * 1024 * gib,
            expireEpochSec: null,
          ),
        );

        await db.insertSyncLogsBatch(<SyncLogEntry>[
          SyncLogEntry(
            id: 'log-err-1',
            timestampMs: nowMs,
            eventType: SyncLogEventType.httpFailed,
            level: SyncLogLevel.error,
            source: 'worker',
            subscriptionId: 'profile:2002',
            subscriptionName: '10 TB',
            message: 'HTTP 502 error in test',
          ),
          SyncLogEntry(
            id: 'log-other-sub',
            timestampMs: nowMs + 10,
            eventType: SyncLogEventType.httpSucceeded,
            level: SyncLogLevel.success,
            source: 'worker',
            subscriptionId: 'profile:9999',
            subscriptionName: 'Other Sub',
            message: 'Other sub log should stay hidden',
          ),
        ]);

        await tester.pumpWidget(
          TestApp(
            locale: const Locale('vi'),
            overrides: [
              statsDatabaseProvider.overrideWithValue(db),
              statsAutoBackupProvider.overrideWithValue(
                createTempBackupService(),
              ),
            ],
            child: const TrafficStatsView(),
          ),
        );
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
        expect(find.text('2012 GB / 10 TB'), findsOneWidget);
        expect(find.textContaining('8228 GB'), findsOneWidget);
        expect(find.textContaining('Vĩnh viễn'), findsOneWidget);
        await tester.scrollUntilVisible(
          find.text(
            lookupAppLocalizations(
              const Locale('vi'),
            ).trafficStatsIntervalChartTitle,
          ),
          250,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.pumpAndSettle();
        expect(
          find.text(
            lookupAppLocalizations(
              const Locale('vi'),
            ).trafficStatsIntervalChartTitle,
          ),
          findsOneWidget,
        );

        await tester.pumpWidget(
          TestApp(
            locale: const Locale('vi'),
            overrides: [
              statsDatabaseProvider.overrideWithValue(db),
              statsAutoBackupProvider.overrideWithValue(
                createTempBackupService(),
              ),
            ],
            child: const SyncHistoryLogsView(),
          ),
        );
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
        expect(find.text('Trạng thái đồng bộ'), findsOneWidget);
        expect(find.text('Worker gần nhất'), findsOneWidget);
        expect(find.text('HTTP thành công'), findsOneWidget);
        expect(find.textContaining('Dự kiến chạy tiếp theo'), findsOneWidget);

        await tester.scrollUntilVisible(
          find.text('Nhật ký đồng bộ'),
          250,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.pumpAndSettle();
        expect(find.text('Nhật ký đồng bộ'), findsOneWidget);

        await tester.scrollUntilVisible(
          find.textContaining('HTTP 502 error in test'),
          150,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.pumpAndSettle();
        expect(find.textContaining('HTTP 502 error in test'), findsOneWidget);
        expect(find.textContaining('Other sub log'), findsNothing);
        expect(find.text('Lỗi'), findsOneWidget);

        await tester.scrollUntilVisible(
          find.byTooltip('Xóa nhật ký'),
          -150,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.pumpAndSettle();
        expect(find.byTooltip('Sao chép nhật ký'), findsOneWidget);
        await tester.tap(find.byTooltip('Xóa nhật ký'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Xác nhận'));
        await tester.pumpAndSettle();

        expect(find.textContaining('HTTP 502 error in test'), findsNothing);
        final remainingIds = (await db.getSyncLogs()).map((e) => e.id).toList();
        expect(remainingIds, contains('log-other-sub'));
        expect(remainingIds, isNot(contains('log-err-1')));
        await tester.scrollUntilVisible(
          find.textContaining('Lịch sử cập nhật'),
          -250,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.pumpAndSettle();
        expect(
          find.textContaining(
            const StatsTimeConfig(tzOffsetMinutes: 420).dayKeyFor(nowMs),
          ),
          findsWidgets,
        );
      },
    );

    test(
      'importBackupJson restores tracked subscription and deduplicates URLs strictly',
      () async {
        final db = StatsDatabase.memory();
        addTearDown(db.close);
        final container = ProviderContainer(
          overrides: [
            statsDatabaseProvider.overrideWithValue(db),
            statsAutoBackupProvider.overrideWithValue(
              createTempBackupService(),
            ),
          ],
        );
        addTearDown(container.dispose);

        final controller = container.read(subscriptionStatsProvider.notifier);
        await controller.initialize();

        final backup = jsonEncode(<String, Object?>{
          'version': 1,
          'exportedAtMs': 1796962728121,
          'settings': const StatsGlobalSettings(
            autoSyncEnabled: false,
          ).toJson(),
          'subscriptions': <Map<String, Object?>>[
            <String, Object?>{
              'id': 'profile:555',
              'source': 'linkedProfile',
              'profileId': 555,
              'name': 'Restored Origin',
              'url': 'https://example.org/api/v1/sub?token=abc',
              'createdAtMs': 1000,
              'updatedAtMs': 1000,
            },
          ],
          'snapshots': <Map<String, Object?>>[
            <String, Object?>{
              'subscriptionId': 'profile:555',
              'requestedAtMs': 2000,
              'recordedAtMs': 2050,
              'statDayKey': '2026-12-10',
              'statHourSlot': 8,
              'triggerSource': 'manual',
              'status': 'ok',
              'httpStatus': 200,
              'uploadBytes': 100,
              'downloadBytes': 200,
              'totalBytes': 10000,
              'expireEpochSec': 0,
            },
          ],
        });

        final importedCount = await controller.importBackupJson(backup);
        expect(importedCount, 1);

        final trackedBefore = await db.getAllSubscriptions();
        expect(trackedBefore.length, 1);
        expect(trackedBefore.single.id, 'profile:555');

        final dupBatch = await controller.addSubscriptionsBatch([
          (
            name: 'Duplicate Origin',
            url: 'HTTPS://EXAMPLE.ORG/api/v1/sub?token=abc',
          ),
          (
            name: 'Second Origin',
            url: 'https://example.org/api/v1/sub?token=xyz',
          ),
        ]);
        expect(dupBatch.addedCount, 1);
        expect(dupBatch.skippedCount, 1);
        expect((await db.getAllSubscriptions()).length, 2);
        expect((await db.getSnapshots('profile:555')).length, 1);
      },
    );

    testWidgets(
      'IntervalUsageTimelineCard resets daily from 00:00 and excludes yesterday intervals',
      (tester) async {
        const gib = 1024 * 1024 * 1024;
        const timeConfig = StatsTimeConfig(tzOffsetMinutes: 480);
        // 2026-12-13 12:00 UTC+8
        final nowMs = DateTime.utc(2026, 12, 13, 4, 0).millisecondsSinceEpoch;
        HeaderSnapshot snap(DateTime utcTime, int up, int down) {
          final ms = utcTime.millisecondsSinceEpoch;
          return HeaderSnapshot(
            subscriptionId: 'sub-day',
            requestedAtMs: ms - 100,
            recordedAtMs: ms,
            statDayKey: timeConfig.dayKeyFor(ms),
            statHourSlot: timeConfig.hourSlotFor(ms),
            triggerSource: SnapshotTriggerSource.workmanager,
            status: SnapshotStatus.ok,
            httpStatus: 200,
            uploadBytes: up,
            downloadBytes: down,
            totalBytes: 100 * gib,
          );
        }

        final report = const TrafficCalculator().buildReport(
          subscriptionId: 'sub-day',
          timeConfig: timeConfig,
          nowUtcMs: nowMs,
          snapshots: [
            // Yesterday (2026-12-12 20:00 -> 21:00 UTC+8): delta = +7 GB
            snap(DateTime.utc(2026, 12, 12, 12, 0), 0, 0),
            snap(DateTime.utc(2026, 12, 12, 13, 0), 1 * gib, 6 * gib),
            // Overnight pure yesterday grace rollover (23:10 -> 00:05 UTC+8): +1 GB
            snap(DateTime.utc(2026, 12, 12, 15, 10), 1 * gib, 6 * gib),
            snap(DateTime.utc(2026, 12, 12, 16, 5), 1 * gib, 7 * gib),
            // Today (2026-12-13 08:00 -> 09:00 UTC+8): delta = +3 GB
            snap(DateTime.utc(2026, 12, 13, 0, 0), 1 * gib, 7 * gib),
            snap(DateTime.utc(2026, 12, 13, 1, 0), 1 * gib, 10 * gib),
          ],
        );

        await tester.pumpWidget(
          TestApp(
            locale: const Locale('vi'),
            child: SingleChildScrollView(
              child: IntervalUsageTimelineCard(
                report: report,
                unitSystem: TrafficUnitSystem.binary1024,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
        expect(find.text('+3 GB'), findsWidgets);
        expect(find.text('+7 GB'), findsNothing);
        expect(find.text('+1 GB'), findsNothing);
      },
    );

    testWidgets(
      'TrafficUsageView switches Day/Week/Month and navigates periods',
      (tester) async {
        final db = await createSeededDb(tzOffsetMinutes: 480);
        addTearDown(db.close);
        final tNow = DateTime.now().toUtc().millisecondsSinceEpoch;
        await db.upsertSubscription(
          TrackedSubscription(
            id: 'url:cycle',
            source: TrackedSubscriptionSource.standaloneUrl,
            name: 'Annual Monthly Reset',
            url: 'https://sub.example.com/annual',
            billingCycleMonths: 12,
            monthlyResetDay: 20,
            costAmount: 900000,
            costCurrency: 'VND',
            createdAtMs: tNow,
            updatedAtMs: tNow,
          ),
        );
        await db.insertSnapshot(
          HeaderSnapshot(
            subscriptionId: 'url:cycle',
            requestedAtMs: tNow - 100,
            recordedAtMs: tNow - 50,
            statDayKey: const StatsTimeConfig().dayKeyFor(tNow),
            statHourSlot: const StatsTimeConfig().hourSlotFor(tNow),
            triggerSource: SnapshotTriggerSource.workmanager,
            status: SnapshotStatus.ok,
            httpStatus: 200,
            uploadBytes: 0,
            downloadBytes: 200 * 1024 * 1024 * 1024,
            totalBytes: 1000 * 1024 * 1024 * 1024,
            expireEpochSec: (tNow ~/ 1000) + 300 * 86400,
          ),
        );

        await tester.pumpWidget(
          TestApp(
            locale: const Locale('en'),
            overrides: [
              statsDatabaseProvider.overrideWithValue(db),
              statsAutoBackupProvider.overrideWithValue(
                createTempBackupService(),
              ),
            ],
            child: const TrafficUsageView(),
          ),
        );
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
        expect(find.text('Traffic usage'), findsOneWidget);
        expect(find.text('Today'), findsOneWidget);

        await tester.tap(find.byTooltip('Previous period'));
        await tester.pumpAndSettle();
        expect(find.text('Yesterday'), findsOneWidget);

        await tester.tap(find.text('Week'));
        await tester.pumpAndSettle();
        expect(find.text('This week'), findsOneWidget);

        await tester.tap(find.text('Month'));
        await tester.pumpAndSettle();
        expect(find.text('This month'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'renders all views cleanly across en, vi, zh on 360x640 phone without overflow',
      (tester) async {
        tester.view.physicalSize = const Size(360, 640);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final db = await createSeededDb(tzOffsetMinutes: 480);
        addTearDown(db.close);
        final tNow = DateTime.now().toUtc().millisecondsSinceEpoch;
        await db.upsertSubscription(
          TrackedSubscription(
            id: 'url:cycle',
            source: TrackedSubscriptionSource.standaloneUrl,
            name: 'Annual Monthly Reset',
            url: 'https://sub.example.com/annual',
            billingCycleMonths: 12,
            monthlyResetDay: 20,
            costAmount: 900000,
            costCurrency: 'VND',
            createdAtMs: tNow,
            updatedAtMs: tNow,
          ),
        );
        await db.insertSnapshot(
          HeaderSnapshot(
            subscriptionId: 'url:cycle',
            requestedAtMs: tNow - 100,
            recordedAtMs: tNow - 50,
            statDayKey: const StatsTimeConfig().dayKeyFor(tNow),
            statHourSlot: const StatsTimeConfig().hourSlotFor(tNow),
            triggerSource: SnapshotTriggerSource.workmanager,
            status: SnapshotStatus.ok,
            httpStatus: 200,
            uploadBytes: 0,
            downloadBytes: 200 * 1024 * 1024 * 1024,
            totalBytes: 1000 * 1024 * 1024 * 1024,
            expireEpochSec: (tNow ~/ 1000) + 300 * 86400,
          ),
        );

        for (final locale in <Locale>[
          const Locale('en'),
          const Locale('vi'),
          const Locale('zh'),
        ]) {
          for (final view in <Widget>[
            const PortfolioOverviewView(),
            const TrafficUsageView(),
            const TrafficStatsView(),
            const SyncHistoryLogsView(),
            const SourcesAndSettingsView(),
            const SmartAlertsSettingsView(),
            const TelegramSettingsView(),
          ]) {
            await tester.pumpWidget(
              TestApp(
                locale: locale,
                overrides: [
                  statsDatabaseProvider.overrideWithValue(db),
                  statsAutoBackupProvider.overrideWithValue(
                    createTempBackupService(),
                  ),
                ],
                child: view,
              ),
            );
            await tester.pumpAndSettle();
            expect(
              tester.takeException(),
              isNull,
              reason: 'Failed on $view with locale $locale',
            );
            if (view is PortfolioOverviewView) {
              expect(find.text('Sắp xếp theo'), findsNothing);
            } else if (view is TrafficStatsView) {
              expect(find.text('Gần đây'), findsNothing);
            }
          }
        }
      },
    );

    test(
      'syncStatusFor clears stale red error banner after a newer successful sync',
      () {
        const sub = TrackedSubscription(
          id: 'sub-recover',
          source: TrackedSubscriptionSource.standaloneUrl,
          name: 'Recovering Sub',
          url: 'https://example.com/recover',
          createdAtMs: 0,
          updatedAtMs: 0,
        );
        const timeConfig = StatsTimeConfig(tzOffsetMinutes: 420);
        final tFail = DateTime.utc(2026, 12, 13, 10, 0).millisecondsSinceEpoch;
        final tOk = DateTime.utc(2026, 12, 13, 11, 0).millisecondsSinceEpoch;
        final failSnap = HeaderSnapshot(
          subscriptionId: sub.id,
          requestedAtMs: tFail - 50,
          recordedAtMs: tFail,
          statDayKey: timeConfig.dayKeyFor(tFail),
          statHourSlot: timeConfig.hourSlotFor(tFail),
          triggerSource: SnapshotTriggerSource.alarm,
          status: SnapshotStatus.networkError,
          errorMessage: 'Old timeout error',
        );
        final okSnap = HeaderSnapshot(
          subscriptionId: sub.id,
          requestedAtMs: tOk - 50,
          recordedAtMs: tOk,
          statDayKey: timeConfig.dayKeyFor(tOk),
          statHourSlot: timeConfig.hourSlotFor(tOk),
          triggerSource: SnapshotTriggerSource.alarm,
          status: SnapshotStatus.ok,
          httpStatus: 200,
          uploadBytes: 1000,
          downloadBytes: 2000,
          totalBytes: 100000,
        );
        final report = const TrafficCalculator().buildReport(
          subscriptionId: sub.id,
          snapshots: [failSnap, okSnap],
          timeConfig: timeConfig,
          nowUtcMs: tOk + 60000,
        );
        expect(report.health.hasRecentError, isFalse);
        expect(report.health.lastErrorMessage, isNotNull);

        final recoveredState = SubscriptionStatsState(
          isLoading: false,
          subscriptions: const [sub],
          selectedSubscriptionId: sub.id,
          snapshotsBySubId: {
            sub.id: [failSnap, okSnap],
          },
          reportsBySubId: {sub.id: report},
          scheduleStatus: {
            'lastErrorMessage': 'Old timeout error',
            'lastErrorAtMs': tFail,
            'subStates': {
              sub.id: {
                'lastStatus': 'ok',
                'lastSuccessAtMs': tOk,
                'lastErrorMessage': 'Old timeout error',
                'lastErrorAtMs': tFail,
              },
            },
          },
        );
        expect(recoveredState.syncStatusFor(sub).lastErrorMessage, isNull);
        expect(recoveredState.syncStatus.lastErrorMessage, isNull);

        final latestFailReport = const TrafficCalculator().buildReport(
          subscriptionId: sub.id,
          snapshots: [
            okSnap,
            failSnap.copyWith(recordedAtMs: tOk + 3600000),
          ],
          timeConfig: timeConfig,
          nowUtcMs: tOk + 3660000,
        );
        final failedState = SubscriptionStatsState(
          isLoading: false,
          subscriptions: const [sub],
          selectedSubscriptionId: sub.id,
          snapshotsBySubId: {
            sub.id: [okSnap, failSnap.copyWith(recordedAtMs: tOk + 3600000)],
          },
          reportsBySubId: {sub.id: latestFailReport},
        );
        expect(
          failedState.syncStatusFor(sub).lastErrorMessage,
          'Old timeout error',
        );
      },
    );

    testWidgets(
      'new settings sub-pages and slim editor render without overflow across locales',
      (WidgetTester tester) async {
        tester.view.physicalSize = const Size(360, 640);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final db = StatsDatabase.memory();
        addTearDown(db.close);
        const sub = TrackedSubscription(
          id: 'url:cfg1',
          source: TrackedSubscriptionSource.standaloneUrl,
          name: 'Alpha VIP Node',
          url: 'https://example.com/sub/alpha',
          providerName: 'AlphaNet',
          enabled: true,
          notifyOnAutoSync: true,
          smartAlertsEnabled: true,
          telegramEnabled: true,
          intervalMinutes: 60,
          createdAtMs: 1700000000000,
          updatedAtMs: 1700000000000,
        );
        await db.upsertSubscription(sub);

        final views = <Widget>[
          const PushNotificationsSettingsView(),
          const SyncScheduleSettingsView(),
          const HttpConnectionSettingsView(),
          const TimezoneSettingsView(),
          const SubscriptionEditorSheet(existing: sub),
        ];

        for (final locale in const [Locale('en'), Locale('vi'), Locale('zh')]) {
          for (final view in views) {
            await tester.pumpWidget(
              TestApp(
                locale: locale,
                overrides: [
                  statsDatabaseProvider.overrideWithValue(db),
                  statsAutoBackupProvider.overrideWithValue(
                    createTempBackupService(),
                  ),
                ],
                child: view,
              ),
            );
            await tester.pumpAndSettle();
            expect(
              tester.takeException(),
              isNull,
              reason: '${view.runtimeType} failed for $locale',
            );
          }
        }
      },
    );

    testWidgets(
      'PushNotificationsSettingsView master and per-source toggles update DB',
      (WidgetTester tester) async {
        final db = StatsDatabase.memory();
        addTearDown(db.close);
        await db.upsertSubscription(
          const TrackedSubscription(
            id: 'url:p1',
            source: TrackedSubscriptionSource.standaloneUrl,
            name: 'Source One',
            url: 'https://example.com/p1',
            enabled: true,
            notifyOnAutoSync: true,
            intervalMinutes: 60,
            createdAtMs: 1700000000000,
            updatedAtMs: 1700000000000,
          ),
        );
        await db.upsertSubscription(
          const TrackedSubscription(
            id: 'url:p2',
            source: TrackedSubscriptionSource.standaloneUrl,
            name: 'Source Two',
            url: 'https://example.com/p2',
            enabled: true,
            notifyOnAutoSync: false,
            intervalMinutes: 60,
            createdAtMs: 1700000001000,
            updatedAtMs: 1700000001000,
          ),
        );

        await tester.pumpWidget(
          TestApp(
            locale: const Locale('vi'),
            overrides: [
              statsDatabaseProvider.overrideWithValue(db),
              statsAutoBackupProvider.overrideWithValue(
                createTempBackupService(),
              ),
            ],
            child: const PushNotificationsSettingsView(),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('Đang bật 1/2 nguồn'), findsOneWidget);

        await tester.tap(find.text('Bật cho tất cả nguồn'));
        await tester.pumpAndSettle();
        expect(
          (await db.getAllSubscriptions()).every((s) => s.notifyOnAutoSync),
          isTrue,
        );
        expect(find.text('Đang bật 2/2 nguồn'), findsOneWidget);

        await tester.tap(find.text('Source One'));
        await tester.pumpAndSettle();
        expect((await db.getSubscription('url:p1'))?.notifyOnAutoSync, isFalse);
        expect((await db.getSubscription('url:p2'))?.notifyOnAutoSync, isTrue);
      },
    );

    test(
      'formatQuickPortfolioReport uses clean separator without emoji clutter',
      () {
        const sub = TrackedSubscription(
          id: 'url:r1',
          source: TrackedSubscriptionSource.standaloneUrl,
          name: 'Clean Sub',
          url: 'https://example.com/r1',
          enabled: true,
          intervalMinutes: 60,
          createdAtMs: 1700000000000,
          updatedAtMs: 1700000000000,
        );
        const settings = StatsGlobalSettings();
        final report = const TrafficCalculator().buildReport(
          subscriptionId: sub.id,
          snapshots: const [],
          timeConfig: settings.timeConfig,
          nowUtcMs: 1700000000000,
        );
        final summary = PortfolioSummary(
          items: [
            PortfolioItemSummary(
              subscription: sub,
              report: report,
              todayBytes: 1024 * 1024 * 500,
              weekBytes: 1024 * 1024 * 500,
              monthBytes: 1024 * 1024 * 500,
              usedBytes: 1024 * 1024 * 1024 * 10,
              totalBytes: 1024 * 1024 * 1024 * 100,
              remainingBytes: 1024 * 1024 * 1024 * 90,
              usedRatio: 0.1,
              forecast: null,
              costEstimate: null,
              urgencyScore: 0,
            ),
          ],
          totalTodayBytes: 1024 * 1024 * 500,
          totalTodayUpload: 1024 * 1024 * 100,
          totalTodayDownload: 1024 * 1024 * 400,
          totalWeekBytes: 1024 * 1024 * 500,
          totalMonthBytes: 1024 * 1024 * 500,
          activeCount: 1,
          warningCount: 0,
          errorCount: 0,
          todayCostByCurrency: const {},
          monthCostByCurrency: const {},
        );
        final text = const TrafficCalculator().formatQuickPortfolioReport(
          summary: summary,
          settings: settings,
        );
        expect(text.startsWith('----------------------------'), isTrue);
        expect(text.contains('📊'), isFalse);
        expect(text.contains('🔥'), isFalse);
        expect(text.contains('Clean Sub'), isTrue);
      },
    );
  });
}
