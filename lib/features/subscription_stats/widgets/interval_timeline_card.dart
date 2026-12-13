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
  static const double _slotWidth = 68.0;
  static const double _padX = 16.0;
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
                                    height: 132,
                                    child: CustomPaint(
                                      painter: _CleanIntervalBarPainter(
                                        downloadValues: [
                                          for (final d in chronological)
                                            (d.downloadDeltaBytes ?? 0)
                                                .toDouble(),
                                        ],
                                        uploadValues: [
                                          for (final d in chronological)
                                            (d.uploadDeltaBytes ?? 0)
                                                .toDouble(),
                                        ],
                                        totalValues: [
                                          for (final d in chronological)
                                            (d.totalDeltaBytes ?? 0).toDouble(),
                                        ],
                                        valueLabels: valueLabels,
                                        startClocks: startClocks,
                                        endClocks: endClocks,
                                        resetFlags: [
                                          for (final d in chronological)
                                            d.hasAnyReset,
                                        ],
                                        selectedIndex: selectedIndex,
                                        slotWidth: _slotWidth,
                                        padX: _padX,
                                        downloadColor: scheme.primary,
                                        uploadColor: colors.series2,
                                        warnColor: colors.warn,
                                        labelColor: scheme.onSurfaceVariant,
                                        selectedLabelColor: scheme.onSurface,
                                        baselineColor: scheme.onSurface
                                            .withValues(alpha: 0.1),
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

class _CleanIntervalBarPainter extends CustomPainter {
  const _CleanIntervalBarPainter({
    required this.downloadValues,
    required this.uploadValues,
    required this.totalValues,
    required this.valueLabels,
    required this.startClocks,
    required this.endClocks,
    required this.resetFlags,
    required this.selectedIndex,
    required this.slotWidth,
    required this.padX,
    required this.downloadColor,
    required this.uploadColor,
    required this.warnColor,
    required this.labelColor,
    required this.selectedLabelColor,
    required this.baselineColor,
  });

  static const double _barWidth = 18.0;

  final List<double> downloadValues;
  final List<double> uploadValues;
  final List<double> totalValues;
  final List<String> valueLabels;
  final List<String> startClocks;
  final List<String> endClocks;
  final List<bool> resetFlags;
  final int selectedIndex;
  final double slotWidth;
  final double padX;
  final Color downloadColor;
  final Color uploadColor;
  final Color warnColor;
  final Color labelColor;
  final Color selectedLabelColor;
  final Color baselineColor;

  Path _capsulePath(Rect rect) {
    final r = math.min(
      math.min(rect.width, rect.height) / 2,
      rect.width * 0.45,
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
    if (totalValues.isEmpty) {
      return;
    }
    const topPad = 20.0;
    const bottomAxisHeight = 22.0;
    final plotBottom = math.max(topPad + 16.0, size.height - bottomAxisHeight);
    final plotHeight = plotBottom - topPad;
    final totalW = totalValues.length * slotWidth;

    final basePaint = Paint()
      ..color = baselineColor
      ..strokeWidth = 1;
    canvas.drawLine(
      Offset(padX, plotBottom),
      Offset(padX + totalW, plotBottom),
      basePaint,
    );

    var maxVal = 0.0;
    for (final v in totalValues) {
      if (v > maxVal) maxVal = v;
    }

    for (var i = 0; i < totalValues.length; i++) {
      final xStart = padX + i * slotWidth;
      final centerX = xStart + slotWidth / 2;
      final isSelected = i == selectedIndex;
      final isReset = i < resetFlags.length && resetFlags[i];
      final accent = isReset ? warnColor : downloadColor;

      if (isSelected) {
        canvas.drawRect(
          Rect.fromLTRB(
            xStart + 3.0,
            topPad,
            xStart + slotWidth - 3.0,
            plotBottom,
          ),
          Paint()..color = accent.withValues(alpha: 0.08),
        );
      }

      final totalVal = totalValues[i];
      final barHeight = totalVal > 0 && maxVal > 0
          ? math.max(3.5, (totalVal / maxVal).clamp(0.0, 1.0) * plotHeight)
          : 2.5;
      final barTop = plotBottom - barHeight;
      final barLeft = centerX - _barWidth / 2;
      final barRect = Rect.fromLTRB(
        barLeft,
        barTop,
        barLeft + _barWidth,
        plotBottom,
      );

      if (totalVal <= 0) {
        canvas.drawPath(
          _capsulePath(barRect),
          Paint()..color = baselineColor.withValues(alpha: 0.45),
        );
      } else {
        final downVal = math.max(0.0, downloadValues[i]);
        final upVal = math.max(0.0, uploadValues[i]);
        final sum = downVal + upVal;
        final downShare = sum > 0 ? (downVal / sum).clamp(0.0, 1.0) : 1.0;
        final downHeight = barHeight * downShare;

        canvas.save();
        canvas.clipPath(_capsulePath(barRect));
        canvas.drawRect(
          barRect,
          Paint()
            ..color = isReset
                ? warnColor.withValues(alpha: 0.45)
                : uploadColor.withValues(alpha: isSelected ? 1.0 : 0.72),
        );
        if (downHeight > 0) {
          canvas.drawRect(
            Rect.fromLTRB(
              barRect.left,
              plotBottom - downHeight,
              barRect.right,
              plotBottom,
            ),
            Paint()..color = accent.withValues(alpha: isSelected ? 1.0 : 0.78),
          );
        }
        canvas.restore();
      }

      _paintText(
        canvas,
        text: valueLabels[i],
        color: isSelected ? accent : labelColor,
        fontSize: isSelected ? 10.0 : 9.0,
        bold: isSelected,
        anchor: Offset(centerX, math.max(1.0, barTop - 14.0)),
        maxWidth: slotWidth - 4.0,
      );

      canvas.drawLine(
        Offset(xStart, plotBottom),
        Offset(xStart, plotBottom + 4.0),
        basePaint,
      );
      _paintText(
        canvas,
        text: startClocks[i],
        color: isSelected ? selectedLabelColor : labelColor,
        fontSize: 9.5,
        bold: isSelected,
        anchor: Offset(xStart, plotBottom + 6.0),
        maxWidth: slotWidth * 0.74,
      );
    }

    final finalX = padX + totalValues.length * slotWidth;
    canvas.drawLine(
      Offset(finalX, plotBottom),
      Offset(finalX, plotBottom + 4.0),
      basePaint,
    );
    _paintText(
      canvas,
      text: endClocks.last,
      color: selectedIndex == totalValues.length - 1
          ? selectedLabelColor
          : labelColor,
      fontSize: 9.5,
      bold: selectedIndex == totalValues.length - 1,
      anchor: Offset(finalX, plotBottom + 6.0),
      maxWidth: slotWidth * 0.74,
    );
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
  bool shouldRepaint(_CleanIntervalBarPainter oldDelegate) =>
      oldDelegate.selectedIndex != selectedIndex ||
      oldDelegate.downloadColor != downloadColor ||
      !listEquals(oldDelegate.totalValues, totalValues) ||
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
