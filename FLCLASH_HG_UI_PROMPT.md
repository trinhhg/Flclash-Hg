# Flclash Hg — Prompt Thiết Kế Giao Diện & Hiệu Ứng (Prism UI / Grey Glass)

Tài liệu này mô tả chi tiết **hệ thống giao diện, bảng màu, hình học bo góc, đổ bóng, typography, bố cục component, biểu đồ và toàn bộ hiệu ứng chuyển động / vật lý lò xo** đang dùng trong **Flclash Hg** (`plugins/prism_ui/lib/`, `lib/views/dashboard/`, `.agents/surfaces.md`, `.agents/ios-measurements.md`).

Bạn có thể **copy nguyên phần "Prompt mẫu copy-paste"** ở cuối file (hoặc gửi cả file này) cho AI khi xây dựng ứng dụng khác (Flutter, SwiftUI, React Native, Web) để tái tạo đúng chất thẩm mỹ **xám sạch, hiện đại, mềm mại, không viền thô và mượt kiểu iOS 27**.

---

## 1. Triết lý thiết kế cốt lõi

- **Dựng cấu trúc bằng độ sáng bề mặt, KHÔNG dùng viền (`border`):** Một card hoặc khối con nổi bật khỏi nền nhờ **bước chênh lightness** giữa 4 tầng bề mặt (`page` → `card` → `block` → `inset`). Không kẻ đường viền xám quanh card/block.
- **Giữ màu cho trạng thái & hành động chính:** Nền, card và khối thông tin luôn trung tính (gần như xám thuần). Màu `primary` chỉ xuất hiện ở: nút hành động chính, tab/segment đang chọn, switch bật, check chọn, đường biểu đồ chính hoặc chỉ số nhấn mạnh.
- **Mọi góc bo đều dùng đường cong liên tục Superellipse (Squircle):** Tuyệt đối không dùng bo góc tròn thông thường (`RRect` / `RoundedRectangleBorder` / `border-radius` cứng kiểu cũ nếu framework hỗ trợ squircle/continuous corner). Mọi góc trong Flclash Hg dùng `RoundedSuperellipseBorder` (`AppShape.all(AppCorner.*)`).
- **Số liệu luôn thẳng hàng (`tabular-nums` / `FontFeature.tabularFigures()`):** Mọi con số lưu lượng, giá tiền, phần trăm, đồng hồ thời gian, độ trễ đều bật `tabularFigures()` để không bị giật ngang khi số đổi.
- **Ưu tiên độ đọc nhanh trên màn hình nhỏ (360–402 dp):** Dùng `FittedBox(scaleDown)` cho con số KPI lớn/đơn vị, cho phép tiêu đề dài tự xuống 2 dòng thay vì cắt cụt vô nghĩa, hạn chế nhồi bảng ngang quá rộng.

---

## 2. Hệ thống màu sắc & 4 tầng bề mặt (`SurfaceLevel`)

### 2.1 Bảng 4 tầng bề mặt (Light & Dark)

| Tầng (`SurfaceLevel`) | Chế độ Sáng (Light) | Chế độ Tối (Dark) | Dùng cho |
| --- | --- | --- | --- |
| `page` | `surfaceContainer` (~tone 94, chroma ≤ 3) | `surface` (~tone 6, chroma ≤ 3) | Nền màn hình, nền sheet |
| `card` | `surfaceBright` (~tone 98, chroma ≤ 1.5 — gần trắng, không chói `#FFFFFF`) | `surfaceContainer` (~tone 15, chroma ≤ 3) | Card nội dung chính, nhóm dòng grouped list, floating panel Light |
| `block` | `surfaceContainer` (~tone 94) | `surfaceContainerHigh` (~tone 21) | Ô metric con bên trong card, segment chưa chọn, khung phụ |
| `inset` | `surfaceContainerHighest` (~tone 90) | `surfaceContainerHighest` (~tone 27) | Thanh track, hốc icon, badge nhỏ bên trong `block` |

**Quy tắc vàng khi lồng nhau:**
- Sáng: **Xám (94) → Trắng ngà (98) → Xám (94) → Xám đậm hơn (90)** (tạo chiều sâu "giấy trên nền xám").
- Tối: **Luôn sáng dần lên** (`6 → 15 → 21 → 27`), bước nhảy rộng gấp ~2.3× so với Light để card tách bạch khỏi nền kể cả trên màn OLED. Không bao giờ lồng bề mặt tối hơn vào trong bề mặt sáng hơn (nhìn như hố thủng).
- **Chế độ Pure Black (OLED Dark):** Ép `surface`, `surfaceDim`, `surfaceContainerLowest` về `#000000` và hạ tất cả các tầng còn lại cùng một độ lệch `shift = surface.tone`.
- **Sheet nổi trong Dark mode (`ElevatedSurfaceTheme`):** Nâng toàn bộ các tầng lên **+1 bậc** (page của sheet lấy tone `card`, card của sheet lấy tone `block`, block lấy tone `inset`) vì nền mờ đen (scrim) không đủ để tách sheet khỏi nền tối.
- **Phần tử nổi (`SurfaceLevel.floatingOf`):** Dialog, menu, popup, toast, floating dock lấy `card` ở Light và `block` ở Dark (vì bóng đổ khó thấy trên nền tối).
- **Màu chữ:** Tiêu đề và giá trị chính dùng `onSurface` (Dark được nâng lên **tone 97** thay vì 90 của Material để độ tương phản tương đương Light). Nhãn phụ, mô tả, đơn vị dùng `onSurfaceVariant`. Không dùng `outline` làm màu chữ.
- **Divider (đường chia mảnh trong nhóm dòng):** Dùng `onSurface` ở độ mờ **14%**, không dùng `outlineVariant` (tránh ám màu seed và không bị gắt trên nền tối).
- **Scrim phía sau sheet / dialog:** Đen mờ **20%** ở Light và **48%** ở Dark. Sheet chồng sheet cộng thêm lớp **0.6×** nữa.

### 2.2 Bốn phong cách màu (`ColorStyle` với HCT)

| Phong cách | Material Variant | `primary` | Bề mặt trung tính |
| --- | --- | --- | --- |
| `vivid` (mặc định) | `content` | Giữ đúng màu seed (Light tone kẹp `35–60`, Dark nâng `+3` kẹp `50–75`) | Gần xám thuần (chroma ≤ 3, giấy ≤ 1.5) |
| `tinted` | `content` | Giữ đúng màu seed | Ám nhẹ màu seed (`chroma / 6`, tối đa 10) |
| `soft` | `tonalSpot` | Primary dịu của Material | Gần xám thuần |
| `monochrome` | `monochrome` | Đen / Trắng | Xám thuần |

- **`primaryContainer`**: Cùng hue với `primary`, chroma kẹp ≤ **48**, tone `90` (Light) / `30` (Dark); chữ `onPrimaryContainer` tone `30` (Light) / `90` (Dark). Tránh bị quá chói khi chọn seed vàng/đỏ.
- **Không dùng `primaryContainer` / `secondaryContainer` / `tertiaryContainer` làm nền card, dòng list hay tab bar.** Nền card/row luôn trung tính.

### 2.3 Bảng màu trạng thái cố định (không bị đổi theo màu seed)

- **Success (`ok`):** Gốc `#4CAF50` — text tone `40` (Light) / `80` (Dark); chip nền `successContainer` (chroma ≤ **16**, tone `90`/`30`) với chữ `onSuccessContainer` (tone `30`/`90`). Nội dung trên nền đặc `success` dùng `onSuccess` (tone `100`/`20`).
- **Warning (`warn`):** Gốc `#FF9800` — quy tắc tone/chroma ≤ 16 tương tự Success (để không bao giờ bị kéo về màu đỏ khi chọn seed hồng/đỏ).
- **Error:** Theo `error` / `errorContainer` / `onErrorContainer` của Material.
- **Destructive (nút xóa/hủy nguy hiểm trong Alert):** Đỏ hệ thống kiểu iOS 27 — Light `#FF383C`, Dark `#FF4245`.
- **Biểu đồ 2 chuỗi dữ liệu (`series2`):** Chuỗi chính = `primary`; chuỗi phụ = `Color.alphaBlend(primary @ 45%, card)` (cùng hue, nhạt hơn theo độ sáng nền nên luôn hài hòa dưới mọi màu theme).

---

## 3. Bo góc Superellipse & Hệ thống Đổ bóng

### 3.1 Thang bo góc (`AppCorner` & `DashboardCorner`)

| Token | Giá trị (`dp`) | Dùng cho |
| --- | --- | --- |
| `AppCorner.xs` / `sm` | `4` / `8` | Tag cực nhỏ, hốc icon bé |
| `DashboardCorner.tableHeader` | `12` | Header bảng, dòng xen kẽ |
| `DashboardCorner.badge` | `14` | Badge số liệu |
| `AppCorner.md` / `DashboardCorner.tab` | `16` | Ô input, dòng compact, tab phụ, khối thông báo nhỏ |
| `AppCorner.lg` / `DashboardCorner.block` | `20` | Khối metric con trong card (desktop) |
| `DashboardCorner.mobileBlock` | `22` | Khối metric con trong card (mobile) |
| `AppCorner.xl` | `24` | Card danh sách bản ghi (`RecordListItem`) |
| `AppCorner.listGroup` | `26` | Nhóm dòng cài đặt kiểu Inset Grouped (iOS 27) |
| `AppCorner.xxl` | `28` | Surface lớn |
| `DashboardCorner.desktopCard` | `32` | Card Dashboard trên desktop |
| `DashboardCorner.mobileCard` | `34` | Card Dashboard / Thống kê trên mobile |
| `AppCorner.alert` | `34` | Hộp thoại Alert Dialog |
| Sheet corner (`bottomSheetRadiusOf`) | `min(screenCorner, 38)` | Đỉnh & góc nổi của Bottom Sheet |
| `AppCorner.full` | `1000` (capsule) | Nút bấm tròn, pill chip, thanh bar biểu đồ, floating dock |

### 3.2 Hệ thống Đổ bóng (`DashboardShadows`)

Trong CSS, `blur` = `2 * sigma`, còn Flutter chuyển `blurRadius r` thành `sigma = 0.57735 * r + 0.5`. Công thức quy đổi:
`flutterBlurRadius = cssBlur <= 1 ? 0 : (cssBlur / 2 - 0.5) / 0.57735`

**Bóng `e1` (dành cho `DashboardCard`):**
- **Light** (3 lớp cực mềm, gần như không nhìn thấy viền bóng):
  1. `rgba(0,0,0, 0.051)` (`0x0D`), `y: 0.5`, `cssBlur: 1`
  2. `rgba(0,0,0, 0.039)` (`0x0A`), `y: 2`, `cssBlur: 6`
  3. `rgba(0,0,0, 0.090)` (`0x17`), `y: 12`, `cssBlur: 32`, `spread: -6`
- **Dark** (2 lớp sâu hơn):
  1. `rgba(0,0,0, 0.50)` (`0x80`), `y: 1`, `cssBlur: 2`
  2. `rgba(0,0,0, 0.55)` (`0x8C`), `y: 10`, `cssBlur: 28`, `spread: -6`

**Bóng `e2` (dành cho thành phần nổi cao):**
- **Light:** `(0x0F, y: 1, cssBlur: 3)`, `(0x14, y: 10, cssBlur: 24)`, `(0x38, y: 32, cssBlur: 64, spread: -12)`.
- **Dark:** `(0x80, y: 2, cssBlur: 6)`, `(0xB3, y: 32, cssBlur: 64, spread: -12)`.

**Bóng Menu & Alert (Liquid Glass):**
- 1 lớp rộng: `rgba(0,0,0, 0.118)`, `y: 8`, `blur: 29` (Dark nhân `1.5×`).

**Bóng Dock khi nghỉ:**
- `rgba(0,0,0, 0.013–0.07)`, `y: 6.5`, `blur: 3.8` (nhẹ, không đục nền). Khi nhấn giữ phóng kính lúp: `0.055`, `y: 8`, `blur: 5` (Dark nhân `3×`).

---

## 4. Hệ thống Typography (`AppTextStyle` & `DashboardText`)

Dựa trên thang iOS Dynamic Type (1 dp = 1 pt) và bổ sung 2 bậc `display` / `pageTitle`:

| Token | Size (`dp`) | Line Height (`dp`) | Weight thường | Weight nhấn (`emphasized`) |
| --- | --- | --- | --- | --- |
| `display` | `40` | `44` | `400` | `700` |
| `largeTitle` | `34` | `41` | `400` | `700` |
| `title1` | `28` | `34` | `400` | `700` |
| `pageTitle` | `24` | `30` | `600` | `700` |
| `title2` | `22` | `28` | `400` | `700` |
| `title3` | `20` | `25` | `400` | `600` |
| `headline` | `17` | `22` | `600` | `600` |
| `body` | `17` | `22` | `400` | `600` |
| `callout` | `16` | `21` | `400` | `600` |
| `subheadline` | `15` | `20` | `400` | `600` |
| `footnote` | `13` | `18` | `400` | `600` |
| `caption1` | `12` | `16` | `400` | `600` |
| `caption2` | `11` | `13` | `400` | `600` |

**Vai trò text trong Card (`DashboardText`):**
- `cardTitle` (desktop): `footnote` emphasized, màu `onSurfaceVariant`.
- `mobileCardTitle`: `subheadline` emphasized, màu `onSurface`.
- `figure`: `emphasized`, `tabularFigures()`, `letterSpacing: -0.02 * fontSize` (số KPI gọn, chặt mắt).
- `unit`: `subheadline` (hoặc `title3` cạnh `largeTitle`) emphasized, màu `onSurfaceVariant`.
- `label`: `caption1`, `tabularFigures()`, màu `onSurfaceVariant`.
- `rowTitle`: `subheadline` emphasized.

---

## 5. Bố cục, Khoảng cách & Giải phẫu Component

- **Lề ngang thích ứng (`ListInsets`):**
  - Chiều rộng `< 400 dp`: lề ngoài `16 dp`, padding trong card `16 dp`.
  - `400–402 dp`: lề ngoài `20 dp`, padding trong card `16 dp`.
  - `> 402 dp` (iPad / desktop): lề ngoài `20 dp`, padding trong card `20 dp`.
- **`DashboardCard`:** Padding mặc định mobile `20 × 18 dp`, desktop `22 × 20 dp`, compact `20 × 16 dp`. Bo góc `34 dp` (mobile) / `32 dp` (desktop). Mặc định `clipBehavior: Clip.none` để hiệu ứng đàn hồi bên trong không bị cắt mép.
- **`DashboardCardHeader`:** Glyph `18 dp` (`onSurfaceVariant`), gap `8 dp`, tiêu đề `maxLines: 2` + `minHeight: 26 dp` (tránh cắt cụt trên màn hẹp), phần trailing tối đa chiếm `50%` hàng và tự `FittedBox(scaleDown)`.
- **`DashboardBlock`:** Khối nằm trong card, màu `tone` (`SurfaceLevel.block`), bo góc `22 dp` (mobile) / `20 dp` (desktop) hoặc `16 dp` cho dòng nhỏ.
- **`ListRow` (nhóm cài đặt):** Chiều cao 1 dòng `53 dp` (padding dọc `15.5 dp`), 2 dòng `62 dp` (padding dọc `10 dp`). Khoảng trống icon `24 dp`, chữ bắt đầu cách lề trong `40 dp`. Chế độ `compact` (trang chi tiết): tiêu đề `15`, phụ `13`, cao `51 / 58 dp`.
- **`SegmentedControl`:** Nền capsule hoặc bo `16 dp` màu `block`, segment đang chọn lấp đầy đặc `primary` với chữ `onPrimary` (chỉ 1 segment được chọn).
- **`AlertDialog`:** Rộng tối đa `348 dp` (iOS `320 pt`), bo góc `34 dp`, lề chữ ngang `30 dp`, trên `22 dp`. Nút bấm dạng **capsule cao `48 dp`**, cách nhau `8 dp`. Nút chính (cuối) màu `primary` đặc, các nút còn lại màu xám `tertiarySystemFill`, nút phá hủy chữ đỏ `destructive`. Khi xếp dọc, nút Hủy luôn nằm dưới cùng.
- **Floating Navigation Dock:**
  - Cao `62 dp`, padding trong `4 dp`, cách mép trái/phải/dưới `21 dp` (tối thiểu bằng system inset Android).
  - Chiều cao item `54 dp`, icon `18–28 dp`, nhãn `10 dp` (thu nhỏ tối thiểu `9 dp` rồi ellipsis kèm tooltip).
  - Tối đa rộng `360 dp` (4 tab) hoặc `398 dp` (5 tab); căn giữa trên màn rộng hơn `440 dp`.
  - Đĩa nền tab đang chọn (`platter`) là một hình viên thuốc nổi bên trong dock, icon/text tab đang chọn dùng màu `primary`.

---

## 6. Thiết kế Biểu đồ cho màn hình điện thoại nhỏ

### 6.1 Biểu đồ cột xếp chồng dạng Capsule + Vòng Donut (`TrafficUsageView` — style FlClash 0.9.6)
- Header gồm SegmentedControl `Ngày / Tuần / Tháng`, tiêu đề kỳ hiện tại + nút `<` `>` dạng capsule.
- Hàng Hero: Bên trái là số lớn (`largeTitle`, `tabular`) + đơn vị (`title3` xám) + dòng `↓ Download  ↑ Upload` + chip chi phí kỳ (`primaryContainer` khi bật tính tiền). Bên phải là **vòng Donut `74 × 74 dp`** dày `8 dp` bo đầu tròn (`StrokeCap.round`), hiển thị `% Download` ở giữa (`primary` chồng trên nền `series2` hoặc `track`).
- Phía trên biểu đồ là **1 đường ngang mảnh** (`onSurface @ 8%`) ghi nhãn giá trị đỉnh (`maxLabel`).
- Các cột là hình **viên thuốc (`capsule`)** rộng `4.5–26 dp`, chia 2 phần xếp chồng: `Download` (`primary`) ở dưới, `Upload` (`series2`) ở trên. Mốc không có dữ liệu vẽ 1 thanh thấp `3 dp` màu `track @ 70%` để giữ nhịp thị giác.
- Khi chạm vào 1 cột, các cột khác mờ xuống `alpha: 0.28`, hero và dòng chi phí tự cập nhật theo đúng khung giờ/ngày được chọn.
- Bên dưới biểu đồ là 2 ô `DashboardBlock` chia đôi `Download` / `Upload` (chấm tròn `8 dp` + giá trị).

### 6.2 Biểu đồ đường chấm tối giản theo mốc thời gian (`IntervalUsageTimelineCard`)
- Thiết kế lấy cảm hứng nét bút chì gọn gàng: 1 trục ngang mảnh (`onSurface @ 18%`), các vạch chia nhỏ và nhãn giờ ở dưới; **khoảng cách giữa 2 điểm tỷ lệ theo thời gian thực** (`48–108 px`).
- Đường nối thẳng dày `2 dp` (`primary`), vùng phủ gradient dọc dưới đường `primary @ 10% → 0%`.
- Điểm thường là chấm tròn đặc `3.4 dp`; điểm đang chọn có vòng hào quang `8.5 dp @ 18%`, viền `4.2 dp`, lõi rỗng màu nền card và đường dóng dọc `1 dp @ 25%`. Điểm có reset counter chuyển màu `warn`.
- Hỗ trợ vuốt ngang (`reverse: true`, mặc định bám sát mốc mới nhất bên phải), reset theo ngày mới lúc `00:00`.

---

## 7. Toàn bộ Hiệu ứng Chuyển động, Vật lý Lò xo & Liquid Glass

> Mục tiêu hiệu năng: **0 khung hình bị rớt khi đang chuyển động**, tối đa 1 khung lúc bắt đầu (ngân sách UI thread **8 ms @ 120 Hz**). Tôn trọng `reduced motion` của hệ thống.

### 7.1 Phản hồi nhấn (`PressSurface`)
- **Card, dòng list, chip, segment (`PressLook.ink`):** KHÔNG phóng to/thu nhỏ card. Khi nhấn, phủ lớp màu nội dung (`onSurface` hoặc `onPrimary`) ở độ mờ **10%** fade in/out trong **200 ms**. Trên scroll view trì hoãn **150 ms** để thao tác cuộn nhanh không làm nháy sáng. Trên Android phát hiệu ứng **Ink Sparkle** (`617 ms`) tỏa từ điểm chạm.
- **Nút bấm (`filled`, `text`, `icon`):** Phủ hiệu ứng tint — Light giảm opacity xuống **75%**, Dark trộn thêm **20% trắng** (nút sáng lên). Nhả tay fade về trong **250 ms** (`Curves.easeInOut`).
- **Hover trên desktop:** Phủ `onSurface` **4%** và đổi con trỏ bàn tay.
- **Switch row:** Biểu tượng tròn bên trái (`MaterialShapes.circle`, nền `card`) đổi hình mượt sang **hình bánh cookie 6 cạnh** (`MaterialShapes.cookie6Sided`, nền `primary`) qua `AnimatedSwitcher` khi bật.

### 7.2 Vật lý lò xo Floating Navigation Dock
- **Nhấn giữ phồng nhẹ (`_pressSpring`):** `mass: 1, stiffness: 311, dampingRatio: 0.593`, tăng tối đa `1/8` kích thước (trần `16 dp`).
- **Đĩa chọn trượt giữa các tab (`_travelSpring`):** `duration: 400 ms, bounce: 0.15`.
- **Hiệu ứng dẻo Jelly khi kéo nhanh (`_jellySpring`):** `mass: 1, stiffness: 100, dampingRatio: 0.40` (kéo giãn theo tốc độ, trần stretch `0.2`, squash `0.15`).
- **Kéo vượt biên kiểu cao su (Rubber Band):** `r = (1 - 1 / (0.55 * |x| / D + 1)) * D`.
- **Thả tay bám đích (`_settleSpring`):** `duration: 500 ms, bounce: 0.32`.
- **Kính lúp khi nhấn giữ (Lens):** Phóng nội dung bên trong `+16%` (`_lensMagnify = 0.16`), viền kính bẻ sáng theo pháp tuyến, tăng sáng `1.33×` trong Dark mode.
- **Hover trên desktop:** `_hoverSpring` `260 ms, bounce: 0.18`, highlight `alpha: 0.08`, parallax `0.5`.

### 7.3 Vật liệu Liquid Glass & Viền ánh sáng (`LiquidGlassRim`)
- **Độ mờ kép (Dock):** Pha trộn `28%` hình nền sắc nét (`σ ≤ 0.5`) + `72%` làm mờ Gaussian `σ = 15.6`.
- **Độ mờ Alert & Menu:** Gaussian đơn `σ = 10–16`.
- **Color matrix:**
  - Light: tint trắng `α = 0.52–0.55`, `saturation = 1.97–2.0`, `brightness = 1.1`.
  - Dark: tint `surfaceContainerHighest` `α = 0.60–0.63`, `saturation = 1.63–1.75`, `brightness = 1.8–2.0`, `contrast = -0.31` đến `-0.53` (nâng vùng tối `#121212` lên ~`#202020`).
- **Viền ánh sáng cộng gộp (`BlendMode.plus`):** Vẽ theo đúng đường superellipse bằng `SweepGradient` × **9 dải chiều sâu** (even-odd ring fills, tránh banding của stroke mảnh), sáng mạnh nhất ở giữa cạnh trên/dưới (`shine = 0.22` Dark, `0.16` Light) và tắt dần sang hai cạnh bên.

### 7.4 Popup Menu dạng giọt nước (Droplet Goo)
- **Mở menu:** Lò xo chính `stiffness: 400, dampingRatio: 0.754` (`450 ms`, vọt lố nhẹ `~2.8%`). Tấm menu nở từ hình tròn `18 pt` tại tâm nút bấm, hòa mượt (smooth union `mergeRadius = 28 dp`) với giọt nước trên nút. Nội dung rõ dần kèm blur `4 → 0` và đỉnh kính nhô nhẹ `0 → 1.89 → 0`.
- **Đóng menu (hút ngược về nút):** Lò xo `stiffness: 165, dampingRatio: 0.80` (`500 ms`), nội dung mờ đi trong `80–100 ms`, hành động chọn chỉ kích hoạt sau khi hoạt ảnh hoàn tất.

### 7.5 Bottom Sheet, Alert Dialog & Khối Mở/Đóng
- **Bottom Sheet:** Lò xo critically damped `ω = 18.25` (nếu vẩy tay theo hướng đích thì `ζ = 0.80`, vọt lố `~1.7%`). Detent `medium` = `56.5%` chiều cao khả dụng dạng **card nổi cách cạnh trái/phải/dưới `8 dp`**, góc đỉnh `52 → 62` (tối đa `38 dp` trên Flutter). Kéo lên quá biên áp dụng rubber band. Khi **sheet chồng sheet**, sheet dưới thu nhỏ `scale = 0.9204`, giữ cố định đỉnh, sheet trên lùi xuống `10 dp` lộ mép (peek).
- **Alert Dialog:** Xuất hiện bằng lò xo critically damped `mass: 1, stiffness: 522.35, damping: 45.71` (`perceptual 275 ms`, tổng `404 ms`), `scale: 1.2 → 1.0`, `opacity: 0 → 1` (riêng lớp glass giữ opacity 1). Khi đóng chỉ fade out (không scale). Nhấn giữ bất kỳ đâu trên dialog khiến cả khối phồng nhẹ `+4 dp` (`ElasticPress`).
- **Mở / đóng nhóm (Disclosure):** Lò xo critically damped `mass: 1, stiffness: 631.65, damping: 50.27` (`367 ms`), khối con trượt ra cứng như một tấm từ sau header (không stagger, không fade từng dòng).
- **Mờ cạnh đáy danh sách dài (`DashboardFadeOut`):** Phủ `ShaderMask` (`BlendMode.dstIn`) cao `44 dp` ở đáy card thay cho thanh cuộn xấu mắt.

---

## 8. Prompt mẫu Copy-Paste (dùng cho app khác)

```text
Hãy thiết kế giao diện ứng dụng theo phong cách "Grey Glass / Prism UI" lấy cảm hứng từ Flclash Hg (iOS 27 tinh gọn, sạch, hiện đại, hỗ trợ cả Light & Dark mode và OLED Pure Black):

1. Triết lý & Bề mặt:
   - Dựng phân cấp hoàn toàn bằng 4 bước độ sáng bề mặt (KHÔNG dùng viền border quanh card hay block):
     * Light: page=tone 94 (xám dịu, chroma ≤ 3), card=tone 98 (trắng ngà, chroma ≤ 1.5), block=tone 94, inset=tone 90.
     * Dark: page=tone 6, card=tone 15, block=tone 21, inset=tone 27 (luôn sáng dần lên, bước nhảy rộng để tách rõ).
     * Sheet nổi trong Dark mode nâng toàn bộ các tầng lên +1 bậc; phần tử nổi (dialog/menu/dock) dùng card ở Light và block ở Dark.
   - Chỉ dùng màu primary cho trạng thái đang chọn, nút hành động chính, switch bật, đường biểu đồ chính. Nền card/row luôn trung tính.
   - Màu trạng thái cố định (không đổi theo màu seed): Success #4CAF50, Warning #FF9800, Destructive #FF383C (Light) / #FF4245 (Dark). Chip trạng thái nền nhạt chroma ≤ 16 (tone 90 Light / 30 Dark).
   - Divider mảnh dùng onSurface @ 14%.

2. Bo góc & Bóng đổ:
   - Mọi góc bo dùng đường cong liên tục Superellipse / Squircle (KHÔNG dùng circular rounded rect thường nếu nền tảng hỗ trợ squircle).
   - Card chính mobile: radius 34dp (desktop 32dp), padding 20x18dp; khối metric con bên trong: radius 22dp (desktop 20dp); grouped list: 26dp; input/compact row: 16dp; dialog: 34dp; nút bấm/chip/dock: capsule (full).
   - Shadow card e1 Light 3 lớp rất nhẹ: (0, 0.5, blur 1, black 5%), (0, 2, blur 6, black 4%), (0, 12, blur 32, spread -6, black 9%). Dark 2 lớp: (0, 1, blur 2, black 50%), (0, 10, blur 28, spread -6, black 55%).

3. Typography & Số liệu:
   - Thang iOS Dynamic Type: display 40/44 Bold, largeTitle 34/41 Bold, title1 28/34 Bold, title3 20/25, headline 17/22 Semibold, body 17/22, subheadline 15/20, footnote 13/18, caption1 12/16, caption2 11/13.
   - Toàn bộ con số (KPI, tiền, dung lượng, giờ) bật tabular-nums và tracking -0.02em cho số lớn.
   - Màn hình nhỏ 360dp: dùng scale-down FittedBox cho KPI số + đơn vị, cho phép tiêu đề/mô tả dài xuống tối đa 2 dòng để không bao giờ bị cắt cụt.

4. Điều hướng & Biểu đồ:
   - Floating Navigation Dock dạng viên thuốc cao 62dp, cách cạnh 21dp, item cao 54dp, có đĩa nền chọn trượt đàn hồi và tab active màu primary.
   - Biểu đồ cho mobile ưu tiên gọn dễ nhìn: (a) Biểu đồ cột xếp chồng dạng capsule + vòng Donut 74x74dp dày 8dp (series chính = primary, series phụ = primary 45% trộn nền card), (b) Biểu đồ đường chấm tối giản có khoảng cách tỷ lệ thời gian thực và vuốt ngang.

5. Hiệu ứng & Vật lý lò xo (60–120fps):
   - Nhấn card/row: KHÔNG scale card; dùng lớp phủ ink 10% (200ms, trì hoãn 150ms trong scroll view) + sparkle nhẹ trên Android. Nút bấm tint 75% (Light) hoặc trộn +20% trắng (Dark), nhả tay easeInOut 250ms.
   - Dock trượt: spring 400ms bounce 0.15; jelly kéo giãn k=100 ζ=0.40; thả tay 500ms bounce 0.32; rubber-band khi kéo quá mép; long-press phóng kính lúp +16%.
   - Liquid Glass cho dock/menu/alert: nền mờ kép (28% sharp + 72% blur σ=15.6), tăng saturation ~1.7–2.0, viền specular additive mảnh dọc cạnh trên/dưới.
   - Droplet menu mở từ nút: k=400 ζ=0.754 (450ms) kèm blur 4→0; đóng hút về nút k=165 ζ=0.80 (500ms).
   - Sheet: ω=18.25, detent giữa nổi cách cạnh 8dp; sheet chồng sheet thu nhỏ lớp dưới 0.9204 và lộ mép 10dp.
   - Alert dialog: mở bằng spring k=522.35 damping=45.71 (scale 1.2→1.0, 275ms), đóng chỉ fade out.
   - Chuyển trạng thái switch row: icon tròn đổi mượt sang hình cookie 6 cạnh màu primary.
   - Danh sách dài trong card: phủ gradient fade-out 44dp ở mép dưới thay cho scrollbar.

6. Những điều CẤM (Anti-patterns):
   - KHÔNG kẻ border 1px quanh mọi card/input block.
   - KHÔNG dùng màu primaryContainer làm nền card lớn.
   - KHÔNG dùng CircularProgressIndicator cổ điển mặc định nếu có spinner kiểu iOS ActivityIndicator.
   - KHÔNG cắt ngắn tiêu đề dài bằng 1 dòng ellipsis trên màn 360dp.
   - KHÔNG làm card phóng to nhảy giật khi người dùng chạm cuộn list.
```
