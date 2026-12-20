import '../models/stats_time_config.dart';
import '../models/tracked_subscription.dart';
import '../models/traffic_report.dart';

enum TrafficUsagePeriod { day, week, month }

class TrafficUsageSlot {
  const TrafficUsageSlot({
    required this.key,
    required this.index,
    this.date,
    required this.uploadBytes,
    required this.downloadBytes,
    required this.totalBytes,
    this.isToday = false,
    this.costByCurrency = const <String, double>{},
  });

  final String key;
  final int index;
  final DateTime? date;
  final int uploadBytes;
  final int downloadBytes;
  final int totalBytes;
  final bool isToday;
  final Map<String, double> costByCurrency;
}

class TrafficUsageSourceBreakdown {
  const TrafficUsageSourceBreakdown({
    required this.subscriptionId,
    required this.subscriptionName,
    required this.uploadBytes,
    required this.downloadBytes,
    required this.totalBytes,
    this.costAmount,
    this.costCurrency,
  });

  final String subscriptionId;
  final String subscriptionName;
  final int uploadBytes;
  final int downloadBytes;
  final int totalBytes;
  final double? costAmount;
  final String? costCurrency;
}

class TrafficUsageData {
  const TrafficUsageData({
    required this.period,
    required this.offset,
    required this.startDate,
    required this.endDate,
    required this.slots,
    required this.totalUploadBytes,
    required this.totalDownloadBytes,
    required this.totalBytes,
    required this.maxSlotBytes,
    required this.sourceBreakdowns,
    this.totalCostByCurrency = const <String, double>{},
  });

  final TrafficUsagePeriod period;
  final int offset;
  final DateTime startDate;
  final DateTime endDate;
  final List<TrafficUsageSlot> slots;
  final int totalUploadBytes;
  final int totalDownloadBytes;
  final int totalBytes;
  final int maxSlotBytes;
  final List<TrafficUsageSourceBreakdown> sourceBreakdowns;
  final Map<String, double> totalCostByCurrency;
}

class TrafficUsageAggregator {
  const TrafficUsageAggregator._();

  static TrafficUsageData build({
    required List<TrackedSubscription> subscriptions,
    required Map<String, TrafficReport> reportsBySubId,
    required StatsTimeConfig timeConfig,
    required TrafficUsagePeriod period,
    int offset = 0,
    String? filterSubscriptionId,
    String defaultCurrency = 'VND',
    int? nowUtcMs,
  }) {
    final safeOffset = offset > 0 ? 0 : offset;
    final nowMs = nowUtcMs ?? DateTime.now().toUtc().millisecondsSinceEpoch;
    final todayDate = _parseDayKey(timeConfig.dayKeyFor(nowMs));

    final included = filterSubscriptionId == null
        ? subscriptions
        : subscriptions
              .where((s) => s.id == filterSubscriptionId)
              .toList(growable: false);

    final dailyMaps = <String, Map<String, DailyTrafficSummary>>{
      for (final sub in included)
        sub.id: <String, DailyTrafficSummary>{
          for (final d
              in reportsBySubId[sub.id]?.dailySummaries ??
                  const <DailyTrafficSummary>[])
            d.dayKey: d,
        },
    };

    final costRates = <String, ({double costPerByte, String currency})>{};
    for (final sub in included) {
      final amount = sub.costAmount;
      if (amount == null || !amount.isFinite || amount <= 0) {
        continue;
      }
      final quotaTotal =
          reportsBySubId[sub.id]?.health.latestValidSnapshot?.totalBytes;
      if (quotaTotal == null || quotaTotal <= 0) {
        continue;
      }
      final cycleMonths =
          (sub.billingCycleMonths != null && sub.billingCycleMonths! > 0)
          ? sub.billingCycleMonths
          : null;
      final effectivePeriodCost = cycleMonths != null
          ? amount / cycleMonths
          : amount;
      final currency = (sub.costCurrency?.trim().isNotEmpty ?? false)
          ? sub.costCurrency!.trim()
          : defaultCurrency;
      costRates[sub.id] = (
        costPerByte: effectivePeriodCost / quotaTotal,
        currency: currency,
      );
    }

    final subUp = <String, int>{for (final sub in included) sub.id: 0};
    final subDown = <String, int>{for (final sub in included) sub.id: 0};

    late final DateTime startDate;
    late final DateTime endDate;
    final slots = <TrafficUsageSlot>[];

    switch (period) {
      case TrafficUsagePeriod.day:
        final targetDate = todayDate.add(Duration(days: safeOffset));
        final targetKey = _formatDayKey(targetDate);
        startDate = targetDate;
        endDate = targetDate;

        for (var hour = 0; hour < 24; hour++) {
          var slotUp = 0;
          var slotDown = 0;
          final slotCosts = <String, double>{};
          for (final sub in included) {
            final summary = dailyMaps[sub.id]?[targetKey];
            if (summary != null && hour < summary.hourlyBuckets.length) {
              final bucket = summary.hourlyBuckets[hour];
              slotUp += bucket.uploadBytes;
              slotDown += bucket.downloadBytes;
              subUp[sub.id] = (subUp[sub.id] ?? 0) + bucket.uploadBytes;
              subDown[sub.id] = (subDown[sub.id] ?? 0) + bucket.downloadBytes;
              final added = bucket.uploadBytes + bucket.downloadBytes;
              final rate = costRates[sub.id];
              if (rate != null && added > 0) {
                slotCosts[rate.currency] =
                    (slotCosts[rate.currency] ?? 0.0) +
                    added * rate.costPerByte;
              }
            }
          }
          slots.add(
            TrafficUsageSlot(
              key: '${hour.toString().padLeft(2, '0')}:00',
              index: hour,
              date: targetDate,
              uploadBytes: slotUp,
              downloadBytes: slotDown,
              totalBytes: slotUp + slotDown,
              isToday: targetDate == todayDate,
              costByCurrency: Map<String, double>.unmodifiable(slotCosts),
            ),
          );
        }

      case TrafficUsagePeriod.week:
        final thisMonday = todayDate.subtract(
          Duration(days: todayDate.weekday - DateTime.monday),
        );
        final targetMonday = thisMonday.add(Duration(days: safeOffset * 7));
        startDate = targetMonday;
        endDate = targetMonday.add(const Duration(days: 6));

        for (var i = 0; i < 7; i++) {
          final slotDate = targetMonday.add(Duration(days: i));
          final dayKey = _formatDayKey(slotDate);
          var slotUp = 0;
          var slotDown = 0;
          final slotCosts = <String, double>{};
          for (final sub in included) {
            final summary = dailyMaps[sub.id]?[dayKey];
            if (summary != null) {
              slotUp += summary.uploadBytes;
              slotDown += summary.downloadBytes;
              subUp[sub.id] = (subUp[sub.id] ?? 0) + summary.uploadBytes;
              subDown[sub.id] = (subDown[sub.id] ?? 0) + summary.downloadBytes;
              final added = summary.uploadBytes + summary.downloadBytes;
              final rate = costRates[sub.id];
              if (rate != null && added > 0) {
                slotCosts[rate.currency] =
                    (slotCosts[rate.currency] ?? 0.0) +
                    added * rate.costPerByte;
              }
            }
          }
          slots.add(
            TrafficUsageSlot(
              key: dayKey,
              index: i,
              date: slotDate,
              uploadBytes: slotUp,
              downloadBytes: slotDown,
              totalBytes: slotUp + slotDown,
              isToday: slotDate == todayDate,
              costByCurrency: Map<String, double>.unmodifiable(slotCosts),
            ),
          );
        }

      case TrafficUsagePeriod.month:
        final shiftedMonths =
            (todayDate.year * 12 + (todayDate.month - 1)) + safeOffset;
        final targetYear = shiftedMonths ~/ 12;
        final targetMonth = (shiftedMonths % 12) + 1;
        final daysInMonth = DateTime.utc(targetYear, targetMonth + 1, 0).day;
        startDate = DateTime.utc(targetYear, targetMonth, 1);
        endDate = DateTime.utc(targetYear, targetMonth, daysInMonth);

        for (var day = 1; day <= daysInMonth; day++) {
          final slotDate = DateTime.utc(targetYear, targetMonth, day);
          final dayKey = _formatDayKey(slotDate);
          var slotUp = 0;
          var slotDown = 0;
          final slotCosts = <String, double>{};
          for (final sub in included) {
            final summary = dailyMaps[sub.id]?[dayKey];
            if (summary != null) {
              slotUp += summary.uploadBytes;
              slotDown += summary.downloadBytes;
              subUp[sub.id] = (subUp[sub.id] ?? 0) + summary.uploadBytes;
              subDown[sub.id] = (subDown[sub.id] ?? 0) + summary.downloadBytes;
              final added = summary.uploadBytes + summary.downloadBytes;
              final rate = costRates[sub.id];
              if (rate != null && added > 0) {
                slotCosts[rate.currency] =
                    (slotCosts[rate.currency] ?? 0.0) +
                    added * rate.costPerByte;
              }
            }
          }
          slots.add(
            TrafficUsageSlot(
              key: dayKey,
              index: day - 1,
              date: slotDate,
              uploadBytes: slotUp,
              downloadBytes: slotDown,
              totalBytes: slotUp + slotDown,
              isToday: slotDate == todayDate,
              costByCurrency: Map<String, double>.unmodifiable(slotCosts),
            ),
          );
        }
    }

    var totalUp = 0;
    var totalDown = 0;
    var maxSlot = 0;
    for (final slot in slots) {
      totalUp += slot.uploadBytes;
      totalDown += slot.downloadBytes;
      if (slot.totalBytes > maxSlot) {
        maxSlot = slot.totalBytes;
      }
    }

    final totalCostByCurrency = <String, double>{};
    final breakdowns = <TrafficUsageSourceBreakdown>[];
    for (final sub in included) {
      final up = subUp[sub.id] ?? 0;
      final down = subDown[sub.id] ?? 0;
      final total = up + down;
      final rate = costRates[sub.id];
      final double? subCost = rate != null ? total * rate.costPerByte : null;
      if (rate != null && subCost != null && subCost > 0) {
        totalCostByCurrency[rate.currency] =
            (totalCostByCurrency[rate.currency] ?? 0.0) + subCost;
      }
      breakdowns.add(
        TrafficUsageSourceBreakdown(
          subscriptionId: sub.id,
          subscriptionName: sub.name,
          uploadBytes: up,
          downloadBytes: down,
          totalBytes: total,
          costAmount: subCost,
          costCurrency: rate?.currency,
        ),
      );
    }
    breakdowns.sort((a, b) {
      final cmp = b.totalBytes.compareTo(a.totalBytes);
      if (cmp != 0) {
        return cmp;
      }
      return a.subscriptionName.toLowerCase().compareTo(
        b.subscriptionName.toLowerCase(),
      );
    });

    return TrafficUsageData(
      period: period,
      offset: safeOffset,
      startDate: startDate,
      endDate: endDate,
      slots: List<TrafficUsageSlot>.unmodifiable(slots),
      totalUploadBytes: totalUp,
      totalDownloadBytes: totalDown,
      totalBytes: totalUp + totalDown,
      maxSlotBytes: maxSlot,
      sourceBreakdowns: List<TrafficUsageSourceBreakdown>.unmodifiable(
        breakdowns,
      ),
      totalCostByCurrency: Map<String, double>.unmodifiable(
        totalCostByCurrency,
      ),
    );
  }

  static DateTime _parseDayKey(String dayKey) {
    final parts = dayKey.split('-');
    return DateTime.utc(
      int.parse(parts[0]),
      int.parse(parts[1]),
      int.parse(parts[2]),
    );
  }

  static String _formatDayKey(DateTime dt) {
    final y = dt.year.toString().padLeft(4, '0');
    final m = dt.month.toString().padLeft(2, '0');
    final d = dt.day.toString().padLeft(2, '0');
    return '$y-$m-$d';
  }
}
