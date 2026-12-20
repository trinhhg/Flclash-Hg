import 'dart:async';
import 'dart:convert';

import 'package:fl_clash/common/common.dart';
import 'package:fl_clash/enum/enum.dart';
import 'package:fl_clash/providers/app.dart';
import 'package:fl_clash/ui/icons/icons.dart';
import 'package:fl_clash/views/dashboard/style.dart';
import 'package:fl_clash/views/dashboard/widgets/card.dart';
import 'package:fl_clash/widgets/widgets.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/stats_global_settings.dart';
import '../models/stats_time_config.dart';
import '../models/traffic_report.dart';
import '../parser/subscription_header_parser.dart';
import '../providers/stats_providers.dart';
import 'subscription_editor_sheet.dart';

class PortfolioOverviewView extends ConsumerWidget {
  const PortfolioOverviewView({super.key});

  Future<void> _syncAll(BuildContext context, WidgetRef ref) async {
    final l10n = context.appLocalizations;
    await ref.read(subscriptionStatsProvider.notifier).syncNow();
    final err = ref.read(subscriptionStatsProvider).lastError;
    if (err != null && err.isNotEmpty) {
      dialogs.showBanner(
        l10n.trafficStatsSyncFailedBanner(err),
        level: BannerLevel.error,
      );
      return;
    }
    dialogs.showBanner(
      l10n.trafficStatsSyncSuccessNoChange,
      level: BannerLevel.info,
    );
  }

  Future<void> _copyQuickReport(BuildContext context, WidgetRef ref) async {
    final l10n = context.appLocalizations;
    final reportText = ref
        .read(subscriptionStatsProvider.notifier)
        .buildQuickReportText();
    await Clipboard.setData(ClipboardData(text: reportText));
    dialogs.showBanner(
      l10n.trafficStatsQuickReportCopied,
      level: BannerLevel.info,
    );
  }

  Future<void> _importBackup(BuildContext context, WidgetRef ref) async {
    final l10n = context.appLocalizations;
    final picked = await picker.pickerFile();
    if (picked == null) {
      return;
    }
    try {
      final bytes = await picked.readBytes();
      final raw = utf8.decode(bytes);
      final count = await ref
          .read(subscriptionStatsProvider.notifier)
          .importBackupJson(raw.trim());
      if (context.mounted) {
        await dialogs.showAlert(
          title: l10n.trafficStatsBackupSection,
          message: TextSpan(text: l10n.trafficStatsImportedCount(count)),
        );
      }
    } catch (e) {
      if (context.mounted) {
        await dialogs.showAlert(
          title: l10n.error,
          message: TextSpan(
            text: SubscriptionHeaderParser.sanitizeErrorMessage(e.toString()),
          ),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.appLocalizations;
    final state = ref.watch(subscriptionStatsProvider);
    final summary = state.portfolioSummary;

    return Scaffold(
      backgroundColor: DashboardColors.of(context).page,
      isLoading: state.isLoading,
      title: l10n.trafficStatsPortfolioTitle,
      iconActions: [
        if (state.subscriptions.isNotEmpty) ...[
          IconButtonData(
            glyph: AppGlyphs.sync,
            tooltip: l10n.trafficStatsSyncAll,
            isLoading: state.isSyncing,
            onPressed: state.isSyncing
                ? null
                : () => unawaited(_syncAll(context, ref)),
          ),
          IconButtonData(
            glyph: AppGlyphs.copy,
            tooltip: l10n.trafficStatsQuickReportCopy,
            onPressed: () => unawaited(_copyQuickReport(context, ref)),
          ),
        ],
      ],
      actions: [
        AddSubscriptionMenu(
          builder: (open) => IconButton(
            tooltip: l10n.trafficStatsCreateSubscription,
            onPressed: open,
            icon: const GlyphIcon(AppGlyphs.addCircle),
          ),
        ),
      ],
      body: NullStatusSwitcher(
        isLoading: state.isLoading,
        isEmpty: state.subscriptions.isEmpty,
        nullStatus: NullStatus(
          illustration: NullStatusIllustration.data,
          label: l10n.trafficStatsEmptyTitle,
          description: l10n.trafficStatsPortfolioEmptyDesc,
          action: Wrap(
            spacing: 10,
            runSpacing: 8,
            alignment: WrapAlignment.center,
            children: [
              TonalButton(
                glyph: AppGlyphs.addCircle,
                label: l10n.trafficStatsQuickAddLink,
                onPressed: () => unawaited(openQuickAddUrlsFlow(context, ref)),
              ),
              TonalButton(
                glyph: AppGlyphs.importFile,
                label: l10n.trafficStatsImportHistory,
                onPressed: () => unawaited(_importBackup(context, ref)),
              ),
            ],
          ),
        ),
        child: summary == null
            ? const SizedBox.shrink()
            : _PortfolioBody(state: state, summary: summary),
      ),
    );
  }
}

class _PortfolioBody extends ConsumerWidget {
  const _PortfolioBody({required this.state, required this.summary});

  final SubscriptionStatsState state;
  final PortfolioSummary summary;

  String _formatCostMap(Map<String, double> map) {
    final parts = <String>[];
    for (final entry in map.entries) {
      parts.add(TrafficFormatter.formatCurrency(entry.value, entry.key));
    }
    return parts.join(' + ');
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.appLocalizations;
    final colors = DashboardColors.of(context);
    final scheme = context.colorScheme;
    final settings = state.settings;
    final spacing = cardSpacingOf(context, ViewMode.mobile);
    final horizontalMargin = context.listInsets.margin;
    final alertTotal = summary.warningCount + summary.errorCount;

    final sections = <Widget>[
      Padding(
        padding: EdgeInsets.symmetric(horizontal: horizontalMargin),
        child: DashboardCard(
          semanticLabel: l10n.trafficStatsPortfolioTodayBurn,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              DashboardCardHeader(
                glyph: AppGlyphs.bolt,
                title: l10n.trafficStatsPortfolioTodayBurn,
                trailing: <Widget>[
                  TonalChip(
                    label: l10n.trafficStatsPortfolioSourcesActive(
                      summary.activeCount,
                      state.subscriptions.length,
                    ),
                    color: colors.okContainer,
                    foregroundColor: colors.onOkContainer,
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
                          summary.totalTodayBytes,
                          unitSystem: settings.unitSystem,
                          displayMode: settings.displayMode,
                        ),
                        maxLines: 1,
                        style: DashboardText.figure(
                          context,
                          AppTextStyle.title1,
                        ),
                      ),
                    ),
                  ),
                  if (alertTotal > 0) ...[
                    const SizedBox(width: 8),
                    TonalChip(
                      label: l10n.trafficStatsPortfolioAlertCount(alertTotal),
                      color: summary.errorCount > 0
                          ? scheme.errorContainer
                          : colors.warnContainer,
                      foregroundColor: summary.errorCount > 0
                          ? scheme.onErrorContainer
                          : colors.onWarnContainer,
                    ),
                  ],
                ],
              ),
              const SizedBox(height: 12),
              Row(
                spacing: 10,
                children: [
                  Expanded(
                    child: _MiniMetricTile(
                      label: l10n.upload,
                      value: TrafficFormatter.formatBytes(
                        summary.totalTodayUpload,
                        unitSystem: settings.unitSystem,
                        displayMode: settings.displayMode,
                      ),
                      colors: colors,
                    ),
                  ),
                  Expanded(
                    child: _MiniMetricTile(
                      label: l10n.download,
                      value: TrafficFormatter.formatBytes(
                        summary.totalTodayDownload,
                        unitSystem: settings.unitSystem,
                        displayMode: settings.displayMode,
                      ),
                      colors: colors,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              SizedBox(
                width: double.infinity,
                child: Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  children: [
                    TonalChip(
                      label: l10n.trafficStatsThisWeek(
                        TrafficFormatter.formatBytes(
                          summary.totalWeekBytes,
                          unitSystem: settings.unitSystem,
                          displayMode: settings.displayMode,
                        ),
                      ),
                      color: colors.tone,
                      foregroundColor: scheme.onSurfaceVariant,
                    ),
                    TonalChip(
                      label: l10n.trafficStatsThisMonth(
                        TrafficFormatter.formatBytes(
                          summary.totalMonthBytes,
                          unitSystem: settings.unitSystem,
                          displayMode: settings.displayMode,
                        ),
                      ),
                      color: colors.tone,
                      foregroundColor: scheme.onSurfaceVariant,
                    ),
                    if (settings.showCostInfo &&
                        summary.todayCostByCurrency.isNotEmpty)
                      TonalChip(
                        label: l10n.trafficStatsCostToday(
                          _formatCostMap(summary.todayCostByCurrency),
                        ),
                        color: colors.tone,
                        foregroundColor: scheme.primary,
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
      for (final item in summary.items)
        Padding(
          padding: EdgeInsets.symmetric(horizontal: horizontalMargin),
          child: _PortfolioItemCard(
            item: item,
            settings: settings,
            onTap: () {
              ref
                  .read(subscriptionStatsProvider.notifier)
                  .selectSubscription(item.subscription.id);
              ref
                  .read(currentPageLabelProvider.notifier)
                  .toPage(PageLabel.trafficStats);
            },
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

class _MiniMetricTile extends StatelessWidget {
  const _MiniMetricTile({
    required this.label,
    required this.value,
    required this.colors,
  });

  final String label;
  final String value;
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
          Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: DashboardText.cardTitle(context),
          ),
          const SizedBox(height: 4),
          SizedBox(
            width: double.infinity,
            child: FittedBox(
              fit: BoxFit.scaleDown,
              alignment: AlignmentDirectional.centerStart,
              child: Text(
                value,
                maxLines: 1,
                style: DashboardText.figure(context, AppTextStyle.headline),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _PortfolioItemCard extends StatelessWidget {
  const _PortfolioItemCard({
    required this.item,
    required this.settings,
    required this.onTap,
  });

  final PortfolioItemSummary item;
  final StatsGlobalSettings settings;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final l10n = context.appLocalizations;
    final colors = DashboardColors.of(context);
    final scheme = context.colorScheme;
    final sub = item.subscription;
    final health = item.report.health;

    final statusChip = switch ((
      sub.enabled,
      health.isPossiblyRevoked,
      health.isExpired,
      health.hasRecentError,
    )) {
      (_, true, _, _) => (
        scheme.errorContainer,
        scheme.onErrorContainer,
        l10n.trafficStatsRevoked,
      ),
      (_, _, true, _) => (
        scheme.errorContainer,
        scheme.onErrorContainer,
        l10n.trafficStatsExpired,
      ),
      (false, _, _, _) => (
        colors.warnContainer,
        colors.onWarnContainer,
        l10n.trafficStatsPaused,
      ),
      (_, _, _, true) => (
        scheme.errorContainer,
        scheme.onErrorContainer,
        l10n.error,
      ),
      _ => (
        colors.okContainer,
        colors.onOkContainer,
        l10n.trafficStatsTracking,
      ),
    };

    final ratio = item.usedRatio;
    final barColor = ratio == null
        ? scheme.primary
        : ratio >= 0.95
        ? scheme.error
        : ratio >= 0.80
        ? colors.warn
        : scheme.primary;

    final forecast = item.forecast;
    String? forecastLabel;
    if (forecast != null) {
      final resetPart =
          forecast.isMonthlyResetCycle && forecast.daysUntilCycleReset != null
          ? l10n.trafficStatsResetInDays(
              forecast.daysUntilCycleReset!.toStringAsFixed(0),
            )
          : null;
      if (forecast.paceStatus == ForecastPaceStatus.overPace &&
          forecast.estimatedDaysRemaining != null) {
        final daysPart = l10n.trafficStatsDaysRemaining(
          forecast.estimatedDaysRemaining!.toStringAsFixed(0),
        );
        final runoutSuffix = forecast.isMonthlyResetCycle
            ? l10n.trafficStatsRunsOutThisMonth
            : l10n.trafficStatsDaysRemainingRunout;
        forecastLabel = resetPart != null
            ? '$daysPart · $resetPart · $runoutSuffix'
            : '$daysPart · $runoutSuffix';
      } else if (forecast.paceStatus == ForecastPaceStatus.underPace &&
          resetPart != null &&
          forecast.headroomBytesPerDay != null) {
        final headroomStr = TrafficFormatter.formatBytes(
          forecast.headroomBytesPerDay!.round(),
          unitSystem: settings.unitSystem,
          displayMode: settings.displayMode,
        );
        forecastLabel =
            '$resetPart · ${l10n.trafficStatsSlotCanAdd(headroomStr)}';
      } else if (forecast.paceStatus == ForecastPaceStatus.balanced &&
          resetPart != null &&
          forecast.projectedCycleRatio != null) {
        final pct = (forecast.projectedCycleRatio! * 100).round();
        forecastLabel = '$resetPart · ${l10n.trafficStatsSlotBalanced(pct)}';
      } else if (forecast.estimatedDaysRemaining != null) {
        forecastLabel = l10n.trafficStatsDaysRemaining(
          forecast.estimatedDaysRemaining!.toStringAsFixed(0),
        );
      } else {
        forecastLabel = l10n.trafficStatsForecastStable;
      }
    }

    final cost = item.costEstimate;
    final costLabel = cost != null
        ? l10n.trafficStatsCostToday(
            TrafficFormatter.formatCurrency(cost.todayCost, cost.currency),
          )
        : null;

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: DashboardCard(
        semanticLabel: sub.name,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              spacing: 8,
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        sub.name,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: AppTextStyle.headline.of(
                          context,
                          emphasized: true,
                        ),
                      ),
                      if (sub.providerName != null &&
                          sub.providerName!.isNotEmpty)
                        Text(
                          sub.providerName!,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: DashboardText.label(context),
                        ),
                    ],
                  ),
                ),
                ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 132),
                  child: TonalChip(
                    label: statusChip.$3,
                    color: statusChip.$1,
                    foregroundColor: statusChip.$2,
                  ),
                ),
                GlyphIcon(
                  AppGlyphs.chevronForward,
                  size: 16,
                  color: scheme.onSurfaceVariant,
                ),
              ],
            ),
            const SizedBox(height: 10),
            Container(
              padding: const EdgeInsets.all(12),
              decoration: ShapeDecoration(
                color: colors.tone,
                shape: AppShape.all(AppCorner.md),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    spacing: 8,
                    children: [
                      Expanded(
                        child: FittedBox(
                          fit: BoxFit.scaleDown,
                          alignment: AlignmentDirectional.centerStart,
                          child: Text(
                            '${l10n.trafficStatsTodayTotal}: '
                            '${TrafficFormatter.formatBytes(item.todayBytes, unitSystem: settings.unitSystem, displayMode: settings.displayMode)}',
                            maxLines: 1,
                            style: DashboardText.figure(
                              context,
                              AppTextStyle.subheadline,
                            ),
                          ),
                        ),
                      ),
                      if (item.usedBytes != null)
                        Flexible(
                          child: FittedBox(
                            fit: BoxFit.scaleDown,
                            alignment: AlignmentDirectional.centerEnd,
                            child: Text(
                              item.totalBytes != null && item.totalBytes! > 0
                                  ? '${TrafficFormatter.formatBytes(item.usedBytes!, unitSystem: settings.unitSystem, displayMode: settings.displayMode)} / '
                                        '${TrafficFormatter.formatBytes(item.totalBytes!, unitSystem: settings.unitSystem, displayMode: settings.displayMode, isQuotaTotal: true)}'
                                  : TrafficFormatter.formatBytes(
                                      item.usedBytes!,
                                      unitSystem: settings.unitSystem,
                                      displayMode: settings.displayMode,
                                    ),
                              maxLines: 1,
                              style: DashboardText.label(context).toTabular,
                            ),
                          ),
                        ),
                    ],
                  ),
                  if (ratio != null) ...[
                    const SizedBox(height: 8),
                    Container(
                      height: 6,
                      width: double.infinity,
                      decoration: ShapeDecoration(
                        color: barColor.withValues(alpha: 0.16),
                        shape: AppShape.all(AppCorner.full),
                      ),
                      child: Align(
                        alignment: AlignmentDirectional.centerStart,
                        child: FractionallySizedBox(
                          widthFactor: ratio.clamp(0.0, 1.0),
                          child: Container(
                            decoration: ShapeDecoration(
                              color: barColor,
                              shape: AppShape.all(AppCorner.full),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                  const SizedBox(height: 8),
                  SizedBox(
                    width: double.infinity,
                    child: Wrap(
                      spacing: 8,
                      runSpacing: 4,
                      children: [
                        if (item.remainingBytes != null)
                          Text(
                            '${l10n.trafficStatsQuotaRemaining}: '
                            '${TrafficFormatter.formatBytes(item.remainingBytes!, unitSystem: settings.unitSystem, displayMode: settings.displayMode)}',
                            style: DashboardText.label(context).toTabular,
                          ),
                        if (forecastLabel != null)
                          Text(
                            forecastLabel,
                            style: DashboardText.label(
                              context,
                              color: forecast!.runsOutBeforeExpiry
                                  ? scheme.error
                                  : scheme.primary,
                            ).toTabular,
                          ),
                        if (costLabel != null)
                          Text(
                            costLabel,
                            style: DashboardText.label(context).toTabular,
                          ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
