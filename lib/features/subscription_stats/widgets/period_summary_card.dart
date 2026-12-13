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

class PeriodSummaryCard extends StatefulWidget {
  const PeriodSummaryCard({
    super.key,
    required this.report,
    required this.unitSystem,
    this.displayMode = TrafficDisplayMode.auto,
  });

  final TrafficReport report;
  final TrafficUnitSystem unitSystem;
  final TrafficDisplayMode displayMode;

  @override
  State<PeriodSummaryCard> createState() => _PeriodSummaryCardState();
}

class _PeriodSummaryCardState extends State<PeriodSummaryCard> {
  _ReportPeriod _period = _ReportPeriod.daily;

  List<_PeriodRowData> _rowsFor(_ReportPeriod period) {
    return switch (period) {
      _ReportPeriod.daily => [
        for (final day in widget.report.dailySummaries.take(14))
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
    final rows = _rowsFor(_period);
    final weekAvgBytes = widget.report.averageBytesPerWeek.round();
    final monthAvgBytes = widget.report.averageBytesPerMonth.round();
    final currentWeekBytes = widget.report.currentWeekSummary?.totalBytes ?? 0;
    final currentMonthBytes =
        widget.report.currentMonthSummary?.totalBytes ?? 0;

    return DashboardCard(
      semanticLabel: appLocalizations.trafficStatsPeriodSummary,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          DashboardCardHeader(
            glyph: AppGlyphs.dataUsage,
            title: appLocalizations.trafficStatsPeriodSummary,
          ),
          const SizedBox(height: 12),
          Row(
            spacing: 10,
            children: [
              Expanded(
                child: _AverageKpiTile(
                  label: appLocalizations.trafficStatsWeeklyAvg,
                  value: TrafficFormatter.formatAsGb(
                    weekAvgBytes,
                    unitSystem: widget.unitSystem,
                  ),
                  subtitle: appLocalizations.trafficStatsThisWeek(
                    TrafficFormatter.formatBytes(
                      currentWeekBytes,
                      unitSystem: widget.unitSystem,
                      displayMode: widget.displayMode,
                    ),
                  ),
                  colors: colors,
                ),
              ),
              Expanded(
                child: _AverageKpiTile(
                  label: appLocalizations.trafficStatsMonthlyAvg,
                  value: TrafficFormatter.formatAsGb(
                    monthAvgBytes,
                    unitSystem: widget.unitSystem,
                  ),
                  subtitle: appLocalizations.trafficStatsThisMonth(
                    TrafficFormatter.formatBytes(
                      currentMonthBytes,
                      unitSystem: widget.unitSystem,
                      displayMode: widget.displayMode,
                    ),
                  ),
                  colors: colors,
                ),
              ),
            ],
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
              });
            },
          ),
          const SizedBox(height: 12),
          for (var i = 0; i < math.min(rows.length, 10); i++) ...[
            if (i > 0) const SizedBox(height: 8),
            _PeriodSummaryRow(
              row: rows[i],
              unitSystem: widget.unitSystem,
              displayMode: widget.displayMode,
              colors: colors,
            ),
          ],
        ],
      ),
    );
  }
}

class _AverageKpiTile extends StatelessWidget {
  const _AverageKpiTile({
    required this.label,
    required this.value,
    required this.subtitle,
    required this.colors,
  });

  final String label;
  final String value;
  final String subtitle;
  final DashboardColors colors;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: ShapeDecoration(
        color: colors.tone,
        shape: AppShape.all(AppCorner.lg),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: double.infinity,
            child: FittedBox(
              fit: BoxFit.scaleDown,
              alignment: AlignmentDirectional.centerStart,
              child: Text(
                label,
                maxLines: 1,
                style: DashboardText.cardTitle(context),
              ),
            ),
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
                style: DashboardText.figure(
                  context,
                  AppTextStyle.title3,
                  color: context.colorScheme.primary,
                ),
              ),
            ),
          ),
          const SizedBox(height: 2),
          SizedBox(
            width: double.infinity,
            child: FittedBox(
              fit: BoxFit.scaleDown,
              alignment: AlignmentDirectional.centerStart,
              child: Text(
                subtitle,
                maxLines: 1,
                style: DashboardText.label(context),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _PeriodSummaryRow extends StatelessWidget {
  const _PeriodSummaryRow({
    required this.row,
    required this.unitSystem,
    required this.displayMode,
    required this.colors,
  });

  final _PeriodRowData row;
  final TrafficUnitSystem unitSystem;
  final TrafficDisplayMode displayMode;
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
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            spacing: 8,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Wrap(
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
              ),
              Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: AlignmentDirectional.centerEnd,
                    child: Text(
                      TrafficFormatter.formatBytes(
                        row.totalBytes,
                        unitSystem: unitSystem,
                        displayMode: displayMode,
                      ),
                      maxLines: 1,
                      style: DashboardText.figure(
                        context,
                        AppTextStyle.headline,
                      ),
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    TrafficFormatter.formatGbPerHour(
                      row.avgBytesPerHour,
                      unitSystem: unitSystem,
                    ),
                    maxLines: 1,
                    style: DashboardText.label(context),
                  ),
                ],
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
                '↑ ${TrafficFormatter.formatBytes(row.uploadBytes, unitSystem: unitSystem, displayMode: displayMode)}  ·  '
                '↓ ${TrafficFormatter.formatBytes(row.downloadBytes, unitSystem: unitSystem, displayMode: displayMode)}',
                maxLines: 1,
                style: DashboardText.label(context).toTabular,
              ),
            ),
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
