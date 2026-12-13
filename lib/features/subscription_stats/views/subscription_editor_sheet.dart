import 'dart:async';

import 'package:fl_clash/common/common.dart';
import 'package:fl_clash/features/form/form.dart';
import 'package:fl_clash/pages/scan.dart';
import 'package:fl_clash/ui/icons/icons.dart';
import 'package:fl_clash/widgets/widgets.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/stats_global_settings.dart';
import '../models/stats_time_config.dart';
import '../models/tracked_subscription.dart';
import '../parser/subscription_header_parser.dart';
import '../providers/stats_providers.dart';

class SubscriptionEditorSheet extends ConsumerStatefulWidget {
  const SubscriptionEditorSheet({super.key, this.existing, this.initialUrl});

  final TrackedSubscription? existing;
  final String? initialUrl;

  @override
  ConsumerState<SubscriptionEditorSheet> createState() =>
      _SubscriptionEditorSheetState();
}

class _SubscriptionEditorSheetState
    extends ConsumerState<SubscriptionEditorSheet> {
  late final TextEditingController _nameController;
  late final TextEditingController _urlController;
  late final TextEditingController _uaController;
  late final TextEditingController _intervalController;
  late final TextEditingController _providerController;
  late final TextEditingController _costController;
  late final TextEditingController _currencyController;
  late final TextEditingController _notesController;

  late bool _enabled;
  late bool _notifyOnAutoSync;
  late bool _smartAlertsEnabled;
  late bool _telegramEnabled;
  int? _billingCycleMonths;
  int? _monthlyResetDay;
  int? _tzOffsetOverride;
  String? _errorMessage;
  bool _saving = false;

  bool get _isEditing => widget.existing != null;

  @override
  void initState() {
    super.initState();
    final existing = widget.existing;
    final settings = ref.read(subscriptionStatsProvider).settings;
    final initUrl = existing?.url ?? (widget.initialUrl ?? '');
    final suggestedName = existing?.name ?? '';

    _nameController = TextEditingController(text: suggestedName);
    _urlController = TextEditingController(text: initUrl);
    _uaController = TextEditingController(text: existing?.userAgent ?? '');
    _intervalController = TextEditingController(
      text: '${existing?.intervalMinutes ?? settings.defaultIntervalMinutes}',
    );
    _providerController = TextEditingController(
      text: existing?.providerName ?? '',
    );
    _costController = TextEditingController(
      text: existing?.costAmount != null ? '${existing!.costAmount}' : '',
    );
    _currencyController = TextEditingController(
      text: existing?.costCurrency ?? settings.defaultCurrency,
    );
    _notesController = TextEditingController(text: existing?.notes ?? '');

    _enabled = existing?.enabled ?? true;
    _notifyOnAutoSync = existing?.notifyOnAutoSync ?? true;
    _smartAlertsEnabled = existing?.smartAlertsEnabled ?? true;
    _telegramEnabled = existing?.telegramEnabled ?? true;
    _billingCycleMonths = existing?.billingCycleMonths;
    _monthlyResetDay = existing?.monthlyResetDay;
    _tzOffsetOverride = existing?.tzOffsetMinutesOverride;
  }

  @override
  void dispose() {
    _nameController.dispose();
    _urlController.dispose();
    _uaController.dispose();
    _intervalController.dispose();
    _providerController.dispose();
    _costController.dispose();
    _currencyController.dispose();
    _notesController.dispose();
    super.dispose();
  }

  String _formatTzOption(BuildContext context, int? offset) {
    if (offset == null) {
      return context.appLocalizations.defaultText;
    }
    return StatsTimeConfig.validated(tzOffsetMinutes: offset).formatUtcOffset();
  }

  Future<void> _save() async {
    final appLocalizations = context.appLocalizations;
    final rawUrl = _urlController.text.trim();
    final uri = Uri.tryParse(rawUrl);
    if (rawUrl.isEmpty ||
        uri == null ||
        !(uri.isScheme('http') || uri.isScheme('https')) ||
        uri.host.isEmpty) {
      setState(() {
        _errorMessage = appLocalizations.trafficStatsInvalidUrl;
      });
      return;
    }

    final interval = int.tryParse(_intervalController.text.trim());
    if (interval == null || interval < 15) {
      setState(() {
        _errorMessage = appLocalizations.trafficStatsInvalidInterval;
      });
      return;
    }

    final normUrl = normalizeSubscriptionUrl(rawUrl);
    final subs = ref.read(subscriptionStatsProvider).subscriptions;
    final duplicate = subs.any(
      (s) =>
          s.id != widget.existing?.id &&
          normalizeSubscriptionUrl(s.url) == normUrl,
    );
    if (duplicate) {
      setState(() {
        _errorMessage = appLocalizations.trafficStatsDuplicateUrlError;
      });
      return;
    }

    setState(() {
      _saving = true;
      _errorMessage = null;
    });

    try {
      final controller = ref.read(subscriptionStatsProvider.notifier);
      final uaText = _uaController.text.trim();
      final rawNameText = _nameController.text.trim();
      final editNameText = rawNameText.isNotEmpty ? rawNameText : uri.host;
      final providerText = _providerController.text.trim();
      final costText = _costController.text.trim().replaceAll(',', '.');
      final parsedCost = double.tryParse(costText);
      final currencyText = _currencyController.text.trim();
      final notesText = _notesController.text.trim();

      if (_isEditing) {
        await controller.updateSubscription(
          widget.existing!.copyWith(
            name: editNameText,
            url: rawUrl,
            userAgent: uaText.isEmpty ? null : uaText,
            clearUserAgent: uaText.isEmpty,
            enabled: _enabled,
            notifyOnAutoSync: _notifyOnAutoSync,
            smartAlertsEnabled: _smartAlertsEnabled,
            telegramEnabled: _telegramEnabled,
            intervalMinutes: interval,
            tzOffsetMinutesOverride: _tzOffsetOverride,
            clearTzOffsetOverride: _tzOffsetOverride == null,
            providerName: providerText.isEmpty ? null : providerText,
            clearProviderName: providerText.isEmpty,
            costAmount: parsedCost,
            clearCostAmount: parsedCost == null || parsedCost <= 0,
            costCurrency: currencyText.isEmpty ? null : currencyText,
            clearCostCurrency: currencyText.isEmpty,
            billingCycleMonths: _billingCycleMonths,
            clearBillingCycleMonths: _billingCycleMonths == null,
            monthlyResetDay: _billingCycleMonths != null
                ? _monthlyResetDay
                : null,
            clearMonthlyResetDay:
                _billingCycleMonths == null || _monthlyResetDay == null,
            notes: notesText.isEmpty ? null : notesText,
            clearNotes: notesText.isEmpty,
          ),
        );
      } else {
        await controller.addStandaloneSubscription(
          name: rawNameText,
          url: rawUrl,
          userAgent: uaText.isEmpty ? null : uaText,
          enabled: _enabled,
          notifyOnAutoSync: _notifyOnAutoSync,
          smartAlertsEnabled: _smartAlertsEnabled,
          telegramEnabled: _telegramEnabled,
          intervalMinutes: interval,
          tzOffsetMinutesOverride: _tzOffsetOverride,
          providerName: providerText.isEmpty ? null : providerText,
          costAmount: parsedCost != null && parsedCost > 0 ? parsedCost : null,
          costCurrency: currencyText.isEmpty ? null : currencyText,
          billingCycleMonths: _billingCycleMonths,
          monthlyResetDay: _billingCycleMonths != null
              ? _monthlyResetDay
              : null,
          notes: notesText.isEmpty ? null : notesText,
        );
      }
      if (mounted) {
        Navigator.of(context).pop(true);
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _errorMessage = SubscriptionHeaderParser.sanitizeErrorMessage(
            e.toString(),
            secretUrl: rawUrl,
          );
          _saving = false;
        });
      }
    }
  }

  Future<void> _delete() async {
    final existing = widget.existing;
    if (existing == null) return;
    final appLocalizations = context.appLocalizations;
    final confirmed = await dialogs.showMessage(
      title: appLocalizations.delete,
      message: TextSpan(
        text: appLocalizations.trafficStatsDeleteConfirm(existing.name),
      ),
      destructive: true,
    );
    if (confirmed != true) {
      return;
    }
    await ref
        .read(subscriptionStatsProvider.notifier)
        .deleteSubscription(existing.id);
    if (mounted) {
      Navigator.of(context).pop(true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final appLocalizations = context.appLocalizations;
    final tzOptions = <int?>[null, ...StatsTimeConfig.commonOffsets];
    const presetIntervals = <int>[15, 30, 60, 120, 240];
    final currentInterval = int.tryParse(_intervalController.text.trim());

    return FormPage(
      title: _isEditing
          ? widget.existing!.name
          : appLocalizations.trafficStatsCreateSubscription,
      error: _errorMessage,
      saving: _saving,
      onSave: _save,
      actions: [
        if (_isEditing)
          IconButtonData(
            glyph: AppGlyphs.delete,
            tooltip: appLocalizations.delete,
            onPressed: _saving ? null : _delete,
          ),
      ],
      children: [
        generateSection(
          title: appLocalizations.basicInfo,
          items: [
            FormRow(
              title: appLocalizations.trafficStatsSubName,
              trailing: FormRowTextField(
                controller: _nameController,
                hintText: _isEditing
                    ? 'Kitty Network'
                    : appLocalizations.trafficStatsAutoNameHint,
                autocorrect: false,
              ),
            ),
            FormRow(
              title: appLocalizations.trafficStatsSubUrl,
              trailing: FormRowTextField(
                controller: _urlController,
                hintText: 'https://...',
                keyboardType: TextInputType.url,
                autocorrect: false,
              ),
            ),
          ],
        ),
        const SizedBox(height: 16),
        generateSection(
          title: appLocalizations.trafficStatsInterval,
          items: [
            FormRow(
              title: appLocalizations.trafficStatsCustomInterval,
              trailing: FormRowTextField(
                controller: _intervalController,
                hintText: '60',
                keyboardType: TextInputType.number,
                inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                onChanged: (_) => setState(() {}),
              ),
            ),
            ListItem(
              title: Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final minutes in presetIntervals)
                    Chip(
                      label: appLocalizations.trafficStatsMinutesUnit(minutes),
                      selected: currentInterval == minutes,
                      onPressed: () {
                        setState(() {
                          _intervalController.text = '$minutes';
                        });
                      },
                    ),
                ],
              ),
            ),
          ],
        ),
        const SizedBox(height: 16),
        generateSection(
          title: appLocalizations.trafficStatsResellerInfoSection,
          items: [
            FormRow(
              title: appLocalizations.trafficStatsProviderName,
              trailing: FormRowTextField(
                controller: _providerController,
                hintText: appLocalizations.optional,
                autocorrect: false,
              ),
            ),
            ListItem<int?>.options(
              title: Text(appLocalizations.trafficStatsBillingPlanType),
              options: <int?>{
                null,
                1,
                3,
                6,
                12,
                24,
                _billingCycleMonths,
              }.toList(),
              value: _billingCycleMonths,
              textBuilder: (months) => months == null || months <= 0
                  ? appLocalizations.trafficStatsBillingPlanFixed
                  : appLocalizations.trafficStatsBillingPlanMonths(months),
              onChanged: (value) => setState(() => _billingCycleMonths = value),
            ),
            if (_billingCycleMonths != null)
              ListItem<int?>.options(
                title: Text(appLocalizations.trafficStatsMonthlyResetDay),
                options: <int?>[null, for (var d = 1; d <= 31; d++) d],
                value: _monthlyResetDay,
                textBuilder: (day) => day == null
                    ? appLocalizations.trafficStatsMonthlyResetAuto
                    : appLocalizations.trafficStatsMonthlyResetDayValue(day),
                onChanged: (value) => setState(() => _monthlyResetDay = value),
              ),
            FormRow(
              title: appLocalizations.trafficStatsCostAmount,
              trailing: FormRowTextField(
                controller: _costController,
                hintText: appLocalizations.optional,
                keyboardType: const TextInputType.numberWithOptions(
                  decimal: true,
                ),
                autocorrect: false,
              ),
            ),
            FormRow(
              title: appLocalizations.trafficStatsCostCurrency,
              trailing: FormRowTextField(
                controller: _currencyController,
                hintText: 'VND',
                autocorrect: false,
              ),
            ),
            FormRow(
              title: appLocalizations.trafficStatsNotes,
              trailing: FormRowTextField(
                controller: _notesController,
                hintText: appLocalizations.optional,
              ),
            ),
          ],
        ),
        const SizedBox(height: 16),
        generateSection(
          items: [
            ListItem.toggle(
              title: Text(appLocalizations.trafficStatsTracking),
              value: _enabled,
              onChanged: (value) => setState(() => _enabled = value),
            ),
            ListItem.toggle(
              title: Text(appLocalizations.trafficStatsNotifyAutoSync),
              subtitle: Text(appLocalizations.trafficStatsNotifyAutoSyncDesc),
              value: _notifyOnAutoSync,
              onChanged: (value) {
                setState(() => _notifyOnAutoSync = value);
                if (value && system.isAndroid) {
                  unawaited(
                    ref
                        .read(subscriptionStatsProvider.notifier)
                        .requestNotificationPermission(),
                  );
                }
              },
            ),
            ListItem.toggle(
              title: Text(appLocalizations.trafficStatsEnableAlertsForSub),
              value: _smartAlertsEnabled,
              onChanged: (value) => setState(() => _smartAlertsEnabled = value),
            ),
            ListItem.toggle(
              title: Text(appLocalizations.trafficStatsEnableTelegramForSub),
              value: _telegramEnabled,
              onChanged: (value) => setState(() => _telegramEnabled = value),
            ),
            ListItem<int?>.options(
              title: Text(appLocalizations.trafficStatsTimezone),
              options: tzOptions,
              value: _tzOffsetOverride,
              textBuilder: (value) => _formatTzOption(context, value),
              onChanged: (value) => setState(() => _tzOffsetOverride = value),
            ),
            FormRow(
              title: appLocalizations.trafficStatsCustomUa,
              trailing: FormRowTextField(
                controller: _uaController,
                hintText: appLocalizations.defaultText,
                autocorrect: false,
                onChanged: (_) => setState(() {}),
              ),
            ),
            ListItem(
              title: Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  Chip(
                    label: appLocalizations.defaultText,
                    selected: _uaController.text.trim().isEmpty,
                    onPressed: () => setState(() => _uaController.clear()),
                  ),
                  for (final preset in StatsGlobalSettings.userAgentPresets)
                    Chip(
                      label: preset,
                      selected: _uaController.text.trim() == preset,
                      onPressed: () =>
                          setState(() => _uaController.text = preset),
                    ),
                ],
              ),
            ),
          ],
        ),
      ],
    );
  }
}

Future<bool> showCreateSubscriptionSheet(
  BuildContext context, {
  String? initialUrl,
}) async {
  final res = await showFormSheet<bool>(
    context: context,
    builder: (_) => SubscriptionEditorSheet(initialUrl: initialUrl),
  );
  return res == true;
}

Future<void> openQuickAddUrlsFlow(BuildContext context, WidgetRef ref) async {
  final l10n = context.appLocalizations;
  final subs = ref.read(subscriptionStatsProvider).subscriptions;
  final res = await showNamedUrlsForm(
    context,
    title: l10n.trafficStatsQuickAddLink,
    urlLabel: l10n.trafficStatsSubUrl,
    batchTip: l10n.trafficStatsAddBatchHint,
    urlValidator: (value) {
      final raw = value?.trim() ?? '';
      if (raw.isEmpty) {
        return l10n.emptyTip(l10n.trafficStatsSubUrl);
      }
      final uri = Uri.tryParse(raw);
      if (uri == null ||
          !(uri.isScheme('http') || uri.isScheme('https')) ||
          uri.host.isEmpty) {
        return l10n.trafficStatsInvalidUrl;
      }
      return null;
    },
    existingUrls: {
      for (final sub in subs) ...[
        sub.url.trim(),
        normalizeSubscriptionUrl(sub.url),
      ],
    },
  );
  if (res == null || res.isEmpty) {
    return;
  }
  final controller = ref.read(subscriptionStatsProvider.notifier);
  if (system.isAndroid) {
    unawaited(controller.requestNotificationPermission());
  }
  if (res.length == 1) {
    final item = res.single;
    final norm = normalizeSubscriptionUrl(item.url);
    final isDup = subs.any((s) => normalizeSubscriptionUrl(s.url) == norm);
    if (isDup) {
      dialogs.showBanner(
        l10n.trafficStatsDuplicateUrlError,
        level: BannerLevel.warning,
      );
      return;
    }
    final created = await controller.addStandaloneSubscription(
      name: item.label,
      url: item.url,
      notifyOnAutoSync: true,
    );
    final after = ref.read(subscriptionStatsProvider);
    final latestSnap = after.snapshotsBySubId[created.id]?.lastOrNull;
    if (latestSnap != null && !latestSnap.isSuccess) {
      dialogs.showBanner(
        l10n.trafficStatsSyncFailedBanner(
          latestSnap.errorMessage ?? latestSnap.status.storageValue,
        ),
        level: BannerLevel.error,
      );
    }
    return;
  }
  final result = await controller.addSubscriptionsBatch([
    for (final item in res) (name: item.label, url: item.url),
  ]);
  dialogs.showBanner(
    l10n.trafficStatsBatchAddedResult(result.addedCount, result.skippedCount),
    level: result.addedCount > 0 ? BannerLevel.success : BannerLevel.warning,
  );
}

Future<void> openQrAddSubscriptionFlow(
  BuildContext context,
  WidgetRef ref,
) async {
  String? url;
  if (system.isDesktop) {
    url = await picker.pickerConfigQRCode();
  } else {
    url = await BaseNavigator.push<String>(context, const ScanPage());
  }
  if (url == null || url.trim().isEmpty || !context.mounted) {
    return;
  }
  final l10n = context.appLocalizations;
  final trimmed = url.trim();
  final uri = Uri.tryParse(trimmed);
  if (uri == null ||
      !(uri.isScheme('http') || uri.isScheme('https')) ||
      uri.host.isEmpty) {
    dialogs.showBanner(l10n.trafficStatsInvalidUrl, level: BannerLevel.error);
    return;
  }
  final subs = ref.read(subscriptionStatsProvider).subscriptions;
  final norm = normalizeSubscriptionUrl(trimmed);
  if (subs.any((s) => normalizeSubscriptionUrl(s.url) == norm)) {
    dialogs.showBanner(
      l10n.trafficStatsDuplicateUrlError,
      level: BannerLevel.warning,
    );
    return;
  }
  final controller = ref.read(subscriptionStatsProvider.notifier);
  if (system.isAndroid) {
    unawaited(controller.requestNotificationPermission());
  }
  await controller.addStandaloneSubscription(
    name: '',
    url: trimmed,
    notifyOnAutoSync: true,
  );
}

class AddSubscriptionMenu extends ConsumerWidget {
  const AddSubscriptionMenu({super.key, required this.builder});

  final Widget Function(PopupOpen open) builder;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.appLocalizations;
    return PopupAnchor(
      targetBuilder: builder,
      popupBuilder: (_) => PopupMenu(
        items: [
          PopupMenuItem(
            glyph: AppGlyphs.cloudDownload,
            label: l10n.trafficStatsQuickAddLink,
            onPressed: () => unawaited(openQuickAddUrlsFlow(context, ref)),
          ),
          PopupMenuItem(
            glyph: AppGlyphs.qrCode,
            label: l10n.trafficStatsScanQrUrl,
            onPressed: () => unawaited(openQrAddSubscriptionFlow(context, ref)),
          ),
          PopupMenuItem(
            glyph: AppGlyphs.edit,
            label: l10n.trafficStatsDetailedAddLink,
            onPressed: () => unawaited(showCreateSubscriptionSheet(context)),
          ),
        ],
      ),
    );
  }
}

Future<void> showSubscriptionPickerSheet(
  BuildContext context,
  WidgetRef ref,
) async {
  final state = ref.read(subscriptionStatsProvider);
  if (state.subscriptions.isEmpty) {
    return;
  }
  final pickedId = await showNestedSheet<String>(
    context,
    builder: (_) => _SubscriptionPickerSheet(state: state),
  );
  if (pickedId != null) {
    ref.read(subscriptionStatsProvider.notifier).selectSubscription(pickedId);
  }
}

class _SubscriptionPickerSheet extends StatefulWidget {
  const _SubscriptionPickerSheet({required this.state});

  final SubscriptionStatsState state;

  @override
  State<_SubscriptionPickerSheet> createState() =>
      _SubscriptionPickerSheetState();
}

class _SubscriptionPickerSheetState extends State<_SubscriptionPickerSheet> {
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
    final subscriptions = widget.state.subscriptions;
    final selectedId = widget.state.selectedSubscription?.id;
    final unitSystem = widget.state.settings.unitSystem;
    final displayMode = widget.state.settings.displayMode;

    return BaseScaffold(
      title: appLocalizations.trafficStatsSelectSub,
      body: Builder(
        builder: (context) => PrismListView(
          controller: _scrollController,
          itemCount: subscriptions.length,
          padding: context.listInsets.page(
            top: context.contentTopPadding,
            bottom: 20 + context.bottomInset,
          ),
          itemBuilder: (context, index) {
            final sub = subscriptions[index];
            final report = widget.state.reportsBySubId[sub.id];
            final todayBytes = report?.todaySummary?.totalBytes ?? 0;
            final isSelected = sub.id == selectedId;
            return ItemPositionProvider(
              position: ItemPosition.get(index, subscriptions.length),
              child: DecorationListItem(
                leading: GlyphIcon(
                  AppGlyphs.dataUsage,
                  color: isSelected
                      ? context.colorScheme.primary
                      : context.colorScheme.onSurfaceVariant,
                ),
                title: Text(
                  sub.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                subtitle: Text(
                  '${appLocalizations.trafficStatsTodayTotal}: '
                  '${TrafficFormatter.formatBytes(todayBytes, unitSystem: unitSystem, displayMode: displayMode)}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                trailing: isSelected
                    ? GlyphIcon(
                        AppGlyphs.check,
                        color: context.colorScheme.primary,
                      )
                    : null,
                onPressed: () => Navigator.of(context).pop(sub.id),
              ),
            );
          },
        ),
      ),
    );
  }
}
