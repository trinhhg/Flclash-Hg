import 'dart:async';

import 'package:fl_clash/common/common.dart';
import 'package:fl_clash/ui/icons/icons.dart';
import 'package:fl_clash/widgets/widgets.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/stats_global_settings.dart';
import '../models/tracked_subscription.dart';
import '../providers/stats_providers.dart';

class HttpConnectionSettingsView extends ConsumerStatefulWidget {
  const HttpConnectionSettingsView({super.key});

  @override
  ConsumerState<HttpConnectionSettingsView> createState() =>
      _HttpConnectionSettingsViewState();
}

class _HttpConnectionSettingsViewState
    extends ConsumerState<HttpConnectionSettingsView> {
  static const _delayPresets = <int>[0, 500, 800, 1500, 3000];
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

  Future<void> _pickDefaultUa(StatsGlobalSettings settings) async {
    final l10n = context.appLocalizations;
    final raw = await dialogs.showCommonDialog<String>(
      child: InputDialog(
        title: l10n.trafficStatsDefaultUa,
        value: settings.defaultUserAgent,
      ),
    );
    if (raw != null && raw.trim().isNotEmpty) {
      await _update(settings.copyWith(defaultUserAgent: raw.trim()));
    }
  }

  Future<void> _pickSubUa(
    TrackedSubscription sub,
    StatsGlobalSettings settings,
  ) async {
    final l10n = context.appLocalizations;
    final raw = await dialogs.showCommonDialog<String>(
      child: InputDialog(
        title: sub.name,
        labelText: l10n.trafficStatsUsingDefault(settings.defaultUserAgent),
        value: sub.userAgent ?? '',
      ),
    );
    if (raw == null) {
      return;
    }
    final trimmed = raw.trim();
    await ref
        .read(subscriptionStatsProvider.notifier)
        .updateSubscription(
          sub.copyWith(
            userAgent: trimmed.isEmpty ? null : trimmed,
            clearUserAgent: trimmed.isEmpty,
          ),
        );
  }

  Future<void> _resetAllUaToDefault() async {
    await ref
        .read(subscriptionStatsProvider.notifier)
        .updateAllSubscriptions(
          (sub) => sub.copyWith(clearUserAgent: true),
          reason: 'ua_reset_all',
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

    final uaOptions = {
      ...StatsGlobalSettings.userAgentPresets,
      settings.defaultUserAgent,
    }.toList();

    final sections = <Widget>[
      generateSection(
        title: l10n.trafficStatsApplyAllSection,
        items: [
          ListItem<String>.options(
            leading: const GlyphIcon(AppGlyphs.devices),
            title: Text(l10n.trafficStatsDefaultUa),
            subtitle: Text(
              settings.defaultUserAgent,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            options: uaOptions,
            value: settings.defaultUserAgent,
            textBuilder: (ua) => ua,
            onChanged: (ua) =>
                unawaited(_update(settings.copyWith(defaultUserAgent: ua))),
          ),
          ListItem(
            leading: const GlyphIcon(AppGlyphs.edit),
            title: Text('${l10n.custom} User-Agent'),
            subtitle: Text(
              settings.defaultUserAgent,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            onTap: () => unawaited(_pickDefaultUa(settings)),
          ),
          ListItem.toggle(
            leading: const GlyphIcon(AppGlyphs.refresh),
            title: Text(
              l10n.trafficStatsRetry403,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
            subtitle: Text(
              l10n.trafficStatsRetry403Desc,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
            value: settings.retry403WithFallbackUa,
            onChanged: (v) => unawaited(
              _update(settings.copyWith(retry403WithFallbackUa: v)),
            ),
          ),
          ListItem<int>.options(
            leading: const GlyphIcon(AppGlyphs.clock),
            title: Text(l10n.trafficStatsRequestDelay),
            options: {..._delayPresets, settings.interRequestDelayMs}.toList()
              ..sort(),
            value: settings.interRequestDelayMs,
            textBuilder: (ms) => '${ms}ms',
            onChanged: (ms) =>
                unawaited(_update(settings.copyWith(interRequestDelayMs: ms))),
          ),
          if (subscriptions.isNotEmpty)
            ListItem(
              leading: GlyphIcon(
                AppGlyphs.checkCircle,
                color: context.colorScheme.primary,
              ),
              title: Text(
                l10n.trafficStatsApplyUaAll,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
              subtitle: Text(
                settings.defaultUserAgent,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              onTap: () => unawaited(_resetAllUaToDefault()),
            ),
        ],
      ),
      if (subscriptions.isNotEmpty)
        generateSection(
          title: l10n.trafficStatsPerSourceSection,
          items: [
            for (final sub in subscriptions)
              ListItem(
                leading: GlyphIcon(
                  AppGlyphs.dataUsage,
                  color: sub.userAgent != null
                      ? context.colorScheme.primary
                      : context.colorScheme.onSurfaceVariant,
                ),
                title: Text(
                  sub.name,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
                subtitle: Text(
                  sub.userAgent != null && sub.userAgent!.isNotEmpty
                      ? sub.userAgent!
                      : l10n.trafficStatsUsingDefault(
                          settings.defaultUserAgent,
                        ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                trailing: const GlyphIcon(AppGlyphs.edit, size: 18),
                onTap: () => unawaited(_pickSubUa(sub, settings)),
              ),
          ],
        ),
    ];

    return BaseScaffold(
      title: l10n.trafficStatsHttpSection,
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
