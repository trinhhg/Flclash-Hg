import 'dart:async';

import 'package:fl_clash/common/common.dart';
import 'package:fl_clash/ui/icons/icons.dart';
import 'package:fl_clash/widgets/widgets.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../providers/stats_providers.dart';

class PushNotificationsSettingsView extends ConsumerStatefulWidget {
  const PushNotificationsSettingsView({super.key});

  @override
  ConsumerState<PushNotificationsSettingsView> createState() =>
      _PushNotificationsSettingsViewState();
}

class _PushNotificationsSettingsViewState
    extends ConsumerState<PushNotificationsSettingsView> {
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

  Future<void> _setAll(bool enabled) async {
    final controller = ref.read(subscriptionStatsProvider.notifier);
    if (enabled && system.isAndroid) {
      unawaited(controller.requestNotificationPermission());
    }
    await controller.updateAllSubscriptions(
      (sub) => sub.copyWith(notifyOnAutoSync: enabled),
      reason: 'push_notifications_batch_updated',
    );
    if (mounted) {
      dialogs.showBanner(
        context.appLocalizations.trafficStatsAppliedToAllBanner,
        level: BannerLevel.success,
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

  @override
  Widget build(BuildContext context) {
    final l10n = context.appLocalizations;
    final state = ref.watch(subscriptionStatsProvider);
    final subscriptions = state.subscriptions;
    final enabledCount = subscriptions.where((s) => s.notifyOnAutoSync).length;
    final allEnabled =
        subscriptions.isNotEmpty && enabledCount == subscriptions.length;

    final sections = <Widget>[
      generateSection(
        title: l10n.trafficStatsApplyAllSection,
        items: [
          ListItem.toggle(
            leading: const GlyphIcon(AppGlyphs.send),
            title: Text(
              l10n.trafficStatsPushNotifAll,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
            subtitle: Text(
              subscriptions.isEmpty
                  ? l10n.trafficStatsPushNotifDesc
                  : l10n.trafficStatsPushNotifEnabledCount(
                      enabledCount,
                      subscriptions.length,
                    ),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
            value: allEnabled,
            onChanged: subscriptions.isEmpty
                ? (_) {}
                : (v) => unawaited(_setAll(v)),
          ),
          if (system.isAndroid)
            ListItem(
              leading: const GlyphIcon(AppGlyphs.bolt),
              title: Text(
                l10n.trafficStatsSendTestNotification,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
              subtitle: Text(
                l10n.trafficStatsSendTestNotificationDesc,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
              onTap: () => unawaited(_sendTestNotification()),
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
                  color: sub.notifyOnAutoSync
                      ? context.colorScheme.primary
                      : context.colorScheme.onSurfaceVariant,
                ),
                title: Text(
                  sub.name,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
                subtitle: Text(
                  sub.providerName != null && sub.providerName!.isNotEmpty
                      ? sub.providerName!
                      : (sub.enabled
                            ? l10n.trafficStatsTracking
                            : l10n.trafficStatsPaused),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                value: sub.notifyOnAutoSync,
                onChanged: (v) {
                  final controller = ref.read(
                    subscriptionStatsProvider.notifier,
                  );
                  if (v && system.isAndroid) {
                    unawaited(controller.requestNotificationPermission());
                  }
                  unawaited(
                    controller.updateSubscription(
                      sub.copyWith(notifyOnAutoSync: v),
                    ),
                  );
                },
              ),
          ],
        ),
    ];

    return BaseScaffold(
      title: l10n.trafficStatsPushNotifTitle,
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
