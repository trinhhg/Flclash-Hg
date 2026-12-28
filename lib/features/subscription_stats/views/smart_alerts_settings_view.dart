import 'dart:async';

import 'package:fl_clash/common/common.dart';
import 'package:fl_clash/ui/icons/icons.dart';
import 'package:fl_clash/widgets/widgets.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/stats_global_settings.dart';
import '../providers/stats_providers.dart';

class SmartAlertsSettingsView extends ConsumerStatefulWidget {
  const SmartAlertsSettingsView({super.key});

  @override
  ConsumerState<SmartAlertsSettingsView> createState() =>
      _SmartAlertsSettingsViewState();
}

class _SmartAlertsSettingsViewState
    extends ConsumerState<SmartAlertsSettingsView> {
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

  String _formatMinute(int totalMinutes) {
    final h = (totalMinutes ~/ 60).toString().padLeft(2, '0');
    final m = (totalMinutes % 60).toString().padLeft(2, '0');
    return '$h:$m';
  }

  int? _parseMinute(String input) {
    final match = RegExp(r'^(\d{1,2}):(\d{2})$').firstMatch(input.trim());
    if (match == null) return null;
    final h = int.tryParse(match.group(1)!);
    final m = int.tryParse(match.group(2)!);
    if (h == null || m == null || h < 0 || h > 23 || m < 0 || m > 59) {
      return null;
    }
    return h * 60 + m;
  }

  Future<void> _pickQuietTime({
    required StatsGlobalSettings settings,
    required bool isStart,
  }) async {
    final l10n = context.appLocalizations;
    final current = isStart
        ? settings.quietHoursStartMinute
        : settings.quietHoursEndMinute;
    final raw = await dialogs.showCommonDialog<String>(
      child: InputDialog(
        title: isStart
            ? l10n.trafficStatsQuietStart
            : l10n.trafficStatsQuietEnd,
        value: _formatMinute(current),
        keyboardType: TextInputType.datetime,
        validator: (value) {
          if (_parseMinute(value ?? '') == null) {
            return l10n.trafficStatsInvalidDayStart;
          }
          return null;
        },
      ),
    );
    final parsed = _parseMinute(raw ?? '');
    if (parsed != null) {
      await _update(
        isStart
            ? settings.copyWith(quietHoursStartMinute: parsed)
            : settings.copyWith(quietHoursEndMinute: parsed),
      );
    }
  }

  Future<void> _pickSpikeThreshold(StatsGlobalSettings settings) async {
    final l10n = context.appLocalizations;
    final raw = await dialogs.showCommonDialog<String>(
      child: InputDialog(
        title: l10n.trafficStatsSpikeThreshold,
        value: '${settings.spikeAlertGbPerHour}',
        suffixText: 'GB/h',
        keyboardType: const TextInputType.numberWithOptions(decimal: true),
        validator: (value) {
          final parsed = double.tryParse((value ?? '').replaceAll(',', '.'));
          if (parsed == null || parsed <= 0) {
            return l10n.required;
          }
          return null;
        },
      ),
    );
    final parsed = double.tryParse((raw ?? '').replaceAll(',', '.'));
    if (parsed != null && parsed > 0) {
      await _update(settings.copyWith(spikeAlertGbPerHour: parsed));
    }
  }

  Future<void> _pickExpiryDays(StatsGlobalSettings settings) async {
    final l10n = context.appLocalizations;
    final raw = await dialogs.showCommonDialog<String>(
      child: InputDialog(
        title: l10n.trafficStatsExpiryAlertDays,
        value: '${settings.expiryAlertDays}',
        keyboardType: TextInputType.number,
        inputFormatters: [FilteringTextInputFormatter.digitsOnly],
        validator: (value) {
          final parsed = int.tryParse(value ?? '');
          if (parsed == null || parsed < 1) {
            return l10n.required;
          }
          return null;
        },
      ),
    );
    final parsed = int.tryParse(raw ?? '');
    if (parsed != null && parsed >= 1) {
      await _update(settings.copyWith(expiryAlertDays: parsed));
    }
  }

  Future<void> _setAllSmartAlerts(bool enabled) async {
    await ref
        .read(subscriptionStatsProvider.notifier)
        .updateAllSubscriptions(
          (sub) => sub.copyWith(smartAlertsEnabled: enabled),
          reason: 'smart_alerts_batch_updated',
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
    final allAlertsEnabled =
        subscriptions.isNotEmpty &&
        subscriptions.every((s) => s.smartAlertsEnabled);
    const presetThresholds = <int>[75, 80, 85, 90, 95, 98];

    final sections = <Widget>[
      generateSection(
        title: l10n.trafficStatsApplyAllSection,
        items: [
          ListItem.toggle(
            leading: const GlyphIcon(AppGlyphs.warning),
            title: Text(l10n.trafficStatsSmartAlertsMaster),
            subtitle: Text(l10n.trafficStatsSmartAlertsDesc),
            value: settings.smartAlertsEnabled,
            onChanged: (v) =>
                unawaited(_update(settings.copyWith(smartAlertsEnabled: v))),
          ),
          if (subscriptions.isNotEmpty)
            ListItem.toggle(
              leading: const GlyphIcon(AppGlyphs.checkCircle),
              title: Text(
                l10n.trafficStatsSmartAlertsAll,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
              value: allAlertsEnabled,
              onChanged: (v) => unawaited(_setAllSmartAlerts(v)),
            ),
        ],
      ),
      generateSection(
        title: l10n.trafficStatsQuotaAlert,
        items: [
          ListItem.toggle(
            leading: const GlyphIcon(AppGlyphs.dataUsage),
            title: Text(l10n.trafficStatsQuotaAlert),
            value: settings.quotaAlertEnabled,
            onChanged: (v) =>
                unawaited(_update(settings.copyWith(quotaAlertEnabled: v))),
          ),
          ListItem(
            title: Text(l10n.trafficStatsQuotaThresholds),
            subtitle: Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final pct in presetThresholds)
                    Chip(
                      label: '$pct%',
                      selected: settings.quotaAlertThresholds.contains(pct),
                      onPressed: () {
                        final next = settings.quotaAlertThresholds.toSet();
                        if (next.contains(pct)) {
                          if (next.length > 1) {
                            next.remove(pct);
                          }
                        } else {
                          next.add(pct);
                        }
                        unawaited(
                          _update(
                            settings.copyWith(
                              quotaAlertThresholds: next.toList()..sort(),
                            ),
                          ),
                        );
                      },
                    ),
                ],
              ),
            ),
          ),
        ],
      ),
      generateSection(
        items: [
          ListItem.toggle(
            leading: const GlyphIcon(AppGlyphs.clock),
            title: Text(l10n.trafficStatsExpiryAlert),
            value: settings.expiryAlertEnabled,
            onChanged: (v) =>
                unawaited(_update(settings.copyWith(expiryAlertEnabled: v))),
          ),
          ListItem(
            leading: const GlyphIcon(AppGlyphs.sliders),
            title: Text(l10n.trafficStatsExpiryAlertDays),
            trailing: Text(l10n.trafficStatsDaysUnit(settings.expiryAlertDays)),
            onTap: () => unawaited(_pickExpiryDays(settings)),
          ),
          ListItem.toggle(
            leading: const GlyphIcon(AppGlyphs.bolt),
            title: Text(l10n.trafficStatsSpikeAlert),
            value: settings.spikeAlertEnabled,
            onChanged: (v) =>
                unawaited(_update(settings.copyWith(spikeAlertEnabled: v))),
          ),
          ListItem(
            leading: const GlyphIcon(AppGlyphs.speed),
            title: Text(l10n.trafficStatsSpikeThreshold),
            trailing: Text('${settings.spikeAlertGbPerHour} GB/h'),
            onTap: () => unawaited(_pickSpikeThreshold(settings)),
          ),
          ListItem.toggle(
            leading: const GlyphIcon(AppGlyphs.error),
            title: Text(l10n.trafficStatsRevokedAlert),
            value: settings.revokedAlertEnabled,
            onChanged: (v) =>
                unawaited(_update(settings.copyWith(revokedAlertEnabled: v))),
          ),
        ],
      ),
      generateSection(
        title: l10n.trafficStatsQuietHours,
        items: [
          ListItem.toggle(
            leading: const GlyphIcon(AppGlyphs.clock),
            title: Text(l10n.trafficStatsQuietHours),
            subtitle: Text(l10n.trafficStatsQuietHoursDesc),
            value: settings.quietHoursEnabled,
            onChanged: (v) =>
                unawaited(_update(settings.copyWith(quietHoursEnabled: v))),
          ),
          ListItem(
            leading: const GlyphIcon(AppGlyphs.edit),
            title: Text(l10n.trafficStatsQuietStart),
            trailing: Text(_formatMinute(settings.quietHoursStartMinute)),
            onTap: () =>
                unawaited(_pickQuietTime(settings: settings, isStart: true)),
          ),
          ListItem(
            leading: const GlyphIcon(AppGlyphs.edit),
            title: Text(l10n.trafficStatsQuietEnd),
            trailing: Text(_formatMinute(settings.quietHoursEndMinute)),
            onTap: () =>
                unawaited(_pickQuietTime(settings: settings, isStart: false)),
          ),
          ListItem.toggle(
            leading: const GlyphIcon(AppGlyphs.warning),
            title: Text(l10n.trafficStatsQuietAllowCritical),
            value: settings.quietHoursAllowCritical,
            onChanged: (v) => unawaited(
              _update(settings.copyWith(quietHoursAllowCritical: v)),
            ),
          ),
        ],
      ),
      if (subscriptions.isNotEmpty)
        generateSection(
          title: l10n.trafficStatsPerSourceSection,
          items: [
            for (final sub in subscriptions)
              ListItem.toggle(
                leading: GlyphIcon(
                  AppGlyphs.dataUsage,
                  color: sub.smartAlertsEnabled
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
                value: sub.smartAlertsEnabled,
                onChanged: (v) => unawaited(
                  ref
                      .read(subscriptionStatsProvider.notifier)
                      .updateSubscription(sub.copyWith(smartAlertsEnabled: v)),
                ),
              ),
          ],
        ),
    ];

    return BaseScaffold(
      title: l10n.trafficStatsSmartAlerts,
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
