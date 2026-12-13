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

  static const int maxTimelineIntervals = 96;

  final TrafficReport report;
  final TrafficUnitSystem unitSystem;
  final TrafficDisplayMode displayMode;

  @override
  State<IntervalUsageTimelineCard> createState() =>
      _IntervalUsageTimelineCardState();
}

class _IntervalUsageTimelineCardState extends State<IntervalUsageTimelineCard> {
  static const double _padX = 28.0;
  static const double _minGap = 48.0;
  static const double _maxGap = 108.0;
  static const double _hourWidth = 68.0;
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
    final tc = widget.report.timeConfig;
    final todayKey = widget.report.todayDayKey;
    final todayStartMs = tc.dayStartUtcMs(todayKey);
    const graceMs = 15 * StatsTimeConfig.msPerMinute;

    final todayDeltas = widget.report.deltas
        .where((d) {
          if (d.totalDeltaBytes == null || d.durationMs <= 0) {
            return false;
          }
          if (tc.dayKeyFor(d.currentSnapshot.recordedAtMs) != todayKey) {
            return false;
          }
          final prevDayKey = tc.dayKeyFor(d.previousSnapshot.recordedAtMs);
          if (prevDayKey != todayKey) {
            final afterMidnightMs =
                d.currentSnapshot.recordedAtMs - todayStartMs;
            final beforeMidnightMs =
                todayStartMs - d.previousSnapshot.recordedAtMs;
            final yesterdayShare = d.durationMs > 0
                ? beforeMidnightMs / d.durationMs
                : 0.0;
            if (afterMidnightMs <= graceMs && yesterdayShare >= 0.75) {
              return false;
            }
          }
          return true;
        })
        .toList(growable: false);

    if (todayDeltas.length <= IntervalUsageTimelineCard.maxTimelineIntervals) {
      return todayDeltas;
    }
    return todayDeltas.sublist(
      todayDeltas.length - IntervalUsageTimelineCard.maxTimelineIntervals,
    );
  }

  List<double> _computeXPositions(List<SnapshotDelta> chronological) {
    if (chronological.isEmpty) {
      return const <double>[];
    }
    final positions = <double>[_padX];
    for (var i = 1; i < chronological.length; i++) {
      final dtMs =
          chronological[i].currentSnapshot.recordedAtMs -
          chronological[i - 1].currentSnapshot.recordedAtMs;
      final dtHours = math.max(0.0, dtMs / StatsTimeConfig.msPerHour);
      final gap = (dtHours * _hourWidth).clamp(_minGap, _maxGap);
      positions.add(positions.last + gap);
    }
    return positions;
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

  String _windowLabel(SnapshotDelta delta) {
    return '${_formatClock(delta.previousSnapshot.recordedAtMs)} → '
        '${_formatClock(delta.currentSnapshot.recordedAtMs)}';
  }

  void _selectIndex(
    int idx,
    List<SnapshotDelta> chronological,
    List<double> xPositions,
    double viewportWidth,
  ) {
    if (idx < 0 || idx >= chronological.length) {
      return;
    }
    setState(() {
      _selectedTimestampMs = chronological[idx].currentSnapshot.recordedAtMs;
    });
    if (!_chartScrollController.hasClients || idx >= xPositions.length) {
      return;
    }
    final canvasWidth = math.max(viewportWidth, xPositions.last + _padX);
    final targetFromRight = (canvasWidth - xPositions[idx]) - viewportWidth / 2;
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

    final endClocks = <String>[
      for (final d in chronological)
        _formatClock(d.currentSnapshot.recordedAtMs),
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
    final maxLabel = TrafficFormatter.formatBytes(
      maxBytes,
      unitSystem: widget.unitSystem,
      displayMode: widget.displayMode,
      decimals: 1,
    );
    final xPositions = _computeXPositions(chronological);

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
                          xPositions.last + _padX,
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
                              Row(
                                spacing: 8,
                                children: [
                                  Text(
                                    maxLabel,
                                    style: DashboardText.label(
                                      context,
                                    ).toTabular,
                                  ),
                                  Expanded(
                                    child: Container(
                                      height: 1,
                                      color: scheme.onSurface.withValues(
                                        alpha: 0.08,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 4),
                              SingleChildScrollView(
                                controller: _chartScrollController,
                                scrollDirection: Axis.horizontal,
                                reverse: true,
                                child: GestureDetector(
                                  behavior: HitTestBehavior.opaque,
                                  onTapUp: (details) {
                                    var nearestIdx = 0;
                                    var minDist = double.infinity;
                                    for (
                                      var i = 0;
                                      i < xPositions.length;
                                      i++
                                    ) {
                                      final dist =
                                          (details.localPosition.dx -
                                                  xPositions[i])
                                              .abs();
                                      if (dist < minDist) {
                                        minDist = dist;
                                        nearestIdx = i;
                                      }
                                    }
                                    _selectIndex(
                                      nearestIdx,
                                      chronological,
                                      xPositions,
                                      viewportWidth,
                                    );
                                  },
                                  child: SizedBox(
                                    width: canvasWidth,
                                    height: 136,
                                    child: CustomPaint(
                                      painter: _PencilLineTimelinePainter(
                                        values: [
                                          for (final d in chronological)
                                            (d.totalDeltaBytes ?? 0).toDouble(),
                                        ],
                                        xPositions: xPositions,
                                        valueLabels: valueLabels,
                                        endClocks: endClocks,
                                        resetFlags: [
                                          for (final d in chronological)
                                            d.hasAnyReset,
                                        ],
                                        selectedIndex: selectedIndex,
                                        padX: _padX,
                                        lineColor: scheme.primary,
                                        warnColor: colors.warn,
                                        labelColor: scheme.onSurfaceVariant,
                                        selectedLabelColor: scheme.onSurface,
                                        baselineColor: scheme.onSurface
                                            .withValues(alpha: 0.18),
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
                                  Flexible(
                                    child: FittedBox(
                                      fit: BoxFit.scaleDown,
                                      alignment: AlignmentDirectional.centerEnd,
                                      child: Text(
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
                                    ),
                                  ),
                                ],
                              ),
                              if (canSwipe) ...[
                                const SizedBox(height: 6),
                                Row(
                                  spacing: 8,
                                  children: [
                                    Expanded(
                                      child: Text(
                                        l10n.trafficStatsSwipeTimelineHint,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: DashboardText.label(context),
                                      ),
                                    ),
                                    TonalChip(
                                      label: '${chronological.length}',
                                      color: colors.card,
                                      foregroundColor: scheme.onSurfaceVariant,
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
                                  xPositions,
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

class _PencilLineTimelinePainter extends CustomPainter {
  const _PencilLineTimelinePainter({
    required this.values,
    required this.xPositions,
    required this.valueLabels,
    required this.endClocks,
    required this.resetFlags,
    required this.selectedIndex,
    required this.padX,
    required this.lineColor,
    required this.warnColor,
    required this.labelColor,
    required this.selectedLabelColor,
    required this.baselineColor,
    required this.dotHoleColor,
  });

  final List<double> values;
  final List<double> xPositions;
  final List<String> valueLabels;
  final List<String> endClocks;
  final List<bool> resetFlags;
  final int selectedIndex;
  final double padX;
  final Color lineColor;
  final Color warnColor;
  final Color labelColor;
  final Color selectedLabelColor;
  final Color baselineColor;
  final Color dotHoleColor;

  @override
  void paint(Canvas canvas, Size size) {
    if (values.isEmpty || xPositions.length != values.length) {
      return;
    }
    const topPad = 24.0;
    const bottomAxisHeight = 24.0;
    final plotBottom = math.max(topPad + 16.0, size.height - bottomAxisHeight);
    final plotHeight = plotBottom - topPad;

    final axisPaint = Paint()
      ..color = baselineColor
      ..strokeWidth = 1.2
      ..strokeCap = StrokeCap.round;

    final axisStartX = math.max(4.0, xPositions.first - 14.0);
    final axisEndX = math.max(size.width - 6.0, xPositions.last + 14.0);
    canvas.drawLine(
      Offset(axisStartX, plotBottom),
      Offset(axisEndX, plotBottom),
      axisPaint,
    );

    var maxVal = 0.0;
    for (final v in values) {
      if (v > maxVal) maxVal = v;
    }

    final points = <Offset>[];
    for (var i = 0; i < values.length; i++) {
      final norm = maxVal > 0 ? (values[i] / maxVal).clamp(0.0, 1.0) : 0.0;
      final y = plotBottom - plotHeight * norm;
      points.add(Offset(xPositions[i], y));
    }

    if (points.length >= 2) {
      final areaPath = Path()..moveTo(points.first.dx, plotBottom);
      for (final p in points) {
        areaPath.lineTo(p.dx, p.dy);
      }
      areaPath
        ..lineTo(points.last.dx, plotBottom)
        ..close();
      final fillRect = Rect.fromLTRB(
        points.first.dx,
        topPad,
        points.last.dx,
        plotBottom,
      );
      canvas.drawPath(
        areaPath,
        Paint()
          ..shader = LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: <Color>[
              lineColor.withValues(alpha: 0.10),
              lineColor.withValues(alpha: 0.0),
            ],
          ).createShader(fillRect),
      );

      final linePath = Path()..moveTo(points.first.dx, points.first.dy);
      for (var i = 1; i < points.length; i++) {
        linePath.lineTo(points[i].dx, points[i].dy);
      }
      canvas.drawPath(
        linePath,
        Paint()
          ..color = lineColor
          ..strokeWidth = 2.0
          ..strokeCap = StrokeCap.round
          ..strokeJoin = StrokeJoin.round
          ..style = PaintingStyle.stroke,
      );
    }

    for (var i = 0; i < points.length; i++) {
      final pt = points[i];
      final isSelected = i == selectedIndex;
      final isReset = i < resetFlags.length && resetFlags[i];
      final accent = isReset ? warnColor : lineColor;

      canvas.drawLine(
        Offset(pt.dx, plotBottom - 3.5),
        Offset(pt.dx, plotBottom + 3.5),
        axisPaint,
      );

      if (isSelected) {
        if (plotBottom > pt.dy) {
          canvas.drawLine(
            Offset(pt.dx, pt.dy),
            Offset(pt.dx, plotBottom),
            Paint()
              ..color = accent.withValues(alpha: 0.25)
              ..strokeWidth = 1.0,
          );
        }
        canvas.drawCircle(
          pt,
          8.5,
          Paint()..color = accent.withValues(alpha: 0.18),
        );
        canvas.drawCircle(pt, 4.2, Paint()..color = accent);
        canvas.drawCircle(pt, 1.6, Paint()..color = dotHoleColor);
      } else {
        canvas.drawCircle(pt, 3.4, Paint()..color = accent);
      }

      _paintText(
        canvas,
        text: valueLabels[i],
        color: isSelected ? accent : labelColor,
        fontSize: isSelected ? 10.0 : 9.0,
        bold: isSelected,
        anchor: Offset(pt.dx, math.max(1.0, pt.dy - 16.0)),
        maxWidth: 58.0,
      );

      _paintText(
        canvas,
        text: endClocks[i],
        color: isSelected ? selectedLabelColor : labelColor,
        fontSize: 9.5,
        bold: isSelected,
        anchor: Offset(pt.dx, plotBottom + 6.0),
        maxWidth: 46.0,
      );
    }
  }

  void _paintText(
    Canvas canvas, {
    required String text,
    required Color color,
    required double fontSize,
    required bool bold,
    required Offset anchor,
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
    painter.paint(canvas, Offset(anchor.dx - painter.width / 2, anchor.dy));
  }

  @override
  bool shouldRepaint(_PencilLineTimelinePainter oldDelegate) =>
      oldDelegate.selectedIndex != selectedIndex ||
      oldDelegate.lineColor != lineColor ||
      !listEquals(oldDelegate.xPositions, xPositions) ||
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
                Flexible(
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: AlignmentDirectional.centerEnd,
                    child: Text(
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
