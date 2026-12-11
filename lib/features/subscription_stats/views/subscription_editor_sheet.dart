import 'dart:async';

import 'package:fl_clash/common/common.dart';
import 'package:fl_clash/enum/enum.dart';
import 'package:fl_clash/features/form/form.dart';
import 'package:fl_clash/models/profile.dart';
import 'package:fl_clash/providers/providers.dart';
import 'package:fl_clash/ui/icons/icons.dart';
import 'package:fl_clash/widgets/widgets.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/stats_time_config.dart';
import '../models/tracked_subscription.dart';
import '../parser/subscription_header_parser.dart';
import '../providers/stats_providers.dart';

class SubscriptionEditorSheet extends ConsumerStatefulWidget {
  const SubscriptionEditorSheet({super.key, required this.existing});

  final TrackedSubscription existing;

  @override
  ConsumerState<SubscriptionEditorSheet> createState() =>
      _SubscriptionEditorSheetState();
}

class _SubscriptionEditorSheetState
    extends ConsumerState<SubscriptionEditorSheet> {
  late final TextEditingController _uaController;
  late final TextEditingController _intervalController;

  late bool _enabled;
  late bool _useLocalProxy;
  late bool _notifyOnAutoSync;
  int? _tzOffsetOverride;
  String? _errorMessage;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    final existing = widget.existing;
    _uaController = TextEditingController(text: existing.userAgent ?? '');
    _intervalController = TextEditingController(
      text: '${existing.intervalMinutes}',
    );
    _enabled = existing.enabled;
    _useLocalProxy = existing.useLocalProxy;
    _notifyOnAutoSync = existing.notifyOnAutoSync;
    _tzOffsetOverride = existing.tzOffsetMinutesOverride;
  }

  @override
  void dispose() {
    _uaController.dispose();
    _intervalController.dispose();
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
    final interval = int.tryParse(_intervalController.text.trim());

    if (interval == null || interval < 15) {
      setState(() {
        _errorMessage = appLocalizations.trafficStatsInvalidInterval;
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
      await controller.updateSubscription(
        widget.existing.copyWith(
          userAgent: uaText.isEmpty ? null : uaText,
          clearUserAgent: uaText.isEmpty,
          useLocalProxy: _useLocalProxy,
          enabled: _enabled,
          notifyOnAutoSync: _notifyOnAutoSync,
          intervalMinutes: interval,
          tzOffsetMinutesOverride: _tzOffsetOverride,
          clearTzOffsetOverride: _tzOffsetOverride == null,
        ),
      );
      if (mounted) {
        Navigator.of(context).pop(true);
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _errorMessage = SubscriptionHeaderParser.sanitizeErrorMessage(
            e.toString(),
            secretUrl: widget.existing.url,
          );
          _saving = false;
        });
      }
    }
  }

  Future<void> _delete() async {
    final existing = widget.existing;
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
      title: widget.existing.name,
      error: _errorMessage,
      saving: _saving,
      onSave: _save,
      actions: [
        IconButtonData(
          glyph: AppGlyphs.delete,
          tooltip: appLocalizations.delete,
          onPressed: _saving ? null : _delete,
        ),
      ],
      children: [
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
              title: Text(appLocalizations.trafficStatsUseLocalProxy),
              value: _useLocalProxy,
              onChanged: (value) => setState(() => _useLocalProxy = value),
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
              ),
            ),
          ],
        ),
      ],
    );
  }
}

Future<void> showLinkProfileDialog(BuildContext context, WidgetRef ref) async {
  final appLocalizations = context.appLocalizations;
  final profiles = ref.read(profilesProvider);
  final trackedSubs = ref.read(subscriptionStatsProvider).subscriptions;
  final trackedProfileIds = <int>{
    for (final sub in trackedSubs)
      if (sub.profileId != null) sub.profileId!,
  };
  final trackedUrls = <String>{
    for (final sub in trackedSubs)
      if (normalizeSubscriptionUrl(sub.url).isNotEmpty)
        normalizeSubscriptionUrl(sub.url),
  };
  final seenCandidateUrls = <String>{};
  final candidates = <Profile>[];
  for (final profile in profiles) {
    if (profile.type != ProfileType.url || profile.url.trim().isEmpty) {
      continue;
    }
    if (trackedProfileIds.contains(profile.id)) {
      continue;
    }
    final normUrl = normalizeSubscriptionUrl(profile.url);
    if (normUrl.isNotEmpty &&
        (trackedUrls.contains(normUrl) || !seenCandidateUrls.add(normUrl))) {
      continue;
    }
    candidates.add(profile);
  }

  if (candidates.isEmpty) {
    await dialogs.showAlert(
      title: appLocalizations.trafficStatsLinkProfile,
      message: TextSpan(text: appLocalizations.trafficStatsNoUrlProfiles),
    );
    return;
  }

  final picked = await showNestedSheet<List<Profile>>(
    context,
    builder: (_) => _ProfilePickerSheet(candidates: candidates),
  );
  if (picked != null && picked.isNotEmpty) {
    try {
      await ref.read(subscriptionStatsProvider.notifier).linkProfiles(picked);
    } catch (e) {
      await dialogs.showAlert(
        title: appLocalizations.error,
        message: TextSpan(
          text: SubscriptionHeaderParser.sanitizeErrorMessage(e.toString()),
        ),
      );
    }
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

class _ProfilePickerSheet extends StatefulWidget {
  const _ProfilePickerSheet({required this.candidates});

  final List<Profile> candidates;

  @override
  State<_ProfilePickerSheet> createState() => _ProfilePickerSheetState();
}

class _ProfilePickerSheetState extends State<_ProfilePickerSheet> {
  late final ScrollController _scrollController;
  final Set<int> _selectedIds = <int>{};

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

  void _toggleProfile(int id) {
    setState(() {
      if (!_selectedIds.remove(id)) {
        _selectedIds.add(id);
      }
    });
  }

  void _toggleAll() {
    setState(() {
      if (_selectedIds.length == widget.candidates.length) {
        _selectedIds.clear();
      } else {
        _selectedIds.addAll(widget.candidates.map((p) => p.id));
      }
    });
  }

  void _confirm() {
    if (_selectedIds.isEmpty) {
      return;
    }
    final picked = [
      for (final profile in widget.candidates)
        if (_selectedIds.contains(profile.id)) profile,
    ];
    Navigator.of(context).pop(picked);
  }

  @override
  Widget build(BuildContext context) {
    final appLocalizations = context.appLocalizations;
    final allSelected =
        widget.candidates.isNotEmpty &&
        _selectedIds.length == widget.candidates.length;
    return Scaffold(
      title: _selectedIds.isEmpty
          ? appLocalizations.trafficStatsLinkProfile
          : appLocalizations.trafficStatsLinkSelectedCount(_selectedIds.length),
      iconActions: [
        IconButtonData(
          glyph: allSelected ? AppGlyphs.deselect : AppGlyphs.selectAll,
          tooltip: allSelected
              ? appLocalizations.cancelSelectAll
              : appLocalizations.selectAll,
          onPressed: _toggleAll,
        ),
        if (_selectedIds.isNotEmpty)
          IconButtonData(
            glyph: AppGlyphs.check,
            tooltip: appLocalizations.confirm,
            onPressed: _confirm,
          ),
      ],
      body: Builder(
        builder: (context) => PrismListView(
          controller: _scrollController,
          itemCount: widget.candidates.length,
          padding: context.listInsets.page(
            top: context.contentTopPadding,
            bottom: 20 + context.bottomInset,
          ),
          itemBuilder: (context, index) {
            final profile = widget.candidates[index];
            final selected = _selectedIds.contains(profile.id);
            return ItemPositionProvider(
              position: ItemPosition.get(index, widget.candidates.length),
              child: DecorationListItem(
                leading: Checkbox(
                  value: selected,
                  onChanged: (_) => _toggleProfile(profile.id),
                ),
                title: Text(
                  profile.realLabel,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                onPressed: () => _toggleProfile(profile.id),
              ),
            );
          },
        ),
      ),
    );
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
