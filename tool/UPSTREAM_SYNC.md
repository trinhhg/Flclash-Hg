# Kiến trúc Flclash Hg (`0.9.5 hg 3`) — App Tracking Lưu Lượng Chuyên Dụng

Bắt đầu từ phiên bản **0.9.5 hg 3** (`com.trinhhg.flclash`), **Flclash Hg** được tinh gọn thành ứng dụng chuyên theo dõi lưu lượng subscription reseller (giữ nguyên giao diện Prism UI / Grey Glass trên nền Flutter `v0.9.5`, không chạy lõi Go VPN/Clash).

## 1. Thông tin đóng gói & chữ ký
- **Package ID Android**: `com.trinhhg.flclash` (`android/app/build.gradle.kts`)
- **Tên ứng dụng & Version**: `Flclash Hg` · `0.9.5 hg 3` (`pubspec.yaml` + `android/app/build.gradle.kts`)
- **Nhánh phát triển**: `mod/traffic-stats` trên `https://github.com/trinhhg/Flclash-Hg`
- **Keystore phát hành**: `trinhhg.jks` cấu hình qua GitHub Secrets (`KEYSTORE`, `KEY_ALIAS`, `STORE_PASSWORD`, `KEY_PASSWORD`) để cài đè liền mạch qua các bản `0.9.5 hg 3+`.
- **Chuyển dữ liệu từ bản cũ (`com.follow.flclash.hg`)**: Xuất tệp JSON sao lưu từ bản cũ rồi nhập trực tiếp vào bản mới (`version: 1` tương thích hoàn toàn).

## 2. Những thành phần đã lược bỏ
- **Android Gradle**: Gỡ bỏ module `:core` và `:service` khỏi `android/settings.gradle.kts` và `android/app/build.gradle.kts`.
- **Android Manifest & Kotlin**: Xóa `VpnService`, `TileService`, `QuickActionActivity`, `ServiceState*`, `ServiceController`, deep links `clash://`, cùng các quyền nhạy cảm không cần thiết (`FOREGROUND_SERVICE`, `ACCESS_*_LOCATION`, `QUERY_ALL_PACKAGES`, `GET_INSTALLED_APPS`). Chỉ giữ `INTERNET`, `ACCESS_NETWORK_STATE`, `POST_NOTIFICATIONS`, `REQUEST_IGNORE_BATTERY_OPTIMIZATIONS`, `RECEIVE_BOOT_COMPLETED`, `SCHEDULE_EXACT_ALARM`, `WAKE_LOCK`.
- **Flutter Boot & UI**: Gỡ bỏ khởi tạo `RustLib`, `CoreManager`, `VpnManager`, `FlClashHttpOverrides` proxy override và ẩn toàn bộ tab VPN/Proxy/MITM/Rules, thay bằng 3 tab chính:
  1. **Tổng quan (`PortfolioOverviewView`)**
  2. **Thống kê (`TrafficStatsView` + biểu đồ cột 7 ngày)**
  3. **Nguồn & Cài đặt (`SourcesAndSettingsView` + Cảnh báo thông minh + Telegram Bot + Auto Backup)**
- **CI GitHub Actions (`.github/workflows/mod-android-apk.yaml`)**: Không còn bước cài Go / Android NDK / CA bundle nên thời gian verify và build APK giảm mạnh.

## 3. Cấu trúc mã nguồn cốt lõi của Mod
- **Flutter (`lib/features/subscription_stats/`)**:
  - `models/`: `stats_global_settings.dart`, `tracked_subscription.dart`, `header_snapshot.dart`, `stats_time_config.dart`, `sync_log_entry.dart`, `traffic_report.dart`.
  - `engine/traffic_calculator.dart`: tính delta/reset/ngày UTC+7/UTC+8/grace qua 0h, dự báo số ngày còn lại (`computeForecast`), ước tính chi phí/TB (`computeCostEstimate`), tổng hợp Portfolio (`buildPortfolioSummary`), báo cáo nhanh (`formatQuickPortfolioReport`).
  - `service/`: `stats_poller.dart` (UA sạch, chống HTTP 403 bằng fallback UA, WAF detect, pacing), `stats_auto_backup.dart` (tự động lưu JSON mỗi ngày vào `auto_backups/`).
  - `storage/stats_database.dart`: SQLite độc lập `subscription_stats.sqlite`.
  - `views/` & `widgets/`: `portfolio_overview_view.dart`, `traffic_stats_view.dart`, `sources_and_settings_view.dart`, `subscription_editor_sheet.dart`, `smart_alerts_settings_view.dart`, `telegram_settings_view.dart`, `snapshot_history_view.dart`, `period_summary_card.dart`, `seven_day_mini_chart.dart`, `sync_diagnostics_cards.dart`.
- **Android Kotlin (`android/app/src/main/kotlin/com/follow/clash/stats/`)**:
  - `StatsHttpFetcher.kt`, `StatsHeaderParser.kt`, `StatsTimeMath.kt`, `StatsAlertEvaluator.kt`, `StatsTelegramSender.kt`, `StatsNotifier.kt`, `StatsWorkerStore.kt`, `StatsSyncEngine.kt`, `StatsSyncWorker.kt`, `StatsAlarmScheduler.kt`, `StatsAlarmReceiver.kt`, `StatsBootReceiver.kt`, `SubscriptionStatsPlugin.kt`.

## 4. Kiểm thử trước khi phát hành
```bash
flutter gen-l10n
dart format --output=none --set-exit-if-changed lib/features/subscription_stats test/features/subscription_stats lib/views/navigation.dart
flutter analyze --no-fatal-infos lib/features/subscription_stats test/features/subscription_stats lib/views/navigation.dart lib/main.dart lib/application.dart lib/bootstrap.dart
flutter test test/features/subscription_stats test/views/navigation_test.dart test/l10n/localization_contract_test.dart test/lint/superellipse_corners_test.dart test/lint/dynamic_message_key_test.dart test/lint/circular_progress_test.dart
```
Android JVM tests chạy tự động trong job `verify` của `.github/workflows/mod-android-apk.yaml` (`./gradlew :common:testDebugUnitTest :app:testDebugUnitTest`).
