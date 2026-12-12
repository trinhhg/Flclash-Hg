import 'dart:async';

import 'package:fl_clash/common/common.dart';
import 'package:fl_clash/ui/icons/icons.dart';
import 'package:fl_clash/widgets/widgets.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/stats_global_settings.dart';
import '../providers/stats_providers.dart';

class TelegramSettingsView extends ConsumerStatefulWidget {
  const TelegramSettingsView({super.key});

  @override
  ConsumerState<TelegramSettingsView> createState() =>
      _TelegramSettingsViewState();
}

class _TelegramSettingsViewState extends ConsumerState<TelegramSettingsView> {
  late final ScrollController _scrollController;
  bool _testing = false;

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

  Future<void> _editBotToken(StatsGlobalSettings settings) async {
    final l10n = context.appLocalizations;
    final raw = await dialogs.showCommonDialog<String>(
      child: InputDialog(
        title: l10n.trafficStatsTelegramToken,
        value: settings.telegramBotToken,
        obscureText: true,
      ),
    );
    if (raw != null) {
      await _update(settings.copyWith(telegramBotToken: raw.trim()));
    }
  }

  Future<void> _editChatId(StatsGlobalSettings settings) async {
    final l10n = context.appLocalizations;
    final raw = await dialogs.showCommonDialog<String>(
      child: InputDialog(
        title: l10n.trafficStatsTelegramChatId,
        value: settings.telegramChatId,
      ),
    );
    if (raw != null) {
      await _update(settings.copyWith(telegramChatId: raw.trim()));
    }
  }

  Future<void> _sendTest(StatsGlobalSettings settings) async {
    if (_testing) return;
    setState(() => _testing = true);
    final l10n = context.appLocalizations;
    try {
      final res = await ref
          .read(subscriptionStatsProvider.notifier)
          .sendTestTelegram(
            botToken: settings.telegramBotToken,
            chatId: settings.telegramChatId,
          );
      if (!mounted) return;
      final ok = res['ok'] == true;
      final err = (res['error'] as String?) ?? l10n.error;
      dialogs.showBanner(
        ok
            ? l10n.trafficStatsTelegramTestOk
            : l10n.trafficStatsTelegramTestFailed(err),
        level: ok ? BannerLevel.success : BannerLevel.error,
      );
    } finally {
      if (mounted) {
        setState(() => _testing = false);
      }
    }
  }

  String _maskToken(String token) {
    final t = token.trim();
    if (t.isEmpty) return '—';
    if (t.length <= 10) return '••••';
    return '${t.substring(0, 6)}••••${t.substring(t.length - 4)}';
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.appLocalizations;
    final state = ref.watch(subscriptionStatsProvider);
    final settings = state.settings;
    final subscriptions = state.subscriptions;

    final sections = <Widget>[
      generateSection(
        items: [
          ListItem.toggle(
            leading: const GlyphIcon(AppGlyphs.send),
            title: Text(l10n.trafficStatsTelegramEnable),
            subtitle: Text(l10n.trafficStatsTelegramDesc),
            value: settings.telegramEnabled,
            onChanged: (v) =>
                unawaited(_update(settings.copyWith(telegramEnabled: v))),
          ),
          ListItem(
            leading: const GlyphIcon(AppGlyphs.key),
            title: Text(l10n.trafficStatsTelegramToken),
            subtitle: Text(_maskToken(settings.telegramBotToken)),
            trailing: const GlyphIcon(AppGlyphs.edit),
            onTap: () => unawaited(_editBotToken(settings)),
          ),
          ListItem(
            leading: const GlyphIcon(AppGlyphs.account),
            title: Text(l10n.trafficStatsTelegramChatId),
            subtitle: Text(
              settings.telegramChatId.isEmpty ? '—' : settings.telegramChatId,
            ),
            trailing: const GlyphIcon(AppGlyphs.edit),
            onTap: () => unawaited(_editChatId(settings)),
          ),
          ListItem(
            leading: const GlyphIcon(AppGlyphs.send),
            title: Text(l10n.trafficStatsTelegramTest),
            trailing: _testing ? const ActivityIndicator(size: 18) : null,
            onTap: () => unawaited(_sendTest(settings)),
          ),
        ],
      ),
      generateSection(
        items: [
          ListItem.toggle(
            leading: const GlyphIcon(AppGlyphs.sync),
            title: Text(l10n.trafficStatsTelegramOnSync),
            value: settings.telegramOnAutoSync,
            onChanged: (v) =>
                unawaited(_update(settings.copyWith(telegramOnAutoSync: v))),
          ),
          ListItem.toggle(
            leading: const GlyphIcon(AppGlyphs.warning),
            title: Text(l10n.trafficStatsTelegramOnAlert),
            value: settings.telegramOnSmartAlert,
            onChanged: (v) =>
                unawaited(_update(settings.copyWith(telegramOnSmartAlert: v))),
          ),
          ListItem.toggle(
            leading: const GlyphIcon(AppGlyphs.clock),
            title: Text(l10n.trafficStatsTelegramDaily),
            value: settings.telegramDailySummaryEnabled,
            onChanged: (v) => unawaited(
              _update(settings.copyWith(telegramDailySummaryEnabled: v)),
            ),
          ),
        ],
      ),
      if (subscriptions.isNotEmpty)
        generateSection(
          title: l10n.trafficStatsSourcesSection,
          items: [
            for (final sub in subscriptions)
              ListItem.toggle(
                leading: const GlyphIcon(AppGlyphs.dataUsage),
                title: Text(
                  sub.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                subtitle: sub.providerName != null
                    ? Text(sub.providerName!)
                    : null,
                value: sub.telegramEnabled,
                onChanged: (v) => unawaited(
                  ref
                      .read(subscriptionStatsProvider.notifier)
                      .updateSubscription(sub.copyWith(telegramEnabled: v)),
                ),
              ),
          ],
        ),
    ];

    return BaseScaffold(
      title: l10n.trafficStatsTelegramTitle,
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
