import 'package:fl_clash/features/subscription_stats/subscription_stats.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const gib = 1024 * 1024 * 1024;
  const calc = TrafficCalculator();
  const timeConfig = StatsTimeConfig(tzOffsetMinutes: 480);

  TrackedSubscription makeSub(String id, String name) {
    return TrackedSubscription(
      id: id,
      source: TrackedSubscriptionSource.standaloneUrl,
      name: name,
      url: 'https://example.com/$id',
      createdAtMs: 0,
      updatedAtMs: 0,
    );
  }

  HeaderSnapshot makeSnap({
    required String subId,
    required DateTime utcTime,
    required int uploadBytes,
    required int downloadBytes,
  }) {
    final ms = utcTime.millisecondsSinceEpoch;
    return HeaderSnapshot(
      subscriptionId: subId,
      requestedAtMs: ms - 100,
      recordedAtMs: ms,
      statDayKey: timeConfig.dayKeyFor(ms),
      statHourSlot: timeConfig.hourSlotFor(ms),
      triggerSource: SnapshotTriggerSource.workmanager,
      status: SnapshotStatus.ok,
      httpStatus: 200,
      uploadBytes: uploadBytes,
      downloadBytes: downloadBytes,
      totalBytes: 1000 * gib,
    );
  }

  group('TrafficUsageAggregator', () {
    final subA = makeSub('sub-a', 'Alpha');
    final subB = makeSub('sub-b', 'Beta');

    // Reference "now": 2026-12-13 15:00 UTC+8 == 2026-12-13 07:00 UTC (Sunday).
    final nowUtc = DateTime.utc(2026, 12, 13, 7, 0);
    final nowMs = nowUtc.millisecondsSinceEpoch;

    final snapsA = <HeaderSnapshot>[
      // 2026-12-05 (last week / this month)
      makeSnap(
        subId: 'sub-a',
        utcTime: DateTime.utc(2026, 12, 5, 2, 0),
        uploadBytes: 0,
        downloadBytes: 0,
      ),
      makeSnap(
        subId: 'sub-a',
        utcTime: DateTime.utc(2026, 12, 5, 3, 0),
        uploadBytes: 1 * gib,
        downloadBytes: 2 * gib,
      ),
      // 2026-12-12 08:00->09:00 UTC+8 == 00:00->01:00 UTC (yesterday)
      makeSnap(
        subId: 'sub-a',
        utcTime: DateTime.utc(2026, 12, 12, 0, 0),
        uploadBytes: 1 * gib,
        downloadBytes: 2 * gib,
      ),
      makeSnap(
        subId: 'sub-a',
        utcTime: DateTime.utc(2026, 12, 12, 1, 0),
        uploadBytes: 2 * gib,
        downloadBytes: 6 * gib,
      ),
      // 2026-12-13 08:00->09:00 UTC+8 == 00:00->01:00 UTC (today)
      makeSnap(
        subId: 'sub-a',
        utcTime: DateTime.utc(2026, 12, 13, 0, 0),
        uploadBytes: 2 * gib,
        downloadBytes: 6 * gib,
      ),
      makeSnap(
        subId: 'sub-a',
        utcTime: DateTime.utc(2026, 12, 13, 1, 0),
        uploadBytes: 3 * gib,
        downloadBytes: 9 * gib,
      ),
    ];

    final snapsB = <HeaderSnapshot>[
      makeSnap(
        subId: 'sub-b',
        utcTime: DateTime.utc(2026, 12, 13, 2, 0),
        uploadBytes: 0,
        downloadBytes: 0,
      ),
      makeSnap(
        subId: 'sub-b',
        utcTime: DateTime.utc(2026, 12, 13, 3, 0),
        uploadBytes: 1 * gib,
        downloadBytes: 1 * gib,
      ),
    ];

    final reports = <String, TrafficReport>{
      'sub-a': calc.buildReport(
        subscriptionId: 'sub-a',
        snapshots: snapsA,
        timeConfig: timeConfig,
        nowUtcMs: nowMs,
      ),
      'sub-b': calc.buildReport(
        subscriptionId: 'sub-b',
        snapshots: snapsB,
        timeConfig: timeConfig,
        nowUtcMs: nowMs,
      ),
    };

    test('aggregates Day period with 24 slots and supports offset -1', () {
      final today = TrafficUsageAggregator.build(
        subscriptions: [subA, subB],
        reportsBySubId: reports,
        timeConfig: timeConfig,
        period: TrafficUsagePeriod.day,
        offset: 0,
        nowUtcMs: nowMs,
      );

      expect(today.slots.length, 24);
      expect(today.totalUploadBytes, 2 * gib);
      expect(today.totalDownloadBytes, 4 * gib);
      expect(today.totalBytes, 6 * gib);
      expect(today.slots[8].totalBytes, 4 * gib);
      expect(today.slots[10].totalBytes, 2 * gib);
      expect(today.sourceBreakdowns.first.subscriptionId, 'sub-a');
      expect(today.sourceBreakdowns.first.totalBytes, 4 * gib);

      final yesterday = TrafficUsageAggregator.build(
        subscriptions: [subA, subB],
        reportsBySubId: reports,
        timeConfig: timeConfig,
        period: TrafficUsagePeriod.day,
        offset: -1,
        nowUtcMs: nowMs,
      );

      expect(yesterday.totalUploadBytes, 1 * gib);
      expect(yesterday.totalDownloadBytes, 4 * gib);
      expect(yesterday.totalBytes, 5 * gib);
      expect(yesterday.slots[8].totalBytes, 5 * gib);
    });

    test('aggregates Week period Monday-Sunday and marks Today', () {
      final thisWeek = TrafficUsageAggregator.build(
        subscriptions: [subA, subB],
        reportsBySubId: reports,
        timeConfig: timeConfig,
        period: TrafficUsagePeriod.week,
        offset: 0,
        nowUtcMs: nowMs,
      );

      expect(thisWeek.slots.length, 7);
      expect(thisWeek.startDate, DateTime.utc(2026, 12, 7));
      expect(thisWeek.endDate, DateTime.utc(2026, 12, 13));
      expect(thisWeek.slots[5].totalBytes, 5 * gib);
      expect(thisWeek.slots[6].isToday, isTrue);
      expect(thisWeek.slots[6].totalBytes, 6 * gib);
      expect(thisWeek.totalBytes, 11 * gib);

      final lastWeek = TrafficUsageAggregator.build(
        subscriptions: [subA, subB],
        reportsBySubId: reports,
        timeConfig: timeConfig,
        period: TrafficUsagePeriod.week,
        offset: -1,
        nowUtcMs: nowMs,
      );

      expect(lastWeek.startDate, DateTime.utc(2026, 11, 30));
      expect(lastWeek.endDate, DateTime.utc(2026, 12, 6));
      expect(lastWeek.slots[5].totalBytes, 3 * gib);
      expect(lastWeek.totalBytes, 3 * gib);
    });

    test('aggregates Month period with exact day counts and source filter', () {
      final dec = TrafficUsageAggregator.build(
        subscriptions: [subA, subB],
        reportsBySubId: reports,
        timeConfig: timeConfig,
        period: TrafficUsagePeriod.month,
        offset: 0,
        nowUtcMs: nowMs,
      );

      expect(dec.slots.length, 31);
      expect(dec.totalBytes, 14 * gib);
      expect(dec.slots[4].totalBytes, 3 * gib);
      expect(dec.slots[11].totalBytes, 5 * gib);
      expect(dec.slots[12].totalBytes, 6 * gib);

      final filteredB = TrafficUsageAggregator.build(
        subscriptions: [subA, subB],
        reportsBySubId: reports,
        timeConfig: timeConfig,
        period: TrafficUsagePeriod.month,
        filterSubscriptionId: 'sub-b',
        nowUtcMs: nowMs,
      );

      expect(filteredB.totalBytes, 2 * gib);
      expect(filteredB.sourceBreakdowns.length, 1);

      final jan2026 = TrafficUsageAggregator.build(
        subscriptions: [subA],
        reportsBySubId: reports,
        timeConfig: timeConfig,
        period: TrafficUsagePeriod.month,
        offset: -10,
        nowUtcMs: DateTime.utc(2026, 12, 13, 7, 0).millisecondsSinceEpoch,
      );
      expect(jan2026.slots.length, 28);
    });

    test(
      'computes Day/Week/Month costs for permanent, monthly-reset, and multi-currency sources',
      () {
        // sub-a: permanent 1000 GiB @ 1,000,000 VND -> 1,000 VND / GiB
        const pricedA = TrackedSubscription(
          id: 'sub-a',
          source: TrackedSubscriptionSource.standaloneUrl,
          name: 'Alpha',
          url: 'https://example.com/a',
          costAmount: 1000000,
          costCurrency: 'VND',
          createdAtMs: 0,
          updatedAtMs: 0,
        );
        // sub-b: 12-month reset 1000 GiB @ 1,200 USD -> 100 USD / month -> 0.1 USD / GiB
        const pricedB = TrackedSubscription(
          id: 'sub-b',
          source: TrackedSubscriptionSource.standaloneUrl,
          name: 'Beta',
          url: 'https://example.com/b',
          costAmount: 1200,
          costCurrency: 'USD',
          billingCycleMonths: 12,
          createdAtMs: 0,
          updatedAtMs: 0,
        );

        final dayData = TrafficUsageAggregator.build(
          subscriptions: [pricedA, pricedB],
          reportsBySubId: reports,
          timeConfig: timeConfig,
          period: TrafficUsagePeriod.day,
          offset: 0,
          nowUtcMs: nowMs,
        );
        expect(dayData.totalCostByCurrency['VND'], closeTo(4000.0, 0.01));
        expect(dayData.totalCostByCurrency['USD'], closeTo(0.2, 0.0001));
        expect(dayData.slots[8].costByCurrency['VND'], closeTo(4000.0, 0.01));
        expect(dayData.slots[10].costByCurrency['USD'], closeTo(0.2, 0.0001));

        final srcA = dayData.sourceBreakdowns.firstWhere(
          (s) => s.subscriptionId == 'sub-a',
        );
        final srcB = dayData.sourceBreakdowns.firstWhere(
          (s) => s.subscriptionId == 'sub-b',
        );
        expect(srcA.costAmount, closeTo(4000.0, 0.01));
        expect(srcA.costCurrency, 'VND');
        expect(srcB.costAmount, closeTo(0.2, 0.0001));
        expect(srcB.costCurrency, 'USD');

        final weekData = TrafficUsageAggregator.build(
          subscriptions: [pricedA, pricedB],
          reportsBySubId: reports,
          timeConfig: timeConfig,
          period: TrafficUsagePeriod.week,
          offset: 0,
          nowUtcMs: nowMs,
        );
        expect(weekData.totalCostByCurrency['VND'], closeTo(9000.0, 0.01));
        expect(weekData.totalCostByCurrency['USD'], closeTo(0.2, 0.0001));

        final monthData = TrafficUsageAggregator.build(
          subscriptions: [pricedA, pricedB],
          reportsBySubId: reports,
          timeConfig: timeConfig,
          period: TrafficUsagePeriod.month,
          offset: 0,
          nowUtcMs: nowMs,
        );
        expect(monthData.totalCostByCurrency['VND'], closeTo(12000.0, 0.01));
        expect(monthData.totalCostByCurrency['USD'], closeTo(0.2, 0.0001));
      },
    );
  });
}
