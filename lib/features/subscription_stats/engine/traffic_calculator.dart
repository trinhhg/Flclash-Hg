import 'dart:math' as math;

import '../models/header_snapshot.dart';
import '../models/stats_global_settings.dart';
import '../models/stats_time_config.dart';
import '../models/tracked_subscription.dart';
import '../models/traffic_report.dart';

class TrafficCalculator {
  const TrafficCalculator();

  static const Set<int> _authRevokedStatuses = <int>{401, 403, 404, 410};

  TrafficReport buildReport({
    required String subscriptionId,
    required List<HeaderSnapshot> snapshots,
    required StatsTimeConfig timeConfig,
    TrafficUnitSystem unitSystem = TrafficUnitSystem.binary1024,
    CounterResetPolicy resetPolicy = CounterResetPolicy.countCurrentAsPostReset,
    DeltaAllocationMode allocationMode =
        DeltaAllocationMode.prorateAcrossBoundaries,
    int rolloverGraceMinutes = 15,
    int? nowUtcMs,
  }) {
    final nowMs = nowUtcMs ?? DateTime.now().toUtc().millisecondsSinceEpoch;
    final todayDayKey = timeConfig.dayKeyFor(nowMs);

    final sorted = List<HeaderSnapshot>.of(snapshots)
      ..sort((a, b) {
        final cmp = a.recordedAtMs.compareTo(b.recordedAtMs);
        if (cmp != 0) {
          return cmp;
        }
        return (a.id ?? 0).compareTo(b.id ?? 0);
      });

    final health = _computeHealth(sorted, nowMs);
    final usableSnapshots = sorted
        .where((s) => s.isUsableForTraffic)
        .toList(growable: false);
    final deltas = _computeDeltas(usableSnapshots, resetPolicy);

    final bucketsByDay = <String, List<_MutableHourlyBucket>>{};
    final sampleDays = <String>{todayDayKey};
    for (final snapshot in sorted) {
      sampleDays.add(timeConfig.dayKeyFor(snapshot.recordedAtMs));
    }

    _MutableHourlyBucket bucketFor(String dayKey, int hourSlot) {
      sampleDays.add(dayKey);
      final dayBuckets = bucketsByDay.putIfAbsent(
        dayKey,
        () => List<_MutableHourlyBucket>.generate(
          24,
          (hour) => _MutableHourlyBucket(dayKey: dayKey, hourSlot: hour),
        ),
      );
      return dayBuckets[hourSlot];
    }

    for (final snapshot in usableSnapshots) {
      final dayKey = timeConfig.dayKeyFor(snapshot.recordedAtMs);
      final hourSlot = timeConfig.hourSlotFor(snapshot.recordedAtMs);
      final bucket = bucketFor(dayKey, hourSlot);
      bucket.sampleCount += 1;
      if (snapshot.status == SnapshotStatus.partialHeader &&
          (snapshot.uploadBytes == null || snapshot.downloadBytes == null)) {
        bucket.hasPartialData = true;
      }
    }

    for (final delta in deltas) {
      _allocateDelta(
        delta: delta,
        timeConfig: timeConfig,
        allocationMode: allocationMode,
        rolloverGraceMinutes: rolloverGraceMinutes,
        bucketFor: bucketFor,
      );
    }

    for (final dayKey in sampleDays) {
      bucketsByDay.putIfAbsent(
        dayKey,
        () => List<_MutableHourlyBucket>.generate(
          24,
          (hour) => _MutableHourlyBucket(dayKey: dayKey, hourSlot: hour),
        ),
      );
    }

    final firstUsableMs = usableSnapshots.isEmpty
        ? null
        : usableSnapshots.first.recordedAtMs;
    final sortedDays = sampleDays.toList()..sort((a, b) => b.compareTo(a));

    final dailySummaries = <DailyTrafficSummary>[];
    for (final dayKey in sortedDays) {
      final mutableBuckets = bucketsByDay[dayKey]!;
      final hourlyBuckets = mutableBuckets
          .map((b) => b.toImmutable())
          .toList(growable: false);

      var dayUpload = 0;
      var dayDownload = 0;
      var dayTotal = 0;
      var daySamples = 0;
      var hasReset = false;
      var hasPartialData = false;
      var hasEstimatedBuckets = false;

      for (final bucket in hourlyBuckets) {
        dayUpload += bucket.uploadBytes;
        dayDownload += bucket.downloadBytes;
        dayTotal += bucket.totalBytes;
        daySamples += bucket.sampleCount;
        hasReset = hasReset || bucket.hasReset;
        hasPartialData = hasPartialData || bucket.hasPartialData;
        hasEstimatedBuckets = hasEstimatedBuckets || bucket.isEstimated;
      }

      final observedHours = _computeObservedHours(
        dayKey: dayKey,
        todayDayKey: todayDayKey,
        nowMs: nowMs,
        firstUsableMs: firstUsableMs,
        dayTotalBytes: dayTotal,
        daySamples: daySamples,
        timeConfig: timeConfig,
      );
      final avgBytesPerHour = observedHours > 0
          ? dayTotal / observedHours
          : 0.0;

      dailySummaries.add(
        DailyTrafficSummary(
          dayKey: dayKey,
          uploadBytes: dayUpload,
          downloadBytes: dayDownload,
          totalBytes: dayTotal,
          observedHours: observedHours,
          averageBytesPerHour: avgBytesPerHour,
          hourlyBuckets: hourlyBuckets,
          sampleCount: daySamples,
          hasReset: hasReset,
          hasPartialData: hasPartialData,
          hasEstimatedBuckets: hasEstimatedBuckets,
        ),
      );
    }

    final weeklySummaries = _aggregatePeriods(
      dailySummaries: dailySummaries,
      keyForDay: timeConfig.isoWeekKeyForDay,
    );
    final monthlySummaries = _aggregatePeriods(
      dailySummaries: dailySummaries,
      keyForDay: timeConfig.monthKeyForDay,
    );

    final activeDays = dailySummaries
        .where((d) => d.sampleCount > 0 || d.totalBytes > 0)
        .toList(growable: false);
    final avgPerDay = activeDays.isEmpty
        ? 0.0
        : activeDays.fold<int>(0, (sum, d) => sum + d.totalBytes) /
              activeDays.length;
    final avgPerWeek = weeklySummaries.isEmpty
        ? 0.0
        : weeklySummaries.fold<int>(0, (sum, w) => sum + w.totalBytes) /
              weeklySummaries.length;
    final avgPerMonth = monthlySummaries.isEmpty
        ? 0.0
        : monthlySummaries.fold<int>(0, (sum, m) => sum + m.totalBytes) /
              monthlySummaries.length;

    return TrafficReport(
      subscriptionId: subscriptionId,
      timeConfig: timeConfig,
      unitSystem: unitSystem,
      generatedAtMs: nowMs,
      todayDayKey: todayDayKey,
      health: health,
      deltas: List<SnapshotDelta>.unmodifiable(deltas),
      dailySummaries: List<DailyTrafficSummary>.unmodifiable(dailySummaries),
      weeklySummaries: List<PeriodTrafficSummary>.unmodifiable(weeklySummaries),
      monthlySummaries: List<PeriodTrafficSummary>.unmodifiable(
        monthlySummaries,
      ),
      averageBytesPerDay: avgPerDay,
      averageBytesPerWeek: avgPerWeek,
      averageBytesPerMonth: avgPerMonth,
    );
  }

  SubscriptionHealthStatus _computeHealth(
    List<HeaderSnapshot> sortedSnapshots,
    int nowMs,
  ) {
    if (sortedSnapshots.isEmpty) {
      return const SubscriptionHealthStatus(
        lastAttemptAtMs: null,
        lastSuccessAtMs: null,
        lastErrorAtMs: null,
        lastErrorStatus: null,
        lastErrorMessage: null,
        latestValidSnapshot: null,
        latestSnapshot: null,
        consecutiveAuthErrors: 0,
        isPossiblyRevoked: false,
        isExpired: false,
      );
    }

    final latest = sortedSnapshots.last;
    HeaderSnapshot? latestSuccess;
    HeaderSnapshot? latestValid;
    HeaderSnapshot? latestError;

    for (var i = sortedSnapshots.length - 1; i >= 0; i--) {
      final snap = sortedSnapshots[i];
      if (latestSuccess == null && snap.isSuccess) {
        latestSuccess = snap;
      }
      if (latestValid == null && snap.isUsableForTraffic) {
        latestValid = snap;
      }
      if (latestError == null && !snap.isSuccess) {
        latestError = snap;
      }
      if (latestSuccess != null && latestValid != null && latestError != null) {
        break;
      }
    }

    var consecutiveAuthErrors = 0;
    for (var i = sortedSnapshots.length - 1; i >= 0; i--) {
      final snap = sortedSnapshots[i];
      if (snap.isSuccess) {
        break;
      }
      if (snap.status == SnapshotStatus.httpError &&
          snap.httpStatus != null &&
          _authRevokedStatuses.contains(snap.httpStatus)) {
        consecutiveAuthErrors += 1;
      } else {
        break;
      }
    }

    final expireSec = latestValid?.expireEpochSec;
    final isExpired =
        expireSec != null && expireSec > 0 && (nowMs ~/ 1000) > expireSec;

    return SubscriptionHealthStatus(
      lastAttemptAtMs: latest.recordedAtMs,
      lastSuccessAtMs: latestSuccess?.recordedAtMs,
      lastErrorAtMs: latestError?.recordedAtMs,
      lastErrorStatus: latestError?.status,
      lastErrorMessage: latestError?.errorMessage,
      latestValidSnapshot: latestValid,
      latestSnapshot: latest,
      consecutiveAuthErrors: consecutiveAuthErrors,
      isPossiblyRevoked: consecutiveAuthErrors >= 5,
      isExpired: isExpired,
    );
  }

  List<SnapshotDelta> _computeDeltas(
    List<HeaderSnapshot> usableSnapshots,
    CounterResetPolicy resetPolicy,
  ) {
    if (usableSnapshots.length < 2) {
      return const <SnapshotDelta>[];
    }

    final deltas = <SnapshotDelta>[];
    for (var i = 1; i < usableSnapshots.length; i++) {
      final prev = usableSnapshots[i - 1];
      final curr = usableSnapshots[i];
      final durationMs = curr.recordedAtMs > prev.recordedAtMs
          ? curr.recordedAtMs - prev.recordedAtMs
          : 0;

      final quotaChanged =
          prev.totalBytes != null &&
          curr.totalBytes != null &&
          prev.totalBytes != curr.totalBytes;
      final expireChanged =
          prev.expireEpochSec != null &&
          curr.expireEpochSec != null &&
          prev.expireEpochSec != curr.expireEpochSec;

      final uploadCalc = _computeCounterDelta(
        prevValue: prev.uploadBytes,
        currValue: curr.uploadBytes,
        resetPolicy: resetPolicy,
      );
      final downloadCalc = _computeCounterDelta(
        prevValue: prev.downloadBytes,
        currValue: curr.downloadBytes,
        resetPolicy: resetPolicy,
      );

      final isPartial = uploadCalc.delta == null || downloadCalc.delta == null;
      final int? totalDelta;
      if (uploadCalc.delta != null && downloadCalc.delta != null) {
        totalDelta = uploadCalc.delta! + downloadCalc.delta!;
      } else if (uploadCalc.delta != null) {
        totalDelta = uploadCalc.delta;
      } else if (downloadCalc.delta != null) {
        totalDelta = downloadCalc.delta;
      } else {
        totalDelta = null;
      }

      final planChangedSuspected =
          (uploadCalc.isReset || downloadCalc.isReset) &&
          (quotaChanged || expireChanged);

      deltas.add(
        SnapshotDelta(
          previousSnapshot: prev,
          currentSnapshot: curr,
          durationMs: durationMs,
          uploadDeltaBytes: uploadCalc.delta,
          downloadDeltaBytes: downloadCalc.delta,
          totalDeltaBytes: totalDelta,
          isUploadCounterReset: uploadCalc.isReset,
          isDownloadCounterReset: downloadCalc.isReset,
          isQuotaChanged: quotaChanged,
          isExpireChanged: expireChanged,
          isPlanChangedSuspected: planChangedSuspected,
          isPartial: isPartial,
        ),
      );
    }
    return deltas;
  }

  _CounterDeltaResult _computeCounterDelta({
    required int? prevValue,
    required int? currValue,
    required CounterResetPolicy resetPolicy,
  }) {
    if (prevValue == null || currValue == null) {
      return const _CounterDeltaResult(delta: null, isReset: false);
    }
    if (currValue >= prevValue) {
      return _CounterDeltaResult(delta: currValue - prevValue, isReset: false);
    }
    final postResetDelta =
        resetPolicy == CounterResetPolicy.countCurrentAsPostReset
        ? currValue
        : 0;
    return _CounterDeltaResult(delta: postResetDelta, isReset: true);
  }

  void _allocateDelta({
    required SnapshotDelta delta,
    required StatsTimeConfig timeConfig,
    required DeltaAllocationMode allocationMode,
    required int rolloverGraceMinutes,
    required _MutableHourlyBucket Function(String dayKey, int hourSlot)
    bucketFor,
  }) {
    final prevMs = delta.previousSnapshot.recordedAtMs;
    final currMs = delta.currentSnapshot.recordedAtMs;
    final upTotal = delta.uploadDeltaBytes ?? 0;
    final downTotal = delta.downloadDeltaBytes ?? 0;

    final prevDayKey = timeConfig.dayKeyFor(prevMs);
    final currDayKey = timeConfig.dayKeyFor(currMs);
    final prevDayEndMs = timeConfig.dayEndUtcMs(prevDayKey);
    final currDayStartMs = timeConfig.dayStartUtcMs(currDayKey);
    final isMidnightCrossing =
        prevDayKey != currDayKey &&
        currDayStartMs == prevDayEndMs &&
        currMs > currDayStartMs &&
        prevMs < currDayStartMs;

    if (isMidnightCrossing) {
      final afterMidnightMs = currMs - currDayStartMs;
      final beforeMidnightMs = currDayStartMs - prevMs;
      final totalSpanMs = currMs - prevMs;
      final yesterdayShare = totalSpanMs > 0
          ? beforeMidnightMs / totalSpanMs
          : 0.0;
      final effectiveGraceMs =
          math.min(rolloverGraceMinutes, 20) * StatsTimeConfig.msPerMinute;

      if (rolloverGraceMinutes > 0 &&
          afterMidnightMs <= effectiveGraceMs &&
          yesterdayShare >= 0.75) {
        final bucket = bucketFor(prevDayKey, 23);
        bucket.uploadBytes += upTotal;
        bucket.downloadBytes += downTotal;
        if (delta.hasAnyReset) {
          bucket.hasReset = true;
        }
        if (delta.isPartial) {
          bucket.hasPartialData = true;
        }
        return;
      }

      if (beforeMidnightMs <= 5 * StatsTimeConfig.msPerMinute &&
          yesterdayShare < 0.25) {
        final bucket = bucketFor(currDayKey, 0);
        bucket.uploadBytes += upTotal;
        bucket.downloadBytes += downTotal;
        if (delta.hasAnyReset) {
          bucket.hasReset = true;
        }
        if (delta.isPartial) {
          bucket.hasPartialData = true;
        }
        return;
      }
    }

    final prevHourStart = timeConfig.hourSlotStartUtcMs(prevMs);
    final currHourStart = timeConfig.hourSlotStartUtcMs(currMs);

    if (allocationMode == DeltaAllocationMode.assignToRecordedSlot ||
        currMs <= prevMs ||
        prevHourStart >= currHourStart) {
      final dayKey = timeConfig.dayKeyFor(currMs);
      final hourSlot = timeConfig.hourSlotFor(currMs);
      final bucket = bucketFor(dayKey, hourSlot);
      bucket.uploadBytes += upTotal;
      bucket.downloadBytes += downTotal;
      if (delta.hasAnyReset) {
        bucket.hasReset = true;
      }
      if (delta.isPartial) {
        bucket.hasPartialData = true;
      }
      return;
    }

    final slices = <_TimeSlice>[];
    var cursor = prevMs;
    var sliceStart = prevHourStart;
    while (cursor < currMs) {
      final sliceEndBoundary = sliceStart + StatsTimeConfig.msPerHour;
      final end = math.min(currMs, sliceEndBoundary);
      final weight = end - cursor;
      if (weight > 0) {
        slices.add(
          _TimeSlice(
            dayKey: timeConfig.dayKeyFor(cursor),
            hourSlot: timeConfig.hourSlotFor(cursor),
            weight: weight,
          ),
        );
      }
      cursor = end;
      sliceStart = sliceEndBoundary;
    }

    if (slices.isEmpty) {
      final dayKey = timeConfig.dayKeyFor(currMs);
      final hourSlot = timeConfig.hourSlotFor(currMs);
      final bucket = bucketFor(dayKey, hourSlot);
      bucket.uploadBytes += upTotal;
      bucket.downloadBytes += downTotal;
      if (delta.hasAnyReset) {
        bucket.hasReset = true;
      }
      if (delta.isPartial) {
        bucket.hasPartialData = true;
      }
      return;
    }

    final weights = slices.map((s) => s.weight).toList(growable: false);
    final upShares = _largestRemainderSplit(upTotal, weights);
    final downShares = _largestRemainderSplit(downTotal, weights);

    final isMultiHourSpan = slices.length > 1;
    for (var i = 0; i < slices.length; i++) {
      final slice = slices[i];
      final bucket = bucketFor(slice.dayKey, slice.hourSlot);
      bucket.uploadBytes += upShares[i];
      bucket.downloadBytes += downShares[i];
      if (isMultiHourSpan && (upShares[i] > 0 || downShares[i] > 0)) {
        bucket.isEstimated = true;
      }
      if (delta.isPartial) {
        bucket.hasPartialData = true;
      }
    }

    if (delta.hasAnyReset) {
      final resetBucket = bucketFor(
        timeConfig.dayKeyFor(currMs),
        timeConfig.hourSlotFor(currMs),
      );
      resetBucket.hasReset = true;
    }
  }

  List<int> _largestRemainderSplit(int total, List<int> weights) {
    if (weights.isEmpty) {
      return const <int>[];
    }
    if (total <= 0) {
      return List<int>.filled(weights.length, 0);
    }
    final totalWeight = weights.fold<int>(0, (sum, w) => sum + w);
    if (totalWeight <= 0) {
      final result = List<int>.filled(weights.length, 0);
      result[weights.length - 1] = total;
      return result;
    }

    final shares = List<int>.filled(weights.length, 0);
    final remainders = List<_IndexedRemainder>.generate(weights.length, (i) {
      final numerator = BigInt.from(total) * BigInt.from(weights[i]);
      final denominator = BigInt.from(totalWeight);
      final base = (numerator ~/ denominator).toInt();
      final rem = numerator % denominator;
      shares[i] = base;
      return _IndexedRemainder(index: i, remainder: rem);
    });

    final allocated = shares.fold<int>(0, (sum, v) => sum + v);
    final leftover = total - allocated;
    if (leftover > 0) {
      remainders.sort((a, b) {
        final cmp = b.remainder.compareTo(a.remainder);
        if (cmp != 0) {
          return cmp;
        }
        return b.index.compareTo(a.index);
      });
      for (var i = 0; i < leftover; i++) {
        shares[remainders[i].index] += 1;
      }
    }
    return shares;
  }

  double _computeObservedHours({
    required String dayKey,
    required String todayDayKey,
    required int nowMs,
    required int? firstUsableMs,
    required int dayTotalBytes,
    required int daySamples,
    required StatsTimeConfig timeConfig,
  }) {
    if (firstUsableMs == null) {
      return 0.0;
    }
    final dayStartMs = timeConfig.dayStartUtcMs(dayKey);
    final dayEndMs = timeConfig.dayEndUtcMs(dayKey);
    if (dayEndMs <= firstUsableMs) {
      return 0.0;
    }

    final effectiveStart = math.max(dayStartMs, firstUsableMs);
    final effectiveEnd = dayKey.compareTo(todayDayKey) >= 0
        ? math.min(dayEndMs, nowMs)
        : dayEndMs;

    if (effectiveEnd <= effectiveStart) {
      if (daySamples > 0 || dayTotalBytes > 0) {
        return 1.0 / 60.0;
      }
      return 0.0;
    }
    final hours = (effectiveEnd - effectiveStart) / StatsTimeConfig.msPerHour;
    return hours.clamp(1.0 / 60.0, 24.0);
  }

  List<PeriodTrafficSummary> _aggregatePeriods({
    required List<DailyTrafficSummary> dailySummaries,
    required String Function(String dayKey) keyForDay,
  }) {
    final grouped = <String, _MutablePeriod>{};
    for (final day in dailySummaries) {
      final periodKey = keyForDay(day.dayKey);
      final acc = grouped.putIfAbsent(
        periodKey,
        () => _MutablePeriod(periodKey: periodKey),
      );
      acc.uploadBytes += day.uploadBytes;
      acc.downloadBytes += day.downloadBytes;
      acc.totalBytes += day.totalBytes;
      acc.observedHours += day.observedHours;
      acc.dayCount += 1;
      acc.hasReset = acc.hasReset || day.hasReset;
      acc.hasPartialData = acc.hasPartialData || day.hasPartialData;
    }

    final keys = grouped.keys.toList()..sort((a, b) => b.compareTo(a));
    return keys
        .map((key) => grouped[key]!.toImmutable())
        .toList(growable: false);
  }

  ForecastEstimate? computeForecast({
    required TrafficReport report,
    int windowDays = 7,
    int? billingCycleMonths,
    int? monthlyResetDay,
    int? nowUtcMs,
  }) {
    final latestValid = report.health.latestValidSnapshot;
    if (latestValid == null) {
      return null;
    }
    final quotaTotal = latestValid.totalBytes;
    final up = latestValid.uploadBytes;
    final down = latestValid.downloadBytes;
    if (quotaTotal == null || quotaTotal <= 0 || (up == null && down == null)) {
      return null;
    }
    final used = (up ?? 0) + (down ?? 0);
    final remaining = math.max(0, quotaTotal - used);

    final activeDays = report.dailySummaries
        .where((d) => d.sampleCount > 0 || d.totalBytes > 0)
        .take(windowDays < 1 ? 1 : windowDays)
        .toList(growable: false);
    final avgDailyBytes = activeDays.isEmpty
        ? 0.0
        : activeDays.fold<int>(0, (sum, d) => sum + d.totalBytes) /
              activeDays.length;

    final double? estDays = avgDailyBytes > 0
        ? (remaining / avgDailyBytes).clamp(0.0, 9999.0)
        : null;

    final isMonthlyReset = billingCycleMonths != null && billingCycleMonths > 0;
    final expireEpochSec = latestValid.expireEpochSec;
    final nowMs = nowUtcMs ?? report.generatedAtMs;
    final double? daysToExpire = (expireEpochSec != null && expireEpochSec > 0)
        ? math.max(
            0.0,
            ((expireEpochSec * 1000) - nowMs) / StatsTimeConfig.msPerDay,
          )
        : null;

    int? resetDayOfMonth;
    double? daysUntilCycleReset;
    double? horizonDays;

    if (isMonthlyReset) {
      if (monthlyResetDay != null &&
          monthlyResetDay >= 1 &&
          monthlyResetDay <= 31) {
        resetDayOfMonth = monthlyResetDay;
      } else if (expireEpochSec != null && expireEpochSec > 0) {
        resetDayOfMonth = report.timeConfig
            .shiftedUtcDateTime(expireEpochSec * 1000)
            .day;
      } else {
        for (var i = report.deltas.length - 1; i >= 0; i--) {
          if (report.deltas[i].hasAnyReset) {
            resetDayOfMonth = report.timeConfig
                .shiftedUtcDateTime(
                  report.deltas[i].currentSnapshot.recordedAtMs,
                )
                .day;
            break;
          }
        }
      }

      double rawResetDays = 30.0;
      if (resetDayOfMonth != null) {
        final localNow = report.timeConfig.shiftedUtcDateTime(nowMs);
        final lastDayThisMonth = DateTime.utc(
          localNow.year,
          localNow.month + 1,
          0,
        ).day;
        final clampedThis = math.min(resetDayOfMonth, lastDayThisMonth);
        var targetShiftedMs = DateTime.utc(
          localNow.year,
          localNow.month,
          clampedThis,
        ).millisecondsSinceEpoch;
        if (targetShiftedMs <= localNow.millisecondsSinceEpoch) {
          final nextMonth = localNow.month + 1;
          final nextYear = localNow.year + (nextMonth > 12 ? 1 : 0);
          final nm = nextMonth > 12 ? 1 : nextMonth;
          final lastDayNext = DateTime.utc(nextYear, nm + 1, 0).day;
          final clampedNext = math.min(resetDayOfMonth, lastDayNext);
          targetShiftedMs = DateTime.utc(
            nextYear,
            nm,
            clampedNext,
          ).millisecondsSinceEpoch;
        }
        rawResetDays = math.max(
          0.1,
          (targetShiftedMs - localNow.millisecondsSinceEpoch) /
              StatsTimeConfig.msPerDay,
        );
      }

      daysUntilCycleReset =
          (daysToExpire != null &&
              daysToExpire > 0 &&
              daysToExpire < rawResetDays)
          ? daysToExpire
          : rawResetDays;
      horizonDays = daysUntilCycleReset;
    } else if (daysToExpire != null && daysToExpire > 0) {
      horizonDays = daysToExpire;
    }

    var runsOutBeforeExpiry = false;
    double? safeDailyBudgetBytes;
    double? headroomBytesPerDay;
    double? projectedCycleRatio;
    var paceStatus = ForecastPaceStatus.permanent;

    if (horizonDays != null && horizonDays > 0) {
      safeDailyBudgetBytes = remaining / horizonDays;
      headroomBytesPerDay = safeDailyBudgetBytes - avgDailyBytes;
      projectedCycleRatio = ((used + avgDailyBytes * horizonDays) / quotaTotal)
          .clamp(0.0, 9.99);
      runsOutBeforeExpiry = estDays != null && estDays < horizonDays;
      if (runsOutBeforeExpiry) {
        paceStatus = ForecastPaceStatus.overPace;
      } else if (projectedCycleRatio < 0.80) {
        paceStatus = ForecastPaceStatus.underPace;
      } else {
        paceStatus = ForecastPaceStatus.balanced;
      }
    }

    return ForecastEstimate(
      remainingBytes: remaining,
      avgDailyBytes: avgDailyBytes,
      estimatedDaysRemaining: estDays,
      runsOutBeforeExpiry: runsOutBeforeExpiry,
      windowDays: activeDays.isEmpty ? windowDays : activeDays.length,
      isMonthlyResetCycle: isMonthlyReset,
      daysUntilExpiry: daysToExpire,
      daysUntilCycleReset: daysUntilCycleReset,
      cycleResetDayOfMonth: resetDayOfMonth,
      safeDailyBudgetBytes: safeDailyBudgetBytes,
      headroomBytesPerDay: headroomBytesPerDay,
      projectedCycleRatio: projectedCycleRatio,
      paceStatus: paceStatus,
    );
  }

  CostEstimate? computeCostEstimate({
    required TrackedSubscription subscription,
    required TrafficReport report,
    String defaultCurrency = 'VND',
  }) {
    final amount = subscription.costAmount;
    if (amount == null || !amount.isFinite || amount <= 0) {
      return null;
    }
    final latestValid = report.health.latestValidSnapshot;
    final quotaTotal = latestValid?.totalBytes;
    if (quotaTotal == null || quotaTotal <= 0) {
      return null;
    }
    final step = report.unitSystem.step;
    final bytesPerGb = report.unitSystem.bytesPerGb.toDouble();
    final bytesPerTb = bytesPerGb * step;
    final totalTb = quotaTotal / bytesPerTb;
    final totalGb = quotaTotal / bytesPerGb;
    if (totalTb <= 0 || totalGb <= 0) {
      return null;
    }
    final used =
        (latestValid?.uploadBytes ?? 0) + (latestValid?.downloadBytes ?? 0);
    final todayBytes = report.todaySummary?.totalBytes ?? 0;
    final monthBytes = report.currentMonthSummary?.totalBytes ?? 0;
    final currency = (subscription.costCurrency?.trim().isNotEmpty ?? false)
        ? subscription.costCurrency!.trim()
        : defaultCurrency;

    final cycleMonths =
        (subscription.billingCycleMonths != null &&
            subscription.billingCycleMonths! > 0)
        ? subscription.billingCycleMonths
        : null;
    final effectivePeriodCost = cycleMonths != null
        ? amount / cycleMonths
        : amount;

    return CostEstimate(
      currency: currency,
      costPerTb: effectivePeriodCost / totalTb,
      costPerGb: effectivePeriodCost / totalGb,
      todayCost: effectivePeriodCost * (todayBytes / quotaTotal),
      monthCost: effectivePeriodCost * (monthBytes / quotaTotal),
      totalUsedCost: effectivePeriodCost * (used / quotaTotal),
      monthlyPackageCost: cycleMonths != null ? effectivePeriodCost : null,
      billingCycleMonths: cycleMonths,
    );
  }

  PortfolioSummary buildPortfolioSummary({
    required List<TrackedSubscription> subscriptions,
    required Map<String, TrafficReport> reportsBySubId,
    required StatsGlobalSettings settings,
    int? nowUtcMs,
  }) {
    final nowMs = nowUtcMs ?? DateTime.now().toUtc().millisecondsSinceEpoch;
    var totalTodayBytes = 0;
    var totalTodayUpload = 0;
    var totalTodayDownload = 0;
    var totalWeekBytes = 0;
    var totalMonthBytes = 0;
    var activeCount = 0;
    var warningCount = 0;
    var errorCount = 0;
    final todayCostByCurrency = <String, double>{};
    final monthCostByCurrency = <String, double>{};
    final items = <PortfolioItemSummary>[];

    for (final sub in subscriptions) {
      final report =
          reportsBySubId[sub.id] ??
          buildReport(
            subscriptionId: sub.id,
            snapshots: const <HeaderSnapshot>[],
            timeConfig: sub.resolveTimeConfig(settings),
            unitSystem: settings.unitSystem,
            nowUtcMs: nowMs,
          );
      if (sub.enabled) {
        activeCount += 1;
      }

      final health = report.health;
      final latestValid = health.latestValidSnapshot;
      final used =
          (latestValid?.uploadBytes != null ||
              latestValid?.downloadBytes != null)
          ? (latestValid?.uploadBytes ?? 0) + (latestValid?.downloadBytes ?? 0)
          : null;
      final total = latestValid?.totalBytes;
      final remaining = (used != null && total != null && total > 0)
          ? math.max(0, total - used)
          : null;
      final ratio = (used != null && total != null && total > 0)
          ? (used / total).clamp(0.0, 1.0).toDouble()
          : null;

      final today = report.todaySummary;
      final todayBytes = today?.totalBytes ?? 0;
      totalTodayBytes += todayBytes;
      totalTodayUpload += today?.uploadBytes ?? 0;
      totalTodayDownload += today?.downloadBytes ?? 0;
      final weekBytes = report.currentWeekSummary?.totalBytes ?? 0;
      final monthBytes = report.currentMonthSummary?.totalBytes ?? 0;
      totalWeekBytes += weekBytes;
      totalMonthBytes += monthBytes;

      final forecast = settings.showPortfolioForecast
          ? computeForecast(
              report: report,
              windowDays: settings.forecastWindowDays,
              billingCycleMonths: sub.billingCycleMonths,
              monthlyResetDay: sub.monthlyResetDay,
              nowUtcMs: nowMs,
            )
          : null;
      final costEstimate = settings.showCostInfo
          ? computeCostEstimate(
              subscription: sub,
              report: report,
              defaultCurrency: settings.defaultCurrency,
            )
          : null;

      if (costEstimate != null) {
        todayCostByCurrency[costEstimate.currency] =
            (todayCostByCurrency[costEstimate.currency] ?? 0.0) +
            costEstimate.todayCost;
        monthCostByCurrency[costEstimate.currency] =
            (monthCostByCurrency[costEstimate.currency] ?? 0.0) +
            costEstimate.monthCost;
      }

      final isErr =
          health.isPossiblyRevoked || health.isExpired || health.hasRecentError;
      final isWarn =
          (ratio != null && ratio >= 0.8) ||
          (forecast != null &&
              forecast.estimatedDaysRemaining != null &&
              forecast.estimatedDaysRemaining! <= 7);
      if (isErr) {
        errorCount += 1;
      } else if (isWarn) {
        warningCount += 1;
      }

      var urgency = 0.0;
      if (health.isPossiblyRevoked || health.isExpired) {
        urgency += 1000.0;
      } else if (health.hasRecentError) {
        urgency += 500.0;
      }
      if (ratio != null) {
        urgency += ratio * 200.0;
      }
      if (forecast != null && forecast.estimatedDaysRemaining != null) {
        urgency += math.max(0.0, 60.0 - forecast.estimatedDaysRemaining!) * 2.0;
      }
      if (!sub.enabled) {
        urgency -= 50.0;
      }

      items.add(
        PortfolioItemSummary(
          subscription: sub,
          report: report,
          usedBytes: used,
          totalBytes: total,
          remainingBytes: remaining,
          usedRatio: ratio,
          todayBytes: todayBytes,
          weekBytes: weekBytes,
          monthBytes: monthBytes,
          forecast: forecast,
          costEstimate: costEstimate,
          urgencyScore: urgency,
        ),
      );
    }

    items.sort((a, b) {
      final cmp = b.todayBytes.compareTo(a.todayBytes);
      return cmp != 0
          ? cmp
          : a.subscription.name.toLowerCase().compareTo(
              b.subscription.name.toLowerCase(),
            );
    });

    return PortfolioSummary(
      items: List<PortfolioItemSummary>.unmodifiable(items),
      totalTodayBytes: totalTodayBytes,
      totalTodayUpload: totalTodayUpload,
      totalTodayDownload: totalTodayDownload,
      totalWeekBytes: totalWeekBytes,
      totalMonthBytes: totalMonthBytes,
      activeCount: activeCount,
      warningCount: warningCount,
      errorCount: errorCount,
      todayCostByCurrency: Map<String, double>.unmodifiable(
        todayCostByCurrency,
      ),
      monthCostByCurrency: Map<String, double>.unmodifiable(
        monthCostByCurrency,
      ),
    );
  }

  String formatQuickPortfolioReport({
    required PortfolioSummary summary,
    required StatsGlobalSettings settings,
    int? nowUtcMs,
  }) {
    final nowMs = nowUtcMs ?? DateTime.now().toUtc().millisecondsSinceEpoch;
    final tc = settings.timeConfig;
    final dt = tc.shiftedUtcDateTime(nowMs);
    final headerTs =
        '${dt.year}-${dt.month.toString().padLeft(2, '0')}-${dt.day.toString().padLeft(2, '0')} '
        '${dt.hour.toString().padLeft(2, '0')}:${dt.minute.toString().padLeft(2, '0')} (${tc.formatUtcOffset()})';
    final todayTotalStr = TrafficFormatter.formatBytes(
      summary.totalTodayBytes,
      unitSystem: settings.unitSystem,
      displayMode: settings.displayMode,
    );
    final todayUpStr = TrafficFormatter.formatBytes(
      summary.totalTodayUpload,
      unitSystem: settings.unitSystem,
      displayMode: settings.displayMode,
    );
    final todayDownStr = TrafficFormatter.formatBytes(
      summary.totalTodayDownload,
      unitSystem: settings.unitSystem,
      displayMode: settings.displayMode,
    );
    final weekStr = TrafficFormatter.formatBytes(
      summary.totalWeekBytes,
      unitSystem: settings.unitSystem,
      displayMode: settings.displayMode,
    );
    final monthStr = TrafficFormatter.formatBytes(
      summary.totalMonthBytes,
      unitSystem: settings.unitSystem,
      displayMode: settings.displayMode,
    );

    final buf = StringBuffer()
      ..writeln('----------------------------')
      ..writeln('Flclash Hg · Báo cáo lưu lượng')
      ..writeln(
        'Thời điểm: $headerTs · ${summary.activeCount}/${summary.items.length} nguồn bật',
      )
      ..writeln('Hôm nay: $todayTotalStr (↓ $todayDownStr | ↑ $todayUpStr)')
      ..writeln('Tuần này: $weekStr · Tháng này: $monthStr');
    if (settings.showCostInfo && summary.todayCostByCurrency.isNotEmpty) {
      final costs = [
        for (final entry in summary.todayCostByCurrency.entries)
          TrafficFormatter.formatCurrency(entry.value, entry.key),
      ].join(' + ');
      buf.writeln('Chi phí hôm nay: $costs');
    }
    if (summary.items.isNotEmpty) {
      buf
        ..writeln('')
        ..writeln('Chi tiết theo nguồn (${summary.items.length}):');
      for (var i = 0; i < summary.items.length; i++) {
        final item = summary.items[i];
        final todayStr = TrafficFormatter.formatBytes(
          item.todayBytes,
          unitSystem: settings.unitSystem,
          displayMode: settings.displayMode,
        );
        final usedStr = item.usedBytes == null
            ? '—'
            : TrafficFormatter.formatBytes(
                item.usedBytes!,
                unitSystem: settings.unitSystem,
                displayMode: settings.displayMode,
              );
        final totalStr = item.totalBytes != null && item.totalBytes! > 0
            ? ' / ${TrafficFormatter.formatBytes(item.totalBytes!, unitSystem: settings.unitSystem, displayMode: settings.displayMode, isQuotaTotal: true)}'
            : '';
        final pctStr = item.usedRatio != null
            ? ' (${(item.usedRatio! * 100).toStringAsFixed(1)}%)'
            : '';
        final remainStr = item.remainingBytes != null
            ? 'Còn ${TrafficFormatter.formatBytes(item.remainingBytes!, unitSystem: settings.unitSystem, displayMode: settings.displayMode)}'
            : '';
        final paceTag = _formatForecastTag(item.forecast, settings);
        final secondLineParts = <String>[
          if (remainStr.isNotEmpty) remainStr,
          if (paceTag.isNotEmpty) paceTag,
        ];
        buf.writeln('${i + 1}. ${item.subscription.name} — Hôm nay: $todayStr');
        buf.writeln('   Đã dùng: $usedStr$totalStr$pctStr');
        if (secondLineParts.isNotEmpty) {
          buf.writeln('   ${secondLineParts.join(' · ')}');
        }
      }
    }
    return buf.toString().trimRight();
  }

  String _formatForecastTag(
    ForecastEstimate? forecast,
    StatsGlobalSettings settings,
  ) {
    if (forecast == null) {
      return '';
    }
    final avgStr = TrafficFormatter.formatBytes(
      forecast.avgDailyBytes.round(),
      unitSystem: settings.unitSystem,
      displayMode: settings.displayMode,
    );
    switch (forecast.paceStatus) {
      case ForecastPaceStatus.permanent:
        final days = forecast.estimatedDaysRemaining;
        return days != null
            ? '~${days.toStringAsFixed(0)} ngày ($avgStr/ngày)'
            : 'Vĩnh viễn ($avgStr/ngày)';
      case ForecastPaceStatus.overPace:
        final resetPart =
            forecast.isMonthlyResetCycle && forecast.daysUntilCycleReset != null
            ? 'Reset sau ${forecast.daysUntilCycleReset!.toStringAsFixed(0)}d · '
            : '';
        final est = forecast.estimatedDaysRemaining?.toStringAsFixed(0) ?? '?';
        return '${resetPart}Còn ~${est}d · Nên chuyển bớt slot';
      case ForecastPaceStatus.underPace:
        final headroom = forecast.headroomBytesPerDay ?? 0.0;
        final headroomStr = TrafficFormatter.formatBytes(
          headroom.round(),
          unitSystem: settings.unitSystem,
          displayMode: settings.displayMode,
        );
        final resetPart =
            forecast.isMonthlyResetCycle && forecast.daysUntilCycleReset != null
            ? 'Reset sau ${forecast.daysUntilCycleReset!.toStringAsFixed(0)}d · '
            : '';
        return '${resetPart}Dư +$headroomStr/ngày';
      case ForecastPaceStatus.balanced:
        final pct = ((forecast.projectedCycleRatio ?? 0.0) * 100).round();
        final resetPart =
            forecast.isMonthlyResetCycle && forecast.daysUntilCycleReset != null
            ? 'Reset sau ${forecast.daysUntilCycleReset!.toStringAsFixed(0)}d · '
            : '';
        return '$resetPart~$pct% chu kỳ';
    }
  }
}

class _CounterDeltaResult {
  const _CounterDeltaResult({required this.delta, required this.isReset});

  final int? delta;
  final bool isReset;
}

class _TimeSlice {
  const _TimeSlice({
    required this.dayKey,
    required this.hourSlot,
    required this.weight,
  });

  final String dayKey;
  final int hourSlot;
  final int weight;
}

class _IndexedRemainder {
  const _IndexedRemainder({required this.index, required this.remainder});

  final int index;
  final BigInt remainder;
}

class _MutableHourlyBucket {
  _MutableHourlyBucket({required this.dayKey, required this.hourSlot});

  final String dayKey;
  final int hourSlot;
  int uploadBytes = 0;
  int downloadBytes = 0;
  int sampleCount = 0;
  bool isEstimated = false;
  bool hasReset = false;
  bool hasPartialData = false;

  HourlyTrafficBucket toImmutable() {
    return HourlyTrafficBucket(
      dayKey: dayKey,
      hourSlot: hourSlot,
      uploadBytes: uploadBytes,
      downloadBytes: downloadBytes,
      totalBytes: uploadBytes + downloadBytes,
      sampleCount: sampleCount,
      isEstimated: isEstimated,
      hasReset: hasReset,
      hasPartialData: hasPartialData,
    );
  }
}

class _MutablePeriod {
  _MutablePeriod({required this.periodKey});

  final String periodKey;
  int uploadBytes = 0;
  int downloadBytes = 0;
  int totalBytes = 0;
  int dayCount = 0;
  double observedHours = 0.0;
  bool hasReset = false;
  bool hasPartialData = false;

  PeriodTrafficSummary toImmutable() {
    final avg = observedHours > 0 ? totalBytes / observedHours : 0.0;
    return PeriodTrafficSummary(
      periodKey: periodKey,
      uploadBytes: uploadBytes,
      downloadBytes: downloadBytes,
      totalBytes: totalBytes,
      dayCount: dayCount,
      averageBytesPerHour: avg,
      hasReset: hasReset,
      hasPartialData: hasPartialData,
    );
  }
}
