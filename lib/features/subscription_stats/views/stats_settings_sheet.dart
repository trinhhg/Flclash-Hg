import 'dart:async';
import 'dart:convert';

import 'package:fl_clash/common/common.dart';
import 'package:fl_clash/ui/icons/icons.dart';
import 'package:fl_clash/widgets/widgets.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/stats_global_settings.dart';
import '../models/stats_time_config.dart';
import '../parser/subscription_header_parser.dart';
import '../providers/stats_providers.dart';

class StatsSettingsSheet extends ConsumerStatefulWidget {
  const StatsSettingsSheet({super.key});

  @override
  ConsumerState<StatsSettingsSheet> createState() => _StatsSettingsSheetState();
}

class _StatsSettingsSheetState extends ConsumerState<StatsSettingsSheet> {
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

  Future<void> _updateSettings(StatsGlobalSettings next) async {
    try {
      await ref
          .read(subscriptionStatsProvider.notifier)
          .updateGlobalSettings(next);
    } catch (e) {
      if (mounted) {
        await dialogs.showAlert(
          title: context.appLocalizations.error,
          message: TextSpan(
            text: SubscriptionHeaderParser.sanitizeErrorMessage(e.toString()),
          ),
        );
      }
    }
  }

  Future<void> _pickCustomInterval(StatsGlobalSettings settings) async {
    final appLocalizations = context.appLocalizations;
    final raw = await dialogs.showCommonDialog<String>(
      child: InputDialog(
        title: appLocalizations.trafficStatsCustomInterval,
        value: '${settings.defaultIntervalMinutes}',
        suffixText: 'min',
        keyboardType: TextInputType.number,
        inputFormatters: [FilteringTextInputFormatter.digitsOnly],
        validator: (value) {
          final parsed = int.tryParse(value ?? '');
          if (parsed == null || parsed < 15) {
            return appLocalizations.trafficStatsInvalidInterval;
          }
          return null;
        },
      ),
    );
    final minutes = int.tryParse(raw ?? '');
    if (minutes != null && minutes >= 15) {
      await _updateSettings(settings.copyWith(defaultIntervalMinutes: minutes));
    }
  }

  Future<void> _pickDayStart(StatsGlobalSettings settings) async {
    final appLocalizations = context.appLocalizations;
    final current = settings.timeConfig.formatDayStart();
    final raw = await dialogs.showCommonDialog<String>(
      child: InputDialog(
        title: appLocalizations.trafficStatsDayStart,
        value: current,
        keyboardType: TextInputType.datetime,
        validator: (value) {
          if (_parseDayStartMinutes(value ?? '') == null) {
            return appLocalizations.trafficStatsInvalidDayStart;
          }
          return null;
        },
      ),
    );
    final parsed = _parseDayStartMinutes(raw ?? '');
    if (parsed != null) {
      await _updateSettings(settings.copyWith(dayStartMinute: parsed));
    }
  }

  Future<void> _exportBackup() async {
    final appLocalizations = context.appLocalizations;
    try {
      final jsonText = await ref
          .read(subscriptionStatsProvider.notifier)
          .exportBackupJson();
      final bytes = Uint8List.fromList(utf8.encode(jsonText));
      final now = DateTime.now();
      final stamp =
          '${now.year}${now.month.toString().padLeft(2, '0')}${now.day.toString().padLeft(2, '0')}_'
          '${now.hour.toString().padLeft(2, '0')}${now.minute.toString().padLeft(2, '0')}';
      final fileName = 'flclash_hg_stats_$stamp.json';
      final saved = await picker.saveFile(fileName, bytes);
      if (saved != null && mounted) {
        await dialogs.showAlert(
          title: appLocalizations.trafficStatsBackupSection,
          message: TextSpan(text: appLocalizations.trafficStatsCopiedBackup),
        );
      }
    } catch (e) {
      if (mounted) {
        await dialogs.showAlert(
          title: appLocalizations.error,
          message: TextSpan(
            text: SubscriptionHeaderParser.sanitizeErrorMessage(e.toString()),
          ),
        );
      }
    }
  }

  Future<void> _importBackup() async {
    final appLocalizations = context.appLocalizations;
    final picked = await picker.pickerFile();
    if (picked == null) {
      return;
    }
    try {
      final bytes = await picked.readBytes();
      final raw = utf8.decode(bytes);
      final imported = await ref
          .read(subscriptionStatsProvider.notifier)
          .importBackupJson(raw.trim());
      if (mounted) {
        await dialogs.showAlert(
          title: appLocalizations.trafficStatsBackupSection,
          message: TextSpan(
            text: appLocalizations.trafficStatsImportedCount(imported),
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        await dialogs.showAlert(
          title: appLocalizations.error,
          message: TextSpan(
            text: SubscriptionHeaderParser.sanitizeErrorMessage(e.toString()),
          ),
        );
      }
    }
  }

  Future<void> _pickCustomLogRetention(StatsGlobalSettings settings) async {
    final appLocalizations = context.appLocalizations;
    final raw = await dialogs.showCommonDialog<String>(
      child: InputDialog(
        title: appLocalizations.trafficStatsCustomLogRetention,
        value: '${settings.syncLogRetentionHours}',
        suffixText: 'h',
        keyboardType: TextInputType.number,
        inputFormatters: [FilteringTextInputFormatter.digitsOnly],
        validator: (value) {
          final parsed = int.tryParse(value ?? '');
          if (parsed == null || parsed < 1) {
            return appLocalizations.trafficStatsInvalidHours;
          }
          return null;
        },
      ),
    );
    final hours = int.tryParse(raw ?? '');
    if (hours != null && hours >= 1) {
      await _updateSettings(settings.copyWith(syncLogRetentionHours: hours));
    }
  }

  Future<void> _sendTestNotification() async {
    final appLocalizations = context.appLocalizations;
    final res = await ref
        .read(subscriptionStatsProvider.notifier)
        .sendTestNotification();
    if (!mounted) {
      return;
    }
    final sent = res['sent'] == true;
    final reason = (res['reason'] as String?) ?? appLocalizations.error;
    dialogs.showBanner(
      sent
          ? appLocalizations.trafficStatsTestNotificationSent
          : appLocalizations.trafficStatsTestNotificationFailed(reason),
      level: sent ? BannerLevel.success : BannerLevel.warning,
    );
  }

  String _formatLogRetentionLabel(BuildContext context, int hours) {
    final appLocalizations = context.appLocalizations;
    if (hours >= 24 && hours % 24 == 0) {
      return appLocalizations.trafficStatsDaysUnit(hours ~/ 24);
    }
    return appLocalizations.trafficStatsHoursUnit(hours);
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

  @override
  Widget build(BuildContext context) {
    final appLocalizations = context.appLocalizations;
    final state = ref.watch(subscriptionStatsProvider);
    final settings = state.settings;
    final batteryIgnored = state.batteryOptimizationIgnored;
    const intervalPresets = <int>[15, 30, 60, 120, 240];
    const retentionPresets = <int>[30, 90, 180, 365];
    const logRetentionPresets = <int>[6, 12, 24, 72, 168, 336, 720];

    final sections = <Widget>[
      generateSection(
        items: [
          ListItem.toggle(
            leading: const GlyphIcon(AppGlyphs.sync),
            title: Text(appLocalizations.trafficStatsAutoSync),
            subtitle: Text(appLocalizations.trafficStatsAutoSyncDesc),
            value: settings.autoSyncEnabled,
            onChanged: (value) => unawaited(
              _updateSettings(settings.copyWith(autoSyncEnabled: value)),
            ),
          ),
          ListItem<int>.options(
            leading: const GlyphIcon(AppGlyphs.clock),
            title: Text(appLocalizations.trafficStatsInterval),
            options: {
              ...intervalPresets,
              settings.defaultIntervalMinutes,
            }.toList()..sort(),
            value: settings.defaultIntervalMinutes,
            textBuilder: (m) => appLocalizations.trafficStatsMinutesUnit(m),
            onChanged: (m) => unawaited(
              _updateSettings(settings.copyWith(defaultIntervalMinutes: m)),
            ),
          ),
          ListItem(
            leading: const GlyphIcon(AppGlyphs.sliders),
            title: Text(appLocalizations.trafficStatsCustomInterval),
            trailing: Text(
              appLocalizations.trafficStatsMinutesUnit(
                settings.defaultIntervalMinutes,
              ),
            ),
            onTap: () => unawaited(_pickCustomInterval(settings)),
          ),
        ],
      ),
      generateSection(
        title: appLocalizations.trafficStatsTimezone,
        items: [
          ListItem<int>.options(
            leading: const GlyphIcon(AppGlyphs.clock),
            title: Text(appLocalizations.trafficStatsTimezone),
            subtitle: Text(appLocalizations.trafficStatsTimezoneDesc),
            options: {
              ...StatsTimeConfig.commonOffsets,
              settings.tzOffsetMinutes,
            }.toList()..sort(),
            value: settings.tzOffsetMinutes,
            textBuilder: (offset) => StatsTimeConfig.validated(
              tzOffsetMinutes: offset,
            ).formatUtcOffset(),
            onChanged: (offset) => unawaited(
              _updateSettings(settings.copyWith(tzOffsetMinutes: offset)),
            ),
          ),
          ListItem(
            leading: const GlyphIcon(AppGlyphs.edit),
            title: Text(appLocalizations.trafficStatsDayStart),
            trailing: Text(settings.timeConfig.formatDayStart()),
            onTap: () => unawaited(_pickDayStart(settings)),
          ),
        ],
      ),
      generateSection(
        items: [
          ListItem<TrafficDisplayMode>.options(
            leading: const GlyphIcon(AppGlyphs.dataUsage),
            title: Text(appLocalizations.trafficStatsDisplayMode),
            subtitle: Text(appLocalizations.trafficStatsDisplayModeDesc),
            options: TrafficDisplayMode.values,
            value: settings.displayMode,
            textBuilder: (mode) => switch (mode) {
              TrafficDisplayMode.auto =>
                appLocalizations.trafficStatsDisplayModeAuto,
              TrafficDisplayMode.gbOnly =>
                appLocalizations.trafficStatsDisplayModeGbOnly,
              TrafficDisplayMode.hybrid =>
                appLocalizations.trafficStatsDisplayModeHybrid,
            },
            onChanged: (mode) => unawaited(
              _updateSettings(settings.copyWith(displayMode: mode)),
            ),
          ),
          ListItem<TrafficUnitSystem>.options(
            leading: const GlyphIcon(AppGlyphs.sliders),
            title: Text(appLocalizations.trafficStatsUnitSystem),
            options: TrafficUnitSystem.values,
            value: settings.unitSystem,
            textBuilder: (unit) => switch (unit) {
              TrafficUnitSystem.binary1024 =>
                appLocalizations.trafficStatsUnitBinary,
              TrafficUnitSystem.decimal1000 =>
                appLocalizations.trafficStatsUnitDecimal,
            },
            onChanged: (unit) =>
                unawaited(_updateSettings(settings.copyWith(unitSystem: unit))),
          ),
          ListItem<int>.options(
            leading: const GlyphIcon(AppGlyphs.resources),
            title: Text(appLocalizations.trafficStatsRetentionDays),
            options: {
              ...retentionPresets,
              settings.defaultRetentionDays,
            }.toList()..sort(),
            value: settings.defaultRetentionDays,
            textBuilder: (days) => appLocalizations.trafficStatsDaysUnit(days),
            onChanged: (days) => unawaited(
              _updateSettings(settings.copyWith(defaultRetentionDays: days)),
            ),
          ),
          ListItem<int>.options(
            leading: const GlyphIcon(AppGlyphs.logs),
            title: Text(appLocalizations.trafficStatsLogRetention),
            subtitle: Text(appLocalizations.trafficStatsLogRetentionDesc),
            options: {
              ...logRetentionPresets,
              settings.syncLogRetentionHours,
            }.toList()..sort(),
            value: settings.syncLogRetentionHours,
            textBuilder: (hours) => _formatLogRetentionLabel(context, hours),
            onChanged: (hours) => unawaited(
              _updateSettings(settings.copyWith(syncLogRetentionHours: hours)),
            ),
          ),
          ListItem(
            leading: const GlyphIcon(AppGlyphs.clock),
            title: Text(appLocalizations.trafficStatsCustomLogRetention),
            trailing: Text(
              _formatLogRetentionLabel(context, settings.syncLogRetentionHours),
            ),
            onTap: () => unawaited(_pickCustomLogRetention(settings)),
          ),
        ],
      ),
      if (system.isAndroid)
        generateSection(
          items: [
            ListItem.toggle(
              leading: const GlyphIcon(AppGlyphs.clock),
              title: Text(appLocalizations.trafficStatsExactAlarmTitle),
              subtitle: Text(appLocalizations.trafficStatsExactAlarmDesc),
              value: settings.exactAlarmEnabled,
              onChanged: (value) => unawaited(
                _updateSettings(settings.copyWith(exactAlarmEnabled: value)),
              ),
            ),
            if (settings.exactAlarmEnabled)
              ListItem(
                leading: const GlyphIcon(AppGlyphs.lock),
                title: Text(appLocalizations.trafficStatsExactAlarmPermTitle),
                subtitle: Text(
                  state.scheduleStatus['canScheduleExactAlarms'] == true
                      ? appLocalizations.trafficStatsExactAlarmPermGranted
                      : appLocalizations.trafficStatsExactAlarmPermDenied,
                ),
                trailing: state.scheduleStatus['canScheduleExactAlarms'] == true
                    ? GlyphIcon(
                        AppGlyphs.checkCircle,
                        color: context.colorScheme.success,
                      )
                    : TonalButton(
                        size: TonalButtonSize.compact,
                        label:
                            appLocalizations.trafficStatsExactAlarmPermAction,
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
              leading: const GlyphIcon(AppGlyphs.send),
              title: Text(appLocalizations.trafficStatsSendTestNotification),
              subtitle: Text(
                appLocalizations.trafficStatsSendTestNotificationDesc,
              ),
              onTap: () => unawaited(_sendTestNotification()),
            ),
            ListItem(
              leading: const GlyphIcon(AppGlyphs.bolt),
              title: Text(appLocalizations.trafficStatsBatteryOpt),
              subtitle: Text(
                batteryIgnored == true
                    ? appLocalizations.trafficStatsBatteryOptIgnored
                    : appLocalizations.trafficStatsBatteryOptRestricted,
              ),
              trailing: batteryIgnored == true
                  ? GlyphIcon(
                      AppGlyphs.checkCircle,
                      color: context.colorScheme.success,
                    )
                  : TonalButton(
                      size: TonalButtonSize.compact,
                      label: appLocalizations.trafficStatsBatteryOptAction,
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
            ListItem(
              leading: const GlyphIcon(AppGlyphs.info),
              title: Text(appLocalizations.trafficStatsWorkManagerNotice),
              subtitle: state.scheduleStatus['state'] != null
                  ? Text('WorkManager: ${state.scheduleStatus['state']}')
                  : null,
            ),
          ],
        ),
      generateSection(
        title: appLocalizations.trafficStatsBackupSection,
        items: [
          ListItem(
            leading: const GlyphIcon(AppGlyphs.export),
            title: Text(appLocalizations.trafficStatsExportHistory),
            onTap: () => unawaited(_exportBackup()),
          ),
          ListItem(
            leading: const GlyphIcon(AppGlyphs.importFile),
            title: Text(appLocalizations.trafficStatsImportHistory),
            onTap: () => unawaited(_importBackup()),
          ),
        ],
      ),
    ];

    return BaseScaffold(
      title: appLocalizations.trafficStatsSettings,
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
