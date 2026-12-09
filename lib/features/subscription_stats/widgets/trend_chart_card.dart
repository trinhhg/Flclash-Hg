import 'dart:math' as math;

import 'package:fl_clash/common/common.dart';
import 'package:fl_clash/ui/icons/icons.dart';
import 'package:fl_clash/views/dashboard/style.dart';
import 'package:fl_clash/views/dashboard/widgets/card.dart';
import 'package:fl_clash/widgets/widgets.dart';
import 'package:flutter/widgets.dart';

import '../models/stats_time_config.dart';
import '../models/traffic_report.dart';

enum _ReportPeriod { daily, weekly, monthly }

class TrendChartCard extends StatefulWidget {
  const TrendChartCard({
    super.key,
    required this.report,
    required this.unitSystem,
  });

  final TrafficReport report;
  final TrafficUnitSystem unitSystem;

  @override
  State<TrendChartCard> createState() => _TrendChartCardState();
}

class _TrendChartCardState extends State<TrendChartCard> {
  _ReportPeriod _period = _ReportPeriod.daily;
  int _chartRevision = 0;

  @override
  void didUpdateWidget(TrendChartCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.report != widget.report) {
      _chartRevision += 1;
    }
  }

  List<_PeriodRowData> _rowsFor(_ReportPeriod period) {
    return switch (period) {
      _ReportPeriod.daily => [
        for (final day in widget.report.dailySummaries.take(30))
          _PeriodRowData(
            label: day.dayKey,
            uploadBytes: day.uploadBytes,
            downloadBytes: day.downloadBytes,
            totalBytes: day.totalBytes,
            avgBytesPerHour: day.averageBytesPerHour,
            hasReset: day.hasReset,
            hasPartialData: day.hasPartialData,
          ),
      ],
      _ReportPeriod.weekly => [
        for (final week in widget.report.weeklySummaries.take(12))
          _PeriodRowData(
            label: week.periodKey,
            uploadBytes: week.uploadBytes,
            downloadBytes: week.downloadBytes,
            totalBytes: week.totalBytes,
            avgBytesPerHour: week.averageBytesPerHour,
            hasReset: week.hasReset,
            hasPartialData: week.hasPartialData,
          ),
      ],
      _ReportPeriod.monthly => [
        for (final month in widget.report.monthlySummaries.take(12))
          _PeriodRowData(
            label: month.periodKey,
            uploadBytes: month.uploadBytes,
            downloadBytes: month.downloadBytes,
            totalBytes: month.totalBytes,
            avgBytesPerHour: month.averageBytesPerHour,
            hasReset: month.hasReset,
            hasPartialData: month.hasPartialData,
          ),
      ],
    };
  }

  @override
  Widget build(BuildContext context) {
    final appLocalizations = context.appLocalizations;
    final colors = DashboardColors.of(context);
    final colorScheme = context.colorScheme;
    final rows = _rowsFor(_period);
    final ascendingValues = rows.reversed
        .map((r) => r.totalBytes.toDouble())
        .toList(growable: false);
    final capacity = math.max(7, ascendingValues.length);
    final minScale = widget.unitSystem.bytesPerMb.toDouble();

    return DashboardCard(
      semanticLabel: appLocalizations.trafficStatsTrend,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          DashboardCardHeader(
            glyph: AppGlyphs.dataUsage,
            title: appLocalizations.trafficStatsTrend,
          ),
          const SizedBox(height: 12),
          SegmentedControl<_ReportPeriod>(
            size: TonalButtonSize.compact,
            stretches: true,
            value: _period,
            segments: <_ReportPeriod, String>{
              _ReportPeriod.daily: appLocalizations.trafficStatsDailyReport,
              _ReportPeriod.weekly: appLocalizations.trafficStatsWeeklyReport,
              _ReportPeriod.monthly: appLocalizations.trafficStatsMonthlyReport,
            }.entries.map((e) => (e.key, e.value)).toList(growable: false),
            onChanged: (next) {
              setState(() {
                _period = next;
                _chartRevision += 1;
              });
            },
          ),
          const SizedBox(height: 14),
          Container(
            height: 92,
            width: double.infinity,
            clipBehavior: Clip.antiAlias,
            decoration: ShapeDecoration(
              color: colors.tone,
              shape: AppShape.all(AppCorner.lg),
            ),
            child: LineChart(
              values: ascendingValues,
              revision: _chartRevision,
              capacity: capacity,
              minScale: minScale,
              baselineRatio: 0.92,
              color: colorScheme.primary,
            ),
          ),
          const SizedBox(height: 12),
          for (var i = 0; i < math.min(rows.length, 10); i++) ...[
            if (i > 0) const SizedBox(height: 8),
            _PeriodRowTile(
              row: rows[i],
              unitSystem: widget.unitSystem,
              colors: colors,
            ),
          ],
        ],
      ),
    );
  }
}

class _PeriodRowTile extends StatelessWidget {
  const _PeriodRowTile({
    required this.row,
    required this.unitSystem,
    required this.colors,
  });

  final _PeriodRowData row;
  final TrafficUnitSystem unitSystem;
  final DashboardColors colors;

  @override
  Widget build(BuildContext context) {
    final appLocalizations = context.appLocalizations;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: ShapeDecoration(
        color: colors.tone,
        shape: AppShape.all(AppCorner.md),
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
                      row.label,
                      style: AppTextStyle.subheadline
                          .of(context, emphasized: true)
                          .toTabular,
                    ),
                    if (row.hasReset)
                      TonalChip(
                        label: appLocalizations.trafficStatsCounterReset,
                        color: colors.warnContainer,
                        foregroundColor: colors.onWarnContainer,
                      ),
                    if (row.hasPartialData)
                      TonalChip(
                        label: appLocalizations.trafficStatsPartialData,
                        color: colors.warnContainer,
                        foregroundColor: colors.onWarnContainer,
                      ),
                  ],
                ),
                const SizedBox(height: 2),
                Text(
                  '↑ ${TrafficFormatter.formatBytes(row.uploadBytes, unitSystem: unitSystem)}  '
                  '↓ ${TrafficFormatter.formatBytes(row.downloadBytes, unitSystem: unitSystem)}  ·  '
                  '${TrafficFormatter.formatGbPerHour(row.avgBytesPerHour, unitSystem: unitSystem)}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: DashboardText.label(context),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          Text(
            TrafficFormatter.formatBytes(
              row.totalBytes,
              unitSystem: unitSystem,
            ),
            style: DashboardText.figure(context, AppTextStyle.headline),
          ),
        ],
      ),
    );
  }
}

class _PeriodRowData {
  const _PeriodRowData({
    required this.label,
    required this.uploadBytes,
    required this.downloadBytes,
    required this.totalBytes,
    required this.avgBytesPerHour,
    required this.hasReset,
    required this.hasPartialData,
  });

  final String label;
  final int uploadBytes;
  final int downloadBytes;
  final int totalBytes;
  final double avgBytesPerHour;
  final bool hasReset;
  final bool hasPartialData;
}
