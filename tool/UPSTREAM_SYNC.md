# Quy trình duy trì & nâng cấp theo FlClash Upstream

Tài liệu này mô tả cấu trúc mã nguồn bản mod **Flclash Hg** để khi `concord-net/FlClash` phát hành bản chính thức mới (`vX.Y.Z`), việc đồng bộ nền và build lại APK diễn ra nhanh chóng, an toàn và không mất tính năng.

## 1. Thông tin nền hiện tại
- **Upstream gốc**: `https://github.com/concord-net/FlClash`
- **Tag nền ổn định đang sử dụng**: `v0.9.5` (commit gốc `deba70d8`, không dùng bản `-pre` để tránh rủi ro Core và không dính nhãn `PRE`)
- **Nhánh phát triển mod**: `mod/traffic-stats` trên `https://github.com/trinhhg/Flclash-Hg`
- **Package ID Android**: `com.follow.flclash.hg`
- **Tên ứng dụng & Version hiển thị**: `Flclash Hg` · `<versionName> hg` (hiện tại `0.9.5 hg` cấu hình tại `android/app/build.gradle.kts`)

## 2. Bản đồ kiến trúc sửa đổi (tách riêng 95% khỏi code gốc)

### A. Các thư mục hoàn toàn độc lập của bản Mod
1. **Flutter / Dart**:
   - `lib/features/subscription_stats/` (models, parser, `StatsDatabase` SQLite riêng `subscription_stats.sqlite`, `TrafficCalculator` UTC+8/UTC+7 & quy tắc qua 0h, poller, providers, UI `TrafficStatsView`, cài đặt, lịch sử, bảng trạng thái & nhật ký đồng bộ).
   - `test/features/subscription_stats/` (unit & widget tests toàn diện).
2. **Android Kotlin**:
   - `android/app/src/main/kotlin/com/follow/clash/stats/` (`StatsSyncEngine.kt`, `StatsSyncWorker.kt`, `StatsAlarmScheduler.kt`, `StatsAlarmReceiver.kt`, `StatsWorkerStore.kt`, `StatsHttpFetcher.kt`, `StatsHeaderParser.kt`, `StatsTimeMath.kt`, `StatsNotifier.kt`, `StatsBootReceiver.kt`, `SubscriptionStatsPlugin.kt`).
   - `android/tests/app/` (`StatsSyncEngineTest.kt`, `StatsWorkerStoreTest.kt`, `StatsHeaderParserTest.kt`).
3. **Đa ngôn ngữ & CI**:
   - `arb/intl_vi.arb` (Việt hóa đầy đủ) và các khóa `trafficStats*` cuối 8 tệp `arb/intl_*.arb`.
   - `.github/workflows/mod-android-apk.yaml` (workflow kiểm thử Dart + Android JVM + build APK `--env stable`).

### B. Điểm chạm tối thiểu vào mã gốc FlClash
Chỉ sửa ít dòng tại các tệp sau để nối hook — khi rebase lên bản upstream mới chỉ cần kiểm tra đúng các tệp này:
- **Android**:
  - `android/gradle/libs.versions.toml` (thêm `androidx-work-runtime`)
  - `android/app/build.gradle.kts` (`applicationId`, `versionName = "${flutter.versionName} hg"`, đọc `storeFile` từ `local.properties`, thêm `androidx.core` và `androidx.work.runtime`)
  - `android/app/src/main/res/values/strings.xml` (`app_name` = `Flclash Hg`)
  - `android/app/src/main/AndroidManifest.xml` (`RECEIVE_BOOT_COMPLETED`, `SCHEDULE_EXACT_ALARM`, `WAKE_LOCK`, đăng ký `StatsBootReceiver` và `StatsAlarmReceiver`)
  - `android/app/proguard-rules.pro` (`-keep class com.follow.clash.stats.** { *; }`)
  - `android/app/src/main/kotlin/com/follow/clash/MainActivity.kt` (đăng ký `SubscriptionStatsPlugin()`)
- **Flutter**:
  - `lib/enum/enum.dart` (thêm `PageLabel.trafficStats`)
  - `lib/views/navigation.dart` (thêm tab Thống kê vào thanh điều hướng)
  - `lib/providers/actions/profiles.dart` (gọi `recordFromProfileUpdate` sau khi cập nhật profile)
  - `lib/application.dart` (khởi tạo `subscriptionStatsProvider` và lắng nghe `AppLifecycleState.resumed`)

## 3. Quy trình nâng cấp khi FlClash có bản phát hành mới (`vX.Y.Z`)

1. Kiểm tra trước khả năng ghép sạch (không thay đổi nhánh hiện tại):
   ```bash
   dart run tool/sync_upstream.dart --dry-run
   ```
2. Tạo nhánh nâng cấp thử theo tag chính thức mới:
   ```bash
   dart run tool/sync_upstream.dart --tag vX.Y.Z
   ```
3. Kiểm tra các điểm hook ở mục 2B xem upstream có đổi tên lớp/API hay cấu trúc điều hướng không, đặc biệt:
   - `pubspec.yaml` (`version:` sẽ tự tăng theo bản upstream mới → `0.9.x hg` tự động cập nhật theo).
   - `arb/intl_en.arb` nếu upstream thêm khóa tiếng Anh mới → cập nhật `arb/intl_vi.arb` rồi chạy lại `flutter gen-l10n`.
   - Không edit tay các file sinh tự động dưới `lib/l10n/`.
4. Chạy bộ kiểm tra đầy đủ trước khi merge:
   ```bash
   flutter gen-l10n
   dart format --output=none --set-exit-if-changed lib/features/subscription_stats test/features/subscription_stats
   flutter analyze --no-fatal-infos lib/application.dart lib/features/subscription_stats test/features/subscription_stats
   flutter test test/features/subscription_stats test/views/navigation_test.dart test/l10n/localization_contract_test.dart
   ```
5. Kiểm tra Android JVM test & APK release:
   - Push nhánh lên GitHub → `mod-android-apk.yaml` tự chạy `Verify Dart & Android JVM Tests` và xuất APK `--env stable`.

## 4. Cấu hình ký APK Release cố định (`trinhhg.jks`)
Để mọi bản cập nhật cài đè được trực tiếp lên điện thoại mà không bị lỗi chữ ký (`INSTALL_FAILED_UPDATE_INCOMPATIBLE`) và không có hậu tố `.dev`:
1. Cấu hình 4 **Repository Secrets** trên GitHub (**Settings → Secrets and variables → Actions**):
   - `KEYSTORE`: Chuỗi Base64 của file `.jks`
   - `KEY_ALIAS`: Alias trong keystore (`trinhhg`)
   - `STORE_PASSWORD`: Mật khẩu keystore
   - `KEY_PASSWORD`: Mật khẩu key
2. Khi build cục bộ, có thể khai báo đường dẫn keystore vào `android/local.properties` (file bị gitignore, không bao giờ commit):
   ```properties
   storeFile=<duong-dan-den-keystore.jks>
   storePassword=<mat-khau>
   keyAlias=<alias>
   keyPassword=<mat-khau>
   ```
