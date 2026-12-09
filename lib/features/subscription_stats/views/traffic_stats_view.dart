import 'dart:async';

import 'package:fl_clash/common/common.dart';
import 'package:fl_clash/enum/enum.dart';
import 'package:fl_clash/features/form/form.dart';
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
import '../widgets/hourly_bar_chart.dart';
import '../widgets/trend_chart_card.dart';
import 'snapshot_history_view.dart';
import 'stats_settings_sheet.dart';
import 'subscription_editor_sheet.dart';

class TrafficStatsView extends ConsumerWidget {
  const TrafficStatsView({super.key});

  Future<void> _openAddUrl(BuildContext context) async {
    await showFormSheet<bool>(
      context: context,
      builder: (_) => const SubscriptionEditorSheet(),
    );
  }

  Future<void> _openEdit(
    BuildContext context,
    TrackedSubscription subscription,
  ) async {
    await showFormSheet<bool>(
      context: context,
      builder: (_) => SubscriptionEditorSheet(existing: subscription),
    );
  }

  Future<void> _openSettings(BuildContext context) async {
    await showNestedSheet<void>(
      context,
      builder: (_) => const StatsSettingsSheet(),
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final appLocalizations = context.appLocalizations;
    final state = ref.watch(subscriptionStatsProvider);
    final selected = state.selectedSubscription;
    final report = state.selectedReport;

    return Scaffold(
      isLoading: state.isLoading,
      title: appLocalizations.trafficStats,
      iconActions: [
        if (selected != null)
          IconButtonData(
            glyph: AppGlyphs.sync,
            tooltip: appLocalizations.trafficStatsSyncNow,
            isLoading: state.isSyncing,
            onPressed: state.isSyncing
                ? null
                : () => unawaited(
                    ref
                        .read(subscriptionStatsProvider.notifier)
                        .syncNow(subscriptionId: selected.id),
                  ),
          ),
        IconButtonData(
          glyph: AppGlyphs.settings,
          tooltip: appLocalizations.trafficStatsSettings,
          onPressed: () => unawaited(_openSettings(context)),
        ),
      ],
      menuItems: [
        PopupMenuItem(
          glyph: AppGlyphs.link,
          label: appLocalizations.trafficStatsLinkProfile,
          onPressed: () => unawaited(showLinkProfileDialog(context, ref)),
        ),
        PopupMenuItem(
          glyph: AppGlyphs.add,
          label: appLocalizations.trafficStatsAddUrl,
          onPressed: () => unawaited(_openAddUrl(context)),
        ),
      ],
      body: Column(
        children: [
          if (state.lastError != null)
            Padding(
              padding: EdgeInsets.symmetric(
                horizontal: context.listInsets.leading,
              ),
              child: ErrorBanner(message: state.lastError),
            ),
          Expanded(
            child: NullStatusSwitcher(
              isLoading: state.isLoading,
              isEmpty: state.subscriptions.isEmpty,
              nullStatus: NullStatus(
                illustration: NullStatusIllustration.data,
                label: appLocalizations.trafficStatsEmptyTitle,
                description: appLocalizations.trafficStatsEmptyDesc,
                action: Wrap(
                  alignment: WrapAlignment.center,
                  spacing: 10,
                  runSpacing: 10,
                  children: [
                    TonalButton(
                      glyph: AppGlyphs.link,
                      label: appLocalizations.trafficStatsLinkProfile,
                      onPressed: () =>
                          unawaited(showLinkProfileDialog(context, ref)),
                    ),
                    TonalButton(
                      glyph: AppGlyphs.add,
                      label: appLocalizations.trafficStatsAddUrl,
                      onPressed: () => unawaited(_openAddUrl(context)),
                    ),
                  ],
                ),
              ),
              child: selected == null || report == null
                  ? const SizedBox.shrink()
                  : _TrafficStatsBody(
                      state: state,
                      subscription: selected,
                      report: report,
                      snapshots: state.selectedSnapshots,
                      onSelectSubscription: (id) => ref
                          .read(subscriptionStatsProvider.notifier)
                          .selectSubscription(id),
                      onEditSubscription: () =>
                          unawaited(_openEdit(context, selected)),
                      onOpenSettings: () => unawaited(_openSettings(context)),
                    ),
            ),
          ),
        ],
      ),
    );
  }
}

class _TrafficStatsBody extends StatelessWidget {
  const _TrafficStatsBody({
    required this.state,
    required this.subscription,
    required this.report,
    required this.snapshots,
    required this.onSelectSubscription,
    required this.onEditSubscription,
    required this.onOpenSettings,
  });

  final SubscriptionStatsState state;
  final TrackedSubscription subscription;
  final TrafficReport report;
  final List<HeaderSnapshot> snapshots;
  final ValueChanged<String> onSelectSubscription;
  final VoidCallback onEditSubscription;
  final VoidCallback onOpenSettings;

  @override
  Widget build(BuildContext context) {
    final appLocalizations = context.appLocalizations;
    final spacing = cardSpacingOf(context, ViewMode.mobile);
    final timeConfig = report.timeConfig;
    final unitSystem = report.unitSystem;
    final today = report.todaySummary;
    final recentSnapshots = snapshots.reversed.take(5).toList(growable: false);

    final sections = <Widget>[
      if (state.subscriptions.length > 1)
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          padding: EdgeInsets.symmetric(horizontal: context.listInsets.leading),
          child: Row(
            spacing: 8,
            children: [
              for (final sub in state.subscriptions)
                Chip(
                  label: sub.name,
                  selected: sub.id == subscription.id,
                  onPressed: () => onSelectSubscription(sub.id),
                ),
            ],
          ),
        ),
      Padding(
        padding: EdgeInsets.symmetric(horizontal: context.listInsets.leading),
        child: _OverviewHeroCard(
          subscription: subscription,
          report: report,
          today: today,
          timeConfig: timeConfig,
          unitSystem: unitSystem,
          onEdit: onEditSubscription,
          onTapTimezone: onOpenSettings,
        ),
      ),
      if (today != null)
        Padding(
          padding: EdgeInsets.symmetric(horizontal: context.listInsets.leading),
          child: HourlyBarChart(
            summary: today,
            timeConfig: timeConfig,
            unitSystem: unitSystem,
          ),
        ),
      Padding(
        padding: EdgeInsets.symmetric(horizontal: context.listInsets.leading),
        child: TrendChartCard(report: report, unitSystem: unitSystem),
      ),
      if (recentSnapshots.isNotEmpty)
        generateSection(
          title: appLocalizations.trafficStatsHistory,
          items: [
            for (var i = 0; i < recentSnapshots.length; i++)
              SnapshotRowTile(
                position: ItemPosition.get(i, recentSnapshots.length + 1),
                snapshot: recentSnapshots[i],
                timeConfig: timeConfig,
                unitSystem: unitSystem,
              ),
            ListItem(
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
                      timeConfig: timeConfig,
                      unitSystem: unitSystem,
                    ),
                  ),
                );
              },
            ),
          ],
        ),
    ];

    return PrismListView(
      padding: EdgeInsets.only(
        top: context.sectionsTopPadding,
        bottom: 24 + context.bottomInset,
      ),
      gap: spacing,
      itemCount: sections.length,
      itemBuilder: (_, index) => sections[index],
    );
  }
}

class _OverviewHeroCard extends StatelessWidget {
  const _OverviewHeroCard({
    required this.subscription,
    required this.report,
    required this.today,
    required this.timeConfig,
    required this.unitSystem,
    required this.onEdit,
    required this.onTapTimezone,
  });

  final TrackedSubscription subscription;
  final TrafficReport report;
  final DailyTrafficSummary? today;
  final StatsTimeConfig timeConfig;
  final TrafficUnitSystem unitSystem;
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

  String _formatExpireDate(BuildContext context, int? expireEpochSec) {
    final appLocalizations = context.appLocalizations;
    if (expireEpochSec == null) {
      return '—';
    }
    if (expireEpochSec == 0) {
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

    final todayTotal = today?.totalBytes ?? 0;
    final todayUp = today?.uploadBytes ?? 0;
    final todayDown = today?.downloadBytes ?? 0;
    final avgBytesPerHour = today?.averageBytesPerHour ?? 0.0;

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
                    const SizedBox(height: 2),
                    Text(
                      '${subscription.source == TrackedSubscriptionSource.linkedProfile ? appLocalizations.trafficStatsSourceLinked : appLocalizations.trafficStatsSourceStandalone} · ${subscription.maskedUrl}',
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
          const SizedBox(height: 10),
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
            ],
          ),
          const SizedBox(height: 8),
          Text(lastUpdateLabel, style: DashboardText.label(context)),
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
          const SizedBox(height: 14),
          Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      appLocalizations.trafficStatsTodayTotal,
                      style: DashboardText.cardTitle(context),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      TrafficFormatter.formatBytes(
                        todayTotal,
                        unitSystem: unitSystem,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: DashboardText.figure(
                        context,
                        AppTextStyle.largeTitle,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 12),
              Flexible(
                child: Column(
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
                      overflow: TextOverflow.ellipsis,
                      style: DashboardText.figure(
                        context,
                        AppTextStyle.title3,
                        color: scheme.primary,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Row(
            spacing: 10,
            children: [
              Expanded(
                child: _DirectionBlock(
                  glyph: AppGlyphs.arrowUp,
                  glyphColor: scheme.onSurfaceVariant,
                  label: appLocalizations.upload,
                  todayValue: TrafficFormatter.formatBytes(
                    todayUp,
                    unitSystem: unitSystem,
                  ),
                  cumulativeValue: totalUp == null
                      ? '—'
                      : TrafficFormatter.formatBytes(
                          totalUp,
                          unitSystem: unitSystem,
                        ),
                  colors: colors,
                ),
              ),
              Expanded(
                child: _DirectionBlock(
                  glyph: AppGlyphs.arrowDown,
                  glyphColor: scheme.primary,
                  label: appLocalizations.download,
                  todayValue: TrafficFormatter.formatBytes(
                    todayDown,
                    unitSystem: unitSystem,
                  ),
                  cumulativeValue: totalDown == null
                      ? '—'
                      : TrafficFormatter.formatBytes(
                          totalDown,
                          unitSystem: unitSystem,
                        ),
                  colors: colors,
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),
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
                      child: Text(
                        appLocalizations.trafficStatsQuotaUsed,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: DashboardText.label(context),
                      ),
                    ),
                    Flexible(
                      child: Text(
                        totalUsed == null
                            ? '—'
                            : quotaTotal != null && quotaTotal > 0
                            ? '${TrafficFormatter.formatBytes(totalUsed, unitSystem: unitSystem)} / ${TrafficFormatter.formatBytes(quotaTotal, unitSystem: unitSystem)}'
                            : TrafficFormatter.formatBytes(
                                totalUsed,
                                unitSystem: unitSystem,
                              ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: AppTextStyle.footnote
                            .of(context, emphasized: true)
                            .toTabular,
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
                          '${TrafficFormatter.formatBytes(remaining, unitSystem: unitSystem)}',
                          style: DashboardText.label(context),
                        ),
                      Text(
                        '${appLocalizations.trafficStatsExpireAt}: '
                        '${_formatExpireDate(context, latestValid?.expireEpochSec)}',
                        style: DashboardText.label(context),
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

class _DirectionBlock extends StatelessWidget {
  const _DirectionBlock({
    required this.glyph,
    required this.glyphColor,
    required this.label,
    required this.todayValue,
    required this.cumulativeValue,
    required this.colors,
  });

  final Glyph glyph;
  final Color glyphColor;
  final String label;
  final String todayValue;
  final String cumulativeValue;
  final DashboardColors colors;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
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
              Text(label, style: DashboardText.cardTitle(context)),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            todayValue,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: DashboardText.figure(context, AppTextStyle.title3),
          ),
          const SizedBox(height: 2),
          Text(
            'Σ $cumulativeValue',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: DashboardText.label(context),
          ),
        ],
      ),
    );
  }
}
