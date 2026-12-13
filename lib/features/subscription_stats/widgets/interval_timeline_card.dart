import 'dart:math' as math;

import 'package:fl_clash/common/common.dart';
import 'package:fl_clash/ui/icons/icons.dart';
import 'package:fl_clash/views/dashboard/style.dart';
import 'package:fl_clash/views/dashboard/widgets/card.dart';
import 'package:fl_clash/widgets/widgets.dart';
import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/widgets.dart';

import '../models/stats_time_config.dart';
import '../models/traffic_report.dart';
import '../views/snapshot_history_view.dart';

class IntervalUsageTimelineCard extends StatefulWidget {
  const IntervalUsageTimelineCard({
    super.key,
    required this.report,
    required this.unitSystem,
    this.displayMode = TrafficDisplayMode.auto,
  });

  static const int maxTimelineIntervals = 48;

  final TrafficReport report;
  final TrafficUnitSystem unitSystem;
  final TrafficDisplayMode displayMode;

  @override
  State<IntervalUsageTimelineCard> createState() =>
      _IntervalUsageTimelineCardState();
}

class _IntervalUsageTimelineCardState extends State<IntervalUsageTimelineCard> {
  static const double _slotWidth = 78.0;
  static const double _padX = 18.0;
  static const int _recentRowsLimit = 8;

  late final ScrollController _chartScrollController;
  int? _selectedTimestampMs;

  @override
  void initState() {
    super.initState();
    _chartScrollController = ScrollController();
  }

  @override
  void dispose() {
    _chartScrollController.dispose();
    super.dispose();
  }

  List<SnapshotDelta> _selectDeltas() {
    final usable = widget.report.deltas
        .where((d) => d.totalDeltaBytes != null && d.durationMs > 0)
        .toList(growable: false);
    if (usable.length <= IntervalUsageTimelineCard.maxTimelineIntervals) {
      return usable;
    }
    return usable.sublist(
      usable.length - IntervalUsageTimelineCard.maxTimelineIntervals,
    );
  }

  String _formatClock(int utcMs) {
    final tc = widget.report.timeConfig;
    final dt = DateTime.fromMillisecondsSinceEpoch(
      utcMs + tc.tzOffsetMinutes * StatsTimeConfig.msPerMinute,
      isUtc: true,
    );
    final hh = dt.hour.toString().padLeft(2, '0');
    final mm = dt.minute.toString().padLeft(2, '0');
    return '$hh:$mm';
  }

  String _formatShortDate(int utcMs) {
    final tc = widget.report.timeConfig;
    final dt = DateTime.fromMillisecondsSinceEpoch(
      utcMs + tc.tzOffsetMinutes * StatsTimeConfig.msPerMinute,
      isUtc: true,
    );
    final mm = dt.month.toString().padLeft(2, '0');
    final dd = dt.day.toString().padLeft(2, '0');
    return '$mm/$dd';
  }

  String _windowLabel(SnapshotDelta delta, {bool includeDateIfPast = true}) {
    final base =
        '${_formatClock(delta.previousSnapshot.recordedAtMs)} → '
        '${_formatClock(delta.currentSnapshot.recordedAtMs)}';
    if (!includeDateIfPast ||
        delta.currentSnapshot.statDayKey == widget.report.todayDayKey) {
      return base;
    }
    return '${_formatShortDate(delta.currentSnapshot.recordedAtMs)} · $base';
  }

  void _selectIndex(
    int idx,
    List<SnapshotDelta> chronological,
    double viewportWidth,
  ) {
    if (idx < 0 || idx >= chronological.length) {
      return;
    }
    setState(() {
      _selectedTimestampMs = chronological[idx].currentSnapshot.recordedAtMs;
    });
    if (!_chartScrollController.hasClients) {
      return;
    }
    final canvasWidth = math.max(
      viewportWidth,
      chronological.length * _slotWidth + _padX * 2,
    );
    final centerFromLeft = _padX + idx * _slotWidth + _slotWidth / 2;
    final targetFromRight = (canvasWidth - centerFromLeft) - viewportWidth / 2;
    final clamped = targetFromRight.clamp(
      0.0,
      _chartScrollController.position.maxScrollExtent,
    );
    _chartScrollController.animateTo(
      clamped,
      duration: const Duration(milliseconds: 220),
      curve: Curves.easeOutCubic,
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.appLocalizations;
    final colors = DashboardColors.of(context);
    final scheme = context.colorScheme;
    final chronological = _selectDeltas();

    SnapshotDelta? selected;
    if (chronological.isNotEmpty) {
      selected = chronological.last;
      if (_selectedTimestampMs != null) {
        for (final item in chronological) {
          if (item.currentSnapshot.recordedAtMs == _selectedTimestampMs) {
            selected = item;
            break;
          }
        }
      }
    }

    final recentList = chronological.reversed
        .take(_recentRowsLimit)
        .toList(growable: false);
    final displayedRows =
        (selected != null &&
            !recentList.any(
              (d) =>
                  d.currentSnapshot.recordedAtMs ==
                  selected!.currentSnapshot.recordedAtMs,
            ))
        ? <SnapshotDelta>[selected, ...recentList]
        : recentList;

    var maxBytes = 0;
    for (final d in chronological) {
      final val = d.totalDeltaBytes ?? 0;
      if (val > maxBytes) {
        maxBytes = val;
      }
    }

    final selectedBytes = selected?.totalDeltaBytes ?? 0;
    final selectedIndex = selected == null
        ? -1
        : chronological.indexOf(selected);
    final selectedRatePerHour =
        (selected != null && selected.durationMs > 0 && selectedBytes > 0)
        ? selectedBytes / (selected.durationMs / StatsTimeConfig.msPerHour)
        : 0.0;

    final startClocks = <String>[
      for (final d in chronological)
        _formatClock(d.previousSnapshot.recordedAtMs),
    ];
    final endClocks = <String>[
      for (final d in chronological)
        _formatClock(d.currentSnapshot.recordedAtMs),
    ];
    final dayBadges = <String?>[
      for (var i = 0; i < chronological.length; i++)
        (i == 0 ||
                chronological[i].currentSnapshot.statDayKey !=
                    chronological[i - 1].currentSnapshot.statDayKey)
            ? _formatShortDate(chronological[i].currentSnapshot.recordedAtMs)
            : null,
    ];
    final valueLabels = <String>[
      for (final d in chronological)
        TrafficFormatter.formatBytes(
          d.totalDeltaBytes ?? 0,
          unitSystem: widget.unitSystem,
          displayMode: widget.displayMode,
          decimals: 1,
        ),
    ];

    return DashboardCard(
      semanticLabel: l10n.trafficStatsIntervalChartTitle,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          DashboardCardHeader(
            glyph: AppGlyphs.clock,
            title: l10n.trafficStatsIntervalChartTitle,
            trailing: [
              if (selected != null)
                TonalChip(
                  label: TrafficFormatter.formatSignedBytes(
                    selectedBytes,
                    unitSystem: widget.unitSystem,
                    displayMode: widget.displayMode,
                  ),
                  color: selected.hasAnyReset
                      ? colors.warnContainer
                      : scheme.primaryContainer,
                  foregroundColor: selected.hasAnyReset
                      ? colors.onWarnContainer
                      : scheme.onPrimaryContainer,
                ),
            ],
          ),
          const SizedBox(height: 12),
          if (chronological.isEmpty || selected == null)
            Text(
              l10n.trafficStatsIntervalEmpty,
              style: DashboardText.label(context),
            )
          else ...[
            Builder(
              builder: (context) {
                final selectedDelta = selected!;
                return Column(
                  children: [
                    LayoutBuilder(
                      builder: (context, constraints) {
                        final viewportWidth = math.max(
                          120.0,
                          constraints.maxWidth - 24.0,
                        );
                        final canvasWidth = math.max(
                          viewportWidth,
                          chronological.length * _slotWidth + _padX * 2,
                        );
                        final canSwipe = canvasWidth > viewportWidth + 1.0;

                        return Container(
                          padding: const EdgeInsets.fromLTRB(12, 12, 12, 10),
                          decoration: ShapeDecoration(
                            color: colors.tone,
                            shape: AppShape.all(AppCorner.lg),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              SingleChildScrollView(
                                controller: _chartScrollController,
                                scrollDirection: Axis.horizontal,
                                reverse: true,
                                child: GestureDetector(
                                  behavior: HitTestBehavior.opaque,
                                  onTapUp: (details) {
                                    final idx =
                                        ((details.localPosition.dx - _padX) /
                                                _slotWidth)
                                            .floor()
                                            .clamp(0, chronological.length - 1);
                                    _selectIndex(
                                      idx,
                                      chronological,
                                      viewportWidth,
                                    );
                                  },
                                  child: SizedBox(
                                    width: canvasWidth,
                                    height: 136,
                                    child: CustomPaint(
                                      painter: _IntervalSpanPainter(
                                        values: [
                                          for (final d in chronological)
                                            (d.totalDeltaBytes ?? 0).toDouble(),
                                        ],
                                        valueLabels: valueLabels,
                                        startClocks: startClocks,
                                        endClocks: endClocks,
                                        dayBadges: dayBadges,
                                        resetFlags: [
                                          for (final d in chronological)
                                            d.hasAnyReset,
                                        ],
                                        selectedIndex: selectedIndex,
                                        slotWidth: _slotWidth,
                                        padX: _padX,
                                        lineColor: scheme.primary,
                                        warnColor: colors.warn,
                                        labelColor: scheme.onSurfaceVariant,
                                        selectedLabelColor: scheme.onSurface,
                                        gridColor: scheme.onSurface.withValues(
                                          alpha: 0.08,
                                        ),
                                        dotHoleColor: colors.tone,
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                              const SizedBox(height: 8),
                              Row(
                                spacing: 8,
                                children: [
                                  Expanded(
                                    child: FittedBox(
                                      fit: BoxFit.scaleDown,
                                      alignment:
                                          AlignmentDirectional.centerStart,
                                      child: Text(
                                        '${_windowLabel(selectedDelta)} · '
                                        '${formatElapsedLabel(l10n, selectedDelta.durationMs)}',
                                        maxLines: 1,
                                        style: AppTextStyle.footnote
                                            .of(context, emphasized: true)
                                            .toTabular,
                                      ),
                                    ),
                                  ),
                                  Text(
                                    TrafficFormatter.formatGbPerHour(
                                      selectedRatePerHour,
                                      unitSystem: widget.unitSystem,
                                    ),
                                    maxLines: 1,
                                    style: DashboardText.label(
                                      context,
                                      color: scheme.primary,
                                    ).toTabular,
                                  ),
                                ],
                              ),
                              if (canSwipe) ...[
                                const SizedBox(height: 4),
                                Row(
                                  mainAxisAlignment:
                                      MainAxisAlignment.spaceBetween,
                                  children: [
                                    Text(
                                      l10n.trafficStatsSwipeTimelineHint,
                                      style: DashboardText.label(context),
                                    ),
                                    Text(
                                      '${chronological.length}',
                                      style: DashboardText.label(
                                        context,
                                      ).toTabular,
                                    ),
                                  ],
                                ),
                              ],
                            ],
                          ),
                        );
                      },
                    ),
                    const SizedBox(height: 10),
                    LayoutBuilder(
                      builder: (context, constraints) => Column(
                        children: [
                          for (var i = 0; i < displayedRows.length; i++) ...[
                            if (i > 0) const SizedBox(height: 6),
                            _TimelineIntervalRow(
                              windowText: _windowLabel(displayedRows[i]),
                              durationText: formatElapsedLabel(
                                l10n,
                                displayedRows[i].durationMs,
                              ),
                              rateText: TrafficFormatter.formatGbPerHour(
                                displayedRows[i].durationMs > 0
                                    ? (displayedRows[i].totalDeltaBytes ?? 0) /
                                          (displayedRows[i].durationMs /
                                              StatsTimeConfig.msPerHour)
                                    : 0.0,
                                unitSystem: widget.unitSystem,
                              ),
                              deltaText: TrafficFormatter.formatSignedBytes(
                                displayedRows[i].totalDeltaBytes ?? 0,
                                unitSystem: widget.unitSystem,
                                displayMode: widget.displayMode,
                              ),
                              ratio: maxBytes > 0
                                  ? ((displayedRows[i].totalDeltaBytes ?? 0) /
                                            maxBytes)
                                        .clamp(0.0, 1.0)
                                  : 0.0,
                              selected:
                                  displayedRows[i]
                                      .currentSnapshot
                                      .recordedAtMs ==
                                  selectedDelta.currentSnapshot.recordedAtMs,
                              hasReset: displayedRows[i].hasAnyReset,
                              onTap: () {
                                final idx = chronological.indexWhere(
                                  (d) =>
                                      d.currentSnapshot.recordedAtMs ==
                                      displayedRows[i]
                                          .currentSnapshot
                                          .recordedAtMs,
                                );
                                _selectIndex(
                                  idx,
                                  chronological,
                                  math.max(120.0, constraints.maxWidth - 24.0),
                                );
                              },
                            ),
                          ],
                        ],
                      ),
                    ),
                  ],
                );
              },
            ),
          ],
        ],
      ),
    );
  }
}

class _IntervalSpanPainter extends CustomPainter {
  const _IntervalSpanPainter({
    required this.values,
    required this.valueLabels,
    required this.startClocks,
    required this.endClocks,
    required this.dayBadges,
    required this.resetFlags,
    required this.selectedIndex,
    required this.slotWidth,
    required this.padX,
    required this.lineColor,
    required this.warnColor,
    required this.labelColor,
    required this.selectedLabelColor,
    required this.gridColor,
    required this.dotHoleColor,
  });

  final List<double> values;
  final List<String> valueLabels;
  final List<String> startClocks;
  final List<String> endClocks;
  final List<String?> dayBadges;
  final List<bool> resetFlags;
  final int selectedIndex;
  final double slotWidth;
  final double padX;
  final Color lineColor;
  final Color warnColor;
  final Color labelColor;
  final Color selectedLabelColor;
  final Color gridColor;
  final Color dotHoleColor;

  @override
  void paint(Canvas canvas, Size size) {
    if (values.isEmpty) {
      return;
    }
    const topPad = 24.0;
    const bottomAxisHeight = 32.0;
    final plotBottom = math.max(topPad + 16.0, size.height - bottomAxisHeight);
    final plotHeight = plotBottom - topPad;
    final totalW = values.length * slotWidth;

    final gridPaint = Paint()
      ..color = gridColor
      ..strokeWidth = 1;
    for (final factor in const <double>[0.0, 0.5, 1.0]) {
      final y = topPad + plotHeight * factor;
      canvas.drawLine(Offset(padX, y), Offset(padX + totalW, y), gridPaint);
    }

    var maxVal = 0.0;
    for (final v in values) {
      if (v > maxVal) maxVal = v;
    }

    final trendPoints = <Offset>[];
    for (var i = 0; i < values.length; i++) {
      final xStart = padX + i * slotWidth;
      final xEnd = xStart + slotWidth;
      final norm = maxVal > 0 ? (values[i] / maxVal).clamp(0.0, 1.0) : 0.0;
      final y = plotBottom - plotHeight * norm;
      final isSelected = i == selectedIndex;
      final isReset = i < resetFlags.length && resetFlags[i];
      final accent = isReset ? warnColor : lineColor;

      final spanLeft = xStart + 5.0;
      final spanRight = xEnd - 5.0;
      if (plotBottom > y) {
        canvas.drawRect(
          Rect.fromLTRB(spanLeft, y, spanRight, plotBottom),
          Paint()..color = accent.withValues(alpha: isSelected ? 0.28 : 0.11),
        );
      }

      canvas.drawLine(
        Offset(spanLeft, y),
        Offset(spanRight, y),
        Paint()
          ..color = accent
          ..strokeWidth = isSelected ? 3.0 : 1.8
          ..strokeCap = StrokeCap.round,
      );

      final dotRadius = isSelected ? 3.2 : 2.0;
      canvas.drawCircle(
        Offset(spanLeft, y),
        dotRadius,
        Paint()..color = accent,
      );
      canvas.drawCircle(
        Offset(spanRight, y),
        dotRadius,
        Paint()..color = accent,
      );
      if (isSelected) {
        canvas.drawCircle(
          Offset(spanLeft, y),
          1.4,
          Paint()..color = dotHoleColor,
        );
        canvas.drawCircle(
          Offset(spanRight, y),
          1.4,
          Paint()..color = dotHoleColor,
        );
      }

      trendPoints.add(Offset((spanLeft + spanRight) / 2, y));

      _paintText(
        canvas,
        text: valueLabels[i],
        color: isSelected ? accent : labelColor,
        fontSize: isSelected ? 10.5 : 9.5,
        bold: isSelected,
        anchor: Offset((xStart + xEnd) / 2, math.max(1.0, y - 15.0)),
        centerHorizontally: true,
        maxWidth: slotWidth - 4.0,
      );

      canvas.drawLine(
        Offset(xStart, plotBottom),
        Offset(xStart, plotBottom + 4.0),
        gridPaint,
      );
      _paintText(
        canvas,
        text: startClocks[i],
        color: isSelected ? selectedLabelColor : labelColor,
        fontSize: 9.5,
        bold: isSelected,
        anchor: Offset(xStart, plotBottom + 5.0),
        centerHorizontally: true,
        maxWidth: slotWidth * 0.72,
      );

      final badge = i < dayBadges.length ? dayBadges[i] : null;
      if (badge != null) {
        _paintText(
          canvas,
          text: badge,
          color: labelColor.withValues(alpha: 0.78),
          fontSize: 8.5,
          bold: false,
          anchor: Offset(xStart, plotBottom + 18.0),
          centerHorizontally: true,
          maxWidth: slotWidth * 0.72,
        );
      }
    }

    if (trendPoints.length >= 2) {
      final path = Path()..moveTo(trendPoints.first.dx, trendPoints.first.dy);
      for (var i = 1; i < trendPoints.length; i++) {
        path.lineTo(trendPoints[i].dx, trendPoints[i].dy);
      }
      canvas.drawPath(
        path,
        Paint()
          ..color = lineColor.withValues(alpha: 0.45)
          ..strokeWidth = 1.4
          ..style = PaintingStyle.stroke,
      );
    }

    final finalX = padX + values.length * slotWidth;
    canvas.drawLine(
      Offset(finalX, plotBottom),
      Offset(finalX, plotBottom + 4.0),
      gridPaint,
    );
    _paintText(
      canvas,
      text: endClocks.last,
      color: selectedIndex == values.length - 1
          ? selectedLabelColor
          : labelColor,
      fontSize: 9.5,
      bold: selectedIndex == values.length - 1,
      anchor: Offset(finalX, plotBottom + 5.0),
      centerHorizontally: true,
      maxWidth: slotWidth * 0.72,
    );
  }

  void _paintText(
    Canvas canvas, {
    required String text,
    required Color color,
    required double fontSize,
    required bool bold,
    required Offset anchor,
    required bool centerHorizontally,
    required double maxWidth,
  }) {
    final painter = TextPainter(
      text: TextSpan(
        text: text,
        style: TextStyle(
          color: color,
          fontSize: fontSize,
          fontWeight: bold ? FontWeight.w600 : FontWeight.w400,
        ),
      ),
      textDirection: TextDirection.ltr,
      maxLines: 1,
      ellipsis: '…',
    )..layout(maxWidth: maxWidth);
    final dx = centerHorizontally ? anchor.dx - painter.width / 2 : anchor.dx;
    painter.paint(canvas, Offset(dx, anchor.dy));
  }

  @override
  bool shouldRepaint(_IntervalSpanPainter oldDelegate) =>
      oldDelegate.selectedIndex != selectedIndex ||
      oldDelegate.lineColor != lineColor ||
      !listEquals(oldDelegate.values, values) ||
      !listEquals(oldDelegate.valueLabels, valueLabels);
}

class _TimelineIntervalRow extends StatelessWidget {
  const _TimelineIntervalRow({
    required this.windowText,
    required this.durationText,
    required this.rateText,
    required this.deltaText,
    required this.ratio,
    required this.selected,
    required this.hasReset,
    required this.onTap,
  });

  final String windowText;
  final String durationText;
  final String rateText;
  final String deltaText;
  final double ratio;
  final bool selected;
  final bool hasReset;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = DashboardColors.of(context);
    final scheme = context.colorScheme;

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        decoration: ShapeDecoration(
          color: selected
              ? scheme.primaryContainer.withValues(alpha: 0.35)
              : colors.tone,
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
                      windowText,
                      maxLines: 1,
                      style: AppTextStyle.footnote
                          .of(context, emphasized: selected)
                          .toTabular,
                    ),
                  ),
                ),
                Text(
                  deltaText,
                  maxLines: 1,
                  style: DashboardText.figure(
                    context,
                    AppTextStyle.footnote,
                    color: hasReset
                        ? colors.warn
                        : selected
                        ? scheme.primary
                        : null,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 3),
            Row(
              spacing: 8,
              children: [
                Expanded(
                  child: Text(
                    durationText,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: DashboardText.label(context).toTabular,
                  ),
                ),
                Text(
                  rateText,
                  maxLines: 1,
                  style: DashboardText.label(
                    context,
                    color: selected ? scheme.primary : null,
                  ).toTabular,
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
                      color: hasReset ? colors.warn : scheme.primary,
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
