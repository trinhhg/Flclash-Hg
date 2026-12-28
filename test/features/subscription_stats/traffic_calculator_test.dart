import 'package:fl_clash/features/subscription_stats/subscription_stats.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const calculator = TrafficCalculator();
  const utc8 = StatsTimeConfig();
  const gib = 1024 * 1024 * 1024;

  HeaderSnapshot makeSnapshot({
    int? id,
    required int utcMs,
    SnapshotStatus status = SnapshotStatus.ok,
    int? httpStatus = 200,
    int? upload,
    int? download,
    int? total = 100 * gib,
    int? expire = 0,
    String? errorMessage,
  }) {
    return HeaderSnapshot(
      id: id,
      subscriptionId: 'sub-1',
      requestedAtMs: utcMs - 100,
      recordedAtMs: utcMs,
      statDayKey: utc8.dayKeyFor(utcMs),
      statHourSlot: utc8.hourSlotFor(utcMs),
      triggerSource: SnapshotTriggerSource.workmanager,
      status: status,
      httpStatus: httpStatus,
      uploadBytes: upload,
      downloadBytes: download,
      totalBytes: total,
      expireEpochSec: expire,
      errorMessage: errorMessage,
    );
  }

  group('TrafficCalculator', () {
    test('calculates normal deltas, daily total, and GB/h', () {
      // 2026-12-09 00:00, 01:00, 02:00 UTC+8 -> 2026-12-08 16:00, 17:00, 18:00 UTC
      final t0 = DateTime.utc(2026, 12, 8, 16, 0).millisecondsSinceEpoch;
      final t1 = DateTime.utc(2026, 12, 8, 17, 0).millisecondsSinceEpoch;
      final t2 = DateTime.utc(2026, 12, 8, 18, 0).millisecondsSinceEpoch;

      final report = calculator.buildReport(
        subscriptionId: 'sub-1',
        timeConfig: utc8,
        nowUtcMs: t2,
        snapshots: <HeaderSnapshot>[
          makeSnapshot(id: 1, utcMs: t0, upload: 1 * gib, download: 2 * gib),
          makeSnapshot(id: 2, utcMs: t1, upload: 2 * gib, download: 5 * gib),
          makeSnapshot(id: 3, utcMs: t2, upload: 3 * gib, download: 10 * gib),
        ],
      );

      expect(report.deltas.length, 2);
      expect(report.deltas[0].uploadDeltaBytes, 1 * gib);
      expect(report.deltas[0].downloadDeltaBytes, 3 * gib);
      expect(report.deltas[0].totalDeltaBytes, 4 * gib);
      expect(report.deltas[1].totalDeltaBytes, 6 * gib);

      final today = report.todaySummary!;
      expect(today.dayKey, '2026-12-09');
      expect(today.uploadBytes, 2 * gib);
      expect(today.downloadBytes, 8 * gib);
      expect(today.totalBytes, 10 * gib);
      expect(today.observedHours, closeTo(2.0, 0.0001));
      expect(today.averageBytesPerHour, closeTo(5.0 * gib, 1.0));
      expect(today.hourlyBuckets[0].totalBytes, 4 * gib);
      expect(today.hourlyBuckets[1].totalBytes, 6 * gib);
    });

    test('handles zero-change intervals cleanly as 0 B without error', () {
      final t0 = DateTime.utc(2026, 12, 8, 16, 0).millisecondsSinceEpoch;
      final t1 = DateTime.utc(2026, 12, 8, 17, 0).millisecondsSinceEpoch;
      final report = calculator.buildReport(
        subscriptionId: 'sub-1',
        timeConfig: utc8,
        nowUtcMs: t1,
        snapshots: <HeaderSnapshot>[
          makeSnapshot(id: 1, utcMs: t0, upload: 500, download: 1000),
          makeSnapshot(id: 2, utcMs: t1, upload: 500, download: 1000),
        ],
      );
      expect(report.deltas.single.totalDeltaBytes, 0);
      expect(report.todaySummary!.totalBytes, 0);
      expect(report.health.hasRecentError, isFalse);
    });

    test(
      'handles counter reset without negative deltas and detects plan change',
      () {
        final t0 = DateTime.utc(2026, 12, 8, 16, 0).millisecondsSinceEpoch;
        final t1 = DateTime.utc(2026, 12, 8, 17, 0).millisecondsSinceEpoch;
        final snapshots = <HeaderSnapshot>[
          makeSnapshot(
            id: 1,
            utcMs: t0,
            upload: 10 * gib,
            download: 50 * gib,
            total: 100 * gib,
          ),
          makeSnapshot(
            id: 2,
            utcMs: t1,
            upload: 1 * gib,
            download: 2 * gib,
            total: 200 * gib,
          ),
        ];

        final reportPostReset = calculator.buildReport(
          subscriptionId: 'sub-1',
          timeConfig: utc8,
          nowUtcMs: t1,
          resetPolicy: CounterResetPolicy.countCurrentAsPostReset,
          snapshots: snapshots,
        );
        final delta = reportPostReset.deltas.single;
        expect(delta.isUploadCounterReset, isTrue);
        expect(delta.isDownloadCounterReset, isTrue);
        expect(delta.isQuotaChanged, isTrue);
        expect(delta.isPlanChangedSuspected, isTrue);
        expect(delta.uploadDeltaBytes, 1 * gib);
        expect(delta.downloadDeltaBytes, 2 * gib);
        expect(delta.totalDeltaBytes, 3 * gib);
        expect(reportPostReset.todaySummary!.hasReset, isTrue);

        final reportIgnoreReset = calculator.buildReport(
          subscriptionId: 'sub-1',
          timeConfig: utc8,
          nowUtcMs: t1,
          resetPolicy: CounterResetPolicy.ignoreResetInterval,
          snapshots: snapshots,
        );
        expect(reportIgnoreReset.deltas.single.totalDeltaBytes, 0);
      },
    );

    test(
      'prorates cross-midnight delta cleanly with exact byte conservation',
      () {
        // 2026-12-08 23:30 UTC+8 -> 2026-12-09 01:30 UTC+8 (2 hours, 30m in day1, 90m in day2)
        final t0 = DateTime.utc(2026, 12, 8, 15, 30).millisecondsSinceEpoch;
        final t1 = DateTime.utc(2026, 12, 8, 17, 30).millisecondsSinceEpoch;
        const oddUpload = 1001;
        const oddDownload = 2003;

        final report = calculator.buildReport(
          subscriptionId: 'sub-1',
          timeConfig: utc8,
          nowUtcMs: t1,
          snapshots: <HeaderSnapshot>[
            makeSnapshot(id: 1, utcMs: t0, upload: 0, download: 0),
            makeSnapshot(
              id: 2,
              utcMs: t1,
              upload: oddUpload,
              download: oddDownload,
            ),
          ],
        );

        final day1 = report.dailySummaries.firstWhere(
          (d) => d.dayKey == '2026-12-08',
        );
        final day2 = report.dailySummaries.firstWhere(
          (d) => d.dayKey == '2026-12-09',
        );

        expect(day1.uploadBytes + day2.uploadBytes, oddUpload);
        expect(day1.downloadBytes + day2.downloadBytes, oddDownload);
        expect(day1.totalBytes + day2.totalBytes, oddUpload + oddDownload);
        expect(day1.hasEstimatedBuckets, isTrue);
        expect(day2.hasEstimatedBuckets, isTrue);
      },
    );

    test(
      're-buckets identical snapshots dynamically when admin changes UTC offset',
      () {
        final t0 = DateTime.utc(2026, 12, 8, 15, 0).millisecondsSinceEpoch;
        final t1 = DateTime.utc(2026, 12, 8, 16, 30).millisecondsSinceEpoch;
        final snapshots = <HeaderSnapshot>[
          makeSnapshot(id: 1, utcMs: t0, upload: 0, download: 0),
          makeSnapshot(id: 2, utcMs: t1, upload: 0, download: 900),
        ];

        final reportUtc8 = calculator.buildReport(
          subscriptionId: 'sub-1',
          timeConfig: StatsTimeConfig.validated(tzOffsetMinutes: 480),
          nowUtcMs: t1,
          snapshots: snapshots,
        );
        final reportUtc0 = calculator.buildReport(
          subscriptionId: 'sub-1',
          timeConfig: StatsTimeConfig.validated(tzOffsetMinutes: 0),
          nowUtcMs: t1,
          snapshots: snapshots,
        );

        // Under UTC+8, t0 is 23:00 on Dec 8 and t1 is 00:30 on Dec 9.
        expect(reportUtc8.dailySummaries.map((d) => d.dayKey), <String>[
          '2026-12-09',
          '2026-12-08',
        ]);
        // Under UTC+0, both t0 (15:00) and t1 (16:30) are on Dec 8.
        expect(reportUtc0.dailySummaries.map((d) => d.dayKey), <String>[
          '2026-12-08',
        ]);
        expect(reportUtc0.todaySummary!.totalBytes, 900);
      },
    );

    test('tracks partial headers, health status, expiry, and revocation', () {
      final base = DateTime.utc(2026, 12, 9, 0, 0).millisecondsSinceEpoch;
      final snapshots = <HeaderSnapshot>[
        makeSnapshot(
          id: 1,
          utcMs: base,
          status: SnapshotStatus.partialHeader,
          upload: null,
          download: 1000,
          expire: 1000,
        ),
        makeSnapshot(
          id: 2,
          utcMs: base + 1000,
          status: SnapshotStatus.partialHeader,
          upload: null,
          download: 2500,
          expire: 1000,
        ),
        for (var i = 0; i < 5; i++)
          makeSnapshot(
            id: 3 + i,
            utcMs: base + (2 + i) * 60000,
            status: SnapshotStatus.httpError,
            httpStatus: 403,
            upload: null,
            download: null,
            total: null,
            expire: null,
            errorMessage: 'HTTP 403 Forbidden',
          ),
      ];

      final report = calculator.buildReport(
        subscriptionId: 'sub-1',
        timeConfig: utc8,
        nowUtcMs: base + 10 * 60000,
        snapshots: snapshots,
      );

      expect(report.deltas.single.isPartial, isTrue);
      expect(report.deltas.single.uploadDeltaBytes, isNull);
      expect(report.deltas.single.downloadDeltaBytes, 1500);
      expect(report.todaySummary!.hasPartialData, isTrue);
      expect(report.health.consecutiveAuthErrors, 5);
      expect(report.health.isPossiblyRevoked, isTrue);
      expect(report.health.isExpired, isTrue);
      expect(report.health.hasRecentError, isTrue);
      expect(report.health.lastErrorStatus, SnapshotStatus.httpError);
    });

    test('aggregates weekly and monthly totals cleanly', () {
      final d1 = DateTime.utc(2026, 12, 7, 12, 0).millisecondsSinceEpoch;
      final d2 = DateTime.utc(2026, 12, 8, 12, 0).millisecondsSinceEpoch;
      final d3 = DateTime.utc(2026, 12, 14, 12, 0).millisecondsSinceEpoch;

      final report = calculator.buildReport(
        subscriptionId: 'sub-1',
        timeConfig: utc8,
        nowUtcMs: d3,
        allocationMode: DeltaAllocationMode.assignToRecordedSlot,
        snapshots: <HeaderSnapshot>[
          makeSnapshot(id: 1, utcMs: d1, upload: 0, download: 0),
          makeSnapshot(id: 2, utcMs: d2, upload: 100, download: 200),
          makeSnapshot(id: 3, utcMs: d3, upload: 150, download: 450),
        ],
      );

      expect(report.weeklySummaries.length, 2);
      expect(report.monthlySummaries.single.periodKey, '2026-12');
      expect(report.monthlySummaries.single.totalBytes, 600);
      expect(report.averageBytesPerWeek, closeTo(300.0, 0.01));
      expect(report.averageBytesPerMonth, closeTo(600.0, 0.01));
    });

    test(
      'computes exact GB deltas across TB-scale counters and elapsed duration',
      () {
        const tib = 1024 * gib;
        final t0 = DateTime.utc(2026, 12, 9, 10, 0).millisecondsSinceEpoch;
        final t1 = t0 + 75 * StatsTimeConfig.msPerMinute;
        const upDelta = 256 * 1024 * 1024;
        final downDelta = (1.5 * gib).round();

        final report = calculator.buildReport(
          subscriptionId: 'sub-tb',
          timeConfig: utc8,
          nowUtcMs: t1,
          snapshots: <HeaderSnapshot>[
            makeSnapshot(
              id: 1,
              utcMs: t0,
              upload: 1 * tib,
              download: 7 * tib,
              total: 10 * tib,
            ),
            makeSnapshot(
              id: 2,
              utcMs: t1,
              upload: 1 * tib + upDelta,
              download: 7 * tib + downDelta,
              total: 10 * tib,
            ),
          ],
        );

        final latest = report.latestDelta!;
        expect(latest.durationMs, 75 * StatsTimeConfig.msPerMinute);
        expect(latest.uploadDeltaBytes, upDelta);
        expect(latest.downloadDeltaBytes, downDelta);
        expect(latest.totalDeltaBytes, upDelta + downDelta);
        expect(TrafficFormatter.formatAsGb(upDelta + downDelta), '1.75 GB');
        expect(
          TrafficFormatter.formatSignedBytes(upDelta + downDelta),
          '+1.75 GB',
        );

        final underMin = TrafficFormatter.elapsedDurationParts(30 * 1000);
        expect(underMin.lessThanOneMinute, isTrue);

        final minsOnly = TrafficFormatter.elapsedDurationParts(
          21 * StatsTimeConfig.msPerMinute,
        );
        expect(minsOnly, (hours: 0, minutes: 21, lessThanOneMinute: false));

        final hoursMins = TrafficFormatter.elapsedDurationParts(
          75 * StatsTimeConfig.msPerMinute,
        );
        expect(hoursMins, (hours: 1, minutes: 15, lessThanOneMinute: false));
      },
    );

    test(
      'attributes first post-midnight sync within rollover grace to yesterday and prorates long overnight gaps',
      () {
        const utc7 = StatsTimeConfig(tzOffsetMinutes: 420);
        final t1 = DateTime.utc(2026, 12, 9, 16, 3).millisecondsSinceEpoch;
        final t2 = DateTime.utc(2026, 12, 9, 17, 4).millisecondsSinceEpoch;
        final t3 = DateTime.utc(2026, 12, 9, 18, 5).millisecondsSinceEpoch;

        HeaderSnapshot snap(int utcMs, int downBytes) {
          return HeaderSnapshot(
            subscriptionId: 'sub-utc7',
            requestedAtMs: utcMs - 100,
            recordedAtMs: utcMs,
            statDayKey: utc7.dayKeyFor(utcMs),
            statHourSlot: utc7.hourSlotFor(utcMs),
            triggerSource: SnapshotTriggerSource.workmanager,
            status: SnapshotStatus.ok,
            httpStatus: 200,
            uploadBytes: 0,
            downloadBytes: downBytes,
            totalBytes: 100 * gib,
            expireEpochSec: 0,
          );
        }

        final reportGrace = calculator.buildReport(
          subscriptionId: 'sub-utc7',
          snapshots: <HeaderSnapshot>[
            snap(t1, 10 * gib),
            snap(t2, 13 * gib),
            snap(t3, 15 * gib),
          ],
          timeConfig: utc7,
          rolloverGraceMinutes: 60,
          nowUtcMs: t3,
        );

        final day1 = reportGrace.dailySummaries.firstWhere(
          (d) => d.dayKey == '2026-12-09',
        );
        final day2 = reportGrace.dailySummaries.firstWhere(
          (d) => d.dayKey == '2026-12-10',
        );
        expect(day1.totalBytes, 3 * gib);
        expect(day2.totalBytes, 2 * gib);

        final tPrev = DateTime.utc(2026, 12, 9, 15, 0).millisecondsSinceEpoch;
        final tNext = DateTime.utc(2026, 12, 10, 1, 0).millisecondsSinceEpoch;
        final reportGap = calculator.buildReport(
          subscriptionId: 'sub-utc7',
          snapshots: <HeaderSnapshot>[snap(tPrev, 0), snap(tNext, 10 * gib)],
          timeConfig: utc7,
          rolloverGraceMinutes: 15,
          nowUtcMs: tNext,
        );
        final gapDay1 = reportGap.dailySummaries.firstWhere(
          (d) => d.dayKey == '2026-12-09',
        );
        final gapDay2 = reportGap.dailySummaries.firstWhere(
          (d) => d.dayKey == '2026-12-10',
        );
        expect(gapDay1.totalBytes, 2 * gib);
        expect(gapDay2.totalBytes, 8 * gib);

        // 23:57 -> 00:57 UTC+7 (almost entire interval is today): must belong to today, NOT yesterday
        final tBeforeMid = DateTime.utc(
          2026,
          12,
          9,
          16,
          57,
        ).millisecondsSinceEpoch;
        final tAfterMid = DateTime.utc(
          2026,
          12,
          9,
          17,
          57,
        ).millisecondsSinceEpoch;
        final reportMostlyToday = calculator.buildReport(
          subscriptionId: 'sub-utc7',
          snapshots: <HeaderSnapshot>[
            snap(tBeforeMid, 10 * gib),
            snap(tAfterMid, 14 * gib),
          ],
          timeConfig: utc7,
          rolloverGraceMinutes: 15,
          nowUtcMs: tAfterMid,
        );
        final dec09 = reportMostlyToday.dailySummaries.firstWhere(
          (d) => d.dayKey == '2026-12-09',
        );
        final dec10 = reportMostlyToday.dailySummaries.firstWhere(
          (d) => d.dayKey == '2026-12-10',
        );
        expect(dec09.totalBytes, 0);
        expect(dec10.totalBytes, 4 * gib);
      },
    );

    test(
      'formats VND clearly without misleading cents and computes annual monthly-reset plans',
      () {
        expect(TrafficFormatter.formatCurrency(0.4, 'VND'), '< 1 ₫');
        expect(TrafficFormatter.formatCurrency(1.44, 'VND'), '1 ₫');
        expect(TrafficFormatter.formatCurrency(458.4, 'VND'), '458 ₫');
        expect(TrafficFormatter.formatCurrency(150000, 'VND'), '150.000 ₫');
        expect(TrafficFormatter.formatCurrency(1.44, 'USD'), '1.44 USD');

        const utc8 = StatsTimeConfig(tzOffsetMinutes: 480);
        final t0 = DateTime.utc(2026, 12, 8, 17, 0).millisecondsSinceEpoch;
        final t1 = DateTime.utc(2026, 12, 9, 2, 0).millisecondsSinceEpoch;
        final expireNextYear =
            DateTime.utc(2027, 12, 8).millisecondsSinceEpoch ~/ 1000;
        final annualSub = TrackedSubscription(
          id: 'sub-annual',
          source: TrackedSubscriptionSource.standaloneUrl,
          name: 'Annual 1TB/mo',
          url: 'https://annual.example.com/sub',
          costAmount: 1200000,
          costCurrency: 'VND',
          billingCycleMonths: 12,
          createdAtMs: t0,
          updatedAtMs: t1,
        );
        HeaderSnapshot makeSnap(int utcMs, int downBytes) {
          return HeaderSnapshot(
            subscriptionId: annualSub.id,
            requestedAtMs: utcMs - 100,
            recordedAtMs: utcMs,
            statDayKey: utc8.dayKeyFor(utcMs),
            statHourSlot: utc8.hourSlotFor(utcMs),
            triggerSource: SnapshotTriggerSource.workmanager,
            status: SnapshotStatus.ok,
            httpStatus: 200,
            uploadBytes: 0,
            downloadBytes: downBytes,
            totalBytes: 1024 * gib,
            expireEpochSec: expireNextYear,
          );
        }

        final report = calculator.buildReport(
          subscriptionId: annualSub.id,
          timeConfig: utc8,
          nowUtcMs: t1,
          snapshots: <HeaderSnapshot>[makeSnap(t0, 0), makeSnap(t1, 100 * gib)],
        );

        final cost = calculator.computeCostEstimate(
          subscription: annualSub,
          report: report,
        )!;
        expect(cost.monthlyPackageCost, closeTo(100000.0, 0.01));
        expect(cost.costPerTb, closeTo(100000.0, 0.01));

        final forecast = calculator.computeForecast(
          report: report,
          windowDays: 7,
          billingCycleMonths: annualSub.billingCycleMonths,
          nowUtcMs: t1,
        )!;
        expect(forecast.isMonthlyResetCycle, isTrue);
        expect(forecast.estimatedDaysRemaining, closeTo(9.24, 0.2));
        expect(forecast.runsOutBeforeExpiry, isTrue);
      },
    );

    test(
      'computes forecast, cost estimate, today-desc portfolio sorting, and quick report',
      () {
        const utc8 = StatsTimeConfig(tzOffsetMinutes: 480);
        final t0 = DateTime.utc(2026, 12, 8, 2, 0).millisecondsSinceEpoch;
        final t1 = DateTime.utc(2026, 12, 9, 2, 0).millisecondsSinceEpoch;
        final t2 = DateTime.utc(2026, 12, 9, 10, 0).millisecondsSinceEpoch;
        final subA = TrackedSubscription(
          id: 'sub-a',
          source: TrackedSubscriptionSource.standaloneUrl,
          name: 'Alpha 1TB',
          url: 'https://a.example.com/sub',
          costAmount: 100000,
          costCurrency: 'VND',
          createdAtMs: t0,
          updatedAtMs: t2,
        );
        final subB = TrackedSubscription(
          id: 'sub-b',
          source: TrackedSubscriptionSource.standaloneUrl,
          name: 'Beta 2TB',
          url: 'https://b.example.com/sub',
          costAmount: 200000,
          costCurrency: 'VND',
          createdAtMs: t0,
          updatedAtMs: t2,
        );

        HeaderSnapshot makeSubSnap(
          String subId,
          int utcMs,
          int downBytes,
          int totalBytes,
        ) {
          return HeaderSnapshot(
            subscriptionId: subId,
            requestedAtMs: utcMs - 100,
            recordedAtMs: utcMs,
            statDayKey: utc8.dayKeyFor(utcMs),
            statHourSlot: utc8.hourSlotFor(utcMs),
            triggerSource: SnapshotTriggerSource.workmanager,
            status: SnapshotStatus.ok,
            httpStatus: 200,
            uploadBytes: 0,
            downloadBytes: downBytes,
            totalBytes: totalBytes,
            expireEpochSec: 0,
          );
        }

        // Alpha: 900 GiB / 1024 GiB used (+20 GiB over Dec 9) -> ~6.2 days remaining
        final reportA = calculator.buildReport(
          subscriptionId: subA.id,
          timeConfig: utc8,
          nowUtcMs: t2,
          snapshots: <HeaderSnapshot>[
            makeSubSnap(subA.id, t0, 860 * gib, 1024 * gib),
            makeSubSnap(subA.id, t1, 880 * gib, 1024 * gib),
            makeSubSnap(subA.id, t2, 900 * gib, 1024 * gib),
          ],
        );
        // Beta: 500 GiB / 2048 GiB used (+50 GiB today) -> higher todayUsage
        final reportB = calculator.buildReport(
          subscriptionId: subB.id,
          timeConfig: utc8,
          nowUtcMs: t2,
          snapshots: <HeaderSnapshot>[
            makeSubSnap(subB.id, t1, 450 * gib, 2048 * gib),
            makeSubSnap(subB.id, t2, 500 * gib, 2048 * gib),
          ],
        );

        final forecastA = calculator.computeForecast(
          report: reportA,
          windowDays: 7,
          nowUtcMs: t2,
        );
        expect(forecastA, isNotNull);
        expect(forecastA!.remainingBytes, 124 * gib);
        expect(forecastA.estimatedDaysRemaining, closeTo(6.2, 0.2));

        final costA = calculator.computeCostEstimate(
          subscription: subA,
          report: reportA,
        );
        expect(costA, isNotNull);
        expect(costA!.costPerTb, closeTo(100000.0, 0.01));
        expect(costA.todayCost, greaterThan(0));

        final reportsMap = <String, TrafficReport>{
          subA.id: reportA,
          subB.id: reportB,
        };
        final subs = <TrackedSubscription>[subA, subB];

        final summary = calculator.buildPortfolioSummary(
          subscriptions: subs,
          reportsBySubId: reportsMap,
          settings: const StatsGlobalSettings(),
          nowUtcMs: t2,
        );
        expect(summary.items.first.subscription.id, subB.id);
        expect(summary.warningCount, 1);

        final quickText = calculator.formatQuickPortfolioReport(
          summary: summary,
          settings: const StatsGlobalSettings(),
          nowUtcMs: t2,
        );
        expect(quickText, contains('Alpha 1TB'));
        expect(quickText, contains('Beta 2TB'));
        expect(quickText, startsWith('----------------------------'));
        expect(quickText, contains('Flclash Hg · Báo cáo lưu lượng'));
        expect(quickText, isNot(contains('📊')));
      },
    );

    test(
      'ignores legacy partialHeader flag when both upload and download counters exist',
      () {
        const utc8 = StatsTimeConfig(tzOffsetMinutes: 480);
        final t0 = DateTime.utc(2026, 12, 13, 1, 0).millisecondsSinceEpoch;
        final report = calculator.buildReport(
          subscriptionId: 'sub-legacy',
          timeConfig: utc8,
          nowUtcMs: t0,
          snapshots: <HeaderSnapshot>[
            makeSnapshot(
              id: 1,
              utcMs: t0,
              status: SnapshotStatus.partialHeader,
              upload: 500,
              download: 1500,
              expire: null,
            ),
          ],
        );
        expect(report.todaySummary!.hasPartialData, isFalse);
      },
    );

    test(
      'computes reseller cycle reset countdown, safe daily budget, headroom, and permanent pace',
      () {
        const utc8 = StatsTimeConfig(tzOffsetMinutes: 480);
        // 2026-12-10 10:00 UTC+8 == 2026-12-10 02:00 UTC
        final nowMs = DateTime.utc(2026, 12, 10, 2, 0).millisecondsSinceEpoch;
        final t0 = nowMs - StatsTimeConfig.msPerDay;
        final expireOn20thNextYear =
            DateTime.utc(2027, 12, 20, 0, 0).millisecondsSinceEpoch ~/ 1000;

        HeaderSnapshot makeSnap(int utcMs, int downBytes, int? expireSec) {
          return HeaderSnapshot(
            subscriptionId: 'sub-cycle',
            requestedAtMs: utcMs - 100,
            recordedAtMs: utcMs,
            statDayKey: utc8.dayKeyFor(utcMs),
            statHourSlot: utc8.hourSlotFor(utcMs),
            triggerSource: SnapshotTriggerSource.workmanager,
            status: SnapshotStatus.ok,
            httpStatus: 200,
            uploadBytes: 0,
            downloadBytes: downBytes,
            totalBytes: 1000 * gib,
            expireEpochSec: expireSec,
          );
        }

        // Case 1: Under-pace monthly reset (used 100 GB, avg 25 GB/d, reset on day 20 -> ~9.58d left)
        // Remaining = 900 GB, budget ~93.9 GB/d -> headroom +68.9 GB/d -> underPace!
        final underReport = calculator.buildReport(
          subscriptionId: 'sub-cycle',
          timeConfig: utc8,
          nowUtcMs: nowMs,
          snapshots: <HeaderSnapshot>[
            makeSnap(t0, 75 * gib, expireOn20thNextYear),
            makeSnap(nowMs, 100 * gib, expireOn20thNextYear),
          ],
        );
        final underForecast = calculator.computeForecast(
          report: underReport,
          windowDays: 7,
          billingCycleMonths: 12,
          nowUtcMs: nowMs,
        )!;
        expect(underForecast.paceStatus, ForecastPaceStatus.underPace);
        expect(underForecast.cycleResetDayOfMonth, 20);
        expect(underForecast.daysUntilCycleReset, closeTo(9.58, 0.25));
        expect(underForecast.headroomBytesPerDay!, greaterThan(50 * gib));

        // Explicit monthlyResetDay override = 15 (~4.58d until Dec 15)
        final overrideForecast = calculator.computeForecast(
          report: underReport,
          windowDays: 7,
          billingCycleMonths: 12,
          monthlyResetDay: 15,
          nowUtcMs: nowMs,
        )!;
        expect(overrideForecast.cycleResetDayOfMonth, 15);
        expect(overrideForecast.daysUntilCycleReset, closeTo(4.58, 0.25));

        // Case 2: Balanced pace (~88% of cycle used: 800 GB used, +80 GB across 1d vs ~11d reset)
        final balancedReport = calculator.buildReport(
          subscriptionId: 'sub-cycle',
          timeConfig: utc8,
          nowUtcMs: nowMs,
          snapshots: <HeaderSnapshot>[
            makeSnap(t0, 780 * gib, expireOn20thNextYear),
            makeSnap(nowMs, 800 * gib, expireOn20thNextYear),
          ],
        );
        final balancedForecast = calculator.computeForecast(
          report: balancedReport,
          windowDays: 7,
          billingCycleMonths: 12,
          nowUtcMs: nowMs,
        )!;
        expect(balancedForecast.paceStatus, ForecastPaceStatus.balanced);
        expect(balancedForecast.projectedCycleRatio, greaterThanOrEqualTo(0.8));

        // Case 3: Permanent plan (no expire, no monthly reset)
        final permReport = calculator.buildReport(
          subscriptionId: 'sub-cycle',
          timeConfig: utc8,
          nowUtcMs: nowMs,
          snapshots: <HeaderSnapshot>[
            makeSnap(t0, 100 * gib, null),
            makeSnap(nowMs, 150 * gib, null),
          ],
        );
        final permForecast = calculator.computeForecast(
          report: permReport,
          windowDays: 7,
          billingCycleMonths: null,
          nowUtcMs: nowMs,
        )!;
        expect(permForecast.paceStatus, ForecastPaceStatus.permanent);
        expect(permForecast.runsOutBeforeExpiry, isFalse);
        expect(permForecast.estimatedDaysRemaining, closeTo(34.0, 0.2));
      },
    );
  });
}
