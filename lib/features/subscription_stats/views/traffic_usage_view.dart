import 'dart:async';
import 'dart:math' as math;

import 'package:fl_clash/common/common.dart';
import 'package:fl_clash/enum/enum.dart';
import 'package:fl_clash/l10n/l10n.dart';
import 'package:fl_clash/ui/icons/icons.dart';
import 'package:fl_clash/views/dashboard/style.dart';
import 'package:fl_clash/views/dashboard/widgets/card.dart';
import 'package:fl_clash/widgets/widgets.dart';
import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../engine/traffic_usage_aggregator.dart';
import '../models/stats_time_config.dart';
import '../models/tracked_subscription.dart';
import '../providers/stats_providers.dart';
import 'subscription_editor_sheet.dart';

class TrafficUsageView extends ConsumerStatefulWidget {
  const TrafficUsageView({super.key});

  @override
  ConsumerState<TrafficUsageView> createState() => _TrafficUsageViewState();
}

class _TrafficUsageViewState extends ConsumerState<TrafficUsageView> {
  static const List<String> _enMonths = <String>[
    'Jan',
    'Feb',
    'Mar',
    'Apr',
    'May',
    'Jun',
    'Jul',
    'Aug',
    'Sep',
    'Oct',
    'Nov',
    'Dec',
  ];

  TrafficUsagePeriod _period = TrafficUsagePeriod.day;
  int _offset = 0;
  String? _scopeSubId;
  int? _selectedSlotIndex;

  String _formatCostMap(Map<String, double> map) {
    final parts = <String>[];
    for (final entry in map.entries) {
      parts.add(TrafficFormatter.formatCurrency(entry.value, entry.key));
    }
    return parts.join(' + ');
  }

  Future<void> _syncScope(String? subId) async {
    final l10n = context.appLocalizations;
    final snap = await ref
        .read(subscriptionStatsProvider.notifier)
        .syncNow(subscriptionId: subId);
    final after = ref.read(subscriptionStatsProvider);
    if (!mounted) {
      return;
    }
    if (subId == null) {
      final err = after.lastError;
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
      return;
    }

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
    final latestDelta = after.reportsBySubId[subId]?.latestDelta;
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
        l10n.trafficStatsSyncSuccessDelta(deltaText),
        level: BannerLevel.success,
      );
      return;
    }
    dialogs.showBanner(
      l10n.trafficStatsSyncSuccessNoChange,
      level: BannerLevel.info,
    );
  }

  Future<void> _pickScope(SubscriptionStatsState state) async {
    final picked = await showNestedSheet<_ScopePickResult>(
      context,
      builder: (_) => _UsageScopeSheet(
        subscriptions: state.subscriptions,
        selectedId: _scopeSubId,
      ),
    );
    if (picked == null || !mounted) {
      return;
    }
    setState(() {
      _scopeSubId = picked.subscriptionId;
      _selectedSlotIndex = null;
    });
  }

  String _formatShortDate(BuildContext context, DateTime date) {
    final lang = Localizations.localeOf(context).languageCode;
    return switch (lang) {
      'en' => '${_enMonths[date.month - 1]} ${date.day}',
      'zh' => '${date.month}月${date.day}日',
      _ => '${date.day}/${date.month}',
    };
  }

  String _formatMonthYear(BuildContext context, DateTime date) {
    final lang = Localizations.localeOf(context).languageCode;
    return switch (lang) {
      'en' => '${_enMonths[date.month - 1]} ${date.year}',
      'zh' => '${date.year}年${date.month}月',
      _ => 'Th${date.month}/${date.year}',
    };
  }

  String _weekdayShort(AppLocalizations l10n, int weekday) {
    return switch (weekday) {
      DateTime.monday => l10n.trafficStatsWeekdayMon,
      DateTime.tuesday => l10n.trafficStatsWeekdayTue,
      DateTime.wednesday => l10n.trafficStatsWeekdayWed,
      DateTime.thursday => l10n.trafficStatsWeekdayThu,
      DateTime.friday => l10n.trafficStatsWeekdayFri,
      DateTime.saturday => l10n.trafficStatsWeekdaySat,
      _ => l10n.trafficStatsWeekdaySun,
    };
  }

  (String title, String subtitle) _periodLabels(
    BuildContext context,
    AppLocalizations l10n,
    TrafficUsageData data,
  ) {
    switch (data.period) {
      case TrafficUsagePeriod.day:
        final title = switch (data.offset) {
          0 => l10n.trafficStatsIntervalToday,
          -1 => l10n.trafficStatsUsageYesterday,
          _ => _formatShortDate(context, data.startDate),
        };
        final subtitle =
            '${_formatShortDate(context, data.startDate)} '
            '${_weekdayShort(l10n, data.startDate.weekday)}';
        return (title, subtitle);

      case TrafficUsagePeriod.week:
        final range =
            '${_formatShortDate(context, data.startDate)} – '
            '${_formatShortDate(context, data.endDate)}';
        final title = switch (data.offset) {
          0 => l10n.trafficStatsUsageThisWeekLabel,
          -1 => l10n.trafficStatsUsageLastWeekLabel,
          _ => range,
        };
        return (title, range);

      case TrafficUsagePeriod.month:
        final monthYear = _formatMonthYear(context, data.startDate);
        final title = switch (data.offset) {
          0 => l10n.trafficStatsUsageThisMonthLabel,
          -1 => l10n.trafficStatsUsageLastMonthLabel,
          _ => monthYear,
        };
        return (title, monthYear);
    }
  }

  String _slotBadgeLabel(
    BuildContext context,
    AppLocalizations l10n,
    TrafficUsagePeriod period,
    TrafficUsageSlot slot,
  ) {
    if (period == TrafficUsagePeriod.day) {
      final startHour = slot.index.toString().padLeft(2, '0');
      final endHour = ((slot.index + 1) % 24).toString().padLeft(2, '0');
      return '$startHour:00 – $endHour:00';
    }
    if (slot.isToday) {
      return l10n.trafficStatsIntervalToday;
    }
    if (slot.date != null) {
      return _formatShortDate(context, slot.date!);
    }
    return slot.key;
  }

  List<({int index, String label})> _xAxisTicks(
    AppLocalizations l10n,
    TrafficUsageData data,
  ) {
    switch (data.period) {
      case TrafficUsagePeriod.day:
        return const <({int index, String label})>[
          (index: 0, label: '0'),
          (index: 6, label: '6'),
          (index: 12, label: '12'),
          (index: 18, label: '18'),
        ];
      case TrafficUsagePeriod.week:
        return <({int index, String label})>[
          for (var i = 0; i < data.slots.length; i++)
            (
              index: i,
              label: data.slots[i].isToday
                  ? l10n.trafficStatsIntervalToday
                  : _weekdayShort(l10n, data.slots[i].date?.weekday ?? (i + 1)),
            ),
        ];
      case TrafficUsagePeriod.month:
        return <({int index, String label})>[
          for (final dayIndex in const <int>[0, 7, 14, 21, 28])
            if (dayIndex < data.slots.length)
              (index: dayIndex, label: '${dayIndex + 1}'),
        ];
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.appLocalizations;
    final state = ref.watch(subscriptionStatsProvider);
    final colors = DashboardColors.of(context);
    final scheme = context.colorScheme;

    TrackedSubscription? scopedSub;
    if (_scopeSubId != null) {
      for (final sub in state.subscriptions) {
        if (sub.id == _scopeSubId) {
          scopedSub = sub;
          break;
        }
      }
    }
    final activeScopeId = scopedSub?.id;

    final timeConfig =
        scopedSub?.resolveTimeConfig(state.settings) ??
        state.settings.timeConfig;
    final unitSystem = state.settings.unitSystem;
    final displayMode = state.settings.displayMode;

    final data = TrafficUsageAggregator.build(
      subscriptions: state.subscriptions,
      reportsBySubId: state.reportsBySubId,
      timeConfig: timeConfig,
      period: _period,
      offset: _offset,
      filterSubscriptionId: activeScopeId,
      defaultCurrency: state.settings.defaultCurrency,
      nowUtcMs: state.lastUiRefreshedAtMs,
    );

    final selectedSlot =
        (_selectedSlotIndex != null &&
            _selectedSlotIndex! >= 0 &&
            _selectedSlotIndex! < data.slots.length)
        ? data.slots[_selectedSlotIndex!]
        : null;

    final shownTotal = selectedSlot?.totalBytes ?? data.totalBytes;
    final shownDownload =
        selectedSlot?.downloadBytes ?? data.totalDownloadBytes;
    final shownUpload = selectedSlot?.uploadBytes ?? data.totalUploadBytes;
    final shownCostMap =
        selectedSlot?.costByCurrency ?? data.totalCostByCurrency;
    final downloadPct = shownTotal > 0
        ? ((shownDownload / shownTotal) * 100).round().clamp(0, 100)
        : 0;

    final formattedHero = TrafficFormatter.formatBytes(
      shownTotal,
      unitSystem: unitSystem,
      displayMode: displayMode,
      decimals: 1,
    );
    final heroSpaceIdx = formattedHero.lastIndexOf(' ');
    final heroNumber = heroSpaceIdx > 0
        ? formattedHero.substring(0, heroSpaceIdx)
        : formattedHero;
    final heroUnit = heroSpaceIdx > 0
        ? formattedHero.substring(heroSpaceIdx + 1)
        : '';

    final periodTitles = _periodLabels(context, l10n, data);
    final maxLabel = TrafficFormatter.formatBytes(
      data.maxSlotBytes,
      unitSystem: unitSystem,
      displayMode: displayMode,
      decimals: 1,
    );
    final spacing = cardSpacingOf(context, ViewMode.mobile);
    final horizontalMargin = context.listInsets.margin;

    final sections = <Widget>[
      Padding(
        padding: EdgeInsets.symmetric(horizontal: horizontalMargin),
        child: SegmentedControl<TrafficUsagePeriod>(
          size: TonalButtonSize.section,
          stretches: true,
          value: _period,
          segments: <(TrafficUsagePeriod, String)>[
            (TrafficUsagePeriod.day, l10n.trafficStatsUsageDay),
            (TrafficUsagePeriod.week, l10n.trafficStatsUsageWeek),
            (TrafficUsagePeriod.month, l10n.trafficStatsUsageMonth),
          ],
          onChanged: (next) {
            setState(() {
              _period = next;
              _offset = 0;
              _selectedSlotIndex = null;
            });
          },
        ),
      ),
      if (scopedSub != null)
        Padding(
          padding: EdgeInsets.symmetric(horizontal: horizontalMargin),
          child: Wrap(
            spacing: 8,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              TonalChip(
                label: scopedSub.name,
                color: scheme.primaryContainer,
                foregroundColor: scheme.onPrimaryContainer,
                onPressed: () => setState(() {
                  _scopeSubId = null;
                  _selectedSlotIndex = null;
                }),
              ),
              TonalChip(
                label: l10n.trafficStatsUsageAllSources,
                color: colors.tone,
                foregroundColor: scheme.onSurfaceVariant,
                onPressed: () => setState(() {
                  _scopeSubId = null;
                  _selectedSlotIndex = null;
                }),
              ),
            ],
          ),
        ),
      Padding(
        padding: EdgeInsets.symmetric(horizontal: horizontalMargin),
        child: DashboardCard(
          semanticLabel: l10n.trafficStatsUsageTitle,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                spacing: 8,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        FittedBox(
                          fit: BoxFit.scaleDown,
                          alignment: AlignmentDirectional.centerStart,
                          child: Text(
                            periodTitles.$1,
                            maxLines: 1,
                            style: AppTextStyle.title3.of(
                              context,
                              emphasized: true,
                            ),
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          periodTitles.$2,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: DashboardText.label(context),
                        ),
                      ],
                    ),
                  ),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 2,
                      vertical: 2,
                    ),
                    decoration: ShapeDecoration(
                      color: colors.tone,
                      shape: AppShape.full,
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        IconButton(
                          tooltip: l10n.trafficStatsUsagePrevPeriod,
                          padding: EdgeInsets.zero,
                          style: ButtonStyle.from(
                            minimumSize: const Size.square(32),
                            fixedSize: const Size.square(32),
                            tapTargetSize: TapTargetSize.shrinkWrap,
                          ),
                          onPressed: () => setState(() {
                            _offset -= 1;
                            _selectedSlotIndex = null;
                          }),
                          icon: const GlyphIcon(
                            AppGlyphs.chevronBack,
                            size: 16,
                          ),
                        ),
                        IconButton(
                          tooltip: l10n.trafficStatsUsageNextPeriod,
                          padding: EdgeInsets.zero,
                          style: ButtonStyle.from(
                            minimumSize: const Size.square(32),
                            fixedSize: const Size.square(32),
                            tapTargetSize: TapTargetSize.shrinkWrap,
                          ),
                          onPressed: _offset < 0
                              ? () => setState(() {
                                  _offset += 1;
                                  _selectedSlotIndex = null;
                                })
                              : null,
                          icon: const GlyphIcon(
                            AppGlyphs.chevronForward,
                            size: 16,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 16),
              Row(
                spacing: 12,
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        if (selectedSlot != null) ...[
                          TonalChip(
                            label: _slotBadgeLabel(
                              context,
                              l10n,
                              data.period,
                              selectedSlot,
                            ),
                            color: scheme.primaryContainer,
                            foregroundColor: scheme.onPrimaryContainer,
                            onPressed: () =>
                                setState(() => _selectedSlotIndex = null),
                          ),
                          const SizedBox(height: 4),
                        ],
                        FittedBox(
                          fit: BoxFit.scaleDown,
                          alignment: AlignmentDirectional.centerStart,
                          child: Text.rich(
                            TextSpan(
                              children: [
                                TextSpan(
                                  text: heroNumber,
                                  style: AppTextStyle.largeTitle
                                      .of(context, emphasized: true)
                                      .toTabular,
                                ),
                                if (heroUnit.isNotEmpty)
                                  TextSpan(
                                    text: ' $heroUnit',
                                    style: DashboardText.unit(
                                      context,
                                      AppTextStyle.title3,
                                    ),
                                  ),
                              ],
                            ),
                            maxLines: 1,
                          ),
                        ),
                        const SizedBox(height: 4),
                        SizedBox(
                          width: double.infinity,
                          child: FittedBox(
                            fit: BoxFit.scaleDown,
                            alignment: AlignmentDirectional.centerStart,
                            child: Text(
                              '↓ ${TrafficFormatter.formatBytes(shownDownload, unitSystem: unitSystem, displayMode: displayMode)}   '
                              '↑ ${TrafficFormatter.formatBytes(shownUpload, unitSystem: unitSystem, displayMode: displayMode)}',
                              maxLines: 1,
                              style: DashboardText.label(context).toTabular,
                            ),
                          ),
                        ),
                        if (state.settings.showCostInfo &&
                            shownCostMap.isNotEmpty) ...[
                          const SizedBox(height: 6),
                          FittedBox(
                            fit: BoxFit.scaleDown,
                            alignment: AlignmentDirectional.centerStart,
                            child: TonalChip(
                              label: l10n.trafficStatsUsagePeriodCost(
                                _formatCostMap(shownCostMap),
                              ),
                              color: scheme.primaryContainer,
                              foregroundColor: scheme.onPrimaryContainer,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                  SizedBox.square(
                    dimension: 74,
                    child: CustomPaint(
                      painter: _UsageDonutPainter(
                        fraction: shownTotal > 0
                            ? shownDownload / shownTotal
                            : 0,
                        hasData: shownTotal > 0,
                        primaryColor: scheme.primary,
                        secondaryColor: colors.series2,
                        trackColor: colors.track,
                      ),
                      child: Center(
                        child: Text(
                          '$downloadPct%',
                          style: AppTextStyle.footnote
                              .of(context, emphasized: true)
                              .toTabular,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 18),
              Row(
                spacing: 8,
                children: [
                  Text(maxLabel, style: DashboardText.label(context).toTabular),
                  Expanded(
                    child: Container(
                      height: 1,
                      color: scheme.onSurface.withValues(alpha: 0.08),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              LayoutBuilder(
                builder: (context, constraints) => GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTapUp: (details) {
                    if (data.slots.isEmpty) {
                      return;
                    }
                    final idx =
                        ((details.localPosition.dx / constraints.maxWidth) *
                                data.slots.length)
                            .floor()
                            .clamp(0, data.slots.length - 1);
                    setState(() {
                      _selectedSlotIndex = _selectedSlotIndex == idx
                          ? null
                          : idx;
                    });
                  },
                  child: SizedBox(
                    width: double.infinity,
                    height: 164,
                    child: CustomPaint(
                      painter: _UsageStackedBarPainter(
                        slots: data.slots,
                        maxSlotBytes: data.maxSlotBytes,
                        selectedIndex: _selectedSlotIndex,
                        xAxisTicks: _xAxisTicks(l10n, data),
                        downloadColor: scheme.primary,
                        uploadColor: colors.series2,
                        emptyStubColor: colors.track,
                        labelColor: scheme.onSurfaceVariant,
                        selectedLabelColor: scheme.primary,
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 14),
              Row(
                spacing: 10,
                children: [
                  Expanded(
                    child: _UsageDirectionTile(
                      dotColor: scheme.primary,
                      label: l10n.download,
                      value: TrafficFormatter.formatBytes(
                        shownDownload,
                        unitSystem: unitSystem,
                        displayMode: displayMode,
                      ),
                      colors: colors,
                    ),
                  ),
                  Expanded(
                    child: _UsageDirectionTile(
                      dotColor: colors.series2,
                      label: l10n.upload,
                      value: TrafficFormatter.formatBytes(
                        shownUpload,
                        unitSystem: unitSystem,
                        displayMode: displayMode,
                      ),
                      colors: colors,
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
      if (activeScopeId == null && state.subscriptions.length > 1)
        Padding(
          padding: EdgeInsets.symmetric(horizontal: horizontalMargin),
          child: DashboardCard(
            semanticLabel: l10n.trafficStatsUsageBySource,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                DashboardCardHeader(
                  glyph: AppGlyphs.dataUsage,
                  title: l10n.trafficStatsUsageBySource,
                ),
                const SizedBox(height: 10),
                if (data.sourceBreakdowns.isEmpty)
                  Text(
                    l10n.trafficStatsUsageNoData,
                    style: DashboardText.label(context),
                  )
                else
                  for (var i = 0; i < data.sourceBreakdowns.length; i++) ...[
                    if (i > 0) const SizedBox(height: 8),
                    _UsageSourceRow(
                      item: data.sourceBreakdowns[i],
                      portfolioTotal: data.totalBytes,
                      unitSystem: unitSystem,
                      displayMode: displayMode,
                      showCostInfo: state.settings.showCostInfo,
                      onTap: () => setState(() {
                        _scopeSubId = data.sourceBreakdowns[i].subscriptionId;
                        _selectedSlotIndex = null;
                      }),
                    ),
                  ],
              ],
            ),
          ),
        ),
    ];

    return Scaffold(
      backgroundColor: colors.page,
      isLoading: state.isLoading,
      title: l10n.trafficStatsUsageTitle,
      iconActions: [
        if (state.subscriptions.isNotEmpty) ...[
          IconButtonData(
            glyph: AppGlyphs.sync,
            tooltip: activeScopeId == null
                ? l10n.trafficStatsSyncAll
                : l10n.trafficStatsSyncNow,
            isLoading: state.isSyncing,
            onPressed: state.isSyncing
                ? null
                : () => unawaited(_syncScope(activeScopeId)),
          ),
          IconButtonData(
            glyph: AppGlyphs.dragHandle,
            tooltip: l10n.trafficStatsUsageSelectScope,
            onPressed: () => unawaited(_pickScope(state)),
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
        child: PrismListView(
          padding: EdgeInsets.only(
            top: context.contentTopPadding,
            bottom: 24 + context.bottomInset,
          ),
          gap: spacing,
          itemCount: sections.length,
          itemBuilder: (_, index) => sections[index],
        ),
      ),
    );
  }
}

class _UsageDonutPainter extends CustomPainter {
  const _UsageDonutPainter({
    required this.fraction,
    required this.hasData,
    required this.primaryColor,
    required this.secondaryColor,
    required this.trackColor,
  });

  final double fraction;
  final bool hasData;
  final Color primaryColor;
  final Color secondaryColor;
  final Color trackColor;

  @override
  void paint(Canvas canvas, Size size) {
    const strokeWidth = 8.0;
    final center = Offset(size.width / 2, size.height / 2);
    final radius = (math.min(size.width, size.height) - strokeWidth) / 2;

    canvas.drawCircle(
      center,
      radius,
      Paint()
        ..color = hasData ? secondaryColor : trackColor
        ..strokeWidth = strokeWidth
        ..style = PaintingStyle.stroke,
    );

    if (hasData && fraction > 0) {
      final sweep = 2 * math.pi * fraction.clamp(0.0, 1.0);
      canvas.drawArc(
        Rect.fromCircle(center: center, radius: radius),
        -math.pi / 2,
        sweep,
        false,
        Paint()
          ..color = primaryColor
          ..strokeWidth = strokeWidth
          ..strokeCap = StrokeCap.round
          ..style = PaintingStyle.stroke,
      );
    }
  }

  @override
  bool shouldRepaint(_UsageDonutPainter oldDelegate) =>
      oldDelegate.fraction != fraction ||
      oldDelegate.hasData != hasData ||
      oldDelegate.primaryColor != primaryColor;
}

class _UsageStackedBarPainter extends CustomPainter {
  const _UsageStackedBarPainter({
    required this.slots,
    required this.maxSlotBytes,
    required this.selectedIndex,
    required this.xAxisTicks,
    required this.downloadColor,
    required this.uploadColor,
    required this.emptyStubColor,
    required this.labelColor,
    required this.selectedLabelColor,
  });

  final List<TrafficUsageSlot> slots;
  final int maxSlotBytes;
  final int? selectedIndex;
  final List<({int index, String label})> xAxisTicks;
  final Color downloadColor;
  final Color uploadColor;
  final Color emptyStubColor;
  final Color labelColor;
  final Color selectedLabelColor;

  Path _capsulePath(Rect rect) {
    final r = math.min(
      math.min(rect.width, rect.height) / 2,
      rect.width * 0.48,
    );
    return Path()
      ..moveTo(rect.left + r, rect.top)
      ..lineTo(rect.right - r, rect.top)
      ..arcToPoint(Offset(rect.right, rect.top + r), radius: Radius.circular(r))
      ..lineTo(rect.right, rect.bottom - r)
      ..arcToPoint(
        Offset(rect.right - r, rect.bottom),
        radius: Radius.circular(r),
      )
      ..lineTo(rect.left + r, rect.bottom)
      ..arcToPoint(
        Offset(rect.left, rect.bottom - r),
        radius: Radius.circular(r),
      )
      ..lineTo(rect.left, rect.top + r)
      ..arcToPoint(Offset(rect.left + r, rect.top), radius: Radius.circular(r))
      ..close();
  }

  @override
  void paint(Canvas canvas, Size size) {
    if (slots.isEmpty) {
      return;
    }
    const bottomAxisHeight = 22.0;
    final plotBottom = math.max(24.0, size.height - bottomAxisHeight);
    final plotHeight = plotBottom - 4.0;
    final slotWidth = size.width / slots.length;
    final barWidth = math.min(
      26.0,
      math.max(4.5, slotWidth * (slots.length <= 10 ? 0.42 : 0.6)),
    );

    for (var i = 0; i < slots.length; i++) {
      final slot = slots[i];
      final centerX = (i + 0.5) * slotWidth;
      final isDimmed = selectedIndex != null && selectedIndex != i;
      final alpha = isDimmed ? 0.28 : 1.0;

      if (slot.totalBytes <= 0 || maxSlotBytes <= 0) {
        final stubRect = Rect.fromLTRB(
          centerX - barWidth / 2,
          plotBottom - 3.0,
          centerX + barWidth / 2,
          plotBottom,
        );
        canvas.drawPath(
          _capsulePath(stubRect),
          Paint()..color = emptyStubColor.withValues(alpha: 0.7),
        );
        continue;
      }

      final barHeight = math.max(
        4.0,
        (slot.totalBytes / maxSlotBytes).clamp(0.0, 1.0) * plotHeight,
      );
      final barRect = Rect.fromLTRB(
        centerX - barWidth / 2,
        plotBottom - barHeight,
        centerX + barWidth / 2,
        plotBottom,
      );
      final downShare = (slot.downloadBytes / slot.totalBytes).clamp(0.0, 1.0);
      final downHeight = barHeight * downShare;

      canvas.save();
      canvas.clipPath(_capsulePath(barRect));
      canvas.drawRect(
        barRect,
        Paint()..color = uploadColor.withValues(alpha: alpha),
      );
      if (downHeight > 0) {
        canvas.drawRect(
          Rect.fromLTRB(
            barRect.left,
            plotBottom - downHeight,
            barRect.right,
            plotBottom,
          ),
          Paint()..color = downloadColor.withValues(alpha: alpha),
        );
      }
      canvas.restore();
    }

    final maxTickWidth = math.max(28.0, slotWidth * 1.4);
    for (final tick in xAxisTicks) {
      if (tick.index < 0 || tick.index >= slots.length) {
        continue;
      }
      final centerX = (tick.index + 0.5) * slotWidth;
      final isSelected = selectedIndex == tick.index;
      final painter = TextPainter(
        text: TextSpan(
          text: tick.label,
          style: TextStyle(
            color: isSelected ? selectedLabelColor : labelColor,
            fontSize: 11.0,
            fontWeight: isSelected ? FontWeight.w600 : FontWeight.w400,
          ),
        ),
        textDirection: TextDirection.ltr,
        maxLines: 1,
        ellipsis: '…',
      )..layout(maxWidth: maxTickWidth);
      final dx = (centerX - painter.width / 2)
          .clamp(0.0, math.max(0.0, size.width - painter.width))
          .toDouble();
      painter.paint(canvas, Offset(dx, plotBottom + 6.0));
    }
  }

  @override
  bool shouldRepaint(_UsageStackedBarPainter oldDelegate) =>
      oldDelegate.selectedIndex != selectedIndex ||
      oldDelegate.maxSlotBytes != maxSlotBytes ||
      oldDelegate.downloadColor != downloadColor ||
      !listEquals(oldDelegate.slots, slots);
}

class _UsageDirectionTile extends StatelessWidget {
  const _UsageDirectionTile({
    required this.dotColor,
    required this.label,
    required this.value,
    required this.colors,
  });

  final Color dotColor;
  final String label;
  final String value;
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
              DecoratedBox(
                decoration: ShapeDecoration(
                  color: dotColor,
                  shape: AppShape.circle,
                ),
                child: const SizedBox.square(dimension: 8),
              ),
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

class _UsageSourceRow extends StatelessWidget {
  const _UsageSourceRow({
    required this.item,
    required this.portfolioTotal,
    required this.unitSystem,
    required this.displayMode,
    required this.showCostInfo,
    required this.onTap,
  });

  final TrafficUsageSourceBreakdown item;
  final int portfolioTotal;
  final TrafficUnitSystem unitSystem;
  final TrafficDisplayMode displayMode;
  final bool showCostInfo;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = DashboardColors.of(context);
    final scheme = context.colorScheme;
    final ratio = portfolioTotal > 0
        ? (item.totalBytes / portfolioTotal).clamp(0.0, 1.0)
        : 0.0;
    final pct = portfolioTotal > 0 ? (ratio * 100).round() : 0;
    final hasCost =
        showCostInfo && item.costAmount != null && item.costCurrency != null;

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        decoration: ShapeDecoration(
          color: colors.tone,
          shape: AppShape.all(AppCorner.md),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              spacing: 8,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  flex: 3,
                  child: Text(
                    item.subscriptionName,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: AppTextStyle.footnote.of(context, emphasized: true),
                  ),
                ),
                Text(
                  '$pct%',
                  style: DashboardText.label(
                    context,
                    color: scheme.primary,
                  ).toTabular,
                ),
                Flexible(
                  flex: 2,
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: AlignmentDirectional.centerEnd,
                    child: Text(
                      TrafficFormatter.formatBytes(
                        item.totalBytes,
                        unitSystem: unitSystem,
                        displayMode: displayMode,
                      ),
                      maxLines: 1,
                      style: DashboardText.figure(
                        context,
                        AppTextStyle.footnote,
                      ),
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 4),
            Row(
              spacing: 8,
              children: [
                Expanded(
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: AlignmentDirectional.centerStart,
                    child: Text(
                      '↓ ${TrafficFormatter.formatBytes(item.downloadBytes, unitSystem: unitSystem, displayMode: displayMode)} · '
                      '↑ ${TrafficFormatter.formatBytes(item.uploadBytes, unitSystem: unitSystem, displayMode: displayMode)}',
                      maxLines: 1,
                      style: DashboardText.label(context).toTabular,
                    ),
                  ),
                ),
                if (hasCost)
                  Flexible(
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      alignment: AlignmentDirectional.centerEnd,
                      child: Text(
                        TrafficFormatter.formatCurrency(
                          item.costAmount!,
                          item.costCurrency!,
                        ),
                        maxLines: 1,
                        style: AppTextStyle.caption1
                            .of(context, emphasized: true)
                            .toTabular
                            .copyWith(color: scheme.primary),
                      ),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 6),
            Container(
              height: 4,
              width: double.infinity,
              decoration: ShapeDecoration(
                color: colors.track.withValues(alpha: 0.45),
                shape: AppShape.all(AppCorner.full),
              ),
              child: Align(
                alignment: AlignmentDirectional.centerStart,
                child: FractionallySizedBox(
                  widthFactor: ratio > 0 ? math.max(0.04, ratio) : 0.0,
                  child: Container(
                    decoration: ShapeDecoration(
                      color: scheme.primary,
                      shape: AppShape.all(AppCorner.full),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ScopePickResult {
  const _ScopePickResult(this.subscriptionId);

  final String? subscriptionId;
}

class _UsageScopeSheet extends StatefulWidget {
  const _UsageScopeSheet({
    required this.subscriptions,
    required this.selectedId,
  });

  final List<TrackedSubscription> subscriptions;
  final String? selectedId;

  @override
  State<_UsageScopeSheet> createState() => _UsageScopeSheetState();
}

class _UsageScopeSheetState extends State<_UsageScopeSheet> {
  late final ScrollController _scrollController;

  @override
  void initState() {
    super.initState();
    _scrollController = sheetScrollController(context);
  }

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.appLocalizations;
    final totalItems = widget.subscriptions.length + 1;

    return BaseScaffold(
      title: l10n.trafficStatsUsageSelectScope,
      body: Builder(
        builder: (context) => PrismListView(
          controller: _scrollController,
          itemCount: totalItems,
          padding: context.listInsets.page(
            top: context.contentTopPadding,
            bottom: 20 + context.bottomInset,
          ),
          itemBuilder: (context, index) {
            final isAll = index == 0;
            final sub = isAll ? null : widget.subscriptions[index - 1];
            final selected = isAll
                ? widget.selectedId == null
                : sub!.id == widget.selectedId;
            return ItemPositionProvider(
              position: ItemPosition.get(index, totalItems),
              child: DecorationListItem(
                leading: GlyphIcon(
                  isAll ? AppGlyphs.dashboard : AppGlyphs.dataUsage,
                  color: selected
                      ? context.colorScheme.primary
                      : context.colorScheme.onSurfaceVariant,
                ),
                title: Text(
                  isAll ? l10n.trafficStatsUsageAllSources : sub!.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                trailing: selected
                    ? GlyphIcon(
                        AppGlyphs.check,
                        color: context.colorScheme.primary,
                      )
                    : null,
                onPressed: () =>
                    Navigator.of(context).pop(_ScopePickResult(sub?.id)),
              ),
            );
          },
        ),
      ),
    );
  }
}
