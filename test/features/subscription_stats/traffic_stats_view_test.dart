import 'package:fl_clash/features/subscription_stats/subscription_stats.dart';
import 'package:fl_clash/features/subscription_stats/views/traffic_stats_view.dart';
import 'package:fl_clash/l10n/l10n.dart';
import 'package:fl_clash/providers/database.dart';
import 'package:fl_clash/ui/ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../helpers/test_app.dart';
import '../../helpers/test_profiles.dart';

void main() {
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
      'renders empty state cleanly in Vietnamese with link-profile action only',
      (tester) async {
        final db = StatsDatabase.memory();
        addTearDown(db.close);

        await tester.pumpWidget(
          TestApp(
            locale: const Locale('vi'),
            themeMode: ThemeMode.light,
            overrides: [
              statsDatabaseProvider.overrideWithValue(db),
              profilesProvider.overrideWith(TestProfiles.new),
            ],
            child: const TrafficStatsView(),
          ),
        );
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
        final l10n = lookupAppLocalizations(const Locale('vi'));
        expect(find.text(l10n.trafficStats), findsOneWidget);
        expect(find.text(l10n.trafficStatsEmptyTitle), findsOneWidget);
        expect(find.text(l10n.trafficStatsLinkProfile), findsOneWidget);
        expect(find.text(l10n.trafficStatsAddUrl), findsNothing);
      },
    );

    testWidgets(
      'renders delta block, daily block, weekly/monthly avg and hides URL',
      (tester) async {
        final db = await createSeededDb(tzOffsetMinutes: 480);
        addTearDown(db.close);

        await tester.pumpWidget(
          TestApp(
            locale: const Locale('en'),
            themeMode: ThemeMode.dark,
            overrides: [
              statsDatabaseProvider.overrideWithValue(db),
              profilesProvider.overrideWith(TestProfiles.new),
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
            profilesProvider.overrideWith(TestProfiles.new),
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

        await db.insertSyncLog(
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
        );

        await tester.pumpWidget(
          TestApp(
            locale: const Locale('vi'),
            overrides: [
              statsDatabaseProvider.overrideWithValue(db),
              profilesProvider.overrideWith(TestProfiles.new),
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
          find.text('Trạng thái đồng bộ'),
          250,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.pumpAndSettle();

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

        await tester.tap(find.byTooltip('Mở rộng'));
        await tester.pumpAndSettle();
        await tester.scrollUntilVisible(
          find.textContaining('HTTP 502 error in test'),
          150,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.pumpAndSettle();
        expect(find.textContaining('HTTP 502 error in test'), findsOneWidget);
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
        // History and quota summary MUST remain intact after clearing logs
        await tester.scrollUntilVisible(
          find.text('2012 GB / 10 TB'),
          -250,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.pumpAndSettle();
        expect(find.text('2012 GB / 10 TB'), findsOneWidget);
      },
    );
  });
}
