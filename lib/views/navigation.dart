import 'package:fl_clash/common/app_ports.dart';
import 'package:fl_clash/enum/enum.dart';
import 'package:fl_clash/features/subscription_stats/views/portfolio_overview_view.dart';
import 'package:fl_clash/features/subscription_stats/views/sources_and_settings_view.dart';
import 'package:fl_clash/features/subscription_stats/views/sync_history_logs_view.dart';
import 'package:fl_clash/features/subscription_stats/views/traffic_stats_view.dart';
import 'package:fl_clash/features/subscription_stats/views/traffic_usage_view.dart';
import 'package:fl_clash/models/models.dart';
import 'package:fl_clash/ui/icons/app_glyphs.dart';

class Navigation implements NavigationPort {
  static Navigation? _instance;

  @override
  List<NavigationItem> getItems({
    bool openLogs = false,
    bool hasProxies = false,
    bool capturing = false,
  }) {
    return [
      NavigationItem(
        glyph: AppGlyphs.dashboard,
        label: PageLabel.dashboard,
        builder: (_) => const PortfolioOverviewView(),
      ),
      NavigationItem(
        glyph: AppGlyphs.status,
        label: PageLabel.trafficUsage,
        builder: (_) => const TrafficUsageView(),
      ),
      NavigationItem(
        glyph: AppGlyphs.dataUsage,
        label: PageLabel.trafficStats,
        builder: (_) => const TrafficStatsView(),
      ),
      NavigationItem(
        glyph: AppGlyphs.logs,
        label: PageLabel.logs,
        builder: (_) => const SyncHistoryLogsView(),
      ),
      NavigationItem(
        glyph: AppGlyphs.sliders,
        label: PageLabel.tools,
        builder: (_) => const SourcesAndSettingsView(),
        modes: [NavigationItemMode.desktop, NavigationItemMode.mobile],
      ),
    ];
  }

  Navigation._internal();

  factory Navigation() {
    _instance ??= Navigation._internal();
    return _instance!;
  }
}

final navigation = Navigation();
