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
  const SubscriptionEditorSheet({super.key, this.existing});

  final TrackedSubscription? existing;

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

  late bool _enabled;
  late bool _useLocalProxy;
  int? _tzOffsetOverride;
  String? _errorMessage;
  bool _saving = false;

  bool get _isEditing => widget.existing != null;

  bool get _isLinkedProfile =>
      widget.existing?.source == TrackedSubscriptionSource.linkedProfile;

  @override
  void initState() {
    super.initState();
    final existing = widget.existing;
    final defaultInterval = ref
        .read(subscriptionStatsProvider)
        .settings
        .defaultIntervalMinutes;
    _nameController = TextEditingController(text: existing?.name ?? '');
    _urlController = TextEditingController(text: existing?.url ?? '');
    _uaController = TextEditingController(text: existing?.userAgent ?? '');
    _intervalController = TextEditingController(
      text: '${existing?.intervalMinutes ?? defaultInterval}',
    );
    _enabled = existing?.enabled ?? true;
    _useLocalProxy = existing?.useLocalProxy ?? false;
    _tzOffsetOverride = existing?.tzOffsetMinutesOverride;
  }

  @override
  void dispose() {
    _nameController.dispose();
    _urlController.dispose();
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
    final name = _nameController.text.trim();
    final url = _urlController.text.trim();
    final interval = int.tryParse(_intervalController.text.trim());

    if (name.isEmpty) {
      setState(() {
        _errorMessage = appLocalizations.emptyTip(
          appLocalizations.trafficStatsSubName,
        );
      });
      return;
    }
    if (!url.isUrl) {
      setState(() {
        _errorMessage = appLocalizations.trafficStatsInvalidUrl;
      });
      return;
    }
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
      final existing = widget.existing;
      if (existing != null) {
        final uaText = _uaController.text.trim();
        await controller.updateSubscription(
          existing.copyWith(
            name: name,
            url: url,
            userAgent: uaText.isEmpty ? null : uaText,
            clearUserAgent: uaText.isEmpty,
            useLocalProxy: _useLocalProxy,
            enabled: _enabled,
            intervalMinutes: interval,
            tzOffsetMinutesOverride: _tzOffsetOverride,
            clearTzOffsetOverride: _tzOffsetOverride == null,
          ),
        );
      } else {
        await controller.addStandaloneSubscription(
          name: name,
          url: url,
          userAgent: _uaController.text.trim(),
          useLocalProxy: _useLocalProxy,
          intervalMinutes: interval,
          tzOffsetMinutesOverride: _tzOffsetOverride,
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
            secretUrl: url,
          );
          _saving = false;
        });
      }
    }
  }

  Future<void> _delete() async {
    final existing = widget.existing;
    if (existing == null) {
      return;
    }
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
          ? appLocalizations.trafficStatsEditSubscription
          : appLocalizations.trafficStatsAddUrl,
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
          items: [
            FormRow(
              title: appLocalizations.trafficStatsSubName,
              trailing: FormRowTextField(
                controller: _nameController,
                hintText: appLocalizations.name,
              ),
            ),
            if (!_isLinkedProfile)
              FormRow(
                title: appLocalizations.trafficStatsSubUrl,
                trailing: FormRowTextField(
                  controller: _urlController,
                  hintText: 'https://...',
                  keyboardType: TextInputType.url,
                  autocorrect: false,
                ),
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
          items: [
            if (_isEditing)
              ListItem.toggle(
                title: Text(appLocalizations.trafficStatsTracking),
                value: _enabled,
                onChanged: (value) => setState(() => _enabled = value),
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
          ],
        ),
      ],
    );
  }
}

Future<void> showLinkProfileDialog(BuildContext context, WidgetRef ref) async {
  final appLocalizations = context.appLocalizations;
  final profiles = ref.read(profilesProvider);
  final trackedProfileIds = {
    for (final sub in ref.read(subscriptionStatsProvider).subscriptions)
      if (sub.profileId != null) sub.profileId!,
  };
  final candidates = [
    for (final profile in profiles)
      if (profile.type == ProfileType.url &&
          profile.url.trim().isNotEmpty &&
          !trackedProfileIds.contains(profile.id))
        profile,
  ];

  if (candidates.isEmpty) {
    await dialogs.showAlert(
      title: appLocalizations.trafficStatsLinkProfile,
      message: TextSpan(text: appLocalizations.trafficStatsNoUrlProfiles),
    );
    return;
  }

  final picked = await showNestedSheet<Profile>(
    context,
    builder: (sheetContext) => _ProfilePickerSheet(candidates: candidates),
  );
  if (picked != null) {
    try {
      await ref.read(subscriptionStatsProvider.notifier).linkProfile(picked);
    } catch (e) {
      await dialogs.showAlert(
        title: appLocalizations.error,
        message: TextSpan(
          text: SubscriptionHeaderParser.sanitizeErrorMessage(
            e.toString(),
            secretUrl: picked.url,
          ),
        ),
      );
    }
  }
}

class _ProfilePickerSheet extends StatelessWidget {
  const _ProfilePickerSheet({required this.candidates});

  final List<Profile> candidates;

  @override
  Widget build(BuildContext context) {
    final appLocalizations = context.appLocalizations;
    return BaseScaffold(
      title: appLocalizations.trafficStatsLinkProfile,
      body: PrismListView(
        itemCount: candidates.length,
        padding: context.listInsets.page(
          top: context.sectionsTopPadding,
          bottom: 20 + context.bottomInset,
        ),
        itemBuilder: (context, index) {
          final profile = candidates[index];
          return ItemPositionProvider(
            position: ItemPosition.get(index, candidates.length),
            child: DecorationListItem(
              leading: const GlyphIcon(AppGlyphs.link),
              title: Text(profile.realLabel),
              subtitle: Text(
                TrackedSubscription(
                  id: 'preview:${profile.id}',
                  source: TrackedSubscriptionSource.linkedProfile,
                  profileId: profile.id,
                  name: profile.realLabel,
                  url: profile.url,
                  createdAtMs: 0,
                  updatedAtMs: 0,
                ).maskedUrl,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              onPressed: () => Navigator.of(context).pop(profile),
            ),
          );
        },
      ),
    );
  }
}
