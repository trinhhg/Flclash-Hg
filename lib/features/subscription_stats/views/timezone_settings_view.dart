import 'dart:async';

import 'package:fl_clash/common/common.dart';
import 'package:fl_clash/ui/icons/icons.dart';
import 'package:fl_clash/widgets/widgets.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/stats_global_settings.dart';
import '../models/stats_time_config.dart';
import '../providers/stats_providers.dart';

class TimezoneSettingsView extends ConsumerStatefulWidget {
  const TimezoneSettingsView({super.key});

  @override
  ConsumerState<TimezoneSettingsView> createState() =>
      _TimezoneSettingsViewState();
}

class _TimezoneSettingsViewState extends ConsumerState<TimezoneSettingsView> {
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

  Future<void> _update(StatsGlobalSettings next) async {
    await ref
        .read(subscriptionStatsProvider.notifier)
        .updateGlobalSettings(next);
  }

  int? _parseDayStartMinutes(String input) {
    final match = RegExp(r'^(\d{1,2}):(\d{2})$').firstMatch(input.trim());
    if (match == null) {
      return null;
    }
    final h = int.tryParse(match.group(1)!);
    final m = int.tryParse(match.group(2)!);
    if (h == null || m == null || h < 0 || h > 23 || m < 0 || m > 59) {
      return null;
    }
    return h * 60 + m;
  }

  Future<void> _pickDayStart(StatsGlobalSettings settings) async {
    final l10n = context.appLocalizations;
    final current = settings.timeConfig.formatDayStart();
    final raw = await dialogs.showCommonDialog<String>(
      child: InputDialog(
        title: l10n.trafficStatsDayStart,
        value: current,
        keyboardType: TextInputType.datetime,
        validator: (value) {
          if (_parseDayStartMinutes(value ?? '') == null) {
            return l10n.trafficStatsInvalidDayStart;
          }
          return null;
        },
      ),
    );
    final parsed = _parseDayStartMinutes(raw ?? '');
    if (parsed != null) {
      await _update(settings.copyWith(dayStartMinute: parsed));
    }
  }

  Future<void> _resetAllToDefaultTimezone() async {
    await ref
        .read(subscriptionStatsProvider.notifier)
        .updateAllSubscriptions(
          (sub) => sub.copyWith(
            clearTzOffsetOverride: true,
            clearDayStartOverride: true,
          ),
          recomputeStatKeys: true,
          reason: 'timezone_reset_all',
        );
    if (mounted) {
      dialogs.showBanner(
        context.appLocalizations.trafficStatsAppliedToAllBanner,
        level: BannerLevel.success,
      );
    }
  }

  String _formatOffset(int offset) {
    return StatsTimeConfig.validated(tzOffsetMinutes: offset).formatUtcOffset();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.appLocalizations;
    final state = ref.watch(subscriptionStatsProvider);
    final settings = state.settings;
    final subscriptions = state.subscriptions;
    final globalOffsets = {
      ...StatsTimeConfig.commonOffsets,
      settings.tzOffsetMinutes,
    }.toList()..sort();
    final subOffsets = <int?>[null, ...globalOffsets];

    final sections = <Widget>[
      generateSection(
        title: l10n.trafficStatsApplyAllSection,
        items: [
          ListItem<int>.options(
            leading: const GlyphIcon(AppGlyphs.clock),
            title: Text(l10n.trafficStatsTimezone),
            subtitle: Text(
              l10n.trafficStatsTimezoneDesc,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
            options: globalOffsets,
            value: settings.tzOffsetMinutes,
            textBuilder: _formatOffset,
            onChanged: (offset) =>
                unawaited(_update(settings.copyWith(tzOffsetMinutes: offset))),
          ),
          ListItem(
            leading: const GlyphIcon(AppGlyphs.edit),
            title: Text(l10n.trafficStatsDayStart),
            trailing: Text(settings.timeConfig.formatDayStart()),
            onTap: () => unawaited(_pickDayStart(settings)),
          ),
          if (subscriptions.isNotEmpty)
            ListItem(
              leading: GlyphIcon(
                AppGlyphs.checkCircle,
                color: context.colorScheme.primary,
              ),
              title: Text(
                l10n.trafficStatsApplyTzAll,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
              subtitle: Text(
                '${_formatOffset(settings.tzOffsetMinutes)} · ${settings.timeConfig.formatDayStart()}',
              ),
              onTap: () => unawaited(_resetAllToDefaultTimezone()),
            ),
        ],
      ),
      if (subscriptions.isNotEmpty)
        generateSection(
          title: l10n.trafficStatsPerSourceSection,
          items: [
            for (final sub in subscriptions)
              ListItem<int?>.options(
                leading: GlyphIcon(
                  AppGlyphs.dataUsage,
                  color: sub.tzOffsetMinutesOverride != null
                      ? context.colorScheme.primary
                      : context.colorScheme.onSurfaceVariant,
                ),
                title: Text(
                  sub.name,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
                subtitle:
                    sub.providerName != null && sub.providerName!.isNotEmpty
                    ? Text(
                        sub.providerName!,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      )
                    : null,
                options: subOffsets,
                value: sub.tzOffsetMinutesOverride,
                textBuilder: (offset) => offset == null
                    ? l10n.trafficStatsUsingDefault(
                        _formatOffset(settings.tzOffsetMinutes),
                      )
                    : _formatOffset(offset),
                onChanged: (offset) => unawaited(
                  ref
                      .read(subscriptionStatsProvider.notifier)
                      .updateSubscription(
                        sub.copyWith(
                          tzOffsetMinutesOverride: offset,
                          clearTzOffsetOverride: offset == null,
                        ),
                      ),
                ),
              ),
          ],
        ),
    ];

    return BaseScaffold(
      title: l10n.trafficStatsTimezoneTitle,
      body: Builder(
        builder: (context) => PrismListView(
          controller: _scrollController,
          itemCount: sections.length,
          padding: context.listInsets.page(
            top: context.sectionsTopPadding,
            bottom: 24 + context.bottomInset,
          ),
          itemBuilder: (_, index) => sections[index],
        ),
      ),
    );
  }
}
