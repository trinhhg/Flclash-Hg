import 'package:fl_clash/common/common.dart';
import 'package:fl_clash/views/dashboard/style.dart';
import 'package:fl_clash/widgets/widgets.dart';
import 'package:flutter/widgets.dart';

import '../models/header_snapshot.dart';
import '../models/stats_time_config.dart';

class SnapshotHistoryView extends StatefulWidget {
  const SnapshotHistoryView({
    super.key,
    required this.subscriptionName,
    required this.snapshots,
    required this.timeConfig,
    required this.unitSystem,
  });

  final String subscriptionName;
  final List<HeaderSnapshot> snapshots;
  final StatsTimeConfig timeConfig;
  final TrafficUnitSystem unitSystem;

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

    return BaseScaffold(
      title:
          '${appLocalizations.trafficStatsHistory} · ${widget.subscriptionName}',
      body: PrismListView(
        controller: _scrollController,
        itemCount: ordered.length,
        padding: context.listInsets.page(
          top: context.sectionsTopPadding,
          bottom: 24 + context.bottomInset,
        ),
        itemBuilder: (context, index) {
          final snapshot = ordered[index];
          return SnapshotRowTile(
            position: ItemPosition.get(index, ordered.length),
            snapshot: snapshot,
            timeConfig: widget.timeConfig,
            unitSystem: widget.unitSystem,
          );
        },
      ),
    );
  }
}

class SnapshotRowTile extends StatelessWidget {
  const SnapshotRowTile({
    super.key,
    required this.position,
    required this.snapshot,
    required this.timeConfig,
    required this.unitSystem,
  });

  final ItemPosition position;
  final HeaderSnapshot snapshot;
  final StatsTimeConfig timeConfig;
  final TrafficUnitSystem unitSystem;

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

  (Color bg, Color fg, String label) _statusBadge(BuildContext context) {
    final colors = DashboardColors.of(context);
    final scheme = context.colorScheme;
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
    final badge = _statusBadge(context);
    final upText = snapshot.uploadBytes == null
        ? '—'
        : TrafficFormatter.formatBytes(
            snapshot.uploadBytes!,
            unitSystem: unitSystem,
          );
    final downText = snapshot.downloadBytes == null
        ? '—'
        : TrafficFormatter.formatBytes(
            snapshot.downloadBytes!,
            unitSystem: unitSystem,
          );

    final subtitleLine = snapshot.isUsableForTraffic
        ? '${appLocalizations.upload}: $upText  ·  ${appLocalizations.download}: $downText'
        : (snapshot.errorMessage ?? snapshot.status.storageValue);

    return ItemPositionProvider(
      position: position,
      child: DecorationListItem(
        title: Row(
          spacing: 8,
          children: [
            Expanded(
              child: Text(
                _formatTimestamp(snapshot.recordedAtMs),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: AppTextStyle.subheadline
                    .of(context, emphasized: true)
                    .toTabular,
              ),
            ),
            TonalChip(
              label: badge.$3,
              color: badge.$1,
              foregroundColor: badge.$2,
            ),
          ],
        ),
        subtitle: Text(
          subtitleLine,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: DashboardText.label(context),
        ),
      ),
    );
  }
}
