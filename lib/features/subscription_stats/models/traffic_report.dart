import 'header_snapshot.dart';
import 'stats_time_config.dart';
import 'tracked_subscription.dart';

enum CounterResetPolicy { countCurrentAsPostReset, ignoreResetInterval }

enum DeltaAllocationMode { prorateAcrossBoundaries, assignToRecordedSlot }

class SnapshotDelta {
  const SnapshotDelta({
    required this.previousSnapshot,
    required this.currentSnapshot,
    required this.durationMs,
    required this.uploadDeltaBytes,
    required this.downloadDeltaBytes,
    required this.totalDeltaBytes,
    required this.isUploadCounterReset,
    required this.isDownloadCounterReset,
    required this.isQuotaChanged,
    required this.isExpireChanged,
    required this.isPlanChangedSuspected,
    required this.isPartial,
  });

  final HeaderSnapshot previousSnapshot;
  final HeaderSnapshot currentSnapshot;
  final int durationMs;
  final int? uploadDeltaBytes;
  final int? downloadDeltaBytes;
  final int? totalDeltaBytes;
  final bool isUploadCounterReset;
  final bool isDownloadCounterReset;
  final bool isQuotaChanged;
  final bool isExpireChanged;
  final bool isPlanChangedSuspected;
  final bool isPartial;

  bool get hasAnyReset => isUploadCounterReset || isDownloadCounterReset;
}

class HourlyTrafficBucket {
  const HourlyTrafficBucket({
    required this.dayKey,
    required this.hourSlot,
    required this.uploadBytes,
    required this.downloadBytes,
    required this.totalBytes,
    required this.sampleCount,
    required this.isEstimated,
    required this.hasReset,
    required this.hasPartialData,
  });

  final String dayKey;
  final int hourSlot;
  final int uploadBytes;
  final int downloadBytes;
  final int totalBytes;
  final int sampleCount;
  final bool isEstimated;
  final bool hasReset;
  final bool hasPartialData;
}

class DailyTrafficSummary {
  const DailyTrafficSummary({
    required this.dayKey,
    required this.uploadBytes,
    required this.downloadBytes,
    required this.totalBytes,
    required this.observedHours,
    required this.averageBytesPerHour,
    required this.hourlyBuckets,
    required this.sampleCount,
    required this.hasReset,
    required this.hasPartialData,
    required this.hasEstimatedBuckets,
  });

  final String dayKey;
  final int uploadBytes;
  final int downloadBytes;
  final int totalBytes;
  final double observedHours;
  final double averageBytesPerHour;
  final List<HourlyTrafficBucket> hourlyBuckets;
  final int sampleCount;
  final bool hasReset;
  final bool hasPartialData;
  final bool hasEstimatedBuckets;
}

class PeriodTrafficSummary {
  const PeriodTrafficSummary({
    required this.periodKey,
    required this.uploadBytes,
    required this.downloadBytes,
    required this.totalBytes,
    required this.dayCount,
    required this.averageBytesPerHour,
    required this.hasReset,
    required this.hasPartialData,
  });

  final String periodKey;
  final int uploadBytes;
  final int downloadBytes;
  final int totalBytes;
  final int dayCount;
  final double averageBytesPerHour;
  final bool hasReset;
  final bool hasPartialData;
}

class SubscriptionHealthStatus {
  const SubscriptionHealthStatus({
    required this.lastAttemptAtMs,
    required this.lastSuccessAtMs,
    required this.lastErrorAtMs,
    required this.lastErrorStatus,
    required this.lastErrorMessage,
    required this.latestValidSnapshot,
    required this.latestSnapshot,
    required this.consecutiveAuthErrors,
    required this.isPossiblyRevoked,
    required this.isExpired,
  });

  final int? lastAttemptAtMs;
  final int? lastSuccessAtMs;
  final int? lastErrorAtMs;
  final SnapshotStatus? lastErrorStatus;
  final String? lastErrorMessage;
  final HeaderSnapshot? latestValidSnapshot;
  final HeaderSnapshot? latestSnapshot;
  final int consecutiveAuthErrors;
  final bool isPossiblyRevoked;
  final bool isExpired;

  bool get hasRecentError =>
      latestSnapshot != null && !latestSnapshot!.isSuccess;
}

enum ForecastPaceStatus { permanent, overPace, underPace, balanced }

class ForecastEstimate {
  const ForecastEstimate({
    required this.remainingBytes,
    required this.avgDailyBytes,
    required this.estimatedDaysRemaining,
    required this.runsOutBeforeExpiry,
    required this.windowDays,
    this.isMonthlyResetCycle = false,
    this.daysUntilExpiry,
    this.daysUntilCycleReset,
    this.cycleResetDayOfMonth,
    this.safeDailyBudgetBytes,
    this.headroomBytesPerDay,
    this.projectedCycleRatio,
    this.paceStatus = ForecastPaceStatus.permanent,
  });

  final int remainingBytes;
  final double avgDailyBytes;
  final double? estimatedDaysRemaining;
  final bool runsOutBeforeExpiry;
  final int windowDays;
  final bool isMonthlyResetCycle;
  final double? daysUntilExpiry;
  final double? daysUntilCycleReset;
  final int? cycleResetDayOfMonth;
  final double? safeDailyBudgetBytes;
  final double? headroomBytesPerDay;
  final double? projectedCycleRatio;
  final ForecastPaceStatus paceStatus;
}

class CostEstimate {
  const CostEstimate({
    required this.currency,
    required this.costPerTb,
    required this.costPerGb,
    required this.todayCost,
    required this.monthCost,
    required this.totalUsedCost,
    this.monthlyPackageCost,
    this.billingCycleMonths,
  });

  final String currency;
  final double costPerTb;
  final double costPerGb;
  final double todayCost;
  final double monthCost;
  final double totalUsedCost;
  final double? monthlyPackageCost;
  final int? billingCycleMonths;
}

class PortfolioItemSummary {
  const PortfolioItemSummary({
    required this.subscription,
    required this.report,
    required this.usedBytes,
    required this.totalBytes,
    required this.remainingBytes,
    required this.usedRatio,
    required this.todayBytes,
    required this.weekBytes,
    required this.monthBytes,
    required this.forecast,
    required this.costEstimate,
    required this.urgencyScore,
  });

  final TrackedSubscription subscription;
  final TrafficReport report;
  final int? usedBytes;
  final int? totalBytes;
  final int? remainingBytes;
  final double? usedRatio;
  final int todayBytes;
  final int weekBytes;
  final int monthBytes;
  final ForecastEstimate? forecast;
  final CostEstimate? costEstimate;
  final double urgencyScore;
}

class PortfolioSummary {
  const PortfolioSummary({
    required this.items,
    required this.totalTodayBytes,
    required this.totalTodayUpload,
    required this.totalTodayDownload,
    required this.totalWeekBytes,
    required this.totalMonthBytes,
    required this.activeCount,
    required this.warningCount,
    required this.errorCount,
    required this.todayCostByCurrency,
    required this.monthCostByCurrency,
  });

  final List<PortfolioItemSummary> items;
  final int totalTodayBytes;
  final int totalTodayUpload;
  final int totalTodayDownload;
  final int totalWeekBytes;
  final int totalMonthBytes;
  final int activeCount;
  final int warningCount;
  final int errorCount;
  final Map<String, double> todayCostByCurrency;
  final Map<String, double> monthCostByCurrency;
}

class TrafficReport {
  const TrafficReport({
    required this.subscriptionId,
    required this.timeConfig,
    required this.unitSystem,
    required this.generatedAtMs,
    required this.todayDayKey,
    required this.health,
    required this.deltas,
    required this.dailySummaries,
    required this.weeklySummaries,
    required this.monthlySummaries,
    this.averageBytesPerDay = 0.0,
    this.averageBytesPerWeek = 0.0,
    this.averageBytesPerMonth = 0.0,
  });

  final String subscriptionId;
  final StatsTimeConfig timeConfig;
  final TrafficUnitSystem unitSystem;
  final int generatedAtMs;
  final String todayDayKey;
  final SubscriptionHealthStatus health;
  final List<SnapshotDelta> deltas;
  final List<DailyTrafficSummary> dailySummaries;
  final List<PeriodTrafficSummary> weeklySummaries;
  final List<PeriodTrafficSummary> monthlySummaries;
  final double averageBytesPerDay;
  final double averageBytesPerWeek;
  final double averageBytesPerMonth;

  SnapshotDelta? get latestDelta => deltas.isEmpty ? null : deltas.last;

  DailyTrafficSummary? get todaySummary {
    for (final summary in dailySummaries) {
      if (summary.dayKey == todayDayKey) {
        return summary;
      }
    }
    return null;
  }

  PeriodTrafficSummary? get currentWeekSummary {
    final key = timeConfig.isoWeekKeyForDay(todayDayKey);
    for (final summary in weeklySummaries) {
      if (summary.periodKey == key) {
        return summary;
      }
    }
    return weeklySummaries.isEmpty ? null : weeklySummaries.first;
  }

  PeriodTrafficSummary? get currentMonthSummary {
    final key = timeConfig.monthKeyForDay(todayDayKey);
    for (final summary in monthlySummaries) {
      if (summary.periodKey == key) {
        return summary;
      }
    }
    return monthlySummaries.isEmpty ? null : monthlySummaries.first;
  }
}
