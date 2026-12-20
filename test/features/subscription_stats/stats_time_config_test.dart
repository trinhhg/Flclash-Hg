import 'package:fl_clash/features/subscription_stats/subscription_stats.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('StatsTimeConfig', () {
    test('defaults to UTC+8 starting at 00:00', () {
      const config = StatsTimeConfig();
      expect(config.tzOffsetMinutes, 480);
      expect(config.dayStartMinute, 0);
      expect(config.formatUtcOffset(), 'UTC+8');
      expect(config.formatDayStart(), '00:00');
    });

    test(
      'classifies 23:59 and 00:00 UTC+8 accurately regardless of host TZ',
      () {
        const config = StatsTimeConfig();
        final beforeMidnightUtc = DateTime.utc(
          2026,
          12,
          8,
          15,
          59,
          59,
        ).millisecondsSinceEpoch;
        final atMidnightUtc = DateTime.utc(
          2026,
          12,
          8,
          16,
          0,
          0,
        ).millisecondsSinceEpoch;

        expect(config.dayKeyFor(beforeMidnightUtc), '2026-12-08');
        expect(config.hourSlotFor(beforeMidnightUtc), 23);

        expect(config.dayKeyFor(atMidnightUtc), '2026-12-09');
        expect(config.hourSlotFor(atMidnightUtc), 0);
      },
    );

    test('supports admin-configurable UTC offsets and custom day start', () {
      final utc7 = StatsTimeConfig.validated(tzOffsetMinutes: 420);
      final utc0 = StatsTimeConfig.validated(tzOffsetMinutes: 0);
      final utcMinus5 = StatsTimeConfig.validated(tzOffsetMinutes: -300);
      final indiaHalfHour = StatsTimeConfig.validated(tzOffsetMinutes: 330);
      final customDayStart = StatsTimeConfig.validated(
        tzOffsetMinutes: 480,
        dayStartMinute: 360,
      );

      final sampleUtc = DateTime.utc(
        2026,
        12,
        8,
        16,
        30,
        0,
      ).millisecondsSinceEpoch;
      expect(utc7.dayKeyFor(sampleUtc), '2026-12-08');
      expect(utc7.hourSlotFor(sampleUtc), 23);
      expect(utc0.dayKeyFor(sampleUtc), '2026-12-08');
      expect(utc0.hourSlotFor(sampleUtc), 16);
      expect(utcMinus5.dayKeyFor(sampleUtc), '2026-12-08');
      expect(utcMinus5.hourSlotFor(sampleUtc), 11);
      expect(indiaHalfHour.formatUtcOffset(), 'UTC+5:30');
      expect(indiaHalfHour.dayKeyFor(sampleUtc), '2026-12-08');
      expect(indiaHalfHour.hourSlotFor(sampleUtc), 22);

      // 2026-12-09 05:59 UTC+8 belongs to 2026-12-08 when day starts at 06:00.
      final utc8_0559 = DateTime.utc(
        2026,
        12,
        8,
        21,
        59,
        0,
      ).millisecondsSinceEpoch;
      final utc8_0600 = DateTime.utc(
        2026,
        12,
        8,
        22,
        0,
        0,
      ).millisecondsSinceEpoch;
      expect(customDayStart.dayKeyFor(utc8_0559), '2026-12-08');
      expect(customDayStart.dayKeyFor(utc8_0600), '2026-12-09');
    });

    test('validates bounds on tzOffsetMinutes and dayStartMinute', () {
      expect(
        () => StatsTimeConfig.validated(tzOffsetMinutes: -721),
        throwsRangeError,
      );
      expect(
        () => StatsTimeConfig.validated(tzOffsetMinutes: 841),
        throwsRangeError,
      );
      expect(
        () => StatsTimeConfig.validated(dayStartMinute: 1440),
        throwsRangeError,
      );
    });

    test('computes ISO week and month keys cleanly', () {
      const config = StatsTimeConfig();
      expect(config.isoWeekKeyForDay('2026-12-07'), '2026-W50');
      expect(config.isoWeekKeyForDay('2026-12-13'), '2026-W50');
      expect(config.isoWeekKeyForDay('2026-12-14'), '2026-W51');
      expect(config.monthKeyForDay('2026-12-09'), '2026-12');
    });

    test('aligns periodic sync timestamps cleanly to clock boundaries', () {
      const utc7 = StatsTimeConfig(tzOffsetMinutes: 420);
      // 2026-12-13 18:22:15 UTC+7 == 2026-12-13 11:22:15 UTC
      final midHour = DateTime.utc(
        2026,
        12,
        13,
        11,
        22,
        15,
      ).millisecondsSinceEpoch;
      expect(
        utc7.nextAlignedBoundaryUtcMs(midHour, 60),
        DateTime.utc(2026, 12, 13, 12, 0).millisecondsSinceEpoch,
      );
      expect(
        utc7.nextAlignedBoundaryUtcMs(midHour, 30),
        DateTime.utc(2026, 12, 13, 11, 30).millisecondsSinceEpoch,
      );
      expect(
        utc7.nextAlignedBoundaryUtcMs(midHour, 15),
        DateTime.utc(2026, 12, 13, 11, 30).millisecondsSinceEpoch,
      );
      expect(
        utc7.nextAlignedBoundaryUtcMs(midHour, 120),
        DateTime.utc(2026, 12, 13, 13, 0).millisecondsSinceEpoch,
      );
      // 23:55 UTC+7 -> 00:00 next day UTC+7 (17:00 UTC)
      final lateNight = DateTime.utc(
        2026,
        12,
        13,
        16,
        55,
      ).millisecondsSinceEpoch;
      expect(
        utc7.nextAlignedBoundaryUtcMs(lateNight, 60),
        DateTime.utc(2026, 12, 13, 17, 0).millisecondsSinceEpoch,
      );
      expect(
        utc7.nextAlignedBoundaryUtcMs(lateNight, 45),
        DateTime.utc(2026, 12, 13, 17, 0).millisecondsSinceEpoch,
      );
      // Right at 19:00:00 UTC+7 advances to 20:00:00 when within minLeadMs
      final exact = DateTime.utc(2026, 12, 13, 12, 0).millisecondsSinceEpoch;
      expect(
        utc7.nextAlignedBoundaryUtcMs(exact - 2000, 60, minLeadMs: 10000),
        DateTime.utc(2026, 12, 13, 13, 0).millisecondsSinceEpoch,
      );
    });
  });

  group('TrafficFormatter', () {
    test('formats binary 1024 and decimal 1000 consistently', () {
      const oneGib = 1024 * 1024 * 1024;
      expect(
        TrafficFormatter.bytesToGb(
          oneGib,
          unitSystem: TrafficUnitSystem.binary1024,
        ),
        1.0,
      );
      expect(
        TrafficFormatter.formatBytes(
          oneGib,
          unitSystem: TrafficUnitSystem.binary1024,
        ),
        '1 GB',
      );
      expect(
        TrafficFormatter.formatBytes(
          1000 * 1000 * 1000,
          unitSystem: TrafficUnitSystem.decimal1000,
        ),
        '1 GB',
      );
      expect(TrafficFormatter.formatBytes(0), '0 B');
      expect(
        TrafficFormatter.formatGbPerHour(
          (oneGib * 3).toDouble(),
          unitSystem: TrafficUnitSystem.binary1024,
        ),
        '3 GB/h',
      );
    });

    test('respects auto, gbOnly, and hybrid TrafficDisplayMode', () {
      const oneGib = 1024 * 1024 * 1024;
      const twoPointFiveTib = 2560 * oneGib;
      const tenTib = 10 * 1024 * oneGib;

      expect(
        TrafficFormatter.formatBytes(
          twoPointFiveTib,
          displayMode: TrafficDisplayMode.auto,
        ),
        '2.5 TB',
      );
      expect(
        TrafficFormatter.formatBytes(
          twoPointFiveTib,
          displayMode: TrafficDisplayMode.gbOnly,
          isQuotaTotal: true,
        ),
        '2560 GB',
      );
      expect(
        TrafficFormatter.formatBytes(
          twoPointFiveTib,
          displayMode: TrafficDisplayMode.hybrid,
          isQuotaTotal: false,
        ),
        '2560 GB',
      );
      expect(
        TrafficFormatter.formatBytes(
          tenTib,
          displayMode: TrafficDisplayMode.hybrid,
          isQuotaTotal: true,
        ),
        '10 TB',
      );
      expect(
        TrafficFormatter.formatSignedBytes(
          twoPointFiveTib,
          displayMode: TrafficDisplayMode.hybrid,
        ),
        '+2560 GB',
      );
    });
  });
}
