import 'dart:async';

import 'package:fl_clash/common/common.dart';
import 'package:fl_clash/enum/enum.dart';
import 'package:fl_clash/providers/app.dart';
import 'package:fl_clash/ui/icons/icons.dart';
import 'package:fl_clash/views/dashboard/style.dart';
import 'package:fl_clash/views/dashboard/widgets/card.dart';
import 'package:fl_clash/widgets/widgets.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/header_snapshot.dart';
import '../models/tracked_subscription.dart';
import '../models/traffic_report.dart';
import '../providers/stats_providers.dart';
import '../widgets/sync_diagnostics_cards.dart';
import 'snapshot_history_view.dart';
import 'subscription_editor_sheet.dart';

class SyncHistoryLogsView extends ConsumerWidget {
  const SyncHistoryLogsView({super.key});

  Future<void> _syncSelected(
    BuildContext context,
    WidgetRef ref,
    String subscriptionId,
  ) async {
    final l10n = context.appLocalizations;
    final snap = await ref
        .read(subscriptionStatsProvider.notifier)
        .syncNow(subscriptionId: subscriptionId);
    final after = ref.read(subscriptionStatsProvider);
    if (snap == null) {
      dialogs.showBanner(
        l10n.trafficStatsSyncFailedBanner(after.lastError ?? l10n.error),
        level: BannerLevel.error,
      );
      return;
    }
    if (!snap.isSuccess) {
      dialogs.showBanner(
        l10n.trafficStatsSyncFailedBanner(
          snap.errorMessage ?? snap.status.storageValue,
        ),
        level: BannerLevel.error,
      );
      return;
    }
    dialogs.showBanner(l10n.trafficStatsSyncSuccessNoChange);
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.appLocalizations;
    final state = ref.watch(subscriptionStatsProvider);
    final selected = state.selectedSubscription;
    final report = state.selectedReport;

    return Scaffold(
      backgroundColor: DashboardColors.of(context).page,
      isLoading: state.isLoading,
      title: l10n.logs,
      iconActions: [
        if (selected != null) ...[
          IconButtonData(
            glyph: AppGlyphs.sync,
            tooltip: l10n.trafficStatsSyncNow,
            isLoading: state.isSyncing,
            onPressed: state.isSyncing
                ? null
                : () => unawaited(_syncSelected(context, ref, selected.id)),
          ),
          IconButtonData(
            glyph: AppGlyphs.dragHandle,
            tooltip: l10n.trafficStatsSelectSub,
            onPressed: () =>
                unawaited(showSubscriptionPickerSheet(context, ref)),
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
          action: TonalButton(
            glyph: AppGlyphs.addCircle,
            label: l10n.trafficStatsQuickAddLink,
            onPressed: () => unawaited(openQuickAddUrlsFlow(context, ref)),
          ),
        ),
        child: selected == null || report == null
            ? const SizedBox.shrink()
            : _SyncHistoryLogsBody(
                state: state,
                subscription: selected,
                report: report,
                snapshots: state.selectedSnapshots,
                onOpenSettings: () => ref
                    .read(currentPageLabelProvider.notifier)
                    .toPage(PageLabel.tools),
              ),
      ),
    );
  }
}

class _SyncHistoryLogsBody extends StatelessWidget {
  const _SyncHistoryLogsBody({
    required this.state,
    required this.subscription,
    required this.report,
    required this.snapshots,
    required this.onOpenSettings,
  });

  final SubscriptionStatsState state;
  final TrackedSubscription subscription;
  final TrafficReport report;
  final List<HeaderSnapshot> snapshots;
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
  Widget build(BuildContext context) {
    final l10n = context.appLocalizations;
    final colors = DashboardColors.of(context);
    final scheme = context.colorScheme;
    final spacing = cardSpacingOf(context, ViewMode.mobile);
    final horizontalMargin = context.listInsets.margin;
    final settings = state.settings;
    final timeConfig = report.timeConfig;
    final unitSystem = report.unitSystem;
    final displayMode = settings.displayMode;
    final deltaByKey = _buildDeltaLookup();
    final baselineKey = _findBaselineKey();
    final recentSnapshots = snapshots.reversed.take(6).toList(growable: false);
    final dailyMap = <String, DailyTrafficSummary>{
      for (final d in report.dailySummaries) d.dayKey: d,
    };

    final sections = <Widget>[
      Padding(
        padding: EdgeInsets.symmetric(horizontal: horizontalMargin),
        child: SyncStatusCard(
          status: state.selectedSyncStatus,
          timeConfig: timeConfig,
          onOpenSettings: onOpenSettings,
        ),
      ),
      if (recentSnapshots.isNotEmpty)
        Padding(
          padding: EdgeInsets.symmetric(horizontal: horizontalMargin),
          child: DashboardCard(
            semanticLabel: l10n.trafficStatsHistory,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                DashboardCardHeader(
                  glyph: AppGlyphs.clock,
                  title: '${l10n.trafficStatsHistory} · ${subscription.name}',
                  trailing: [
                    TonalChip(
                      label: l10n.trafficStatsSamplesCount(snapshots.length),
                      color: colors.tone,
                      foregroundColor: scheme.onSurfaceVariant,
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                for (final group in groupSnapshotsByDay(
                  recentSnapshots,
                  timeConfig,
                )) ...[
                  HistoryDayBadgeHeader(
                    dayKey: group.dayKey,
                    sampleCount: group.snapshots.length,
                    isToday: group.dayKey == report.todayDayKey,
                    dailySummary: dailyMap[group.dayKey],
                    unitSystem: unitSystem,
                    displayMode: displayMode,
                  ),
                  const SizedBox(height: 8),
                  for (var i = 0; i < group.snapshots.length; i++) ...[
                    if (i > 0) const SizedBox(height: 6),
                    SnapshotRowTile(
                      snapshot: group.snapshots[i],
                      delta:
                          deltaByKey[snapshotDeltaLookupKey(
                            group.snapshots[i],
                          )],
                      isBaseline:
                          snapshotDeltaLookupKey(group.snapshots[i]) ==
                          baselineKey,
                      timeConfig: timeConfig,
                      unitSystem: unitSystem,
                      displayMode: displayMode,
                    ),
                  ],
                  const SizedBox(height: 10),
                ],
                Align(
                  alignment: AlignmentDirectional.centerEnd,
                  child: TonalButton(
                    size: TonalButtonSize.compact,
                    glyph: AppGlyphs.clock,
                    label:
                        '${l10n.trafficStatsViewAllHistory} (${snapshots.length})',
                    onPressed: () => unawaited(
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
                          dailySummariesByKey: dailyMap,
                          todayDayKey: report.todayDayKey,
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      Padding(
        padding: EdgeInsets.symmetric(horizontal: horizontalMargin),
        child: SyncLogsCard(
          logs: state.syncLogsFor(subscription.id),
          timeConfig: timeConfig,
          subscriptionId: subscription.id,
          subscriptionName: subscription.name,
          initiallyExpanded: true,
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
