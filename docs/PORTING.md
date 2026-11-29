# Khảo sát port upstream: serpantinum v2.5.3 → lucretia 2.0.8

Tài liệu này là **sổ theo dõi port** (port ledger) giữa fork `lucretia` và upstream
[`ilyamiro/serpantinum`](https://github.com/ilyamiro/serpantinum). Mục tiêu: biết chính xác
fork đang ở đâu, thiếu gì, cái gì nên port, cái gì không nên, và tốn bao nhiêu công.

- Ngày khảo sát: **2026-11-25** (bản trước: 2026-11-11, mốc v2.5.1)
- Upstream mốc: **v2.5.3** (`6e18148`, phát hành 2026-11-23) + 2 commit sau tag trên `master`
  (`6bf19bee` perf website, `e1ba3de9` fix mango overlay) — không có thay đổi QML nào đáng port
- Fork mốc: working tree `dev`, `DOTS_VERSION=2.0.8`, `git describe v2.0.7-4-g0cd7d710`
- Quy mô đo được: fork **232 file QML/JS · 109.188 dòng**; upstream **438 file · 131.058 dòng**

---

## 0. TL;DR

1. **Fork không phải bản 2.0.7** — nó đã hấp thụ tới khoảng **upstream v2.1.6** (có `distinctPills`,
   `MaterialFace`, workspace Pills/Numbers/Pacman, `timeStyle`) cộng cherry-pick perf 2.3.4,
   `serpantinum-audio 0.3.0`, Ski 0.5.1. Khoảng cách thực tế là **2.1.7 → 2.5.3**.
2. Khoảng cách đó là **33 release, 1.120 bullet changelog** (461 fix, 282 feat, 114 perf,
   75 refactor, 74 style, 64 chore, 23 docs, 27 khác). Port thủ công từng commit **không scale** —
   cần ledger + port theo lô như tài liệu này.
3. Hai kiến trúc đã rẽ hẳn: upstream dùng **Rust D-Bus** (`serpantinum-core 0.8.0`, `-audio`,
   `-gamma`), fork dùng **C++20 unix-socket** (`qs_daemon`, 74 file / 14.997 dòng). Không thể
   rebase; chỉ port được **UI, shader, hành vi, fix** — không port được backend.
4. Thiếu lớn nhất vẫn là **3 tầng nền**: (a) surface field + liquid glass hợp nhất,
   (b) wallpaper transitions + tab Wallpaper, (c) full-setup presets. Ba thứ này kéo theo phần
   lớn polish 2.4–2.5.
5. **Mới trong 2.5.1 → 2.5.3 (56 commit, 246 file)** bổ sung 4 thứ đáng port ngay: wallpaper
   transitions mới (wave/blinds/clock/hex/ink), per-monitor bar, dock `iconsOnly`, notification
   timeout theo urgency. Ngoài ra redactor được tách module (có undo), widget có graph variant.
6. Fork đang **hơn upstream ở 10 điểm** (keycast, photobooth, notes backend, monitor popup, lunar
   calendar, OSD tuỳ biến, services overlay, clipboard pin/QR, theme editor, updater 3-way merge).
   Chiến lược đúng là **giữ bản sắc Niri + port chọn lọc**, không đuổi ngang upstream.
7. **Ledger bản trước có 5 dòng sai** — xem §9. Đừng tin bảng cũ khi lập kế hoạch.

### 0.1. Trạng thái repo của bạn (không phải upstream)

Đo cùng ngày, tách riêng để khỏi lẫn với delta upstream:

- `origin/main` (noqokhxnh/lucretia) **đi trước local 2 commit**: `b963c0a` merge PR #14 +
  `ecc4647` fix(install): preserve live settings at `~/.config/lucretia/settings.json`.
  Local là ancestor của remote → fast-forward sạch, không conflict.
- Commit đó sửa **mode `install.sh` 100755 → 100644**: sau khi pull **phải `chmod +x install.sh`**,
  nếu không installer mất bit thực thi.
- Nhánh `origin/dev` **đã bị xoá** — local `dev` đang ở trạng thái `[origin/dev: gone]`.
  Quy ước hiện tại (CLAUDE.md) là làm trên `dev`, publish bằng cách merge vào `main`, nên chỉ cần
  biết `dev` không còn tồn tại trên remote.
- Working tree đang có 6 file sửa dở + `docs/` untracked — **không đụng** (working-tree integrity).

---

## 1. Phương pháp

- Lấy upstream **không làm bẩn remote**: `git fetch <upstream-url> master:v2up --no-tags`, rồi
  `git worktree add <scratch>/srp v2up` để có cây đọc được (shallow clone trực tiếp hay bị timeout).
- Đếm quy mô bằng Python `os.walk` trên **cả hai cây** (file + dòng), không dựa changelog.
- Mọi tính năng được kiểm chứng bằng **symbol**, không bằng đường dẫn: path diff báo 343 file
  "thiếu" trong khi phần lớn chỉ là upstream đổi sang thư mục con.
- File có mặt **chưa chắc còn sống**: phải grep thêm *nơi dùng*, không chỉ tên file.
- Delta 2.5.1→2.5.3 lấy từ GitHub `releases` + `compare` API để có tag order, body và `files`.

Ký hiệu trạng thái:

| Ký hiệu | Nghĩa |
| --- | --- |
| ✅ | Fork có, ngang hoặc hơn upstream |
| 🟡 | Có một phần / khác cách làm |
| ❌ | Thiếu |
| ⛔ | Không áp dụng (kiến trúc hoặc phạm vi khác) |

Ưu tiên: **P0** (làm ngay, ≤2 tuần) · **P1** (1–2 tháng) · **P2** (dài hạn) · **P3** (tuỳ chọn).

---

## 2. Khối lượng delta upstream

### 2.1. Theo release (2.1.7 → 2.5.3)

| Release | Bullet | Thành phần chính |
| --- | ---: | --- |
| 2.5.3 | 21 | per-monitor bar, OSD kb-layout indicator, dock iconsOnly, notif timeout theo urgency, widget history graph, tray recolor, installer uninstall, guide/GuideScrollView |
| 2.5.2 | 36 | 6 wallpaper transition mới (wave/blinds/clock/hex/ink), umbriel compositor, caffeine vô hạn, redactor tách module, presets export, Ski 0.6.4, core 0.7.0 |
| 2.5.1 | 51 | SurfaceField, glass union, dashboard calendar, presets, light/dark |
| 2.5.0 | 9 | Weather notifications, widget Timer/Stopwatch/Pomodoro, Ski 0.6.3 |
| 2.4.3 | 42 | Wallpaper paint transition, chuyển hẳn sang `serpantinum-core`, bỏ `iw`/`cava` |
| 2.4.2 | 25 | Core 0.2.0: launcher rank, screentime, brightness, idle, compositor state |
| 2.4.1 | 22 | Wallpaper tab + transitions, favorites, tray menu, lock mirror, widget nudge |
| 2.4.0 | 33 | App theming 42 app, `serpantinum-gamma`, Compositor singleton, SDDM mới |
| 2.3.4 | 49 | `FileView`, bỏ poll, CLI refactor, Ski 0.5.1 |
| 2.3.3 | 16 | Widget picker redesign, text widget, lock no-autorepeat |
| 2.3.1 | 62 | Đợt perf lớn (15 perf), widget picker, settings tách cửa sổ rồi revert |
| 2.3.0 | 86 | `serpantinum-audio`, Void Linux, Ski 0.4.x |
| 2.2.x (14 release) | 586 | Desktop menu, GitHub widget, lyrics, visualizer widget, redactor riêng, dock, OSD |
| 2.1.7–2.1.10 | 64 | Idle, blur, clock material analog/lumen, lyrics widget |

### 2.2. Theo loại (toàn khoảng, 1.120 bullet)

```
fix 461 · feat 282 · perf 114 · refactor 75 · style 74 · chore 64 · docs 23 · khác 27
```

> 41% delta là **fix**, không phải tính năng mới. Phần lớn bug đã fix ở upstream vẫn còn trong
> fork — loại port rẻ nhất, nên làm trước.

### 2.3. Theo area (đếm theo tiền tố commit, 779 bullet có prefix)

```
bar 55 · guide 49 · settings 44 · lock 40 · i18n 31 · widgets 29 · theme 28 · glass 28 ·
site 28 · wallpaper 26 · launcher 25 · quickactions 18 · wellbeing 17 · screenshot 15 ·
network 15 · cli 14 · install 14 · dock 12 · music 12 · audio 12 · installer 10 ·
calendar 10 · lyrics 10 · media 10 · tray 9 · weather 9 · surfaces 9 · aur 8 · sddm 8
```

**341 bullet (30%) không có tiền tố area** — phần lớn là fix nhỏ rải rác. Muốn đầy đủ phải đọc
changelog theo release, không lọc theo area được.

### 2.4. Delta riêng 2.5.1 → 2.5.3 (mới so với ledger cũ)

56 commit, **246 file**: `src/` 191 · `website/` 25 · `docs/` 8 · `install/` 8 · `compositors/` 5 ·
`nix/` 2 · `packaging/` 2. Nặng nhất trong `src/quickshell`:

```
widgets/faces 34 · widgets/redactor 14 · guide/general 9 · guide/bar 8 · guide/display 8 ·
singletons/system 7 · guide/notifications 6 · bar/faces 5 · guide/wallpaper 4
```

Tính năng mới đáng chú ý (đã kiểm chứng bằng grep, xem cột "Fork" ở §4):

- wallpaper: fluid wave, venetian blinds, clock sweep, hex grid, ink bleed (iris được thêm rồi
  **bỏ** trong cùng 2.5.2); setting `hex grid size`
- bar: hiển thị bar **theo từng màn hình** + `MonitorSelector` tái dùng
- dock: `iconsOnly` (ẩn nền ô app)
- notifications: timeout theo **urgency** (low/normal/critical) + override theo app
- widgets: **history graph** variant cho CPU/RAM/Temp + update rate cấu hình được; text widget
  có font control; preview mode khi chọn widget; 3 preset/hàng; preset "desk clock" +
  "system monitor"
- redactor: tách thành module `widgets/redactor/` (có undo/history, snap overlay riêng)
- tray: recolor icon theo accent, giữ luminance (shader `icon_recolor.frag`)
- caffeine: bật từ bar/syspanel giữ **vô hạn tới khi tắt tay** (click trái) hoặc +1h (click phải)
- installer: option **uninstall**; detect package manager theo `os-release` (fix Fedora)
- guide: `GuideScrollView`, search tốt hơn, autosave input, nút copy có animation
- khác: OSD keyboard-layout indicator, umbriel compositor, i18n hr + sr, Ski 0.6.4,
  core 0.7.0 → 0.8.0, glass shader tính field 1 lần/pixel, calendar liquid-glass chọn ngày

---

## 3. Điểm rẽ nhánh thực tế của fork

Bằng chứng trong working tree:

| Tính năng upstream | Release | Fork |
| --- | --- | --- |
| `distinctPills` | 2.1.1 | ✅ `settings.json → bar.distinctPills` |
| Workspace faces Pills/Numbers/Pacman | ≤2.1.0 | ✅ `bar/modules/workspaces/faces/` (3 face) |
| `MaterialFace` (time style) | 2.1.6 | ✅ `bar/modules/timedate/faces/MaterialFace.qml` |
| Material **Analog** / **Lumen** clock | 2.1.9–2.1.10 | ❌ chỉ có Analog/Digital/Minimal |
| Lyrics (widget + popup + singleton) | 2.1.10 | ❌ 0 hit `Lyrics` |
| Desktop menu chuột phải | 2.2.0 | ❌ 0 hit `DesktopMenu` |
| GitHub widget | 2.2.0 | ❌ 0 hit `GithubFace` |
| Redactor là scope riêng, tách module | 2.2.0 / 2.5.2 | ❌ 1 file `WidgetRedactor.qml` 2.128 dòng (upstream 14 file 2.764 dòng) |
| Perf 2.3.4 (`FileView`, bỏ poll) | 2.3.4 | 🟡 port một phần, 24 file dùng `FileView` |
| Widget history graph | 2.5.3 | 🟡 có `CpuFace`/`RamFace`/`TempFace`/`DiskFace` nhưng **không có** `*FaceGraph`, `*FaceCircle` |
| Wallpaper transitions | 2.4.1 → 2.5.2 | 🟡 4 loại (fade/wipe/circle/swipe), upstream 10 |
| Bar theo màn hình | 2.5.3 | ❌ 0 hit `bar.monitors` / `MonitorSelector` |

**Kết luận:** base ≈ **v2.1.6**; các thứ về sau là cherry-pick rời rạc. Ghi con số này vào
`version.txt`/state để updater và người dùng không nhầm với 2.0.7.

---

## 4. Đối chiếu chi tiết theo lĩnh vực

Số liệu dưới đây là **đo trực tiếp**, không suy từ changelog. Cột "Fork" chỉ ghi cái fork **có**.

### A. Backend / daemon

| # | Năng lực | Upstream 2.5.3 | Fork 2.0.8 | TT | Ưu tiên |
| --- | --- | --- | --- | --- | --- |
| A1 | Daemon hợp nhất | `serpantinum-core 0.8.0` (Rust, D-Bus, lease theo client) | `qs_daemon` (C++20, unix socket, push) | 🟡 | P1 |
| A2 | Audio DSP | `serpantinum-audio 0.3.1` + `singletons/audio/Spectrum.qml` (105 dòng) | `-audio 0.3.0`, `singletons/Cava.qml` (116 dòng), `src/media/audio_spectrum.cpp` vẫn spawn `cava` | 🟡 | **P0** |
| A3 | Blue light | `serpantinum-gamma 0.7` | `wl-gammarelay-rs` qua `BlueLight` | ❌ | P1 |
| A4 | Brightness | core `brightness get/set/watch` | `brightnessctl` | ❌ | P1 |
| A5 | Idle inhibition | core `watch idle` (event-driven) | `bin/swayidle.sh` + watcher | 🟡 | P1 |
| A6 | Screen time | core `screentime track/stats` | `src/focus` + `focustime/focus_daemon` | ✅ | — |
| A7 | Launcher ranking | core `launcher rank/log/files` | `launcher/app_rank.py` (Python) | 🟡 | P1 |
| A8 | Clipboard history | core `clipboard list/pin/delete` | `src/clipboard` + `cliphist` + pin UI + QR (2.520 dòng) | ✅ | — |
| A9 | Keyboard locks | core `watch locks` (evdev + LED) | `src/keycast_backend.cpp` (evdev) | ✅ | — |
| A10 | Compositor state | `Compositor` + `CompositorStateBase` + `{Niri,Sway,Mango,Umbriel}State` (7 file) | Niri socket trong daemon + `workspaces.sh` | 🟡 | P2 |
| A11 | Monitors | core `monitors` | `MonitorPopup` + script | 🟡 | P2 |
| A12 | Wallpaper index | core | `wallpaper/indexer.py` (Python) | ❌ | P2 |
| A13 | Notification gửi đi | core `notify` | `notify-send`/libnotify | 🟡 | P2 |
| A14 | Đọc/ghi file | `FileView` | `FileView` (24 file) + C++ watcher | ✅ | — |
| A15 | Window/focus tracking | `WindowTracker.qml` (623 dòng), `ShellSurfaces.qml` | không có; daemon tự làm | 🟡 | P2 |
| A16 | Recording state | `RecordingState.qml` (chỉ báo đang quay) | ❌ | ❌ | P3 |

**Điểm mấu chốt:** không cần chuyển sang Rust. `qs_daemon` đã làm được 60–70% việc của
`serpantinum-core`; chỉ cần **mở rộng endpoint** và thêm **lease/capability** để tránh sample
khi không ai xem.

### B. Surface / thị giác

Fork có **2 shader** (`ui/marquee_scroll.frag`, `gauges/circular_wave_gauge_smooth.frag`),
upstream có **33 `.frag`**. `reusables/display/` upstream = 24 file; fork = 0 thư mục, file rải
phẳng trong `reusables/` (29 file tổng).

| # | Năng lực | Upstream | Fork | TT | Ưu tiên |
| --- | --- | --- | --- | --- | --- |
| B1 | Surface field hợp nhất | `singletons/system/SurfaceField.qml` + `reusables/display/AttachedSurface.qml` + `LiquidGlass`/`GlassLens`/`GlassFill` | không có; glass thủ công | ❌ | P1 |
| B2 | Fillet nối liền giữa surface | có, radius cap theo shape mỏng nhất | không có | ❌ | P1 |
| B3 | Blur cắt theo union | `surface_field_tex.frag` | blur riêng từng panel | ❌ | P1 |
| B4 | Wallpaper transitions | **10 loại** (`transitionIds`: fade, wipe, circle, swipe, paint, wave, blinds, clock, hex, ink) + shader `wallpaper_transition.frag` 403 dòng + `wallpaper_blend.frag` | **4 loại** (`activeTransitionType` 0–3: fade/wipe/circle/swipe) làm bằng clip/scale trong `WallpaperEngine.qml`; không có shader, không có setting `wallpaperTransition` nào được đọc | ❌ | **P0** |
| B5 | Wallpaper favorites | `favorites.txt` + filter "Favorites" (64 hit trong `WallpaperPicker.qml`) | ❌ (chỉ có `history.txt` / filter History) | ❌ | **P0** |
| B6 | Shuffle wallpaper | có (menu bar) | ❌ 0 hit | ❌ | P2 |
| B7 | Spring reveal popout | `reusables/behavior/SpringProgress.qml` | animation riêng lẻ | ❌ | P1 |
| B8 | Dashboard calendar gắn bar | `calendar/Dashboard.qml` + `SunArc.qml`, hourly strip, 2-stage reveal, liquid-glass chọn ngày (2.5.2) | `CalendarPopup.qml` rời (1.050 dòng, upstream 1.579) | ❌ | P2 |
| B9 | Tray menu animation | slide giữa icon, submenu animate, detach | tĩnh | 🟡 | P2 |
| B10 | Đồng hồ: 8 face | Analog, Digital, Minimal, Material, MaterialAnalog, MaterialLumen, Stretched, Lockscreen | Analog, Digital, Minimal | ❌ | P2 |
| B11 | OSD tuỳ biến | `popouts/Osd.qml` + option keyboard-layout indicator (kind `layout`) | `popouts/Osd.qml` + tab riêng nhiều option hơn, **nhưng** kind chỉ có volume/brightness/mic/airplane/capslock/numlock | 🟡 | P2 |
| B12 | Screenshot freeze frame | ✅ | ✅ | ✅ | — |
| B13 | Screenshot gallery | ❌ | `screenshot/ScreenshotGallery.qml` tồn tại nhưng **0 reference** → dead code | 🟡 | P2 |
| B14 | OCR screenshot | `tesseract` trong deps, tab chọn 10 ngôn ngữ (`OcrLanguages.js`) | `scripts/screenshot.sh` gọi `tesseract` với `eng+vie` **hardcode**, và `install.sh` **không cài** `tesseract` → chết nếu user chưa tự cài | 🟡 | P1 |
| B15 | Lock intro waves | ✅ | ✅ (nhiều lớp) | ✅ | — |
| B16 | Reusable UI kit | `reusables/inputs` 15 file (Checkbox, MonitorSelector, TimeRangeSlider, ImagePickerVideo…), `reusables/media` 3, `reusables/behavior` 4 | 29 file phẳng; thiếu `Checkbox`, `MonitorSelector`, `TimeRangeSlider`, `ImagePickerVideo`, `BoundedImage`, `MaterialDigitGrid`, `LiquidFill`, `AxisFlow`, `SpringProgress`, `SubscriptionGate`, `FluidWave`, `LyricsView`, `Visualizer`, `WavySeekBar`, `CloseButton` | ❌ | P1 |

### C. Settings / Guide

Fork **21 file / 19.714 dòng**; upstream **106 file / 24.609 dòng**. Đây là area lệch nặng nhất
về số file, dù số dòng không chênh nhiều (upstream chia nhỏ).

| # | Năng lực | Upstream | Fork | TT | Ưu tiên |
| --- | --- | --- | --- | --- | --- |
| C1 | Preset toàn bộ setup | `PresetsCache`, `GeneralPresetsTab`, `SettingsPresetCard`, `SaveSettingsPresetPopup`, `ApplyPresetConfirmPopup` (5 file) + export per preset (2.5.2) | chỉ `guide/display/SavePresetPopup.qml` (lưu widget) | ❌ | **P0** |
| C2 | Import/export preset | file picker, strip location/custom path | ❌ | ❌ | P1 |
| C3 | Tab Wallpaper | `guide/wallpaper/` **8 file** (TransitionEffectsSection, TransitionTile, TransitionModeRow, WallpaperTab, WallpaperPreview, WallpaperDirRow, CurrentWallpaper, WallpaperTabState) | ❌ 0 file, chỉ picker rời | ❌ | **P0** |
| C4 | Tab Weather + quiet hours | `GeneralWeatherTab.qml` | ❌ | ❌ | P1 |
| C5 | Tab Screenshot (thư mục lưu, OCR lang) | `guide/screenshot/{ScreenshotTab,OcrLanguages.js}` | ❌ | ❌ | P2 |
| C6 | Tab Lockscreen | `DisplayLockscreenTab.qml` + `LockBackgroundPreview.qml` | ❌ | ❌ | P2 |
| C7 | Bar module card + preview | `guide/bar/` **24 file** (12 card + preview + layout editor + placement section) | `guide/bar/` **2 file** (`BarGeneralTab` 1.513 dòng, `BarModulesTab` 914 dòng); có preview 14 hit nhưng không tách card | 🟡 | P2 |
| C8 | Theme editor | chỉ preset | `ThemeEditor.qml` + `FontPicker` | ✅ | — |
| C9 | Theme preset tile | `ThemePresetTile`, `ThemePresetDelegate`, `ThemePresetsSection` (tách file, preview ảnh) | có system + user preset, delegate inline trong `ThemeTab.qml` (1.566 dòng) | 🟡 | P2 |
| C10 | App theming | `AppTheming.qml` + `ThemeAppsTab` + `AppPickerPopup` + `AppIssuePopup` + `scripts/theming/apptheme.py` | ❌ 0 hit | ❌ | P2 |
| C11 | Light/dark switch + color-scheme | 2.5.1, nối vào matugen + GTK/Qt | 🟡 `Config.themeMode` **chết**: khai báo + serialize, **không consumer** | 🟡 | P1 |
| C12 | Tìm kiếm settings + lazy tab | có | có từ 2.0.5, nhanh hơn | ✅ | — |
| C13 | Guide scroll/search infra | `GuideScrollView`, `SettingsBlob`, `CollapsibleSection`, `RevealableSettingsRow`, `DragChipEditor` (5 file trong `reusables/guide`, tổng 7) | `reusables/guide` 2 file, không có 5 file trên | ❌ | P1 |
| C14 | `guide/display` chi tiết | `guide/display/` **15 file** (DisplayCache, MainState, WidgetsState, MonitorCard, WidgetItemCard, WidgetPresetCard/Mini, WidgetPresetsPanel…) | `guide/display/` **3 file** | ❌ | P1 |

Tab hiện có ở fork: Welcome, General, Display (2 subtab), Theme, Bar (2), Launcher, Dock, Keybinds,
OSD, Notifications, Wellbeing, Idle, About.
Tab chỉ upstream có: **Presets**, **Wallpaper**, **App theming**, **Weather**, **Screenshot**,
**Lock screen**.

### D. Desktop widgets

`widgets/faces`: fork **26 file phẳng**, upstream **44 file / 13 thư mục**. Fork có 7 face riêng
không có upstream (Lunar ×4, Note ×3). Upstream có **24 file face mà fork thiếu**:

| # | Widget | Upstream | Fork | TT | Ưu tiên |
| --- | --- | --- | --- | --- | --- |
| D1 | Text | `text/TextFace.qml` + font control (2.5.2) | ❌ | ❌ | P1 |
| D2 | Timer / Stopwatch / Pomodoro | `timer/TimerFace{,Timer,Stopwatch,Pomodoro}.qml` (4) | chỉ popup FocusTime + `quickactions/Timer.qml`, không phải widget | ❌ | P1 |
| D3 | GitHub | `github/GithubFace.qml` | ❌ | ❌ | P3 |
| D4 | Lyrics (face + popup + singleton) | `music/MusicFaceLyrics{,Simple}.qml`, `singletons/audio/Lyrics.qml`, `LyricsMatch.js`, `reusables/media/LyricsView.qml`, `reusables/inputs/LyricsPicker.qml` | ❌ 0 hit | ❌ | P2 |
| D5 | Lunar calendar | ❌ | `LunarFace*` (4) + `LunarCalendar.js` + `Lunar.qml` | ✅ | — |
| D6 | Notes | chỉ face (`notes/NotesFace.qml`) | popup + backend + 3 face | ✅ | — |
| D7 | Picker category + preview | 4 category (time/media/system/info) + preview mode + 3 preset/hàng | picker cũ, không category | 🟡 | P1 |
| D8 | Usage graph variant | `usage/CpuFaceGraph`, `RamFaceGraph`, `TempFaceGraph`, `UsageFaceGraphBase` + `*FaceCircle` ×5 + `UsageFaceBase`/`CircleBase` (**10 file**), update rate cấu hình được (2.5.3) | `CpuFace`, `RamFace`, `TempFace`, `DiskFace` (số/circle cơ bản), **không có graph** | ❌ | P1 |
| D9 | Widget preset/template | `WidgetPresetsPanel`, `WidgetPresetCard`, `WidgetPresetMiniWidget` + preset "desk clock"/"system monitor" (2.5.2) | có `assets/widgets/*.json` (4 preset) + save/apply, không có panel preview | 🟡 | P1 |
| D10 | Desktop menu chuột phải | `popouts/DesktopMenu.qml` + `DesktopMenuController` | ❌ | ❌ | P2 |
| D11 | Redactor chuyên biệt | `widgets/redactor/` **14 file** 2.764 dòng: History (undo), SnapOverlay, Geometry, ResizeHandle, Chrome, Toolbar, Workspace, Window, EmptyState, ImagePicker, SettingLoader, WidgetProxy | 1 file 2.128 dòng, có grid + `calculateSnap` thủ công, **không undo** | ❌ | P1 |
| D12 | Quickactions Timer/Usage/Draw | Timer/Usage/Draw | có (cả hai đều có) | ✅ | — |
| D13 | Visualizer overlay click-through xoay | ❌ | có, xoay 2 chiều | ✅ | — |

### E. Bar

Fork có **46 file / 10.820 dòng** (`topbar/`, `sidemodules/`, `modules/`), upstream **27 file /
8.303 dòng** (`bar/faces/` 13 module). Fork tách nhiều hơn vì có TopBar + SideBar độc lập —
**đây là bản sắc, không phải thiếu**.

| # | Năng lực | Upstream | Fork | TT | Ưu tiên |
| --- | --- | --- | --- | --- | --- |
| E1 | Bar theo màn hình (2.5.3) | `bar.monitors` array + `BarPlacementSection` + `MonitorSelector` | ❌ 0 hit; `bar` chỉ có `position` (`Bar.qml` render mọi screen như nhau) | ❌ | P1 |
| E2 | `bar.height` setting | có (2.5.3) | ❌ chỉ có `width` | ❌ | P2 |
| E3 | Menu module: nightlight/caffeine/shuffle | `BarModuleRegistry.menuItemIds = [settings, launcher, nightlight, caffeine, shuffle]` | nightlight có trong syspanel, **caffeine 0 hit**, shuffle 0 hit | ❌ | P2 |
| E4 | Caffeine vô hạn (2.5.2) | bar + syspanel, click trái = tới khi tắt, click phải = +1h | ❌ | ❌ | P2 |
| E5 | Ẩn media khi không phát | `mediaHideWhenIdle` + `BarMediaCard` | ❌ 0 hit | ❌ | P2 |
| E6 | Tray recolor theo accent (2.5.3) | `icon_recolor.frag.qsb`, giữ luminance | ❌ không có shader | ❌ | P2 |
| E7 | Sysmon drag chip editor | `DragChipEditor` | 🟡 cấu hình tĩnh (`SysMonWidget` 225 dòng ≈ upstream 228) | 🟡 | P2 |
| E8 | `distinctPills` | có | ✅ | ✅ | — |
| E9 | Kb layout in-process | `KeyboardLayout.qml` singleton | ✅ `KbWidget` + keycast backend | ✅ | — |
| E10 | Bar face base/registry | `BarFaceBase`, `BarModuleRegistry`, `BarModule` | widget rời, không registry | 🟡 | P2 |

### F. Launcher / clipboard

Fork launcher **1 file 2.051 dòng**; upstream **4 file 20.423 dòng** — nhưng ~18k dòng đó là
**dataset emoji** (`EmojiData.js`), không phải logic. Đừng đọc con số này thành "upstream gấp 10".

| # | Năng lực | Upstream | Fork | TT | Ưu tiên |
| --- | --- | --- | --- | --- | --- |
| F1 | File browser | có (2.1.9) | ❌ | ❌ | P2 |
| F2 | Ranking + log launch | core | `app_rank.py` | 🟡 | P1 |
| F3 | Emoji picker | `EmojiData.js` + `EmojiSearch.qml` | ❌ 0 hit | ❌ | P2 |
| F4 | Provider hoá tìm kiếm | `SearchProviders.js` | logic inline trong `Launcher.qml` | 🟡 | P2 |
| F5 | Converter (đơn vị/tiền tệ) | `quickactions/actions/ConverterEngine.js` | ❌ | ❌ | P2 |
| F6 | Clipboard pin + ảnh + QR | core list/pin | ✅ pin, ảnh, QR (ZBar), 2.520 dòng — **fork hơn** | ✅ | — |
| F7 | Clipboard search | có animation | có search, không animation | 🟡 | P2 |
| F8 | Calculator | `Calculator.qml` + `CalculatorEngine.js` + `CalculatorKey.qml` (module riêng) | có trong launcher, xử lý dấu phẩy thập phân | 🟡 | P3 |

### G. Weather / notifications

Fork notifications **8 file / 1.926 dòng**; upstream **30 file / 3.545 dòng**.

| # | Năng lực | Upstream | Fork | TT | Ưu tiên |
| --- | --- | --- | --- | --- | --- |
| G1 | Weather alert + gov alert | `WeatherAlerts.qml`, `GovAlerts.qml` + `GovAlertsLib.js` + `WeatherRules.js` (4 file) | ❌ 0 hit | ❌ | P1 |
| G2 | Card minh hoạ theo mã Open-Meteo | `notifications/weather/` **18 file**: WeatherCardBackground, WeatherIcon, WeatherIllustration, Wx{Bolt,Cloud,Crystal,Flame,Fog,Hero,Moon,Particles,Precip,Shield,Sun,Thermo,Waves,Wind} | `notifications/types/Weather.qml` (1 file, glyph) | ❌ | P1 |
| G3 | Quiet hours dạng range | `TimeRangeSlider` + `GeneralWeatherTab` | ❌ 0 hit | ❌ | P1 |
| G4 | Battery card | `notifications/battery/` 3 file + `Battery.qml` + `BatteryKinds.js` | ❌ | ❌ | P2 |
| G5 | Timeout theo urgency (2.5.3) | `timeoutLow`/`timeoutNormal`/`timeoutCritical` + override theo app, `NotificationsTimeoutSection` | chỉ đọc `expireTimeout` daemon gửi (mặc định 5000ms), không cấu hình được | ❌ | P1 |
| G6 | Position / Sound / Behavior tách section | 3 file riêng + SoundPicker | `NotificationsTab.qml` gộp, có 6 vị trí + sound file | 🟡 | P2 |
| G7 | System group icon | có | ❌ | ❌ | P2 |
| G8 | DND | có | ✅ | ✅ | — |
| G9 | Weather polling tuned | alert/weather interval tăng (2.5.2) | `Weather.qml` 122 dòng vs upstream 246 | 🟡 | P1 |

### H. Lock / idle

Fork lock **3 file / 2.902 dòng**; upstream **25 file / 5.253 dòng**.

| # | Năng lực | Upstream | Fork | TT | Ưu tiên |
| --- | --- | --- | --- | --- | --- |
| H1 | Lock redactor (kéo thả element) | `lock/redactor/` **16 file**: LockPasswordElement, LockAvatarElement, LockBatteryElement, LockFingerprintElement, LockKeyboardElement, LockNotificationsElement, LockLockStatusElement, LockUserElement, LockElementRegistry, LockLayoutStore, LockLayoutView, LockPanelStage, LockScene, LockStageFrame, LockSettingsRepeater, LockRedactor | ❌ 0 hit | ❌ | P1 |
| H2 | Nền sau ô mật khẩu | `LockBackdrop.qml` (PR #578) + `DisplayLockscreenTab` preview | ❌ | ❌ | P2 |
| H3 | Lock tách module | `LockScreen`, `LockSurface`, `LockDashboard`, `LockClock`, `LockPowerControls` | 1 `Lock.qml` + `FingerprintIndicator` + `VideoLock` | 🟡 | P2 |
| H4 | Mirror password đa màn hình | có (2.4.1) | ❌ 0 hit `mirror` (mỗi screen nhập riêng) | ❌ | P1 |
| H5 | Fingerprint + retry sau resume | có | ✅ `FingerprintIndicator` + PAM kép + retry timer | ✅ | — |
| H6 | Log inhibitor vào journal | có | ❌ | ❌ | P3 |
| H7 | Intro waves | có | ✅ (nhiều lớp) | ✅ | — |

### I. Network / bluetooth

Fork `network/` **1 file 2.658 dòng**; upstream **5 file 2.892 dòng** (tách layer).

| # | Năng lực | Upstream | Fork | TT | Ưu tiên |
| --- | --- | --- | --- | --- | --- |
| I1 | Decode wifi security theo enum (open/OWE) | có (2.5.0) | ❌ 0 hit `OWE`/`securityType` | ❌ | P1 |
| I2 | Skip BT discovery khi adapter tắt | có (2.5.1) | ❌ 0 hit | ❌ | P2 |
| I3 | Connect lại sau pairing | có (2.3.3) | ❌ | ❌ | P2 |
| I4 | Clear stuck connect state | có | 🟡 | 🟡 | P2 |

### J. Wellbeing (bản cũ **không có mục này**)

Fork **1 file 1.381 dòng** (`DigitalWellbeingTab.qml`, chỉ thống kê tuần/ngày).
Upstream **14 file**: WellbeingState, SettingsView, AppPicker, LimitOverlay, WeekChart, WeekView,
WeekDetails, DailyView, StatsRow, Metric, Header, MidRow, BottomPanel.

| # | Năng lực | Upstream | Fork | TT | Ưu tiên |
| --- | --- | --- | --- | --- | --- |
| J1 | Giới hạn thời gian theo app + overlay chặn | `WellbeingLimitOverlay.qml` + `WellbeingAppPicker.qml` | ❌ 0 hit `limit` trong tab | ❌ | P2 |
| J2 | Chart tuần + drill-down ngày | 5 file view | số liệu tuần dạng list | 🟡 | P2 |

### K. Music / media (bản cũ không tách)

Fork `media/` **3 file 2.306 dòng** (MusicPopup 1.843 dòng monolith); upstream **12 file
2.843 dòng**.

| # | Năng lực | Upstream | Fork | TT | Ưu tiên |
| --- | --- | --- | --- | --- | --- |
| K1 | Lyrics (view + match + picker) | `MusicLyricsView`, `LyricsView`, `Lyrics.qml`, `LyricsMatch.js`, `LyricsPicker` | ❌ 0 hit `lyric` trong `MusicPopup.qml` | ❌ | P2 |
| K2 | EQ view + state | `MusicEqView`, `MusicEqualizerState`, `MusicPresetButton` | EQ qua `equalizer.sh` + UI trong monolith | 🟡 | P2 |
| K3 | Crossfade blur + cover + border | `MusicBlurCrossfader`, `MusicCover`, `MusicBorder` | ❌ | ❌ | P3 |
| K4 | WavySeekBar | `reusables/media/WavySeekBar.qml` | seekbar thường | 🟡 | P3 |
| K5 | Player state singleton | `MusicPlayerState.qml` | `MprisController.qml` (fork) | ✅ | — |

### L. Dock (bản cũ chỉ có 1 dòng)

Fork **1 file 1.935 dòng**; upstream **10 file 2.982 dòng**. Settings key fork có: `apps`,
`autohide`, `autohideTimeout`, `cascadeScale`, `editing`, `elementSize`, `enableScrolling`,
`enabled`, `exclusive`, `floating`, `hoverScale`, `onTop`, `opacity`, `overrideBoundsCorrection`,
`position`, `visibleElements`.

| # | Năng lực | Upstream | Fork | TT | Ưu tiên |
| --- | --- | --- | --- | --- | --- |
| L1 | `iconsOnly` (ẩn nền ô app, 2.5.3) | `DockWindowState.iconsOnly` + toggle | ❌ | ❌ | P1 |
| L2 | Running apps / taskbar | `showRunningApps`, `runningScope`, `showRunningIndicators`, `focusRunning`, `DockRunningButton` | ❌ tất cả | ❌ | P2 |
| L3 | Right-click app menu | `popouts/DockAppMenu.qml` + `DockAppMenuController` | ❌ | ❌ | P2 |
| L4 | `maxElements`, `smartAutohide` | có | ❌ | ❌ | P2 |
| L5 | Cửa sổ loại trừ + picker | `DockExclusionWindow`, `DockPickerRow`, `DockAppPicker`, `DockAppButton` | inline trong `Dock.qml` | 🟡 | P2 |
| L6 | Cascade scale / hover scale | có | ✅ (`cascadeScale`, `hoverScale`) | ✅ | — |

### M. Đóng gói / hạ tầng

| # | Năng lực | Upstream | Fork | TT | Ưu tiên |
| --- | --- | --- | --- | --- | --- |
| M1 | CI build/lint | **chỉ có `.github/workflows/deploy-site.yml`** (deploy docs) + 2 script test (`apptheme_test.py`, `migrate_easyeffects_test.sh`); **không có CI build QML/C++** | ❌ | ❌ | **P0** |
| M2 | Docs site | `website/` + `docs/` (Docusaurus, có deploy workflow) | ❌ | ❌ | P1 |
| M3 | AUR | `packaging/aur/{serpantinum,serpantinum-git}` | ❌ | ❌ | P2 |
| M4 | Nix flake | `flake.nix` + `nix/` + `default.nix` | ❌ | ❌ | P3 |
| M5 | Đa distro | `install/modules/pm/{pacman,dnf,void}.sh` + detect theo `os-release` | `install.sh` pacman-only (2.088 dòng) | ❌ | P2 |
| M6 | Installer tách module | `install/modules/` **17 file / 3.888 dòng** (audio, config, core, daemons, deps, deploy, gamma, migrate, pm, service, ski, state, telemetry, ui, uninstall, version) | 1 `install.sh` 2.088 dòng | 🟡 | P2 |
| M7 | Uninstall option | `install/modules/uninstall.sh` (xoá shell, reset app theme/Qt/SDDM) | ❌ | ❌ | P1 |
| M8 | Đa compositor | `compositors/{hyprland,mango,niri,sway,umbriel}` + 4 `*State.qml` | niri-only (vài nhánh Hyprland chết trong `Main.qml`) | ❌ | P3 |
| M9 | i18n | **25 locale** (ar az bg de en es fa fr hi hr hy id it ja ko nl pl pt ru sr tr ua vi zh zh_tw) | **2** (en, vi) | ❌ | P2 |
| M10 | Ski | **0.6.4** | 0.5.1 | 🟡 | P2 |
| M11 | Updater 3-way merge `config.kdl` | ❌ | có, atomic `settings.json` | ✅ | — |
| M12 | SDDM theme | thiết kế lại Material | có tích hợp trong `install.sh` | 🟡 | P3 |
| M13 | Telemetry opt-in | có, "send nothing when disabled" (2.5.2 fix) | có `ENABLE_TELEMETRY` (8 hit) | 🟡 | P3 |
| M14 | `version.txt` | `2.5.3` | ❌ không có | ❌ | **P0** |
| M15 | Widgetcontrols (controller tách riêng) | **12 file**: + `DashboardController`, `DesktopMenuController`, `DockAppMenuController`, `FloatingController`, `HoverMenuController`, `ScreenToggleController` | 6 file | 🟡 | P2 |

### N. Fork hơn upstream (đừng port ngược)

| Năng lực | Bằng chứng |
| --- | --- |
| Photobooth | `photobooth/` (3 file) — upstream 0 hit |
| Lunar calendar | `LunarFace*` ×4 + `LunarCalendar.js` + `Lunar.qml` — upstream 0 |
| Notes backend + 3 face | `notes/` backend riêng — upstream chỉ 1 face |
| Monitor popup | `monitors/MonitorPopup.qml` — upstream 0 |
| Keybinds tab | `guide/KeybindsTab.qml` — upstream 0 |
| Services overlay | `services/ServicesOverlay.qml` — upstream 0 |
| Clipboard pin/ảnh/QR | 2.520 dòng vs 1.447 — fork hơn hẳn |
| Theme editor + FontPicker | `guide/theme/ThemeEditor.qml` — upstream chỉ preset |
| Updater 3-way merge `config.kdl` | `updater/` — upstream không có |
| TopBar/SideBar độc lập | `bar/topbar/`, `bar/sidemodules/` 46 file vs 27 |

---

## 5. Delta phụ thuộc

Fork `install.sh` (dòng ~225–250) so với upstream `install/modules/{deps,pm}/*.sh`.

### 5.1. Fork còn dùng, upstream đã bỏ

| Gói | Vì sao upstream bỏ | Thay thế trong fork |
| --- | --- | --- |
| `cava` | `serpantinum-audio` cung cấp spectrum | `src/media/audio_spectrum.cpp` → spawn `cava`, `Shell.qml` còn `killall cava` |
| `brightnessctl` | core đọc/set brightness | `Brightness*` |
| `wl-gammarelay-rs` | `serpantinum-gamma` | `BlueLight.qml` |
| `inotify-tools` | `FileView`/evdev | watcher scripts |
| `libnotify` | core `notify` | notification IPC |
| `iw` | core đọc wifi | `iw` trong network |
| `pavucontrol` | popup volume nội bộ | — |
| `bluez-utils` | core/Quickshell | `bluetoothctl` |
| `yq`, `socat`, `bc`, `acpi` | không cần | script |

### 5.2. Upstream có, fork thiếu

`tesseract` + `tesseract-data-*` (OCR — **fork gọi tesseract nhưng không cài**),
`ddcutil` (DDC brightness), `qt6-multimedia`, `file`, `playerctl`,
`adwaita-icon-theme`/`adw-gtk-theme` (app theming), `xdg-desktop-portal-gtk`,
`quickshell` bản ổn định thay `quickshell-git`.

### 5.3. Ước lượng lợi ích

Bỏ 6–7 gói + 3 tiến trình thường trú (`cava`, `wl-gammarelay-rs`, `brightnessctl` poll) ≈
**giảm 40–80 MB RSS** và **giảm 1 fork/poll cycle** trên máy 8 GB. Đo lại bằng `ps_mem`
trước/sau khi làm P0-1.

---

## 6. Delta kiến trúc

| Trục | Upstream | Fork | Đánh giá |
| --- | --- | --- | --- |
| IPC | D-Bus + CLI JSON | Unix socket + `QsDaemonClient.qml` | Fork đơn giản hơn, khó tích hợp app ngoài |
| Ngôn ngữ backend | Rust | C++20 (74 file / 14.997 dòng) | Ngang; C++ dễ build trong repo hơn |
| Vòng đời daemon | lease, sống qua login | start/stop theo shell | Fork cần cơ chế lease để hết sample thừa |
| Surface | shader union | QML item lồng nhau | Fork tốn draw call hơn khi nhiều panel |
| Cấu trúc QML | thư mục con sâu (`singletons/system/`, `bar/faces/`, `widgets/redactor/`) | phẳng (`singletons/*.qml`, `widgets/*.qml`) | Fork dễ đọc hơn nhưng file phình to (MusicPopup 1.843, WidgetRedactor 2.128, Dock 1.935 dòng) |
| Theme | matugen + app theming + preset | matugen + editor | Fork thiếu app theming |
| i18n | 25 locale, fallback en | 2 locale, fallback en | Fork đủ cho mục tiêu VN |
| Compositor | niri/sway/mango/hyprland/umbriel | niri (+ code path sway/hyprland chết) | Nên dọn hoặc tuyên bố niri-only |
| Đóng gói | flake/AUR/dnf/void + docs | `install.sh` pacman + updater git | Fork linh hoạt cho người dùng VN, thiếu distro khác |

---

## 7. Kế hoạch port theo lô

### Lô 0 — Quản trị & CI (1–2 ngày, làm trước mọi thứ)

| Việc | File | Nghiệm thu |
| --- | --- | --- |
| Pull fast-forward `origin/main` + `chmod +x install.sh` | — | mode 100755 trở lại, `git status` sạch |
| Ghi base upstream | `version.txt` (mới) + state file | updater hiển thị `2.5.3-luc.N` |
| CI build C++ | `.github/workflows/build.yml` | `cmake -B src/build -S src && cmake --build` xanh |
| QML lint | `qmllint` trên `bin/quickshell/**` | 0 error (warning có baseline) |
| i18n parity | script trong `CLAUDE.md` | fail nếu en/vi lệch key |
| Shellcheck | `bin/*.sh`, `bin/quickshell/**/*.sh` | không lỗi mới |

### Lô 1 — P0 (≈7–10 ngày)

1. **Bỏ `cava`, dùng spectrum của `serpantinum-audio`**
   - `src/media/audio_spectrum.cpp`: thay `QProcess("cava")` bằng client IPC tới `-audio`.
   - Xoá `bin/quickshell/singletons/Cava.qml`; sửa import trong `VisWidget`, `Floating`,
     `Lock.qml`, `MusicPopup`.
   - `Shell.qml`: bỏ `killall cava`. `install.sh`: bỏ `cava`, thêm check `serpantinum-audio ctl spectrum`.
   - Nghiệm thu: `pgrep cava` rỗng, visualizer 60 FPS, CPU giảm.

2. **Wallpaper transitions + tab Wallpaper + Favorites**
   - Port shader: `src/assets/shaders/transitions/{wallpaper_transition,wallpaper_blend}.frag` → fork.
   - Port UI: `guide/wallpaper/` 8 file (đổi `Caching.serpantinumDir` → `Caching.lucretiaDir`).
   - Sửa `wallpaper/WallpaperEngine.qml` (hiện chỉ có 4 loại clip-based), `WallpaperPicker.qml`:
     freeze frame khi ngắt, favorites JSON, recent LRU.
   - Nghiệm thu: **10 loại** transition chạy mượt 60 FPS, ngắt giữa chừng không nháy.

3. **Full-setup presets + export**
   - Mở rộng `guide/display/SavePresetPopup.qml` (đang lưu widget) thành bundle:
     `settings.json` + widget layout + dock + theme + bar.
   - Xử lý qua `qs_daemon` (không thêm Python như upstream). Export per preset, strip location.
   - Nghiệm thu: lưu → reset → áp → UI trở lại đúng, không crash.

4. **Port fix rẻ (mỗi fix ≤ 30 phút)**
   - Lock mirror password (`lock/Lock.qml`).
   - Bar `implicitHeight` binding loop.
   - Dropdown mở ngược khi hết chỗ.
   - Wifi security enum (`network/*`, OWE/open).
   - Bluetooth discovery khi adapter tắt; connect lại sau pairing.
   - Widget preset apply phải refresh redactor.
   - `bar.height` setting.

### Lô 2 — P1 (≈3–4 tuần)

5. **SurfaceField bản rút gọn** — registry + 2 shader; áp bar+dock trước, rồi launcher/clipboard/OSD.
   Rủi ro trung bình, cần nhánh riêng + ảnh so sánh trước/sau.
6. **Theme: light/dark thật + app theming** — nối `Config.themeMode` vào `Matugen.generate`,
   đồng bộ `color-scheme` portal/GTK; port `apptheme.py` nhưng chỉ giữ app verify được.
7. **Weather hoàn chỉnh** — tab, quiet-hours range, alert card, giữ glyph trên bar (đừng lặp lại
   việc 2.5.1 phải revert art → glyph).
8. **Widget:** Text + Timer/Stopwatch/Pomodoro + picker category + usage **graph** variant
   + redactor snap/undo (port `widgets/redactor/` 14 file thay vì viết lại).
9. **Dock `iconsOnly`** (2.5.3) — rẻ, tách khỏi `Dock.qml` trước khi làm running-apps taskbar.
10. **Notification timeout theo urgency** (2.5.3) + `TimeRangeSlider`.
11. **Lock redactor** — 16 file, kéo thả element; rủi ro trung bình vì đụng cả `Lock.qml`.
12. **Hợp nhất backend** — gamma, brightness, idle, launcher ranking vào `qs_daemon`.
13. **i18n scale** — import 23 locale upstream, remap key theo `I18n.qml` fork, fallback en.
14. **Docs site skeleton** — tái dùng cấu trúc `docs/` upstream, viết lại phần cài đặt.
15. **OCR có cấu hình** — cài `tesseract` trong `install.sh`, port `ScreenshotTab` + `OcrLanguages.js`.

### Lô 3 — P2/P3 (chạy nền)

Per-monitor bar · dashboard calendar · tray animation/recolor · launcher file browser/emoji ·
converter · battery card · lock prompt background · caffeine + shuffle · wellbeing limit overlay ·
lyrics · music module split · AUR · Fedora/Void backend · Nix flake · Ski 0.6.4 ·
GitHub widget · guide infra (GuideScrollView/SettingsBlob) · widgetcontrols controller

### Việc dọn dẹp (không phải port)

- `screenshot/ScreenshotGallery.qml` — dead code, hoặc wire vào UI hoặc xoá.
- Code path sway/hyprland trong `Main.qml`, `SideWorkspacesWidget`, `SideNumbersFace` — xoá
  hoặc tuyên bố niri-only.
- `Config.themeMode` — nối vào matugen hoặc xoá.

---

## 8. Rủi ro & quản trị

| Rủi ro | Mức | Giảm thiểu |
| --- | --- | --- |
| 1.120 bullet / 33 release, port thủ công không scale | Cao | Ledger này + port theo lô + chỉ port thứ có test |
| Backend khác ngôn ngữ, không rebase được | Cao | Chấp nhận hard-fork; chỉ port UI/hành vi |
| API Quickshell thay đổi (SurfaceField, `FileView`) | Trung bình | Pin `MIN_QUICKSHELL_VERSION` trong `install.sh`; CI build với bản pin |
| Fork có 15k dòng C++ không test | Cao | Lô 0 bắt buộc CI trước khi thêm endpoint |
| Lệch version gây nhiễu user/updater | Trung bình | `version.txt` với base `2.5.3` + scheme `2.5.3-luc.N` |
| i18n key drift khi port UI | Trung bình | CI parity en↔vi, fallback en đã có |
| Port shader làm tăng GPU load trên iGPU | Trung bình | Đo trước/sau, có toggle tắt surface field |
| Port theo đường dẫn (path diff) gây ảo giác khối lượng | Trung bình | Luôn kiểm chứng bằng symbol grep, không bằng path |
| File upstream "có" nhưng thực ra dead | Trung bình | Kiểm tra nơi import/dùng trước khi tính là có |

### Nguyên tắc port

1. **Fix trước, feat sau** — 41% delta là fix, rủi ro thấp, giá trị cao.
2. **Không port backend Rust** — chỉ port hành vi và giao diện.
3. **Không port thứ làm mất bản sắc** — theme editor, OSD, widget preset, gallery, updater,
   notes backend, lunar calendar, keybinds tab.
4. **Mỗi lô phải có ảnh chụp trước/sau + số đo perf.**
5. **Ghi lại mọi thứ đã bỏ qua và lý do** — tránh khảo sát lại lần sau.
6. **Port theo file cluster, không theo commit** — upstream tách thư mục liên tục; bám cluster
   (`lock/redactor/`, `widgets/redactor/`, `guide/wallpaper/`) rẻ hơn bám commit lẻ.

---

## 9. Ledger drift — những dòng bản cũ ghi sai

Bản 2026-11-11 (mốc 2.5.1) có 5 dòng không còn đúng với code hiện tại:

| # | Dòng cũ | Thực tế |
| --- | --- | --- |
| B13 | Screenshot gallery ✅ | `ScreenshotGallery.qml` tồn tại nhưng **0 reference** trong toàn repo → dead code |
| C9 | Theme preset tile ❌ | Fork **có** system + user preset, delegate inline trong `ThemeTab.qml` → sửa thành 🟡 |
| B11 | OSD "nhiều option hơn upstream" ✅ | Fork thiếu **keyboard-layout indicator** (2.5.3); kind chỉ có volume/brightness/mic/airplane/capslock/numlock |
| J1 | "CI build/lint: GitHub Actions + `install/tests`" | Upstream **không có CI build** — chỉ `deploy-site.yml` + 2 script test rời. Fork cũng không có gì → cả hai đều ❌, đừng mô tả upstream mạnh hơn thực tế |
| B4/B5 | "5+ transitions" | Upstream hiện **10** (`transitionIds`), fork **4** (fade/wipe/circle/swipe) |

Bản cũ **chưa cover** các area sau (đã thêm ở trên): §4-J Wellbeing limit, §4-K Music module split,
§4-L Dock, §4-H1 lock redactor 16 file, §4-G2 weather illustration 18 file, §4-E1 per-monitor bar,
§4-B16 reusable UI kit, §4-M15 widgetcontrols, §2.4 delta 2.5.1→2.5.3.

---

## Phụ lục A — Lệnh tái tạo khảo sát

```bash
# 0. Chuẩn bị: fetch upstream vào ref riêng, KHÔNG làm bẩn remote
git fetch https://github.com/ilyamiro/serpantinum.git master:v2up --no-tags
git worktree add /tmp/srp v2up          # nhanh hơn clone --depth 1 (clone hay timeout)
S=/tmp/srp

# 1. Delta changelog theo release
python3 - <<'EOF'
import re
from collections import Counter
txt=open('/tmp/srp/CHANGELOG.md').read()
c=Counter(); sel=[]
for s in re.split(r'^#{2,3} ', txt, flags=re.M)[1:]:
    name=s.split('\n',1)[0].strip()
    m=re.match(r'v?(\d+)\.(\d+)\.(\d+)', name)
    if not m: continue
    v=tuple(map(int,m.groups()))
    if not ((2,1,7)<=v<=(2,5,3)): continue
    lines=[l for l in s.splitlines()[1:] if l.startswith('- ')]
    sel.append((v,len(lines)))
    for l in lines:
        t=l[2:].split('(')[0].split(':')[0].strip().split()[0].lower()
        c[t if t in ('fix','feat','perf','refactor','style','chore','docs') else 'other']+=1
print('releases', len(sel), 'bullets', sum(n for _,n in sel)); print(dict(c))
EOF

# 2. Đo quy mô hai cây (file + dòng)
for r in bin/quickshell $S/src/quickshell; do
  echo "$r  files=$(find $r -name '*.qml' -o -name '*.js' | wc -l)  \
lines=$(cat $(find $r -name '*.qml' -o -name '*.js') | wc -l)"
done

# 3. Kiểm tra năng lực ở cả hai cây — BATCH trong một loop, đừng grep từng cái
for f in SurfaceField AttachedSurface Lyrics DesktopMenu GithubFace TextFace TimerFace \
         AppTheming GuideScrollView MonitorSelector TimeRangeSlider WellbeingLimit \
         CpuFaceGraph iconsOnly barMonitors; do
  printf "%-20s local:%-3s up:%s\n" "$f" \
    "$(grep -rIl --include=*.qml --include=*.js "$f" bin/quickshell 2>/dev/null | wc -l)" \
    "$(grep -rIl --include=*.qml --include=*.js "$f" $S/src/quickshell 2>/dev/null | wc -l)"
done

# 4. File có mặt nhưng dead? (grep nơi dùng, không chỉ tên file)
grep -rn "ScreenshotGallery" bin/quickshell --include=*.qml     # 0 hit = dead

# 5. So dependency
grep -A40 'REQUIRED_PKGS=' $S/install/modules/deps.sh
sed -n '225,255p' install.sh

# 6. Delta 2.5.1 → 2.5.3 (scale + area)
curl -s "https://api.github.com/repos/ilyamiro/serpantinum/compare/v2.5.1...v2.5.3" \
 | python3 -c "import json,sys;from collections import Counter;
d=json.load(sys.stdin);f=[x['filename'] for x in d['files']];
c=Counter('/'.join(p.split('/')[:4]) for p in f if p.startswith('src/quickshell'));
print(d['total_commits'],'commits',len(f),'files');print(c.most_common(12))"
```

## Phụ lục B — File upstream tham chiếu nhanh

| Chủ đề | Đường dẫn upstream |
| --- | --- |
| Surface field / glass | `src/quickshell/singletons/system/SurfaceField.qml`, `src/quickshell/reusables/display/{AttachedSurface,LiquidGlass,GlassFill,GlassLens}.qml`, `src/assets/shaders/ui/surface_field*` |
| Wallpaper | `src/quickshell/wallpaper/`, `src/quickshell/guide/wallpaper/` (8 file), `src/assets/shaders/transitions/` |
| Presets | `guide/general/{GeneralPresetsTab,PresetsCache,SettingsPresetCard,SaveSettingsPresetPopup,ApplyPresetConfirmPopup}.qml` |
| App theming | `singletons/theme/AppTheming.qml`, `guide/theme/{ThemeAppsTab,AppPickerPopup,AppIssuePopup}.qml`, `src/scripts/theming/apptheme.py` |
| Widgets | `src/quickshell/widgets/faces/{text,timer,github,music,usage,clock}/`, `widgets/redactor/` (14 file) |
| Weather | `singletons/environment/{Weather,WeatherAlerts,GovAlerts,WeatherRules}.*`, `notifications/weather/` (18 file) |
| Lock redactor | `src/quickshell/lock/redactor/` (16 file) |
| Dock | `src/quickshell/dock/` (10 file) |
| Wellbeing | `src/quickshell/guide/wellbeing/` (14 file) |
| Compositor | `src/quickshell/singletons/system/{Compositor,CompositorStateBase,NiriState,SwayState,MangoState,UmbrielState}.qml`, `compositors/` |
| Daemon docs | `docs/components/serpantinum-core.md` |
| Installer | `install/modules/{deps,core,audio,gamma,deploy,pm,uninstall,state,version}.*` |

## Phụ lục C — Việc cần xác minh lại

- Fork có thực sự mirror password đa màn hình chưa? (`lock/Lock.qml` mỗi screen có
  `passwordInput` riêng — cần test 2 màn hình thật.)
- `themeMode` trong `Config.qml` có consumer nào ngoài chính nó? Hiện `grep` chỉ thấy khai báo +
  serialize → coi là dead setting.
- Captive portal được quảng cáo trong commit `448a64d` nhưng không tìm thấy chuỗi `captive`
  trong QML/script → cần xác minh đã bị xoá hay đổi tên.
- `bin/quickshell/focustime/focus_daemon` là binary build sẵn hay wrapper? Cần đối chiếu
  `src/focus` khi port screentime.
- `ScreenshotGallery.qml` — wire vào UI (fork hơn upstream) hay xoá? Nếu wire thì phải thêm entry
  trong `Main.qml`/`WindowRegistry.js`.
- Wallpaper transitions bản shader của upstream có chạy trên GPU tích hợp ở 60 FPS không?
  Đo trước khi chọn làm P0.
