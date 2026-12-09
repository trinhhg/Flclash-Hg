import 'dart:math' as math;

import 'package:fl_clash/common/common.dart';
import 'package:fl_clash/ui/icons/icons.dart';
import 'package:fl_clash/views/dashboard/style.dart';
import 'package:fl_clash/views/dashboard/widgets/card.dart';
import 'package:fl_clash/widgets/widgets.dart';
import 'package:flutter/widgets.dart';

import '../models/stats_time_config.dart';
import '../models/traffic_report.dart';

class HourlyBarChart extends StatefulWidget {
  const HourlyBarChart({
    super.key,
    required this.summary,
    required this.timeConfig,
    required this.unitSystem,
  });

  final DailyTrafficSummary summary;
  final StatsTimeConfig timeConfig;
  final TrafficUnitSystem unitSystem;

  @override
  State<HourlyBarChart> createState() => _HourlyBarChartState();
}

class _HourlyBarChartState extends State<HourlyBarChart> {
  int? _selectedHour;

  @override
  void didUpdateWidget(HourlyBarChart oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.summary.dayKey != widget.summary.dayKey) {
      _selectedHour = null;
    }
  }

  int _defaultHighlightedHour(List<HourlyTrafficBucket> buckets) {
    var bestHour = 0;
    var bestBytes = -1;
    for (final bucket in buckets) {
      if (bucket.totalBytes > bestBytes) {
        bestBytes = bucket.totalBytes;
        bestHour = bucket.hourSlot;
      }
    }
    return bestHour;
  }

  void _selectAtOffset(double dx, double width) {
    if (width <= 0) {
      return;
    }
    final slot = ((dx / width) * 24).floor().clamp(0, 23);
    if (_selectedHour != slot) {
      setState(() {
        _selectedHour = slot;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final appLocalizations = context.appLocalizations;
    final colors = DashboardColors.of(context);
    final colorScheme = context.colorScheme;
    final buckets = widget.summary.hourlyBuckets;
    final activeHour = _selectedHour ?? _defaultHighlightedHour(buckets);
    final activeBucket = buckets[activeHour];
    final hasAnyTraffic = buckets.any((b) => b.totalBytes > 0);
    final maxTotal = buckets.fold<int>(
      0,
      (maxVal, bucket) => math.max(maxVal, bucket.totalBytes),
    );

    final hourLabel =
        '${activeHour.toString().padLeft(2, '0')}:00 - '
        '${((activeHour + 1) % 24).toString().padLeft(2, '0')}:00';

    return DashboardCard(
      semanticLabel: appLocalizations.trafficStatsHourlyUsage,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          DashboardCardHeader(
            glyph: AppGlyphs.clock,
            title: appLocalizations.trafficStatsHourlyUsage,
            trailing: <Widget>[
              TonalChip(
                label:
                    '${widget.summary.dayKey} (${widget.timeConfig.formatUtcOffset()})',
                color: colors.tone,
                foregroundColor: colorScheme.onSurfaceVariant,
              ),
            ],
          ),
          const SizedBox(height: 12),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            decoration: ShapeDecoration(
              color: colors.tone,
              shape: AppShape.all(AppCorner.lg),
            ),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Wrap(
                        spacing: 6,
                        runSpacing: 4,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          Text(
                            hourLabel,
                            style: AppTextStyle.subheadline
                                .of(context, emphasized: true)
                                .toTabular,
                          ),
                          if (activeBucket.isEstimated)
                            TonalChip(
                              label: appLocalizations.trafficStatsEstimated,
                              color: colors.warnContainer,
                              foregroundColor: colors.onWarnContainer,
                            ),
                          if (activeBucket.hasReset)
                            TonalChip(
                              label: appLocalizations.trafficStatsCounterReset,
                              color: colors.warnContainer,
                              foregroundColor: colors.onWarnContainer,
                            ),
                        ],
                      ),
                      const SizedBox(height: 4),
                      Text(
                        '${appLocalizations.upload}: '
                        '${TrafficFormatter.formatBytes(activeBucket.uploadBytes, unitSystem: widget.unitSystem)}  ·  '
                        '${appLocalizations.download}: '
                        '${TrafficFormatter.formatBytes(activeBucket.downloadBytes, unitSystem: widget.unitSystem)}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: DashboardText.label(context),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 12),
                Text(
                  TrafficFormatter.formatBytes(
                    activeBucket.totalBytes,
                    unitSystem: widget.unitSystem,
                  ),
                  style: DashboardText.figure(
                    context,
                    AppTextStyle.title3,
                    color: colorScheme.primary,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 14),
          if (!hasAnyTraffic)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 16),
              child: Center(
                child: Text(
                  appLocalizations.trafficStatsAllHoursZero,
                  style: DashboardText.label(context),
                ),
              ),
            )
          else
            Column(
              children: [
                LayoutBuilder(
                  builder: (context, constraints) {
                    return GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTapDown: (details) => _selectAtOffset(
                        details.localPosition.dx,
                        constraints.maxWidth,
                      ),
                      onHorizontalDragUpdate: (details) => _selectAtOffset(
                        details.localPosition.dx,
                        constraints.maxWidth,
                      ),
                      child: SizedBox(
                        height: 112,
                        width: double.infinity,
                        child: RepaintBoundary(
                          child: CustomPaint(
                            painter: _HourlyBarsPainter(
                              buckets: buckets,
                              maxTotal: maxTotal,
                              selectedHour: activeHour,
                              downloadColor: colorScheme.primary,
                              uploadColor: colors.series2,
                              trackColor: colors.track,
                              warnColor: colors.warn,
                            ),
                          ),
                        ),
                      ),
                    );
                  },
                ),
                const SizedBox(height: 6),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    for (final label in const ['00', '06', '12', '18', '23'])
                      Text(label, style: DashboardText.label(context)),
                  ],
                ),
                const SizedBox(height: 8),
                Row(
                  spacing: 14,
                  children: [
                    _LegendDot(
                      color: colorScheme.primary,
                      label: appLocalizations.download,
                    ),
                    _LegendDot(
                      color: colors.series2,
                      label: appLocalizations.upload,
                    ),
                  ],
                ),
              ],
            ),
        ],
      ),
    );
  }
}

class _LegendDot extends StatelessWidget {
  const _LegendDot({required this.color, required this.label});

  final Color color;
  final String label;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      spacing: 6,
      children: [
        Container(
          width: 8,
          height: 8,
          decoration: ShapeDecoration(color: color, shape: AppShape.full),
        ),
        Text(label, style: DashboardText.label(context)),
      ],
    );
  }
}

class _HourlyBarsPainter extends CustomPainter {
  const _HourlyBarsPainter({
    required this.buckets,
    required this.maxTotal,
    required this.selectedHour,
    required this.downloadColor,
    required this.uploadColor,
    required this.trackColor,
    required this.warnColor,
  });

  final List<HourlyTrafficBucket> buckets;
  final int maxTotal;
  final int selectedHour;
  final Color downloadColor;
  final Color uploadColor;
  final Color trackColor;
  final Color warnColor;

  @override
  void paint(Canvas canvas, Size size) {
    if (buckets.isEmpty || size.width <= 0 || size.height <= 0) {
      return;
    }

    final slotWidth = size.width / 24;
    final barWidth = math.max(3.0, slotWidth * 0.56);
    final chartHeight = size.height - 8.0;
    final radius = Radius.circular(math.min(4.0, barWidth / 2));

    final trackPaint = Paint()..color = trackColor.withValues(alpha: 0.45);
    final downloadPaint = Paint()..color = downloadColor;
    final uploadPaint = Paint()..color = uploadColor;
    final selectedHighlightPaint = Paint()
      ..color = downloadColor.withValues(alpha: 0.12);
    final warnPaint = Paint()..color = warnColor;

    for (var i = 0; i < 24 && i < buckets.length; i++) {
      final bucket = buckets[i];
      final left = i * slotWidth + (slotWidth - barWidth) / 2;

      if (i == selectedHour) {
        final highlightRect = RSuperellipse.fromRectAndRadius(
          Rect.fromLTWH(i * slotWidth + 1, 0, slotWidth - 2, size.height),
          const Radius.circular(6),
        );
        canvas.drawRSuperellipse(highlightRect, selectedHighlightPaint);
      }

      final trackRect = RSuperellipse.fromRectAndRadius(
        Rect.fromLTWH(left, 4, barWidth, chartHeight),
        radius,
      );
      canvas.drawRSuperellipse(trackRect, trackPaint);

      if (maxTotal <= 0 || bucket.totalBytes <= 0) {
        continue;
      }

      final totalHeight = math.max(
        3.0,
        (bucket.totalBytes / maxTotal) * chartHeight,
      );
      final downloadHeight =
          totalHeight * (bucket.downloadBytes / bucket.totalBytes);
      final uploadHeight = totalHeight - downloadHeight;

      final bottom = 4.0 + chartHeight;
      final totalTop = bottom - totalHeight;

      canvas.save();
      canvas.clipRSuperellipse(
        RSuperellipse.fromRectAndRadius(
          Rect.fromLTWH(left, totalTop, barWidth, totalHeight),
          radius,
        ),
      );
      if (uploadHeight > 0) {
        canvas.drawRect(
          Rect.fromLTWH(left, totalTop, barWidth, uploadHeight),
          uploadPaint,
        );
      }
      if (downloadHeight > 0) {
        canvas.drawRect(
          Rect.fromLTWH(
            left,
            totalTop + uploadHeight,
            barWidth,
            downloadHeight,
          ),
          downloadPaint,
        );
      }
      canvas.restore();

      if (bucket.hasReset || bucket.isEstimated) {
        canvas.drawCircle(
          Offset(left + barWidth / 2, math.max(2.0, totalTop - 3.0)),
          2.0,
          warnPaint,
        );
      }
    }
  }

  @override
  bool shouldRepaint(_HourlyBarsPainter oldDelegate) {
    return oldDelegate.buckets != buckets ||
        oldDelegate.maxTotal != maxTotal ||
        oldDelegate.selectedHour != selectedHour ||
        oldDelegate.downloadColor != downloadColor ||
        oldDelegate.uploadColor != uploadColor ||
        oldDelegate.trackColor != trackColor;
  }
}
