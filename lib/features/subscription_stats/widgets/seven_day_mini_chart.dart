import 'dart:math' as math;

import 'package:fl_clash/common/common.dart';
import 'package:fl_clash/ui/icons/icons.dart';
import 'package:fl_clash/views/dashboard/style.dart';
import 'package:fl_clash/widgets/widgets.dart';
import 'package:flutter/widgets.dart';

import '../models/stats_time_config.dart';
import '../models/traffic_report.dart';

class SevenDayMiniChart extends StatefulWidget {
  const SevenDayMiniChart({
    super.key,
    required this.dailySummaries,
    required this.unitSystem,
    this.displayMode = TrafficDisplayMode.auto,
  });

  final List<DailyTrafficSummary> dailySummaries;
  final TrafficUnitSystem unitSystem;
  final TrafficDisplayMode displayMode;

  @override
  State<SevenDayMiniChart> createState() => _SevenDayMiniChartState();
}

class _SevenDayMiniChartState extends State<SevenDayMiniChart> {
  String? _selectedDayKey;

  List<DailyTrafficSummary> _recentDays() {
    final slice = widget.dailySummaries.take(7).toList(growable: false);
    return slice.reversed.toList(growable: false);
  }

  String _shortDayLabel(String dayKey) {
    final parts = dayKey.split('-');
    if (parts.length == 3) {
      return '${parts[2]}/${parts[1]}';
    }
    return dayKey;
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.appLocalizations;
    final colors = DashboardColors.of(context);
    final scheme = context.colorScheme;
    final days = _recentDays();
    if (days.isEmpty) {
      return const SizedBox.shrink();
    }

    DailyTrafficSummary selected = days.last;
    if (_selectedDayKey != null) {
      for (final d in days) {
        if (d.dayKey == _selectedDayKey) {
          selected = d;
          break;
        }
      }
    }

    var maxBytes = 0;
    for (final d in days) {
      if (d.totalBytes > maxBytes) {
        maxBytes = d.totalBytes;
      }
    }

    return Container(
      padding: const EdgeInsets.all(12),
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
              GlyphIcon(AppGlyphs.dataUsage, size: 15, color: scheme.primary),
              Expanded(
                child: Text(
                  l10n.trafficStatsSevenDayChart,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: DashboardText.cardTitle(context),
                ),
              ),
              TonalChip(
                label:
                    '${_shortDayLabel(selected.dayKey)} · '
                    '${TrafficFormatter.formatBytes(selected.totalBytes, unitSystem: widget.unitSystem, displayMode: widget.displayMode)}',
                color: scheme.primaryContainer,
                foregroundColor: scheme.onPrimaryContainer,
              ),
            ],
          ),
          const SizedBox(height: 12),
          SizedBox(
            height: 84,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              spacing: 6,
              children: [
                for (final day in days)
                  Expanded(
                    child: _MiniChartBar(
                      label: _shortDayLabel(day.dayKey),
                      ratio: maxBytes > 0
                          ? (day.totalBytes / maxBytes).clamp(0.0, 1.0)
                          : 0.0,
                      selected: day.dayKey == selected.dayKey,
                      hasTraffic: day.totalBytes > 0,
                      onTap: () => setState(() => _selectedDayKey = day.dayKey),
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 8),
          SizedBox(
            width: double.infinity,
            child: Wrap(
              spacing: 10,
              runSpacing: 4,
              alignment: WrapAlignment.spaceBetween,
              children: [
                Text(
                  '↑ ${TrafficFormatter.formatBytes(selected.uploadBytes, unitSystem: widget.unitSystem, displayMode: widget.displayMode)}  ·  '
                  '↓ ${TrafficFormatter.formatBytes(selected.downloadBytes, unitSystem: widget.unitSystem, displayMode: widget.displayMode)}',
                  style: DashboardText.label(context).toTabular,
                ),
                Text(
                  TrafficFormatter.formatGbPerHour(
                    selected.averageBytesPerHour,
                    unitSystem: widget.unitSystem,
                  ),
                  style: DashboardText.label(
                    context,
                    color: scheme.primary,
                  ).toTabular,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _MiniChartBar extends StatelessWidget {
  const _MiniChartBar({
    required this.label,
    required this.ratio,
    required this.selected,
    required this.hasTraffic,
    required this.onTap,
  });

  final String label;
  final double ratio;
  final bool selected;
  final bool hasTraffic;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = context.colorScheme;
    final colors = DashboardColors.of(context);
    final barHeight = hasTraffic ? math.max(8.0, 56.0 * ratio) : 4.0;
    final barColor = selected
        ? scheme.primary
        : hasTraffic
        ? colors.series2
        : colors.track;

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: Column(
        mainAxisAlignment: MainAxisAlignment.end,
        children: [
          Expanded(
            child: Align(
              alignment: Alignment.bottomCenter,
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 220),
                width: double.infinity,
                height: barHeight,
                decoration: ShapeDecoration(
                  color: barColor,
                  shape: AppShape.all(AppCorner.sm),
                ),
              ),
            ),
          ),
          const SizedBox(height: 6),
          FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(
              label,
              maxLines: 1,
              style: DashboardText.label(
                context,
                color: selected ? scheme.primary : null,
              ).toTabular,
            ),
          ),
        ],
      ),
    );
  }
}
