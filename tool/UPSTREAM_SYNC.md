# Quy trình nâng cấp nhanh theo FlClash Upstream

## 1. Cấu trúc bản Mod (giảm tối đa xung đột)
- **Nhánh `main` / tag nền**: Luôn bám theo tag **chính thức (stable)** mới nhất từ `https://github.com/concord-net/FlClash` (hiện là `v0.9.5`, không dùng bản `-pre` để tránh rủi ro Core và bỏ dải băng `PRE`).
- **Nhánh `mod/traffic-stats`**: Chứa toàn bộ phần sửa đổi được gom thành các commit độc lập, 95% mã nằm trong thư mục riêng:
  - Dart: `lib/features/subscription_stats/` và `test/features/subscription_stats/`
  - Android Kotlin: `android/app/src/main/kotlin/com/follow/clash/stats/` và `android/tests/app/`
  - Đa ngôn ngữ: `arb/intl_vi.arb` + khóa `trafficStats*` ở cuối các file `arb/*.arb`
  - CI riêng: `.github/workflows/mod-android-apk.yaml`
- Các điểm hook chạm vào mã gốc chỉ vài dòng tại: `MainActivity.kt`, `AndroidManifest.xml`, `build.gradle.kts`, `libs.versions.toml`, `strings.xml`, `enum.dart`, `navigation.dart`, `profile.dart`, `profiles.dart`, `action.dart`, `application.dart`.

## 2. Các bước nâng cấp khi FlClash ra bản `vX.Y.Z` mới

Chạy 1 lệnh kiểm tra trước (không sửa nhánh):
```bash
dart run tool/sync_upstream.dart --dry-run
```

Thực hiện rebase tạo nhánh nâng cấp thử `mod/upgrade-vX.Y.Z`:
```bash
dart run tool/sync_upstream.dart --tag vX.Y.Z
```
- Nếu tự động ghép sạch (không conflict): kiểm tra lại theo 4 bước in trên màn hình:
  1. `flutter gen-l10n` (sinh lại mã l10n nếu `arb/` thay đổi)
  2. `flutter analyze --no-fatal-infos`
  3. `flutter test test/features/subscription_stats test/views/navigation_test.dart`
  4. Cập nhật `mod/traffic-stats`, push lên GitHub (`git push origin mod/traffic-stats --force-with-lease`) → GitHub Actions tự build APK mới với `--env stable`.
- Nếu có conflict ở `lib/l10n/` → chạy lại `flutter gen-l10n` thay vì sửa tay file sinh tự động.

## 3. Khuyến nghị ký APK cố định để cập nhật đè không cần gỡ app

Mặc định nếu chưa cấu hình keystore riêng, mỗi lượt build trên GitHub Actions ký bằng debug key tạm nên Android báo `INSTALL_FAILED_UPDATE_INCOMPATIBLE` khi cài đè và thêm hậu tố `.dev`.

Để build ra `com.follow.flclash.hg` ký cố định (cài đè trực tiếp các bản sau mà không mất dữ liệu):
1. Tạo `keystore.jks` một lần bằng `keytool -genkeypair ...`
2. Mã hóa Base64 file `keystore.jks` và thêm 4 secret vào **Repo → Settings → Secrets and variables → Actions**:
   - `KEYSTORE`
   - `KEY_ALIAS`
   - `STORE_PASSWORD`
   - `KEY_PASSWORD`
