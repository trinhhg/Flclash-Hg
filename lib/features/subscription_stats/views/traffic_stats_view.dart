import 'dart:async';

import 'package:fl_clash/common/common.dart';
import 'package:fl_clash/enum/enum.dart';
import 'package:fl_clash/features/form/form.dart';
import 'package:fl_clash/providers/app.dart';
import 'package:fl_clash/ui/icons/icons.dart';
import 'package:fl_clash/views/dashboard/style.dart';
import 'package:fl_clash/views/dashboard/widgets/card.dart';
import 'package:fl_clash/widgets/widgets.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/header_snapshot.dart';
import '../models/stats_time_config.dart';
import '../models/tracked_subscription.dart';
import '../models/traffic_report.dart';
import '../providers/stats_providers.dart';
import '../widgets/period_summary_card.dart';
import '../widgets/sync_diagnostics_cards.dart';
import 'snapshot_history_view.dart';
import 'subscription_editor_sheet.dart';

class TrafficStatsView extends ConsumerWidget {
  const TrafficStatsView({super.key});

  Future<void> _openEdit(
    BuildContext context,
    TrackedSubscription subscription,
  ) async {
    await showFormSheet<bool>(
      context: context,
      builder: (_) => SubscriptionEditorSheet(existing: subscription),
    );
  }

  void _goToSettings(WidgetRef ref) {
    ref.read(currentPageLabelProvider.notifier).toPage(PageLabel.tools);
  }

  Future<void> _syncSelected(
    BuildContext context,
    WidgetRef ref,
    String subscriptionId,
  ) async {
    final appLocalizations = context.appLocalizations;
    final snap = await ref
        .read(subscriptionStatsProvider.notifier)
        .syncNow(subscriptionId: subscriptionId);
    final after = ref.read(subscriptionStatsProvider);

    if (snap == null) {
      dialogs.showBanner(
        appLocalizations.trafficStatsSyncFailedBanner(
          after.lastError ?? appLocalizations.error,
        ),
        level: BannerLevel.error,
      );
      return;
    }
    if (!snap.isSuccess) {
      dialogs.showBanner(
        appLocalizations.trafficStatsSyncFailedBanner(
          snap.errorMessage ?? snap.status.storageValue,
        ),
        level: BannerLevel.error,
      );
      return;
    }

    final report = after.reportsBySubId[subscriptionId];
    final latestDelta = report?.latestDelta;
    if (latestDelta != null &&
        latestDelta.currentSnapshot.recordedAtMs == snap.recordedAtMs &&
        latestDelta.totalDeltaBytes != null &&
        latestDelta.totalDeltaBytes! > 0) {
      final deltaText = TrafficFormatter.formatSignedBytes(
        latestDelta.totalDeltaBytes!,
        unitSystem: after.settings.unitSystem,
        displayMode: after.settings.displayMode,
      );
      dialogs.showBanner(
        appLocalizations.trafficStatsSyncSuccessDelta(deltaText),
        level: BannerLevel.success,
      );
      return;
    }
    dialogs.showBanner(
      appLocalizations.trafficStatsSyncSuccessNoChange,
      level: BannerLevel.info,
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final appLocalizations = context.appLocalizations;
    final state = ref.watch(subscriptionStatsProvider);
    final selected = state.selectedSubscription;
    final report = state.selectedReport;

    return Scaffold(
      backgroundColor: DashboardColors.of(context).page,
      isLoading: state.isLoading,
      title: appLocalizations.trafficStats,
      iconActions: [
        if (selected != null) ...[
          IconButtonData(
            glyph: AppGlyphs.sync,
            tooltip: appLocalizations.trafficStatsSyncNow,
            isLoading: state.isSyncing,
            onPressed: state.isSyncing
                ? null
                : () => unawaited(_syncSelected(context, ref, selected.id)),
          ),
          IconButtonData(
            glyph: AppGlyphs.dragHandle,
            tooltip: appLocalizations.trafficStatsSelectSub,
            onPressed: () =>
                unawaited(showSubscriptionPickerSheet(context, ref)),
          ),
          IconButtonData(
            glyph: AppGlyphs.edit,
            tooltip: appLocalizations.edit,
            onPressed: () => unawaited(_openEdit(context, selected)),
          ),
        ],
      ],
      body: NullStatusSwitcher(
        isLoading: state.isLoading,
        isEmpty: state.subscriptions.isEmpty,
        nullStatus: NullStatus(
          illustration: NullStatusIllustration.data,
          label: appLocalizations.trafficStatsEmptyTitle,
          description: appLocalizations.trafficStatsPortfolioEmptyDesc,
          action: TonalButton(
            glyph: AppGlyphs.addCircle,
            label: appLocalizations.trafficStatsCreateSubscription,
            onPressed: () => unawaited(showCreateSubscriptionSheet(context)),
          ),
        ),
        child: selected == null || report == null
            ? const SizedBox.shrink()
            : _TrafficStatsBody(
                state: state,
                subscription: selected,
                report: report,
                snapshots: state.selectedSnapshots,
                onEditSubscription: () =>
                    unawaited(_openEdit(context, selected)),
                onOpenSettings: () => _goToSettings(ref),
              ),
      ),
    );
  }
}

class _TrafficStatsBody extends ConsumerWidget {
  const _TrafficStatsBody({
    required this.state,
    required this.subscription,
    required this.report,
    required this.snapshots,
    required this.onEditSubscription,
    required this.onOpenSettings,
  });

  final SubscriptionStatsState state;
  final TrackedSubscription subscription;
  final TrafficReport report;
  final List<HeaderSnapshot> snapshots;
  final VoidCallback onEditSubscription;
  final VoidCallback onOpenSettings;

  Map<String, SnapshotDelta> _buildDeltaLookup() {
    final map = <String, SnapshotDelta>{};
    for (final delta in report.deltas) {
      map[snapshotDeltaLookupKey(delta.currentSnapshot)] = delta;
    }
    return map;
  }

  String? _findBaselineKey() {
    final usable = snapshots.where((s) => s.isUsableForTraffic).toList()
      ..sort((a, b) => a.recordedAtMs.compareTo(b.recordedAtMs));
    if (usable.isEmpty) {
      return null;
    }
    return snapshotDeltaLookupKey(usable.first);
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final appLocalizations = context.appLocalizations;
    final calculator = ref.read(statsCalculatorProvider);
    final spacing = cardSpacingOf(context, ViewMode.mobile);
    final settings = state.settings;
    final timeConfig = report.timeConfig;
    final unitSystem = report.unitSystem;
    final displayMode = settings.displayMode;
    final deltaByKey = _buildDeltaLookup();
    final baselineKey = _findBaselineKey();
    final recentSnapshots = snapshots.reversed.take(5).toList(growable: false);

    final forecast = settings.showPortfolioForecast
        ? calculator.computeForecast(
            report: report,
            windowDays: settings.forecastWindowDays,
          )
        : null;
    final costEstimate = settings.showCostInfo
        ? calculator.computeCostEstimate(
            subscription: subscription,
            report: report,
            defaultCurrency: settings.defaultCurrency,
          )
        : null;

    final sections = <Widget>[
      if (state.lastError != null)
        Padding(
          padding: EdgeInsets.symmetric(horizontal: context.listInsets.leading),
          child: ErrorBanner(message: state.lastError),
        ),
      Padding(
        padding: EdgeInsets.symmetric(horizontal: context.listInsets.leading),
        child: _SubscriptionOverviewCard(
          subscription: subscription,
          report: report,
          timeConfig: timeConfig,
          unitSystem: unitSystem,
          displayMode: displayMode,
          forecast: forecast,
          costEstimate: costEstimate,
          onEdit: onEditSubscription,
          onTapTimezone: onOpenSettings,
        ),
      ),
      Padding(
        padding: EdgeInsets.symmetric(horizontal: context.listInsets.leading),
        child: _LatestDeltaCard(
          latestDelta: report.latestDelta,
          timeConfig: timeConfig,
          unitSystem: unitSystem,
          displayMode: displayMode,
        ),
      ),
      Padding(
        padding: EdgeInsets.symmetric(horizontal: context.listInsets.leading),
        child: _TodaySummaryCard(
          report: report,
          today: report.todaySummary,
          timeConfig: timeConfig,
          unitSystem: unitSystem,
          displayMode: displayMode,
        ),
      ),
      Padding(
        padding: EdgeInsets.symmetric(horizontal: context.listInsets.leading),
        child: PeriodSummaryCard(
          report: report,
          unitSystem: unitSystem,
          displayMode: displayMode,
          showMiniChart: settings.showMiniBarChart,
        ),
      ),
      if (recentSnapshots.isNotEmpty)
        Padding(
          padding: EdgeInsets.symmetric(horizontal: context.listInsets.leading),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              InfoHeader(
                padding: const EdgeInsets.only(bottom: 8),
                info: Info(label: appLocalizations.trafficStatsHistory),
              ),
              for (final group in groupSnapshotsByDay(
                recentSnapshots,
                timeConfig,
              )) ...[
                HistoryDayBadgeHeader(
                  dayKey: group.dayKey,
                  sampleCount: group.snapshots.length,
                  isToday: group.dayKey == report.todayDayKey,
                  dailySummary: <String, DailyTrafficSummary>{
                    for (final d in report.dailySummaries) d.dayKey: d,
                  }[group.dayKey],
                  unitSystem: unitSystem,
                  displayMode: displayMode,
                ),
                const SizedBox(height: 6),
                for (var i = 0; i < group.snapshots.length; i++)
                  SnapshotRowTile(
                    position: ItemPosition.get(i, group.snapshots.length),
                    snapshot: group.snapshots[i],
                    delta:
                        deltaByKey[snapshotDeltaLookupKey(group.snapshots[i])],
                    isBaseline:
                        snapshotDeltaLookupKey(group.snapshots[i]) ==
                        baselineKey,
                    timeConfig: timeConfig,
                    unitSystem: unitSystem,
                    displayMode: displayMode,
                  ),
                const SizedBox(height: 8),
              ],
              ItemPositionProvider(
                position: ItemPosition.get(0, 1),
                child: ListItem(
                  leading: const GlyphIcon(AppGlyphs.clock),
                  title: Text(appLocalizations.trafficStatsViewAllHistory),
                  trailing: Text(
                    appLocalizations.trafficStatsSamplesCount(snapshots.length),
                    style: DashboardText.label(context),
                  ),
                  onTap: () {
                    unawaited(
                      pushNestedPage<void>(
                        context,
                        SnapshotHistoryView(
                          subscriptionName: subscription.name,
                          snapshots: snapshots,
                          deltaBySnapshotKey: deltaByKey,
                          baselineSnapshotKey: baselineKey,
                          timeConfig: timeConfig,
                          unitSystem: unitSystem,
                          displayMode: displayMode,
                          dailySummariesByKey: <String, DailyTrafficSummary>{
                            for (final d in report.dailySummaries) d.dayKey: d,
                          },
                          todayDayKey: report.todayDayKey,
                        ),
                      ),
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      Padding(
        padding: EdgeInsets.symmetric(horizontal: context.listInsets.leading),
        child: SyncStatusCard(
          status: state.selectedSyncStatus,
          timeConfig: timeConfig,
          onOpenSettings: onOpenSettings,
        ),
      ),
      Padding(
        padding: EdgeInsets.symmetric(horizontal: context.listInsets.leading),
        child: SyncLogsCard(
          logs: state.syncLogsFor(subscription.id),
          timeConfig: timeConfig,
          subscriptionId: subscription.id,
          subscriptionName: subscription.name,
        ),
      ),
    ];

    return PrismListView(
      padding: EdgeInsets.only(
        top: context.contentTopPadding,
        bottom: 24 + context.bottomInset,
      ),
      gap: spacing,
      itemCount: sections.length,
      itemBuilder: (_, index) => sections[index],
    );
  }
}

class _SubscriptionOverviewCard extends StatelessWidget {
  const _SubscriptionOverviewCard({
    required this.subscription,
    required this.report,
    required this.timeConfig,
    required this.unitSystem,
    required this.displayMode,
    required this.forecast,
    required this.costEstimate,
    required this.onEdit,
    required this.onTapTimezone,
  });

  final TrackedSubscription subscription;
  final TrafficReport report;
  final StatsTimeConfig timeConfig;
  final TrafficUnitSystem unitSystem;
  final TrafficDisplayMode displayMode;
  final ForecastEstimate? forecast;
  final CostEstimate? costEstimate;
  final VoidCallback onEdit;
  final VoidCallback onTapTimezone;

  String _formatDateTime(int utcMs) {
    final dt = DateTime.fromMillisecondsSinceEpoch(
      utcMs + timeConfig.tzOffsetMinutes * StatsTimeConfig.msPerMinute,
      isUtc: true,
    );
    final month = dt.month.toString().padLeft(2, '0');
    final day = dt.day.toString().padLeft(2, '0');
    final hour = dt.hour.toString().padLeft(2, '0');
    final minute = dt.minute.toString().padLeft(2, '0');
    return '$month-$day $hour:$minute';
  }

  String _formatExpireDate(BuildContext context, HeaderSnapshot? latestValid) {
    final appLocalizations = context.appLocalizations;
    if (latestValid == null) {
      return '—';
    }
    final expireEpochSec = latestValid.expireEpochSec;
    if (expireEpochSec == null || expireEpochSec == 0) {
      return appLocalizations.trafficStatsNoExpiry;
    }
    final dt = DateTime.fromMillisecondsSinceEpoch(
      expireEpochSec * 1000 +
          timeConfig.tzOffsetMinutes * StatsTimeConfig.msPerMinute,
      isUtc: true,
    );
    final month = dt.month.toString().padLeft(2, '0');
    final day = dt.day.toString().padLeft(2, '0');
    return '${dt.year}-$month-$day';
  }

  @override
  Widget build(BuildContext context) {
    final appLocalizations = context.appLocalizations;
    final colors = DashboardColors.of(context);
    final scheme = context.colorScheme;
    final health = report.health;
    final latestValid = health.latestValidSnapshot;

    final statusChip = switch ((
      subscription.enabled,
      health.isPossiblyRevoked,
      health.isExpired,
    )) {
      (_, true, _) => (
        scheme.errorContainer,
        scheme.onErrorContainer,
        appLocalizations.trafficStatsRevoked,
      ),
      (_, _, true) => (
        scheme.errorContainer,
        scheme.onErrorContainer,
        appLocalizations.trafficStatsExpired,
      ),
      (false, _, _) => (
        colors.warnContainer,
        colors.onWarnContainer,
        appLocalizations.trafficStatsPaused,
      ),
      _ => (
        colors.okContainer,
        colors.onOkContainer,
        appLocalizations.trafficStatsTracking,
      ),
    };

    final totalUp = latestValid?.uploadBytes;
    final totalDown = latestValid?.downloadBytes;
    final totalUsed = (totalUp != null || totalDown != null)
        ? (totalUp ?? 0) + (totalDown ?? 0)
        : null;
    final quotaTotal = latestValid?.totalBytes;
    final remaining =
        (totalUsed != null && quotaTotal != null && quotaTotal > 0)
        ? (quotaTotal - totalUsed).clamp(0, quotaTotal)
        : null;
    final quotaProgress =
        (totalUsed != null && quotaTotal != null && quotaTotal > 0)
        ? (totalUsed / quotaTotal).clamp(0.0, 1.0).toDouble()
        : null;

    final lastUpdateLabel = health.lastSuccessAtMs != null
        ? appLocalizations.trafficStatsLastUpdated(
            _formatDateTime(health.lastSuccessAtMs!),
          )
        : appLocalizations.trafficStatsNeverUpdated;

    return DashboardCard(
      semanticLabel: subscription.name,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      subscription.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppTextStyle.headline.of(
                        context,
                        emphasized: true,
                      ),
                    ),
                    if (subscription.providerName != null &&
                        subscription.providerName!.isNotEmpty)
                      Text(
                        subscription.providerName!,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: DashboardText.label(context),
                      ),
                  ],
                ),
              ),
              IconButton(
                tooltip: appLocalizations.edit,
                onPressed: onEdit,
                icon: const GlyphIcon(AppGlyphs.edit),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              TonalChip(
                label: statusChip.$3,
                color: statusChip.$1,
                foregroundColor: statusChip.$2,
              ),
              TonalChip(
                label:
                    '${timeConfig.formatUtcOffset()} (${timeConfig.formatDayStart()})',
                color: colors.tone,
                foregroundColor: scheme.primary,
                onPressed: onTapTimezone,
              ),
              TonalChip(
                label: appLocalizations.trafficStatsMinutesUnit(
                  subscription.intervalMinutes,
                ),
                color: colors.tone,
                foregroundColor: scheme.onSurfaceVariant,
              ),
              if (forecast != null)
                TonalChip(
                  label: forecast!.estimatedDaysRemaining != null
                      ? appLocalizations.trafficStatsDaysRemaining(
                          forecast!.estimatedDaysRemaining!.toStringAsFixed(0),
                        )
                      : appLocalizations.trafficStatsForecastStable,
                  color: forecast!.runsOutBeforeExpiry
                      ? scheme.errorContainer
                      : colors.tone,
                  foregroundColor: forecast!.runsOutBeforeExpiry
                      ? scheme.onErrorContainer
                      : scheme.primary,
                ),
            ],
          ),
          const SizedBox(height: 8),
          Text(lastUpdateLabel, style: DashboardText.label(context)),
          if (subscription.notes != null &&
              subscription.notes!.trim().isNotEmpty) ...[
            const SizedBox(height: 4),
            Text(
              subscription.notes!,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: DashboardText.label(context),
            ),
          ],
          if (health.hasRecentError) ...[
            const SizedBox(height: 10),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              decoration: ShapeDecoration(
                color: scheme.errorContainer,
                shape: AppShape.all(AppCorner.md),
              ),
              child: Row(
                spacing: 8,
                children: [
                  GlyphIcon(
                    AppGlyphs.warning,
                    size: 18,
                    color: scheme.onErrorContainer,
                  ),
                  Expanded(
                    child: Text(
                      '${appLocalizations.trafficStatsErrorStatus}: '
                      '${health.lastErrorMessage ?? health.lastErrorStatus?.storageValue ?? ''}',
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: AppTextStyle.footnote
                          .of(context, emphasized: true)
                          .copyWith(color: scheme.onErrorContainer),
                    ),
                  ),
                ],
              ),
            ),
          ],
          const SizedBox(height: 12),
          Container(
            padding: const EdgeInsets.all(14),
            decoration: ShapeDecoration(
              color: colors.tone,
              shape: AppShape.all(AppCorner.lg),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  spacing: 8,
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Flexible(
                      flex: 2,
                      child: Text(
                        appLocalizations.trafficStatsQuotaUsed,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: DashboardText.label(context),
                      ),
                    ),
                    Flexible(
                      flex: 3,
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        alignment: AlignmentDirectional.centerEnd,
                        child: Text(
                          totalUsed == null
                              ? '—'
                              : quotaTotal != null && quotaTotal > 0
                              ? '${TrafficFormatter.formatBytes(totalUsed, unitSystem: unitSystem, displayMode: displayMode)} / ${TrafficFormatter.formatBytes(quotaTotal, unitSystem: unitSystem, displayMode: displayMode, isQuotaTotal: true)}'
                              : TrafficFormatter.formatBytes(
                                  totalUsed,
                                  unitSystem: unitSystem,
                                  displayMode: displayMode,
                                ),
                          maxLines: 1,
                          style: AppTextStyle.footnote
                              .of(context, emphasized: true)
                              .toTabular,
                        ),
                      ),
                    ),
                  ],
                ),
                if (quotaProgress != null) ...[
                  const SizedBox(height: 8),
                  LinearProgressIndicator(
                    minHeight: 6,
                    value: quotaProgress,
                    backgroundColor: scheme.primary.opacity15,
                  ),
                ],
                const SizedBox(height: 8),
                SizedBox(
                  width: double.infinity,
                  child: Wrap(
                    spacing: 12,
                    runSpacing: 4,
                    alignment: WrapAlignment.spaceBetween,
                    children: [
                      if (remaining != null)
                        Text(
                          '${appLocalizations.trafficStatsQuotaRemaining}: '
                          '${TrafficFormatter.formatBytes(remaining, unitSystem: unitSystem, displayMode: displayMode)}',
                          style: DashboardText.label(context),
                        ),
                      Text(
                        '${appLocalizations.trafficStatsExpireAt}: '
                        '${_formatExpireDate(context, latestValid)}',
                        style: DashboardText.label(context),
                      ),
                      if (costEstimate != null)
                        Text(
                          '${appLocalizations.trafficStatsCostPerTb('${costEstimate!.costPerTb.toStringAsFixed(0)} ${costEstimate!.currency}')} · '
                          '${appLocalizations.trafficStatsCostToday('${costEstimate!.todayCost >= 100 ? costEstimate!.todayCost.toStringAsFixed(0) : costEstimate!.todayCost.toStringAsFixed(2)} ${costEstimate!.currency}')}',
                          style: DashboardText.label(
                            context,
                            color: scheme.primary,
                          ),
                        ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _LatestDeltaCard extends StatelessWidget {
  const _LatestDeltaCard({
    required this.latestDelta,
    required this.timeConfig,
    required this.unitSystem,
    required this.displayMode,
  });

  final SnapshotDelta? latestDelta;
  final StatsTimeConfig timeConfig;
  final TrafficUnitSystem unitSystem;
  final TrafficDisplayMode displayMode;

  String _formatClock(int utcMs) {
    final dt = DateTime.fromMillisecondsSinceEpoch(
      utcMs + timeConfig.tzOffsetMinutes * StatsTimeConfig.msPerMinute,
      isUtc: true,
    );
    final hour = dt.hour.toString().padLeft(2, '0');
    final minute = dt.minute.toString().padLeft(2, '0');
    return '$hour:$minute';
  }

  @override
  Widget build(BuildContext context) {
    final appLocalizations = context.appLocalizations;
    final colors = DashboardColors.of(context);
    final scheme = context.colorScheme;
    final delta = latestDelta;

    return DashboardCard(
      semanticLabel: appLocalizations.trafficStatsLatestDiff,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          DashboardCardHeader(
            glyph: AppGlyphs.clock,
            title: appLocalizations.trafficStatsLatestDiff,
            trailing: <Widget>[
              if (delta != null)
                TonalChip(
                  label: formatElapsedLabel(appLocalizations, delta.durationMs),
                  color: colors.tone,
                  foregroundColor: scheme.primary,
                ),
            ],
          ),
          const SizedBox(height: 12),
          if (delta == null)
            Text(
              appLocalizations.trafficStatsInitialBaseline,
              style: DashboardText.label(context),
            )
          else ...[
            Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Expanded(
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: AlignmentDirectional.centerStart,
                    child: Text(
                      delta.totalDeltaBytes == null
                          ? '—'
                          : TrafficFormatter.formatSignedBytes(
                              delta.totalDeltaBytes!,
                              unitSystem: unitSystem,
                              displayMode: displayMode,
                            ),
                      maxLines: 1,
                      style: DashboardText.figure(context, AppTextStyle.title1),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Column(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    Text(
                      '${_formatClock(delta.previousSnapshot.recordedAtMs)} → '
                      '${_formatClock(delta.currentSnapshot.recordedAtMs)}',
                      maxLines: 1,
                      style: DashboardText.label(context).toTabular,
                    ),
                    if (delta.hasAnyReset) ...[
                      const SizedBox(height: 4),
                      TonalChip(
                        label: appLocalizations.trafficStatsCounterReset,
                        color: colors.warnContainer,
                        foregroundColor: colors.onWarnContainer,
                      ),
                    ],
                  ],
                ),
              ],
            ),
            const SizedBox(height: 12),
            Row(
              spacing: 10,
              children: [
                Expanded(
                  child: _DirectionBox(
                    glyph: AppGlyphs.arrowUp,
                    glyphColor: scheme.onSurfaceVariant,
                    label: appLocalizations.upload,
                    primaryValue: delta.uploadDeltaBytes == null
                        ? '—'
                        : TrafficFormatter.formatSignedBytes(
                            delta.uploadDeltaBytes!,
                            unitSystem: unitSystem,
                            displayMode: displayMode,
                          ),
                    colors: colors,
                  ),
                ),
                Expanded(
                  child: _DirectionBox(
                    glyph: AppGlyphs.arrowDown,
                    glyphColor: scheme.primary,
                    label: appLocalizations.download,
                    primaryValue: delta.downloadDeltaBytes == null
                        ? '—'
                        : TrafficFormatter.formatSignedBytes(
                            delta.downloadDeltaBytes!,
                            unitSystem: unitSystem,
                            displayMode: displayMode,
                          ),
                    colors: colors,
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

class _TodaySummaryCard extends StatelessWidget {
  const _TodaySummaryCard({
    required this.report,
    required this.today,
    required this.timeConfig,
    required this.unitSystem,
    required this.displayMode,
  });

  final TrafficReport report;
  final DailyTrafficSummary? today;
  final StatsTimeConfig timeConfig;
  final TrafficUnitSystem unitSystem;
  final TrafficDisplayMode displayMode;

  @override
  Widget build(BuildContext context) {
    final appLocalizations = context.appLocalizations;
    final colors = DashboardColors.of(context);
    final scheme = context.colorScheme;
    final latestValid = report.health.latestValidSnapshot;

    final todayTotal = today?.totalBytes ?? 0;
    final todayUp = today?.uploadBytes ?? 0;
    final todayDown = today?.downloadBytes ?? 0;
    final avgBytesPerHour = today?.averageBytesPerHour ?? 0.0;
    final totalUp = latestValid?.uploadBytes;
    final totalDown = latestValid?.downloadBytes;

    return DashboardCard(
      semanticLabel: appLocalizations.trafficStatsTodayTotal,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          DashboardCardHeader(
            glyph: AppGlyphs.bolt,
            title: appLocalizations.trafficStatsTodayTotal,
            trailing: <Widget>[
              TonalChip(
                label:
                    '${report.todayDayKey} (${timeConfig.formatUtcOffset()})',
                color: colors.tone,
                foregroundColor: scheme.onSurfaceVariant,
              ),
            ],
          ),
          const SizedBox(height: 12),
          Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Expanded(
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: AlignmentDirectional.centerStart,
                  child: Text(
                    TrafficFormatter.formatBytes(
                      todayTotal,
                      unitSystem: unitSystem,
                      displayMode: displayMode,
                    ),
                    maxLines: 1,
                    style: DashboardText.figure(context, AppTextStyle.title1),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Text(
                    appLocalizations.trafficStatsAvgPerHour,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: DashboardText.label(context),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    TrafficFormatter.formatGbPerHour(
                      avgBytesPerHour,
                      unitSystem: unitSystem,
                    ),
                    maxLines: 1,
                    style: DashboardText.figure(
                      context,
                      AppTextStyle.headline,
                      color: scheme.primary,
                    ),
                  ),
                ],
              ),
            ],
          ),
          const SizedBox(height: 12),
          Row(
            spacing: 10,
            children: [
              Expanded(
                child: _DirectionBox(
                  glyph: AppGlyphs.arrowUp,
                  glyphColor: scheme.onSurfaceVariant,
                  label: appLocalizations.upload,
                  primaryValue: TrafficFormatter.formatBytes(
                    todayUp,
                    unitSystem: unitSystem,
                    displayMode: displayMode,
                  ),
                  secondaryValue: totalUp == null
                      ? 'Σ —'
                      : 'Σ ${TrafficFormatter.formatBytes(totalUp, unitSystem: unitSystem, displayMode: displayMode)}',
                  colors: colors,
                ),
              ),
              Expanded(
                child: _DirectionBox(
                  glyph: AppGlyphs.arrowDown,
                  glyphColor: scheme.primary,
                  label: appLocalizations.download,
                  primaryValue: TrafficFormatter.formatBytes(
                    todayDown,
                    unitSystem: unitSystem,
                    displayMode: displayMode,
                  ),
                  secondaryValue: totalDown == null
                      ? 'Σ —'
                      : 'Σ ${TrafficFormatter.formatBytes(totalDown, unitSystem: unitSystem, displayMode: displayMode)}',
                  colors: colors,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _DirectionBox extends StatelessWidget {
  const _DirectionBox({
    required this.glyph,
    required this.glyphColor,
    required this.label,
    required this.primaryValue,
    required this.colors,
    this.secondaryValue,
  });

  final Glyph glyph;
  final Color glyphColor;
  final String label;
  final String primaryValue;
  final String? secondaryValue;
  final DashboardColors colors;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: ShapeDecoration(
        color: colors.tone,
        shape: AppShape.all(AppCorner.lg),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            spacing: 6,
            children: [
              GlyphIcon(glyph, size: 16, color: glyphColor),
              Expanded(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: DashboardText.cardTitle(context),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          SizedBox(
            width: double.infinity,
            child: FittedBox(
              fit: BoxFit.scaleDown,
              alignment: AlignmentDirectional.centerStart,
              child: Text(
                primaryValue,
                maxLines: 1,
                style: DashboardText.figure(context, AppTextStyle.headline),
              ),
            ),
          ),
          if (secondaryValue != null) ...[
            const SizedBox(height: 2),
            SizedBox(
              width: double.infinity,
              child: FittedBox(
                fit: BoxFit.scaleDown,
                alignment: AlignmentDirectional.centerStart,
                child: Text(
                  secondaryValue!,
                  maxLines: 1,
                  style: DashboardText.label(context).toTabular,
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}
