import 'dart:async';
import 'dart:math' as math;

import 'package:fl_clash/common/common.dart';
import 'package:fl_clash/ui/icons/icons.dart';
import 'package:fl_clash/views/dashboard/style.dart';
import 'package:fl_clash/views/dashboard/widgets/card.dart';
import 'package:fl_clash/widgets/widgets.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/stats_time_config.dart';
import '../models/sync_log_entry.dart';
import '../providers/stats_providers.dart';

String _formatDiagTimestamp(
  int utcMs,
  StatsTimeConfig timeConfig, {
  bool withSeconds = true,
}) {
  final dt = DateTime.fromMillisecondsSinceEpoch(
    utcMs + timeConfig.tzOffsetMinutes * StatsTimeConfig.msPerMinute,
    isUtc: true,
  );
  final m = dt.month.toString().padLeft(2, '0');
  final d = dt.day.toString().padLeft(2, '0');
  final hh = dt.hour.toString().padLeft(2, '0');
  final mm = dt.minute.toString().padLeft(2, '0');
  if (!withSeconds) {
    return '$m-$d $hh:$mm';
  }
  final ss = dt.second.toString().padLeft(2, '0');
  return '$m-$d $hh:$mm:$ss';
}

enum _LogFilter { all, success, warning, error }

class SyncStatusCard extends StatelessWidget {
  const SyncStatusCard({
    super.key,
    required this.status,
    required this.timeConfig,
    this.onOpenSettings,
  });

  final SyncStatusSnapshot status;
  final StatsTimeConfig timeConfig;
  final VoidCallback? onOpenSettings;

  (Color bg, Color fg, String label) _wmChip(BuildContext context) {
    final l10n = context.appLocalizations;
    final colors = DashboardColors.of(context);
    final scheme = context.colorScheme;
    return switch (status.workManagerState.toUpperCase()) {
      'ENQUEUED' => (
        colors.okContainer,
        colors.onOkContainer,
        l10n.trafficStatsWmEnqueued,
      ),
      'RUNNING' => (
        scheme.primaryContainer,
        scheme.onPrimaryContainer,
        l10n.trafficStatsWmRunning,
      ),
      'SUCCEEDED' => (
        colors.okContainer,
        colors.onOkContainer,
        l10n.trafficStatsWmSucceeded,
      ),
      'FAILED' || 'BLOCKED' => (
        scheme.errorContainer,
        scheme.onErrorContainer,
        l10n.trafficStatsWmFailed,
      ),
      'CANCELLED' => (
        colors.warnContainer,
        colors.onWarnContainer,
        l10n.trafficStatsWmCancelled,
      ),
      _ => (colors.tone, scheme.onSurfaceVariant, l10n.trafficStatsWmUnknown),
    };
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.appLocalizations;
    final colors = DashboardColors.of(context);
    final scheme = context.colorScheme;
    final wmChip = _wmChip(context);

    final workerText = status.lastWorkerStartAtMs == null
        ? l10n.trafficStatsNotRunYet
        : '${_formatDiagTimestamp(status.lastWorkerStartAtMs!, timeConfig)}'
              '${status.lastWorkerResult != null ? ' · ${status.lastWorkerResult}' : ''}';
    final httpText = status.lastHttpSuccessAtMs == null
        ? l10n.trafficStatsNoDataYet
        : _formatDiagTimestamp(status.lastHttpSuccessAtMs!, timeConfig);
    final attemptText = status.lastAttemptAtMs == null
        ? l10n.trafficStatsNoDataYet
        : _formatDiagTimestamp(status.lastAttemptAtMs!, timeConfig);
    final dataText = status.lastUiUpdatedAtMs == null
        ? l10n.trafficStatsNoDataYet
        : status.pendingCount > 0
        ? '${_formatDiagTimestamp(status.lastUiUpdatedAtMs!, timeConfig, withSeconds: false)} · ${l10n.trafficStatsPendingQueue(status.pendingCount)}'
        : '${_formatDiagTimestamp(status.lastUiUpdatedAtMs!, timeConfig, withSeconds: false)} · ${l10n.trafficStatsSyncedToUi}';

    final nextRunText = status.nextScheduleTimeMillis == null
        ? l10n.trafficStatsNoDataYet
        : status.nextScheduleIsEstimated
        ? l10n.trafficStatsNextRunEstimated(
            _formatDiagTimestamp(
              status.nextScheduleTimeMillis!,
              timeConfig,
              withSeconds: false,
            ),
          )
        : _formatDiagTimestamp(
            status.nextScheduleTimeMillis!,
            timeConfig,
            withSeconds: false,
          );

    return DashboardCard(
      semanticLabel: l10n.trafficStatsSyncStatusTitle,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          DashboardCardHeader(
            glyph: AppGlyphs.sync,
            title: l10n.trafficStatsSyncStatusTitle,
            trailing: <Widget>[
              TonalChip(
                label: wmChip.$3,
                color: wmChip.$1,
                foregroundColor: wmChip.$2,
              ),
            ],
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              TonalChip(
                label:
                    '${l10n.trafficStatsAutoSyncState}: '
                    '${status.autoSyncEnabled ? l10n.enabled : l10n.disabled}',
                color: status.autoSyncEnabled
                    ? colors.okContainer
                    : colors.warnContainer,
                foregroundColor: status.autoSyncEnabled
                    ? colors.onOkContainer
                    : colors.onWarnContainer,
              ),
              TonalChip(
                label: l10n.trafficStatsMinutesUnit(status.intervalMinutes),
                color: colors.tone,
                foregroundColor: scheme.onSurfaceVariant,
              ),
              if (status.subscriptionName != null)
                ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 220),
                  child: TonalChip(
                    label: status.subscriptionName!,
                    color: colors.tone,
                    foregroundColor: scheme.onSurface,
                  ),
                )
              else
                TonalChip(
                  label:
                      '${l10n.trafficStatsTrackedSubsCount}: '
                      '${status.enabledCount}/${status.trackedCount}',
                  color: colors.tone,
                  foregroundColor: scheme.onSurfaceVariant,
                ),
            ],
          ),
          const SizedBox(height: 12),
          IntrinsicHeight(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: 10,
              children: [
                Expanded(
                  child: _StatusMetricTile(
                    label: l10n.trafficStatsLastWorkerRun,
                    value: workerText,
                    colors: colors,
                  ),
                ),
                Expanded(
                  child: _StatusMetricTile(
                    label: l10n.trafficStatsLastHttpSuccess,
                    value: httpText,
                    colors: colors,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 8),
          IntrinsicHeight(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: 10,
              children: [
                Expanded(
                  child: _StatusMetricTile(
                    label: l10n.trafficStatsLastAttempt,
                    value: attemptText,
                    colors: colors,
                  ),
                ),
                Expanded(
                  child: _StatusMetricTile(
                    label: l10n.trafficStatsDataRefreshed,
                    value: dataText,
                    colors: colors,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 10),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            decoration: ShapeDecoration(
              color: colors.tone,
              shape: AppShape.all(AppCorner.md),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: 4,
              children: [
                Text(
                  '${l10n.trafficStatsNextRunLabel}: $nextRunText',
                  style: DashboardText.label(context).toTabular,
                ),
                if (status.nextRetryAtMs != null)
                  Text(
                    '${l10n.trafficStatsNextRetryLabel}: '
                    '${_formatDiagTimestamp(status.nextRetryAtMs!, timeConfig)}',
                    style: DashboardText.label(
                      context,
                    ).toTabular.copyWith(color: colors.onWarnContainer),
                  ),
              ],
            ),
          ),
          if (status.lastErrorMessage != null &&
              status.lastErrorMessage!.trim().isNotEmpty) ...[
            const SizedBox(height: 8),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              decoration: ShapeDecoration(
                color: scheme.errorContainer,
                shape: AppShape.all(AppCorner.md),
              ),
              child: Row(
                spacing: 8,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  GlyphIcon(
                    AppGlyphs.error,
                    size: 16,
                    color: scheme.onErrorContainer,
                  ),
                  Expanded(
                    child: Text(
                      '${l10n.trafficStatsErrorStatus}: ${status.lastErrorMessage}',
                      maxLines: 5,
                      overflow: TextOverflow.ellipsis,
                      style: AppTextStyle.footnote
                          .of(context, emphasized: true)
                          .copyWith(color: scheme.onErrorContainer),
                    ),
                  ),
                ],
              ),
            ),
          ],
          if (status.hasBatteryOrBackgroundRisk) ...[
            const SizedBox(height: 8),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              decoration: ShapeDecoration(
                color: colors.warnContainer,
                shape: AppShape.all(AppCorner.md),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                spacing: 6,
                children: [
                  Row(
                    spacing: 8,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      GlyphIcon(
                        AppGlyphs.warning,
                        size: 16,
                        color: colors.onWarnContainer,
                      ),
                      Expanded(
                        child: Text(
                          l10n.trafficStatsBatteryRiskNotice,
                          style: AppTextStyle.caption1
                              .of(context)
                              .copyWith(color: colors.onWarnContainer),
                        ),
                      ),
                    ],
                  ),
                  if (onOpenSettings != null)
                    Align(
                      alignment: AlignmentDirectional.centerEnd,
                      child: TonalButton(
                        size: TonalButtonSize.compact,
                        glyph: AppGlyphs.settings,
                        label: l10n.trafficStatsSettings,
                        onPressed: onOpenSettings,
                      ),
                    ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _StatusMetricTile extends StatelessWidget {
  const _StatusMetricTile({
    required this.label,
    required this.value,
    required this.colors,
  });

  final String label;
  final String value;
  final DashboardColors colors;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: ShapeDecoration(
        color: colors.tone,
        shape: AppShape.all(AppCorner.lg),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: DashboardText.cardTitle(context),
          ),
          const SizedBox(height: 4),
          Text(
            value,
            maxLines: 3,
            overflow: TextOverflow.ellipsis,
            style: AppTextStyle.footnote
                .of(context, emphasized: true)
                .toTabular,
          ),
        ],
      ),
    );
  }
}

class SyncLogsCard extends ConsumerStatefulWidget {
  const SyncLogsCard({
    super.key,
    required this.logs,
    required this.timeConfig,
    this.subscriptionId,
    this.subscriptionName,
    this.initiallyExpanded = false,
  });

  final List<SyncLogEntry> logs;
  final StatsTimeConfig timeConfig;
  final String? subscriptionId;
  final String? subscriptionName;
  final bool initiallyExpanded;

  @override
  ConsumerState<SyncLogsCard> createState() => _SyncLogsCardState();
}

class _SyncLogsCardState extends ConsumerState<SyncLogsCard> {
  late bool _expanded;
  _LogFilter _filter = _LogFilter.all;

  @override
  void initState() {
    super.initState();
    _expanded = widget.initiallyExpanded;
  }

  List<SyncLogEntry> _filteredLogs() {
    return switch (_filter) {
      _LogFilter.all => widget.logs,
      _LogFilter.success =>
        widget.logs
            .where((e) => e.level == SyncLogLevel.success)
            .toList(growable: false),
      _LogFilter.warning =>
        widget.logs
            .where((e) => e.level == SyncLogLevel.warning)
            .toList(growable: false),
      _LogFilter.error =>
        widget.logs
            .where((e) => e.level == SyncLogLevel.error)
            .toList(growable: false),
    };
  }

  SyncLogLevel? _levelFilterForEnum() {
    return switch (_filter) {
      _LogFilter.all => null,
      _LogFilter.success => SyncLogLevel.success,
      _LogFilter.warning => SyncLogLevel.warning,
      _LogFilter.error => SyncLogLevel.error,
    };
  }

  Future<void> _copyLogs() async {
    final l10n = context.appLocalizations;
    final text = ref
        .read(subscriptionStatsProvider.notifier)
        .formatSyncLogsForCopy(
          subscriptionId: widget.subscriptionId,
          levelFilter: _levelFilterForEnum(),
        );
    await Clipboard.setData(ClipboardData(text: text));
    if (mounted) {
      dialogs.showBanner(l10n.trafficStatsLogsCopied, level: BannerLevel.info);
    }
  }

  Future<void> _clearLogs() async {
    final l10n = context.appLocalizations;
    final confirmed = await dialogs.showMessage(
      title: l10n.trafficStatsLogsClear,
      message: TextSpan(text: l10n.trafficStatsLogsClearConfirm),
      destructive: true,
    );
    if (confirmed == true) {
      await ref
          .read(subscriptionStatsProvider.notifier)
          .clearSyncLogs(subscriptionId: widget.subscriptionId);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.appLocalizations;
    final scheme = context.colorScheme;
    final filtered = _filteredLogs();
    final previewCount = math.min(filtered.length, 10);

    return DashboardCard(
      semanticLabel: l10n.trafficStatsLogsTitle,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            spacing: 4,
            children: [
              GlyphIcon(AppGlyphs.logs, size: 18, color: scheme.primary),
              const SizedBox(width: 4),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      l10n.trafficStatsLogsTitle,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: DashboardText.cardTitle(
                        context,
                      ).copyWith(color: scheme.onSurface),
                    ),
                    Text(
                      l10n.trafficStatsLogsCount(widget.logs.length),
                      maxLines: 1,
                      style: DashboardText.label(context),
                    ),
                  ],
                ),
              ),
              IconButton(
                tooltip: l10n.trafficStatsLogsCopy,
                padding: EdgeInsets.zero,
                style: ButtonStyle.from(
                  minimumSize: const Size.square(36),
                  fixedSize: const Size.square(36),
                  tapTargetSize: TapTargetSize.shrinkWrap,
                ),
                onPressed: widget.logs.isEmpty
                    ? null
                    : () => unawaited(_copyLogs()),
                icon: const GlyphIcon(AppGlyphs.copy, size: 18),
              ),
              IconButton(
                tooltip: l10n.trafficStatsLogsClear,
                padding: EdgeInsets.zero,
                style: ButtonStyle.from(
                  minimumSize: const Size.square(36),
                  fixedSize: const Size.square(36),
                  tapTargetSize: TapTargetSize.shrinkWrap,
                ),
                onPressed: widget.logs.isEmpty
                    ? null
                    : () => unawaited(_clearLogs()),
                icon: const GlyphIcon(AppGlyphs.delete, size: 18),
              ),
              IconButton(
                tooltip: _expanded ? l10n.showLess : l10n.showMore,
                padding: EdgeInsets.zero,
                style: ButtonStyle.from(
                  minimumSize: const Size.square(36),
                  fixedSize: const Size.square(36),
                  tapTargetSize: TapTargetSize.shrinkWrap,
                ),
                onPressed: () => setState(() => _expanded = !_expanded),
                icon: GlyphIcon(
                  _expanded ? AppGlyphs.chevronUp : AppGlyphs.chevronDown,
                  size: 18,
                ),
              ),
            ],
          ),
          if (_expanded) ...[
            const SizedBox(height: 10),
            SegmentedControl<_LogFilter>(
              size: TonalButtonSize.compact,
              stretches: true,
              value: _filter,
              segments: <_LogFilter, String>{
                _LogFilter.all: l10n.trafficStatsLogsFilterAll,
                _LogFilter.success: l10n.trafficStatsLogsFilterSuccess,
                _LogFilter.warning: l10n.trafficStatsLogsFilterWarning,
                _LogFilter.error: l10n.trafficStatsLogsFilterError,
              }.entries.map((e) => (e.key, e.value)).toList(growable: false),
              onChanged: (next) => setState(() => _filter = next),
            ),
            const SizedBox(height: 10),
            if (filtered.isEmpty)
              Text(
                l10n.trafficStatsLogsEmpty,
                style: DashboardText.label(context),
              )
            else ...[
              for (var i = 0; i < previewCount; i++) ...[
                if (i > 0) const SizedBox(height: 6),
                _SyncLogCompactRow(
                  entry: filtered[i],
                  timeConfig: widget.timeConfig,
                  onTap: () => unawaited(
                    showNestedSheet<void>(
                      context,
                      builder: (_) => _SyncLogDetailSheet(
                        entry: filtered[i],
                        timeConfig: widget.timeConfig,
                      ),
                    ),
                  ),
                ),
              ],
              if (filtered.length > previewCount) ...[
                const SizedBox(height: 10),
                Align(
                  alignment: AlignmentDirectional.centerEnd,
                  child: TonalButton(
                    size: TonalButtonSize.compact,
                    glyph: AppGlyphs.logs,
                    label:
                        '${l10n.trafficStatsLogsViewAll} (${filtered.length})',
                    onPressed: () => unawaited(
                      pushNestedPage<void>(
                        context,
                        SyncLogsFullView(
                          logs: widget.logs,
                          timeConfig: widget.timeConfig,
                          subscriptionName: widget.subscriptionName,
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ],
          ],
        ],
      ),
    );
  }
}

class _SyncLogCompactRow extends StatelessWidget {
  const _SyncLogCompactRow({
    required this.entry,
    required this.timeConfig,
    required this.onTap,
  });

  final SyncLogEntry entry;
  final StatsTimeConfig timeConfig;
  final VoidCallback onTap;

  (Color bg, Color fg, Glyph glyph) _levelStyle(BuildContext context) {
    final colors = DashboardColors.of(context);
    final scheme = context.colorScheme;
    return switch (entry.level) {
      SyncLogLevel.success => (
        colors.okContainer,
        colors.onOkContainer,
        AppGlyphs.checkCircle,
      ),
      SyncLogLevel.warning => (
        colors.warnContainer,
        colors.onWarnContainer,
        AppGlyphs.warning,
      ),
      SyncLogLevel.error => (
        scheme.errorContainer,
        scheme.onErrorContainer,
        AppGlyphs.error,
      ),
    };
  }

  @override
  Widget build(BuildContext context) {
    final colors = DashboardColors.of(context);
    final style = _levelStyle(context);
    final ts = _formatDiagTimestamp(entry.timestampMs, timeConfig);
    final subPrefix = entry.subscriptionName != null
        ? '[${entry.subscriptionName}] '
        : '';
    final durationSuffix = entry.durationMs != null
        ? ' (${entry.durationMs}ms)'
        : '';

    return GestureDetector(
      onTap: onTap,
      behavior: HitTestBehavior.opaque,
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        decoration: ShapeDecoration(
          color: colors.tone,
          shape: AppShape.all(AppCorner.md),
        ),
        child: Row(
          spacing: 10,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              padding: const EdgeInsets.all(6),
              decoration: ShapeDecoration(
                color: style.$1,
                shape: AppShape.all(AppCorner.sm),
              ),
              child: GlyphIcon(style.$3, size: 14, color: style.$2),
            ),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SizedBox(
                    width: double.infinity,
                    child: Wrap(
                      spacing: 6,
                      runSpacing: 4,
                      alignment: WrapAlignment.spaceBetween,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Text(
                          ts,
                          maxLines: 1,
                          style: DashboardText.label(context).toTabular,
                        ),
                        TonalChip(
                          label: entry.eventType.storageValue,
                          color: style.$1,
                          foregroundColor: style.$2,
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 3),
                  Text(
                    '$subPrefix${entry.message}$durationSuffix',
                    maxLines: 4,
                    overflow: TextOverflow.ellipsis,
                    style: AppTextStyle.footnote.of(context),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class SyncLogsFullView extends StatefulWidget {
  const SyncLogsFullView({
    super.key,
    required this.logs,
    required this.timeConfig,
    this.subscriptionName,
  });

  final List<SyncLogEntry> logs;
  final StatsTimeConfig timeConfig;
  final String? subscriptionName;

  @override
  State<SyncLogsFullView> createState() => _SyncLogsFullViewState();
}

class _SyncLogsFullViewState extends State<SyncLogsFullView> {
  late final ScrollController _scrollController;
  _LogFilter _filter = _LogFilter.all;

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
    final l10n = context.appLocalizations;
    final filtered = switch (_filter) {
      _LogFilter.all => widget.logs,
      _LogFilter.success =>
        widget.logs
            .where((e) => e.level == SyncLogLevel.success)
            .toList(growable: false),
      _LogFilter.warning =>
        widget.logs
            .where((e) => e.level == SyncLogLevel.warning)
            .toList(growable: false),
      _LogFilter.error =>
        widget.logs
            .where((e) => e.level == SyncLogLevel.error)
            .toList(growable: false),
    };

    return BaseScaffold(
      title: widget.subscriptionName != null
          ? '${l10n.trafficStatsLogsTitle} · ${widget.subscriptionName}'
          : l10n.trafficStatsLogsTitle,
      body: Builder(
        builder: (context) => PrismListView(
          controller: _scrollController,
          itemCount: filtered.length + 1,
          gap: 10,
          padding: context.listInsets.page(
            top: context.contentTopPadding,
            bottom: 24 + context.bottomInset,
          ),
          itemBuilder: (context, index) {
            if (index == 0) {
              return SegmentedControl<_LogFilter>(
                size: TonalButtonSize.compact,
                stretches: true,
                value: _filter,
                segments: <_LogFilter, String>{
                  _LogFilter.all: l10n.trafficStatsLogsFilterAll,
                  _LogFilter.success: l10n.trafficStatsLogsFilterSuccess,
                  _LogFilter.warning: l10n.trafficStatsLogsFilterWarning,
                  _LogFilter.error: l10n.trafficStatsLogsFilterError,
                }.entries.map((e) => (e.key, e.value)).toList(growable: false),
                onChanged: (next) => setState(() => _filter = next),
              );
            }
            final entry = filtered[index - 1];
            return _SyncLogCompactRow(
              entry: entry,
              timeConfig: widget.timeConfig,
              onTap: () => unawaited(
                showNestedSheet<void>(
                  context,
                  builder: (_) => _SyncLogDetailSheet(
                    entry: entry,
                    timeConfig: widget.timeConfig,
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}

class _SyncLogDetailSheet extends StatefulWidget {
  const _SyncLogDetailSheet({required this.entry, required this.timeConfig});

  final SyncLogEntry entry;
  final StatsTimeConfig timeConfig;

  @override
  State<_SyncLogDetailSheet> createState() => _SyncLogDetailSheetState();
}

class _SyncLogDetailSheetState extends State<_SyncLogDetailSheet> {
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
    final l10n = context.appLocalizations;
    final entry = widget.entry;
    final items = <Widget>[
      DecorationListItem(
        title: Text(l10n.trafficStatsLogTime),
        subtitle: Text(
          '${_formatDiagTimestamp(entry.timestampMs, widget.timeConfig)} '
          '(${widget.timeConfig.formatUtcOffset()})',
        ),
      ),
      DecorationListItem(
        title: Text(l10n.trafficStatsLogEvent),
        subtitle: Text(entry.eventType.storageValue),
      ),
      DecorationListItem(
        title: Text(l10n.trafficStatsLogSource),
        subtitle: Text('${entry.source} · ${entry.level.storageValue}'),
      ),
      if (entry.subscriptionName != null)
        DecorationListItem(
          title: Text(l10n.trafficStatsSubName),
          subtitle: Text(entry.subscriptionName!),
        ),
      if (entry.durationMs != null)
        DecorationListItem(
          title: Text(l10n.trafficStatsLogDuration),
          subtitle: Text('${entry.durationMs} ms'),
        ),
      DecorationListItem(
        title: Text(l10n.trafficStatsErrorStatus),
        subtitle: Text(entry.message),
      ),
      if (entry.details != null && entry.details!.trim().isNotEmpty)
        DecorationListItem(
          title: Text(l10n.trafficStatsLogDetailsField),
          subtitle: Text(entry.details!),
        ),
    ];

    return BaseScaffold(
      title: l10n.trafficStatsLogsDetail,
      body: Builder(
        builder: (context) => PrismListView(
          controller: _scrollController,
          itemCount: items.length,
          padding: context.listInsets.page(
            top: context.contentTopPadding,
            bottom: 24 + context.bottomInset,
          ),
          itemBuilder: (context, index) => ItemPositionProvider(
            position: ItemPosition.get(index, items.length),
            child: items[index],
          ),
        ),
      ),
    );
  }
}
