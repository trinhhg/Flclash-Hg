import 'dart:async';
import 'dart:convert';

import 'package:fl_clash/common/common.dart';
import 'package:fl_clash/l10n/l10n.dart';
import 'package:fl_clash/providers/providers.dart';
import 'package:fl_clash/ui/icons/icons.dart';
import 'package:fl_clash/views/dashboard/style.dart';
import 'package:fl_clash/views/theme.dart';
import 'package:fl_clash/widgets/widgets.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/stats_global_settings.dart';
import '../models/stats_time_config.dart';
import '../models/tracked_subscription.dart';
import '../parser/subscription_header_parser.dart';
import '../providers/stats_providers.dart';
import 'smart_alerts_settings_view.dart';
import 'subscription_editor_sheet.dart';
import 'telegram_settings_view.dart';

class SourcesAndSettingsView extends ConsumerStatefulWidget {
  const SourcesAndSettingsView({super.key});

  @override
  ConsumerState<SourcesAndSettingsView> createState() =>
      _SourcesAndSettingsViewState();
}

class _SourcesAndSettingsViewState
    extends ConsumerState<SourcesAndSettingsView> {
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

  Future<void> _batchAddUrls() async {
    final l10n = context.appLocalizations;
    final raw = await dialogs.showCommonDialog<String>(
      child: _BatchUrlsDialog(
        title: l10n.trafficStatsAddBatchUrls,
        hintText: l10n.trafficStatsAddBatchHint,
        confirmLabel: l10n.confirm,
        cancelLabel: l10n.cancel,
      ),
    );
    if (raw == null || raw.trim().isEmpty) {
      return;
    }
    final entries = <({String name, String url})>[];
    for (final rawLine in raw.split(RegExp(r'\r?\n'))) {
      final line = rawLine.trim();
      if (line.isEmpty) continue;
      final pipeIndex = line.indexOf('|');
      if (pipeIndex > 0) {
        final name = line.substring(0, pipeIndex).trim();
        final url = line.substring(pipeIndex + 1).trim();
        entries.add((name: name, url: url));
      } else {
        entries.add((name: '', url: line));
      }
    }
    if (entries.isEmpty) return;
    final result = await ref
        .read(subscriptionStatsProvider.notifier)
        .addSubscriptionsBatch(entries);
    if (mounted) {
      dialogs.showBanner(
        l10n.trafficStatsBatchAddedResult(
          result.addedCount,
          result.skippedCount,
        ),
        level: result.addedCount > 0
            ? BannerLevel.success
            : BannerLevel.warning,
      );
    }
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
      await _updateSettings(settings.copyWith(defaultIntervalMinutes: minutes));
    }
  }

  Future<void> _pickCustomUa(StatsGlobalSettings settings) async {
    final l10n = context.appLocalizations;
    final raw = await dialogs.showCommonDialog<String>(
      child: InputDialog(
        title: l10n.trafficStatsDefaultUa,
        value: settings.defaultUserAgent,
      ),
    );
    if (raw != null && raw.trim().isNotEmpty) {
      await _updateSettings(settings.copyWith(defaultUserAgent: raw.trim()));
    }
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
      await _updateSettings(settings.copyWith(dayStartMinute: parsed));
    }
  }

  Future<void> _pickCustomLogRetention(StatsGlobalSettings settings) async {
    final l10n = context.appLocalizations;
    final raw = await dialogs.showCommonDialog<String>(
      child: InputDialog(
        title: l10n.trafficStatsCustomLogRetention,
        value: '${settings.syncLogRetentionHours}',
        suffixText: 'h',
        keyboardType: TextInputType.number,
        inputFormatters: [FilteringTextInputFormatter.digitsOnly],
        validator: (value) {
          final parsed = int.tryParse(value ?? '');
          if (parsed == null || parsed < 1) {
            return l10n.trafficStatsInvalidHours;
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

  Future<void> _exportBackup() async {
    final l10n = context.appLocalizations;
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
          title: l10n.trafficStatsBackupSection,
          message: TextSpan(text: l10n.trafficStatsCopiedBackup),
        );
      }
    } catch (e) {
      if (mounted) {
        await dialogs.showAlert(
          title: l10n.error,
          message: TextSpan(
            text: SubscriptionHeaderParser.sanitizeErrorMessage(e.toString()),
          ),
        );
      }
    }
  }

  Future<void> _importBackup() async {
    final l10n = context.appLocalizations;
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
          title: l10n.trafficStatsBackupSection,
          message: TextSpan(text: l10n.trafficStatsImportedCount(imported)),
        );
      }
    } catch (e) {
      if (mounted) {
        await dialogs.showAlert(
          title: l10n.error,
          message: TextSpan(
            text: SubscriptionHeaderParser.sanitizeErrorMessage(e.toString()),
          ),
        );
      }
    }
  }

  Future<void> _runAutoBackupNow() async {
    final l10n = context.appLocalizations;
    final info = await ref
        .read(subscriptionStatsProvider.notifier)
        .runAutoBackupNow();
    if (mounted) {
      dialogs.showBanner(
        l10n.trafficStatsAutoBackupSaved(info.name),
        level: BannerLevel.success,
      );
    }
  }

  Future<void> _restoreAutoBackup(String path, String name) async {
    final l10n = context.appLocalizations;
    final confirmed = await dialogs.showMessage(
      title: l10n.restore,
      message: TextSpan(text: name),
    );
    if (confirmed != true) return;
    final count = await ref
        .read(subscriptionStatsProvider.notifier)
        .importAutoBackupFile(path);
    if (mounted) {
      await dialogs.showAlert(
        title: l10n.trafficStatsBackupSection,
        message: TextSpan(text: l10n.trafficStatsImportedCount(count)),
      );
    }
  }

  Future<void> _deleteAutoBackup(String path, String name) async {
    final l10n = context.appLocalizations;
    final confirmed = await dialogs.showMessage(
      title: l10n.delete,
      message: TextSpan(text: l10n.trafficStatsDeleteAutoBackupConfirm(name)),
      destructive: true,
    );
    if (confirmed != true) return;
    final deleted = await ref
        .read(subscriptionStatsProvider.notifier)
        .deleteAutoBackupFile(path);
    if (mounted && deleted) {
      dialogs.showBanner(
        l10n.trafficStatsDeletedCount(1),
        level: BannerLevel.info,
      );
    }
  }

  Future<void> _clearAllAutoBackups() async {
    final l10n = context.appLocalizations;
    final confirmed = await dialogs.showMessage(
      title: l10n.trafficStatsClearAllAutoBackups,
      message: TextSpan(text: l10n.trafficStatsClearAllAutoBackupsConfirm),
      destructive: true,
    );
    if (confirmed != true) return;
    final count = await ref
        .read(subscriptionStatsProvider.notifier)
        .clearAllAutoBackups();
    if (mounted && count > 0) {
      dialogs.showBanner(
        l10n.trafficStatsDeletedCount(count),
        level: BannerLevel.info,
      );
    }
  }

  Future<void> _sendTestNotification() async {
    final l10n = context.appLocalizations;
    final res = await ref
        .read(subscriptionStatsProvider.notifier)
        .sendTestNotification();
    if (!mounted) {
      return;
    }
    final sent = res['sent'] == true;
    final reason = (res['reason'] as String?) ?? l10n.error;
    dialogs.showBanner(
      sent
          ? l10n.trafficStatsTestNotificationSent
          : l10n.trafficStatsTestNotificationFailed(reason),
      level: sent ? BannerLevel.success : BannerLevel.warning,
    );
  }

  String _formatLogRetentionLabel(BuildContext context, int hours) {
    final l10n = context.appLocalizations;
    if (hours >= 24 && hours % 24 == 0) {
      return l10n.trafficStatsDaysUnit(hours ~/ 24);
    }
    return l10n.trafficStatsHoursUnit(hours);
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

  Future<void> _openEditor(TrackedSubscription sub) async {
    await showFormSheet<bool>(
      context: context,
      builder: (_) => SubscriptionEditorSheet(existing: sub),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.appLocalizations;
    final state = ref.watch(subscriptionStatsProvider);
    final settings = state.settings;
    final subscriptions = state.subscriptions;
    final batteryIgnored = state.batteryOptimizationIgnored;
    final locale = ref.watch(appSettingProvider.select((app) => app.locale));
    final currentLocale = getLocaleForString(locale);

    const intervalPresets = <int>[15, 30, 60, 120, 240];
    const delayPresets = <int>[0, 500, 800, 1500, 3000];
    const windowPresets = <int>[3, 7, 14, 30];
    const retentionPresets = <int>[30, 90, 180, 365];
    const logRetentionPresets = <int>[6, 12, 24, 72, 168, 336, 720];
    const keepPresets = <int>[3, 7, 14, 30];
    const currencies = <String>['VND', 'CNY', 'USD'];

    final sections = <Widget>[
      generateSection(
        title: l10n.trafficStatsSourcesSection,
        items: [
          ListItem(
            leading: const GlyphIcon(AppGlyphs.cloudDownload),
            title: Text(l10n.trafficStatsQuickAddLink),
            onTap: () => unawaited(openQuickAddUrlsFlow(context, ref)),
          ),
          ListItem(
            leading: const GlyphIcon(AppGlyphs.addCircle),
            title: Text(l10n.trafficStatsDetailedAddLink),
            onTap: () => unawaited(showCreateSubscriptionSheet(context)),
          ),
          ListItem(
            leading: const GlyphIcon(AppGlyphs.listAdd),
            title: Text(l10n.trafficStatsAddBatchUrls),
            onTap: () => unawaited(_batchAddUrls()),
          ),
          ListItem(
            leading: const GlyphIcon(AppGlyphs.qrCode),
            title: Text(l10n.trafficStatsScanQrUrl),
            onTap: () => unawaited(openQrAddSubscriptionFlow(context, ref)),
          ),
          for (final sub in subscriptions)
            ListItem(
              leading: GlyphIcon(
                AppGlyphs.dataUsage,
                color: sub.enabled
                    ? context.colorScheme.primary
                    : context.colorScheme.onSurfaceVariant,
              ),
              title: Text(
                sub.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              subtitle: Text(
                '${sub.providerName != null && sub.providerName!.isNotEmpty ? '${sub.providerName} · ' : ''}${sub.maskedUrl}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                spacing: 6,
                children: [
                  if (!sub.enabled)
                    TonalChip(
                      label: l10n.trafficStatsPaused,
                      color: DashboardColors.of(context).warnContainer,
                      foregroundColor: DashboardColors.of(
                        context,
                      ).onWarnContainer,
                    ),
                  const GlyphIcon(AppGlyphs.edit, size: 18),
                ],
              ),
              onTap: () => unawaited(_openEditor(sub)),
            ),
        ],
      ),
      generateSection(
        title: l10n.trafficStatsHttpSection,
        items: [
          ListItem.toggle(
            leading: const GlyphIcon(AppGlyphs.sync),
            title: Text(l10n.trafficStatsAutoSync),
            subtitle: Text(l10n.trafficStatsAutoSyncDesc),
            value: settings.autoSyncEnabled,
            onChanged: (value) => unawaited(
              _updateSettings(settings.copyWith(autoSyncEnabled: value)),
            ),
          ),
          ListItem<int>.options(
            leading: const GlyphIcon(AppGlyphs.clock),
            title: Text(l10n.trafficStatsInterval),
            options: {
              ...intervalPresets,
              settings.defaultIntervalMinutes,
            }.toList()..sort(),
            value: settings.defaultIntervalMinutes,
            textBuilder: (m) => l10n.trafficStatsMinutesUnit(m),
            onChanged: (m) => unawaited(
              _updateSettings(settings.copyWith(defaultIntervalMinutes: m)),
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
          ListItem<String>.options(
            leading: const GlyphIcon(AppGlyphs.devices),
            title: Text(l10n.trafficStatsDefaultUa),
            subtitle: Text(settings.defaultUserAgent),
            options: {
              ...StatsGlobalSettings.userAgentPresets,
              settings.defaultUserAgent,
            }.toList(),
            value: settings.defaultUserAgent,
            textBuilder: (ua) => ua,
            onChanged: (ua) => unawaited(
              _updateSettings(settings.copyWith(defaultUserAgent: ua)),
            ),
          ),
          ListItem(
            leading: const GlyphIcon(AppGlyphs.edit),
            title: Text('${l10n.custom} User-Agent'),
            trailing: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 130),
              child: Text(
                settings.defaultUserAgent,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            onTap: () => unawaited(_pickCustomUa(settings)),
          ),
          ListItem.toggle(
            leading: const GlyphIcon(AppGlyphs.refresh),
            title: Text(l10n.trafficStatsRetry403),
            subtitle: Text(l10n.trafficStatsRetry403Desc),
            value: settings.retry403WithFallbackUa,
            onChanged: (value) => unawaited(
              _updateSettings(settings.copyWith(retry403WithFallbackUa: value)),
            ),
          ),
          ListItem<int>.options(
            leading: const GlyphIcon(AppGlyphs.clock),
            title: Text(l10n.trafficStatsRequestDelay),
            options: {...delayPresets, settings.interRequestDelayMs}.toList()
              ..sort(),
            value: settings.interRequestDelayMs,
            textBuilder: (ms) => '${ms}ms',
            onChanged: (ms) => unawaited(
              _updateSettings(settings.copyWith(interRequestDelayMs: ms)),
            ),
          ),
        ],
      ),
      generateSection(
        items: [
          ListItem.open(
            leading: const GlyphIcon(AppGlyphs.warning),
            title: Text(l10n.trafficStatsSmartAlerts),
            subtitle: Text(l10n.trafficStatsSmartAlertsDesc),
            widget: const SmartAlertsSettingsView(),
          ),
          ListItem.open(
            leading: const GlyphIcon(AppGlyphs.send),
            title: Text(l10n.trafficStatsTelegramTitle),
            subtitle: Text(l10n.trafficStatsTelegramDesc),
            widget: const TelegramSettingsView(),
          ),
        ],
      ),
      if (system.isAndroid)
        generateSection(
          items: [
            ListItem.toggle(
              leading: const GlyphIcon(AppGlyphs.clock),
              title: Text(l10n.trafficStatsExactAlarmTitle),
              subtitle: Text(l10n.trafficStatsExactAlarmDesc),
              value: settings.exactAlarmEnabled,
              onChanged: (value) => unawaited(
                _updateSettings(settings.copyWith(exactAlarmEnabled: value)),
              ),
            ),
            if (settings.exactAlarmEnabled)
              ListItem(
                leading: const GlyphIcon(AppGlyphs.lock),
                title: Text(l10n.trafficStatsExactAlarmPermTitle),
                subtitle: Text(
                  state.scheduleStatus['canScheduleExactAlarms'] == true
                      ? l10n.trafficStatsExactAlarmPermGranted
                      : l10n.trafficStatsExactAlarmPermDenied,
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
              leading: const GlyphIcon(AppGlyphs.send),
              title: Text(l10n.trafficStatsSendTestNotification),
              subtitle: Text(l10n.trafficStatsSendTestNotificationDesc),
              onTap: () => unawaited(_sendTestNotification()),
            ),
            ListItem(
              leading: const GlyphIcon(AppGlyphs.bolt),
              title: Text(l10n.trafficStatsBatteryOpt),
              subtitle: Text(
                batteryIgnored == true
                    ? l10n.trafficStatsBatteryOptIgnored
                    : l10n.trafficStatsBatteryOptRestricted,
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
      generateSection(
        title: l10n.trafficStatsAnalyticsSection,
        items: [
          ListItem<int>.options(
            leading: const GlyphIcon(AppGlyphs.clock),
            title: Text(l10n.trafficStatsTimezone),
            subtitle: Text(l10n.trafficStatsTimezoneDesc),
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
            title: Text(l10n.trafficStatsDayStart),
            trailing: Text(settings.timeConfig.formatDayStart()),
            onTap: () => unawaited(_pickDayStart(settings)),
          ),
          ListItem<TrafficDisplayMode>.options(
            leading: const GlyphIcon(AppGlyphs.dataUsage),
            title: Text(l10n.trafficStatsDisplayMode),
            subtitle: Text(l10n.trafficStatsDisplayModeDesc),
            options: TrafficDisplayMode.values,
            value: settings.displayMode,
            textBuilder: (mode) => switch (mode) {
              TrafficDisplayMode.auto => l10n.trafficStatsDisplayModeAuto,
              TrafficDisplayMode.gbOnly => l10n.trafficStatsDisplayModeGbOnly,
              TrafficDisplayMode.hybrid => l10n.trafficStatsDisplayModeHybrid,
            },
            onChanged: (mode) => unawaited(
              _updateSettings(settings.copyWith(displayMode: mode)),
            ),
          ),
          ListItem<TrafficUnitSystem>.options(
            leading: const GlyphIcon(AppGlyphs.sliders),
            title: Text(l10n.trafficStatsUnitSystem),
            options: TrafficUnitSystem.values,
            value: settings.unitSystem,
            textBuilder: (unit) => switch (unit) {
              TrafficUnitSystem.binary1024 => l10n.trafficStatsUnitBinary,
              TrafficUnitSystem.decimal1000 => l10n.trafficStatsUnitDecimal,
            },
            onChanged: (unit) =>
                unawaited(_updateSettings(settings.copyWith(unitSystem: unit))),
          ),
          ListItem.toggle(
            leading: const GlyphIcon(AppGlyphs.sparkle),
            title: Text(l10n.trafficStatsShowForecast),
            value: settings.showPortfolioForecast,
            onChanged: (v) => unawaited(
              _updateSettings(settings.copyWith(showPortfolioForecast: v)),
            ),
          ),
          if (settings.showPortfolioForecast)
            ListItem<int>.options(
              leading: const GlyphIcon(AppGlyphs.clock),
              title: Text(l10n.trafficStatsForecastWindow),
              options: {...windowPresets, settings.forecastWindowDays}.toList()
                ..sort(),
              value: settings.forecastWindowDays,
              textBuilder: (d) => l10n.trafficStatsDaysUnit(d),
              onChanged: (d) => unawaited(
                _updateSettings(settings.copyWith(forecastWindowDays: d)),
              ),
            ),
          ListItem.toggle(
            leading: const GlyphIcon(AppGlyphs.dataUsage),
            title: Text(l10n.trafficStatsShowMiniChart),
            value: settings.showMiniBarChart,
            onChanged: (v) => unawaited(
              _updateSettings(settings.copyWith(showMiniBarChart: v)),
            ),
          ),
          ListItem.toggle(
            leading: const GlyphIcon(AppGlyphs.star),
            title: Text(l10n.trafficStatsShowCostInfo),
            value: settings.showCostInfo,
            onChanged: (v) =>
                unawaited(_updateSettings(settings.copyWith(showCostInfo: v))),
          ),
          if (settings.showCostInfo)
            ListItem<String>.options(
              leading: const GlyphIcon(AppGlyphs.sliders),
              title: Text(l10n.trafficStatsDefaultCurrency),
              options: {...currencies, settings.defaultCurrency}.toList(),
              value: settings.defaultCurrency,
              textBuilder: (c) => c,
              onChanged: (c) => unawaited(
                _updateSettings(settings.copyWith(defaultCurrency: c)),
              ),
            ),
          ListItem<int>.options(
            leading: const GlyphIcon(AppGlyphs.resources),
            title: Text(l10n.trafficStatsRetentionDays),
            options: {
              ...retentionPresets,
              settings.defaultRetentionDays,
            }.toList()..sort(),
            value: settings.defaultRetentionDays,
            textBuilder: (days) => l10n.trafficStatsDaysUnit(days),
            onChanged: (days) => unawaited(
              _updateSettings(settings.copyWith(defaultRetentionDays: days)),
            ),
          ),
          ListItem<int>.options(
            leading: const GlyphIcon(AppGlyphs.logs),
            title: Text(l10n.trafficStatsLogRetention),
            subtitle: Text(l10n.trafficStatsLogRetentionDesc),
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
            title: Text(l10n.trafficStatsCustomLogRetention),
            trailing: Text(
              _formatLogRetentionLabel(context, settings.syncLogRetentionHours),
            ),
            onTap: () => unawaited(_pickCustomLogRetention(settings)),
          ),
        ],
      ),
      generateSection(
        title: l10n.trafficStatsBackupSection,
        items: [
          ListItem(
            leading: const GlyphIcon(AppGlyphs.export),
            title: Text(l10n.trafficStatsExportHistory),
            onTap: () => unawaited(_exportBackup()),
          ),
          ListItem(
            leading: const GlyphIcon(AppGlyphs.importFile),
            title: Text(l10n.trafficStatsImportHistory),
            onTap: () => unawaited(_importBackup()),
          ),
          ListItem.toggle(
            leading: const GlyphIcon(AppGlyphs.cloudSync),
            title: Text(l10n.trafficStatsAutoBackupEnable),
            value: settings.autoBackupEnabled,
            onChanged: (v) => unawaited(
              _updateSettings(settings.copyWith(autoBackupEnabled: v)),
            ),
          ),
          if (settings.autoBackupEnabled)
            ListItem<int>.options(
              leading: const GlyphIcon(AppGlyphs.clock),
              title: Text(l10n.trafficStatsAutoBackupKeep),
              options: {...keepPresets, settings.autoBackupKeepCount}.toList()
                ..sort(),
              value: settings.autoBackupKeepCount,
              textBuilder: (d) => l10n.trafficStatsDaysUnit(d),
              onChanged: (d) => unawaited(
                _updateSettings(settings.copyWith(autoBackupKeepCount: d)),
              ),
            ),
          ListItem(
            leading: const GlyphIcon(AppGlyphs.export),
            title: Text(l10n.trafficStatsAutoBackupNow),
            onTap: () => unawaited(_runAutoBackupNow()),
          ),
          if (state.autoBackups.isNotEmpty) ...[
            for (final backup in state.autoBackups.take(10))
              ListItem(
                leading: const GlyphIcon(AppGlyphs.profiles),
                title: Text(
                  backup.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                subtitle: Text(
                  '${(backup.sizeBytes / 1024).toStringAsFixed(1)} KB',
                ),
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  spacing: 4,
                  children: [
                    Text(l10n.restore),
                    IconButton(
                      tooltip: l10n.delete,
                      onPressed: () => unawaited(
                        _deleteAutoBackup(backup.path, backup.name),
                      ),
                      icon: const GlyphIcon(AppGlyphs.delete, size: 18),
                    ),
                  ],
                ),
                onTap: () =>
                    unawaited(_restoreAutoBackup(backup.path, backup.name)),
              ),
            ListItem(
              leading: GlyphIcon(
                AppGlyphs.delete,
                color: context.colorScheme.destructive,
              ),
              title: Text(
                l10n.trafficStatsClearAllAutoBackups,
                style: TextStyle(color: context.colorScheme.destructive),
              ),
              onTap: () => unawaited(_clearAllAutoBackups()),
            ),
          ],
        ],
      ),
      generateSection(
        title: l10n.settings,
        items: [
          ListItem<Locale?>.options(
            leading: const GlyphIcon(AppGlyphs.language),
            title: Text(l10n.language),
            options: [null, ...AppLocalizations.supportedLocales],
            onChanged: (Locale? nextLocale) {
              ref
                  .read(appSettingProvider.notifier)
                  .update((s) => s.copyWith(locale: nextLocale?.toString()));
            },
            textBuilder: (loc) => loc == null ? l10n.defaultText : loc.label,
            value: currentLocale == null
                ? null
                : basicLocaleListResolution([
                    currentLocale,
                  ], AppLocalizations.supportedLocales),
          ),
          ListItem.open(
            leading: const GlyphIcon(AppGlyphs.paintbrush),
            title: Text(l10n.theme),
            widget: const ThemeView(),
          ),
          const ListItem(
            leading: GlyphIcon(AppGlyphs.info),
            title: Text('Flclash Hg · 0.9.5 hg 5'),
            subtitle: Text('com.trinhhg.flclash'),
          ),
        ],
      ),
    ];

    return Scaffold(
      title: l10n.trafficStatsSourcesSettingsTab,
      actions: [
        AddSubscriptionMenu(
          builder: (open) => IconButton(
            tooltip: l10n.trafficStatsCreateSubscription,
            onPressed: open,
            icon: const GlyphIcon(AppGlyphs.addCircle),
          ),
        ),
      ],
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

class _BatchUrlsDialog extends StatefulWidget {
  const _BatchUrlsDialog({
    required this.title,
    required this.hintText,
    required this.confirmLabel,
    required this.cancelLabel,
  });

  final String title;
  final String hintText;
  final String confirmLabel;
  final String cancelLabel;

  @override
  State<_BatchUrlsDialog> createState() => _BatchUrlsDialogState();
}

class _BatchUrlsDialogState extends State<_BatchUrlsDialog> {
  late final TextEditingController _controller;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: widget.title,
      hasFields: true,
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(widget.cancelLabel),
        ),
        TextButton(
          onPressed: () => Navigator.of(context).pop(_controller.text),
          child: Text(widget.confirmLabel),
        ),
      ],
      child: TextFormField(
        controller: _controller,
        maxLines: 8,
        minLines: 4,
        autocorrect: false,
        keyboardType: TextInputType.multiline,
        decoration: InputDecoration(hintText: widget.hintText),
      ),
    );
  }
}
