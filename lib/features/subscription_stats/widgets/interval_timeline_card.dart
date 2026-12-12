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

enum _IntervalScope { today, recent }

class IntervalUsageTimelineCard extends StatefulWidget {
  const IntervalUsageTimelineCard({
    super.key,
    required this.report,
    required this.unitSystem,
    this.displayMode = TrafficDisplayMode.auto,
  });

  final TrafficReport report;
  final TrafficUnitSystem unitSystem;
  final TrafficDisplayMode displayMode;

  @override
  State<IntervalUsageTimelineCard> createState() =>
      _IntervalUsageTimelineCardState();
}

class _IntervalUsageTimelineCardState extends State<IntervalUsageTimelineCard> {
  _IntervalScope _scope = _IntervalScope.today;
  int? _selectedTimestampMs;

  List<SnapshotDelta> _selectDeltas() {
    final usable = widget.report.deltas
        .where((d) => d.totalDeltaBytes != null && d.durationMs > 0)
        .toList(growable: false);
    if (usable.isEmpty) {
      return const <SnapshotDelta>[];
    }
    if (_scope == _IntervalScope.today) {
      final todayList = usable
          .where(
            (d) => d.currentSnapshot.statDayKey == widget.report.todayDayKey,
          )
          .toList(growable: false);
      if (todayList.isNotEmpty) {
        return todayList.length <= 12
            ? todayList
            : todayList.sublist(todayList.length - 12);
      }
    }
    return usable.length <= 12 ? usable : usable.sublist(usable.length - 12);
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

  String _windowLabel(SnapshotDelta delta) =>
      '${_formatClock(delta.previousSnapshot.recordedAtMs)} → ${_formatClock(delta.currentSnapshot.recordedAtMs)}';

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

    final newestFirst = chronological.reversed.take(6).toList(growable: false);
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
          const SizedBox(height: 10),
          SegmentedControl<_IntervalScope>(
            size: TonalButtonSize.compact,
            stretches: true,
            value: _scope,
            segments: <_IntervalScope, String>{
              _IntervalScope.today: l10n.trafficStatsIntervalToday,
              _IntervalScope.recent: l10n.trafficStatsIntervalRecent,
            }.entries.map((e) => (e.key, e.value)).toList(growable: false),
            onChanged: (next) => setState(() => _scope = next),
          ),
          const SizedBox(height: 12),
          if (chronological.isEmpty || selected == null)
            Text(
              l10n.trafficStatsIntervalEmpty,
              style: DashboardText.label(context),
            )
          else ...[
            Container(
              padding: const EdgeInsets.fromLTRB(12, 12, 12, 10),
              decoration: ShapeDecoration(
                color: colors.tone,
                shape: AppShape.all(AppCorner.lg),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SizedBox(
                    height: 86,
                    width: double.infinity,
                    child: LayoutBuilder(
                      builder: (context, constraints) => GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTapDown: (details) {
                          if (chronological.length <= 1) {
                            return;
                          }
                          final usableWidth = math.max(
                            1.0,
                            constraints.maxWidth - 20,
                          );
                          final rel =
                              ((details.localPosition.dx - 10) / usableWidth)
                                  .clamp(0.0, 1.0);
                          final idx = (rel * (chronological.length - 1))
                              .round();
                          setState(() {
                            _selectedTimestampMs =
                                chronological[idx].currentSnapshot.recordedAtMs;
                          });
                        },
                        child: CustomPaint(
                          painter: _IntervalLinePainter(
                            values: [
                              for (final d in chronological)
                                (d.totalDeltaBytes ?? 0).toDouble(),
                            ],
                            selectedIndex: selectedIndex,
                            lineColor: scheme.primary,
                            fillTopColor: scheme.primary.withValues(
                              alpha: 0.22,
                            ),
                            fillBottomColor: scheme.primary.withValues(
                              alpha: 0.0,
                            ),
                            gridColor: scheme.onSurface.withValues(alpha: 0.08),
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
                          alignment: AlignmentDirectional.centerStart,
                          child: Text(
                            '${_windowLabel(selected)} · ${formatElapsedLabel(l10n, selected.durationMs)}',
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
                ],
              ),
            ),
            const SizedBox(height: 10),
            for (var i = 0; i < newestFirst.length; i++) ...[
              if (i > 0) const SizedBox(height: 6),
              _TimelineIntervalRow(
                windowText: _windowLabel(newestFirst[i]),
                durationText: formatElapsedLabel(
                  l10n,
                  newestFirst[i].durationMs,
                ),
                deltaText: TrafficFormatter.formatSignedBytes(
                  newestFirst[i].totalDeltaBytes ?? 0,
                  unitSystem: widget.unitSystem,
                  displayMode: widget.displayMode,
                ),
                ratio: maxBytes > 0
                    ? ((newestFirst[i].totalDeltaBytes ?? 0) / maxBytes).clamp(
                        0.0,
                        1.0,
                      )
                    : 0.0,
                selected:
                    newestFirst[i].currentSnapshot.recordedAtMs ==
                    selected.currentSnapshot.recordedAtMs,
                hasReset: newestFirst[i].hasAnyReset,
                onTap: () => setState(() {
                  _selectedTimestampMs =
                      newestFirst[i].currentSnapshot.recordedAtMs;
                }),
              ),
            ],
          ],
        ],
      ),
    );
  }
}

class _IntervalLinePainter extends CustomPainter {
  const _IntervalLinePainter({
    required this.values,
    required this.selectedIndex,
    required this.lineColor,
    required this.fillTopColor,
    required this.fillBottomColor,
    required this.gridColor,
    required this.dotHoleColor,
  });

  final List<double> values;
  final int selectedIndex;
  final Color lineColor;
  final Color fillTopColor;
  final Color fillBottomColor;
  final Color gridColor;
  final Color dotHoleColor;

  @override
  void paint(Canvas canvas, Size size) {
    if (values.isEmpty) {
      return;
    }
    const padX = 10.0;
    const padY = 10.0;
    final w = math.max(1.0, size.width - padX * 2);
    final h = math.max(1.0, size.height - padY * 2);

    final gridPaint = Paint()
      ..color = gridColor
      ..strokeWidth = 1;
    for (final factor in const <double>[0.0, 0.5, 1.0]) {
      final y = padY + h * factor;
      canvas.drawLine(Offset(padX, y), Offset(padX + w, y), gridPaint);
    }

    var maxVal = 0.0;
    for (final v in values) {
      if (v > maxVal) maxVal = v;
    }

    final points = <Offset>[];
    for (var i = 0; i < values.length; i++) {
      final x = values.length == 1
          ? padX + w / 2
          : padX + (i / (values.length - 1)) * w;
      final norm = maxVal > 0 ? (values[i] / maxVal).clamp(0.0, 1.0) : 0.0;
      final y = padY + h * (1.0 - norm);
      points.add(Offset(x, y));
    }

    if (points.length >= 2) {
      final linePath = Path()..moveTo(points.first.dx, points.first.dy);
      for (var i = 1; i < points.length; i++) {
        linePath.lineTo(points[i].dx, points[i].dy);
      }

      final fillPath = Path.from(linePath)
        ..lineTo(points.last.dx, padY + h)
        ..lineTo(points.first.dx, padY + h)
        ..close();
      final fillPaint = Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [fillTopColor, fillBottomColor],
        ).createShader(Rect.fromLTWH(padX, padY, w, h));
      canvas.drawPath(fillPath, fillPaint);

      final linePaint = Paint()
        ..color = lineColor
        ..strokeWidth = 2.4
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round
        ..style = PaintingStyle.stroke;
      canvas.drawPath(linePath, linePaint);
    }

    for (var i = 0; i < points.length; i++) {
      final p = points[i];
      final isSel = i == selectedIndex;
      if (isSel) {
        canvas.drawCircle(
          p,
          6.5,
          Paint()..color = lineColor.withValues(alpha: 0.24),
        );
        canvas.drawCircle(p, 4.2, Paint()..color = lineColor);
        canvas.drawCircle(p, 1.8, Paint()..color = dotHoleColor);
      } else {
        canvas.drawCircle(p, 2.8, Paint()..color = lineColor);
      }
    }
  }

  @override
  bool shouldRepaint(_IntervalLinePainter oldDelegate) =>
      oldDelegate.selectedIndex != selectedIndex ||
      oldDelegate.lineColor != lineColor ||
      !listEquals(oldDelegate.values, values);
}

class _TimelineIntervalRow extends StatelessWidget {
  const _TimelineIntervalRow({
    required this.windowText,
    required this.durationText,
    required this.deltaText,
    required this.ratio,
    required this.selected,
    required this.hasReset,
    required this.onTap,
  });

  final String windowText;
  final String durationText;
  final String deltaText;
  final double ratio;
  final bool selected;
  final bool hasReset;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = DashboardColors.of(context);
    final scheme = context.colorScheme;
    final accent = hasReset
        ? colors.warn
        : selected
        ? scheme.primary
        : scheme.onSurfaceVariant;

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        decoration: ShapeDecoration(
          color: selected
              ? scheme.primaryContainer.withValues(alpha: 0.35)
              : colors.tone,
          shape: AppShape.all(AppCorner.md),
        ),
        child: Row(
          spacing: 10,
          children: [
            SizedBox(
              width: 12,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: selected ? 9 : 7,
                    height: selected ? 9 : 7,
                    decoration: ShapeDecoration(
                      color: accent,
                      shape: AppShape.circle,
                    ),
                  ),
                ],
              ),
            ),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    spacing: 8,
                    children: [
                      Expanded(
                        child: Text(
                          windowText,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: AppTextStyle.footnote
                              .of(context, emphasized: selected)
                              .toTabular,
                        ),
                      ),
                      Text(
                        durationText,
                        maxLines: 1,
                        style: DashboardText.label(context).toTabular,
                      ),
                    ],
                  ),
                  const SizedBox(height: 5),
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
            Text(
              deltaText,
              maxLines: 1,
              style: DashboardText.figure(
                context,
                AppTextStyle.footnote,
                color: selected ? scheme.primary : null,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
