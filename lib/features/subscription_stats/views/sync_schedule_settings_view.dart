import 'dart:async';

import 'package:fl_clash/common/common.dart';
import 'package:fl_clash/ui/icons/icons.dart';
import 'package:fl_clash/widgets/widgets.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/stats_global_settings.dart';
import '../providers/stats_providers.dart';

class SyncScheduleSettingsView extends ConsumerStatefulWidget {
  const SyncScheduleSettingsView({super.key});

  @override
  ConsumerState<SyncScheduleSettingsView> createState() =>
      _SyncScheduleSettingsViewState();
}

class _SyncScheduleSettingsViewState
    extends ConsumerState<SyncScheduleSettingsView> {
  static const _intervalPresets = <int>[15, 30, 60, 120, 240];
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

  Future<void> _pickCustomInterval(StatsGlobalSettings settings) async {
    final l10n = context.appLocalizations;
    final raw = await dialogs.showCommonDialog<String>(
      child: InputDialog(
        title: l10n.trafficStatsCustomInterval,
        value: '${settings.defaultIntervalMinutes}',
        suffixText: 'min',
        keyboardType: TextInputType.number,
        inputFormatters: [FilteringTextInputFormatter.digitsOnly],
        validator: (value) {
          final parsed = int.tryParse(value ?? '');
          if (parsed == null || parsed < 15) {
            return l10n.trafficStatsInvalidInterval;
          }
          return null;
        },
      ),
    );
    final minutes = int.tryParse(raw ?? '');
    if (minutes != null && minutes >= 15) {
      await _update(settings.copyWith(defaultIntervalMinutes: minutes));
    }
  }

  Future<void> _applyIntervalToAll(int minutes) async {
    await ref
        .read(subscriptionStatsProvider.notifier)
        .updateAllSubscriptions(
          (sub) => sub.copyWith(intervalMinutes: minutes),
          reason: 'interval_applied_all',
        );
    if (mounted) {
      dialogs.showBanner(
        context.appLocalizations.trafficStatsAppliedToAllBanner,
        level: BannerLevel.success,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.appLocalizations;
    final state = ref.watch(subscriptionStatsProvider);
    final settings = state.settings;
    final subscriptions = state.subscriptions;
    final batteryIgnored = state.batteryOptimizationIgnored;

    final globalOptions = {
      ..._intervalPresets,
      settings.defaultIntervalMinutes,
    }.toList()..sort();

    final sections = <Widget>[
      generateSection(
        title: l10n.trafficStatsApplyAllSection,
        items: [
          ListItem.toggle(
            leading: const GlyphIcon(AppGlyphs.sync),
            title: Text(
              l10n.trafficStatsAutoSync,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
            subtitle: Text(
              l10n.trafficStatsAutoSyncDesc,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
            value: settings.autoSyncEnabled,
            onChanged: (v) =>
                unawaited(_update(settings.copyWith(autoSyncEnabled: v))),
          ),
          ListItem<int>.options(
            leading: const GlyphIcon(AppGlyphs.clock),
            title: Text(l10n.trafficStatsInterval),
            options: globalOptions,
            value: settings.defaultIntervalMinutes,
            textBuilder: (m) => l10n.trafficStatsMinutesUnit(m),
            onChanged: (m) => unawaited(
              _update(settings.copyWith(defaultIntervalMinutes: m)),
            ),
          ),
          ListItem(
            leading: const GlyphIcon(AppGlyphs.sliders),
            title: Text(l10n.trafficStatsCustomInterval),
            trailing: Text(
              l10n.trafficStatsMinutesUnit(settings.defaultIntervalMinutes),
            ),
            onTap: () => unawaited(_pickCustomInterval(settings)),
          ),
          if (subscriptions.isNotEmpty)
            ListItem(
              leading: GlyphIcon(
                AppGlyphs.checkCircle,
                color: context.colorScheme.primary,
              ),
              title: Text(
                l10n.trafficStatsApplyIntervalAll,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
              subtitle: Text(
                l10n.trafficStatsMinutesUnit(settings.defaultIntervalMinutes),
              ),
              onTap: () => unawaited(
                _applyIntervalToAll(settings.defaultIntervalMinutes),
              ),
            ),
        ],
      ),
      if (system.isAndroid)
        generateSection(
          items: [
            ListItem.toggle(
              leading: const GlyphIcon(AppGlyphs.clock),
              title: Text(
                l10n.trafficStatsExactAlarmTitle,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
              subtitle: Text(
                l10n.trafficStatsExactAlarmDesc,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
              value: settings.exactAlarmEnabled,
              onChanged: (v) =>
                  unawaited(_update(settings.copyWith(exactAlarmEnabled: v))),
            ),
            if (settings.exactAlarmEnabled)
              ListItem(
                leading: const GlyphIcon(AppGlyphs.lock),
                title: Text(
                  l10n.trafficStatsExactAlarmPermTitle,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
                subtitle: Text(
                  state.scheduleStatus['canScheduleExactAlarms'] == true
                      ? l10n.trafficStatsExactAlarmPermGranted
                      : l10n.trafficStatsExactAlarmPermDenied,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
                trailing: state.scheduleStatus['canScheduleExactAlarms'] == true
                    ? GlyphIcon(
                        AppGlyphs.checkCircle,
                        color: context.colorScheme.success,
                      )
                    : TonalButton(
                        size: TonalButtonSize.compact,
                        label: l10n.trafficStatsExactAlarmPermAction,
                        onPressed: () => unawaited(
                          ref
                              .read(subscriptionStatsProvider.notifier)
                              .requestExactAlarmPermission(),
                        ),
                      ),
                onTap: state.scheduleStatus['canScheduleExactAlarms'] == true
                    ? null
                    : () => unawaited(
                        ref
                            .read(subscriptionStatsProvider.notifier)
                            .requestExactAlarmPermission(),
                      ),
              ),
            ListItem(
              leading: const GlyphIcon(AppGlyphs.bolt),
              title: Text(
                l10n.trafficStatsBatteryOpt,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
              subtitle: Text(
                batteryIgnored == true
                    ? l10n.trafficStatsBatteryOptIgnored
                    : l10n.trafficStatsBatteryOptRestricted,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
              trailing: batteryIgnored == true
                  ? GlyphIcon(
                      AppGlyphs.checkCircle,
                      color: context.colorScheme.success,
                    )
                  : TonalButton(
                      size: TonalButtonSize.compact,
                      label: l10n.trafficStatsBatteryOptAction,
                      onPressed: () => unawaited(
                        ref
                            .read(subscriptionStatsProvider.notifier)
                            .requestIgnoreBatteryOptimizations(),
                      ),
                    ),
              onTap: batteryIgnored == true
                  ? null
                  : () => unawaited(
                      ref
                          .read(subscriptionStatsProvider.notifier)
                          .requestIgnoreBatteryOptimizations(),
                    ),
            ),
          ],
        ),
      if (subscriptions.isNotEmpty)
        generateSection(
          title: l10n.trafficStatsPerSourceSection,
          items: [
            for (final sub in subscriptions)
              ListItem<int>.options(
                leading: GlyphIcon(
                  AppGlyphs.dataUsage,
                  color: sub.enabled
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
                options: {
                  ..._intervalPresets,
                  settings.defaultIntervalMinutes,
                  sub.intervalMinutes,
                }.toList()..sort(),
                value: sub.intervalMinutes,
                textBuilder: (m) => l10n.trafficStatsMinutesUnit(m),
                onChanged: (m) => unawaited(
                  ref
                      .read(subscriptionStatsProvider.notifier)
                      .updateSubscription(sub.copyWith(intervalMinutes: m)),
                ),
              ),
          ],
        ),
    ];

    return BaseScaffold(
      title: l10n.trafficStatsSyncScheduleTitle,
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
