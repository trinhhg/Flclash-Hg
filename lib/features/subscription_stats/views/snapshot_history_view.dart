import 'package:fl_clash/common/common.dart';
import 'package:fl_clash/l10n/l10n.dart';
import 'package:fl_clash/views/dashboard/style.dart';
import 'package:fl_clash/views/dashboard/widgets/card.dart';
import 'package:fl_clash/widgets/widgets.dart';
import 'package:flutter/widgets.dart';

import '../models/header_snapshot.dart';
import '../models/stats_time_config.dart';
import '../models/traffic_report.dart';

String snapshotDeltaLookupKey(HeaderSnapshot snapshot) =>
    '${snapshot.id ?? ''}:${snapshot.recordedAtMs}:${snapshot.triggerSource.storageValue}';

class SnapshotDayGroup {
  const SnapshotDayGroup({required this.dayKey, required this.snapshots});

  final String dayKey;
  final List<HeaderSnapshot> snapshots;
}

List<SnapshotDayGroup> groupSnapshotsByDay(
  List<HeaderSnapshot> orderedSnapshots,
  StatsTimeConfig timeConfig,
) {
  final groups = <SnapshotDayGroup>[];
  for (final snapshot in orderedSnapshots) {
    final dayKey = timeConfig.dayKeyFor(snapshot.recordedAtMs);
    if (groups.isNotEmpty && groups.last.dayKey == dayKey) {
      groups.last.snapshots.add(snapshot);
    } else {
      groups.add(
        SnapshotDayGroup(dayKey: dayKey, snapshots: <HeaderSnapshot>[snapshot]),
      );
    }
  }
  return groups;
}

class HistoryDayGroupCard extends StatelessWidget {
  const HistoryDayGroupCard({
    super.key,
    required this.group,
    required this.deltaBySnapshotKey,
    required this.baselineSnapshotKey,
    required this.timeConfig,
    required this.unitSystem,
    required this.displayMode,
    this.isToday = false,
    this.dailySummary,
  });

  final SnapshotDayGroup group;
  final Map<String, SnapshotDelta> deltaBySnapshotKey;
  final String? baselineSnapshotKey;
  final StatsTimeConfig timeConfig;
  final TrafficUnitSystem unitSystem;
  final TrafficDisplayMode displayMode;
  final bool isToday;
  final DailyTrafficSummary? dailySummary;

  @override
  Widget build(BuildContext context) {
    final daySnaps = group.snapshots;
    return DashboardCard(
      semanticLabel: group.dayKey,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          HistoryDayBadgeHeader(
            dayKey: group.dayKey,
            sampleCount: daySnaps.length,
            isToday: isToday,
            dailySummary: dailySummary,
            unitSystem: unitSystem,
            displayMode: displayMode,
          ),
          const SizedBox(height: 10),
          for (var i = 0; i < daySnaps.length; i++) ...[
            if (i > 0) const SizedBox(height: 6),
            SnapshotRowTile(
              snapshot: daySnaps[i],
              delta: deltaBySnapshotKey[snapshotDeltaLookupKey(daySnaps[i])],
              isBaseline:
                  snapshotDeltaLookupKey(daySnaps[i]) == baselineSnapshotKey,
              timeConfig: timeConfig,
              unitSystem: unitSystem,
              displayMode: displayMode,
            ),
          ],
        ],
      ),
    );
  }
}

class HistoryDayBadgeHeader extends StatelessWidget {
  const HistoryDayBadgeHeader({
    super.key,
    required this.dayKey,
    required this.sampleCount,
    this.isToday = false,
    this.dailySummary,
    this.unitSystem = TrafficUnitSystem.binary1024,
    this.displayMode = TrafficDisplayMode.auto,
  });

  final String dayKey;
  final int sampleCount;
  final bool isToday;
  final DailyTrafficSummary? dailySummary;
  final TrafficUnitSystem unitSystem;
  final TrafficDisplayMode displayMode;

  @override
  Widget build(BuildContext context) {
    final l10n = context.appLocalizations;
    final colors = DashboardColors.of(context);
    final scheme = context.colorScheme;
    final badgeLabel = isToday
        ? '$dayKey · ${l10n.trafficStatsTodayTag}'
        : dayKey;
    final summary = dailySummary;
    final countText = l10n.trafficStatsSamplesCount(sampleCount);
    final summaryText = summary != null && summary.totalBytes > 0
        ? '${TrafficFormatter.formatBytes(summary.totalBytes, unitSystem: unitSystem, displayMode: displayMode)} · $countText'
        : countText;

    return Row(
      spacing: 8,
      children: [
        Flexible(
          child: TonalChip(
            label: badgeLabel,
            color: isToday ? scheme.primaryContainer : colors.tone,
            foregroundColor: isToday
                ? scheme.onPrimaryContainer
                : scheme.onSurface,
          ),
        ),
        Expanded(
          child: FittedBox(
            fit: BoxFit.scaleDown,
            alignment: AlignmentDirectional.centerEnd,
            child: Text(
              summaryText,
              textAlign: TextAlign.end,
              maxLines: 1,
              style: DashboardText.label(context).toTabular,
            ),
          ),
        ),
      ],
    );
  }
}

String formatElapsedLabel(AppLocalizations l10n, int durationMs) {
  final parts = TrafficFormatter.elapsedDurationParts(durationMs);
  if (parts.lessThanOneMinute) {
    return l10n.trafficStatsElapsedUnderMinute;
  }
  if (parts.hours == 0) {
    return l10n.trafficStatsElapsedMinutes(parts.minutes);
  }
  if (parts.minutes == 0) {
    return l10n.trafficStatsElapsedHours(parts.hours);
  }
  return l10n.trafficStatsElapsedHoursMinutes(parts.hours, parts.minutes);
}

class SnapshotHistoryView extends StatefulWidget {
  const SnapshotHistoryView({
    super.key,
    required this.subscriptionName,
    required this.snapshots,
    required this.deltaBySnapshotKey,
    required this.baselineSnapshotKey,
    required this.timeConfig,
    required this.unitSystem,
    this.displayMode = TrafficDisplayMode.auto,
    this.dailySummariesByKey = const <String, DailyTrafficSummary>{},
    this.todayDayKey,
  });

  final String subscriptionName;
  final List<HeaderSnapshot> snapshots;
  final Map<String, SnapshotDelta> deltaBySnapshotKey;
  final String? baselineSnapshotKey;
  final StatsTimeConfig timeConfig;
  final TrafficUnitSystem unitSystem;
  final TrafficDisplayMode displayMode;
  final Map<String, DailyTrafficSummary> dailySummariesByKey;
  final String? todayDayKey;

  @override
  State<SnapshotHistoryView> createState() => _SnapshotHistoryViewState();
}

class _SnapshotHistoryViewState extends State<SnapshotHistoryView> {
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
    final appLocalizations = context.appLocalizations;
    final ordered = widget.snapshots.reversed.toList(growable: false);
    final groups = groupSnapshotsByDay(ordered, widget.timeConfig);

    return BaseScaffold(
      title:
          '${appLocalizations.trafficStatsHistory} · ${widget.subscriptionName}',
      body: Builder(
        builder: (context) => PrismListView(
          controller: _scrollController,
          itemCount: groups.length,
          gap: 12,
          padding: context.listInsets.page(
            top: context.contentTopPadding,
            bottom: 24 + context.bottomInset,
          ),
          itemBuilder: (context, groupIndex) {
            final group = groups[groupIndex];
            return HistoryDayGroupCard(
              group: group,
              deltaBySnapshotKey: widget.deltaBySnapshotKey,
              baselineSnapshotKey: widget.baselineSnapshotKey,
              timeConfig: widget.timeConfig,
              unitSystem: widget.unitSystem,
              displayMode: widget.displayMode,
              isToday: group.dayKey == widget.todayDayKey,
              dailySummary: widget.dailySummariesByKey[group.dayKey],
            );
          },
        ),
      ),
    );
  }
}

class SnapshotRowTile extends StatelessWidget {
  const SnapshotRowTile({
    super.key,
    this.position,
    required this.snapshot,
    required this.delta,
    required this.isBaseline,
    required this.timeConfig,
    required this.unitSystem,
    this.displayMode = TrafficDisplayMode.auto,
  });

  final ItemPosition? position;
  final HeaderSnapshot snapshot;
  final SnapshotDelta? delta;
  final bool isBaseline;
  final StatsTimeConfig timeConfig;
  final TrafficUnitSystem unitSystem;
  final TrafficDisplayMode displayMode;

  String _formatTimestamp(int utcMs) {
    final dt = DateTime.fromMillisecondsSinceEpoch(
      utcMs + timeConfig.tzOffsetMinutes * StatsTimeConfig.msPerMinute,
      isUtc: true,
    );
    final month = dt.month.toString().padLeft(2, '0');
    final day = dt.day.toString().padLeft(2, '0');
    final hour = dt.hour.toString().padLeft(2, '0');
    final minute = dt.minute.toString().padLeft(2, '0');
    return '${dt.year}-$month-$day $hour:$minute (${timeConfig.formatUtcOffset()})';
  }

  (Color bg, Color fg, String label) _badge(BuildContext context) {
    final appLocalizations = context.appLocalizations;
    final colors = DashboardColors.of(context);
    final scheme = context.colorScheme;

    final currentDelta = delta;
    if (currentDelta != null && currentDelta.totalDeltaBytes != null) {
      final deltaText = TrafficFormatter.formatSignedBytes(
        currentDelta.totalDeltaBytes!,
        unitSystem: unitSystem,
        displayMode: displayMode,
      );
      if (currentDelta.hasAnyReset) {
        return (colors.warnContainer, colors.onWarnContainer, deltaText);
      }
      if (currentDelta.totalDeltaBytes! > 0) {
        return (scheme.primaryContainer, scheme.onPrimaryContainer, deltaText);
      }
      return (colors.tone, scheme.onSurfaceVariant, deltaText);
    }

    if (isBaseline) {
      return (
        colors.okContainer,
        colors.onOkContainer,
        appLocalizations.trafficStatsFirstSample,
      );
    }

    return switch (snapshot.status) {
      SnapshotStatus.ok => (colors.okContainer, colors.onOkContainer, 'OK'),
      SnapshotStatus.partialHeader => (
        colors.warnContainer,
        colors.onWarnContainer,
        'PARTIAL',
      ),
      SnapshotStatus.missingHeader => (
        colors.warnContainer,
        colors.onWarnContainer,
        'NO HEADER',
      ),
      SnapshotStatus.invalidHeader => (
        scheme.errorContainer,
        scheme.onErrorContainer,
        'INVALID',
      ),
      SnapshotStatus.httpError => (
        scheme.errorContainer,
        scheme.onErrorContainer,
        'HTTP ${snapshot.httpStatus ?? ''}',
      ),
      SnapshotStatus.networkError => (
        scheme.errorContainer,
        scheme.onErrorContainer,
        'NETWORK',
      ),
      SnapshotStatus.timeout => (
        scheme.errorContainer,
        scheme.onErrorContainer,
        'TIMEOUT',
      ),
    };
  }

  @override
  Widget build(BuildContext context) {
    final appLocalizations = context.appLocalizations;
    final badge = _badge(context);
    final upText = snapshot.uploadBytes == null
        ? '—'
        : TrafficFormatter.formatBytes(
            snapshot.uploadBytes!,
            unitSystem: unitSystem,
            displayMode: displayMode,
          );
    final downText = snapshot.downloadBytes == null
        ? '—'
        : TrafficFormatter.formatBytes(
            snapshot.downloadBytes!,
            unitSystem: unitSystem,
            displayMode: displayMode,
          );

    final currentDelta = delta;
    final subtitleLine = snapshot.isUsableForTraffic
        ? currentDelta != null
              ? '↑ $upText · ↓ $downText · ${formatElapsedLabel(appLocalizations, currentDelta.durationMs)}'
              : '↑ $upText · ↓ $downText'
        : (snapshot.errorMessage ?? snapshot.status.storageValue);

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: ShapeDecoration(
        color: DashboardColors.of(context).tone,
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
                    _formatTimestamp(snapshot.recordedAtMs),
                    maxLines: 1,
                    style: AppTextStyle.subheadline
                        .of(context, emphasized: true)
                        .toTabular,
                  ),
                ),
              ),
              TonalChip(
                label: badge.$3,
                color: badge.$1,
                foregroundColor: badge.$2,
              ),
            ],
          ),
          const SizedBox(height: 3),
          Text(
            subtitleLine,
            maxLines: 3,
            overflow: TextOverflow.ellipsis,
            style: DashboardText.label(context),
          ),
        ],
      ),
    );
  }
}
