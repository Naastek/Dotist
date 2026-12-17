# Dotist

<p align="right"><strong>English</strong> · <a href="README.zh-CN.md">简体中文</a></p>

**A native, local-first floating task window for macOS.** Built purely with AppKit and Core Animation (zero SwiftUI), Dotist rests on your desktop as a Liquid Glass panel, stores everything in a local SQLite database, and shares the same task engine between the native UI and an optional local MCP interface.

<p align="center">
  <img src="docs/images/dotist-demo.webp" width="640" alt="Dotist live Liquid Glass demo: animated completion fold-hide with concentric Undo pill, floating side rail with group tinting, and compact floating bubble">
</p>

<p align="center"><sub>Live macOS Liquid Glass in motion — 0.5 s fold-hide with concentric Undo pill, auto-hiding side rail with live group tinting, and compact floating bubble.</sub></p>

<p align="center">
  <img src="docs/images/dotist-main-en.png" width="265" alt="Dotist main floating panel in Light mode over an alpine lake backdrop">
  &nbsp;
  <img src="docs/images/dotist-today-en.png" width="265" alt="Dotist pure Today view over a colorful mesh gradient backdrop">
  &nbsp;
  <img src="docs/images/dotist-dark-en.png" width="265" alt="Dotist floating panel in Dark mode Liquid Glass over a twilight aurora backdrop">
</p>

<p align="center"><sub>Floating Liquid Glass across All view (Light), pure Today view, and Dark mode — shown with fictional demo tasks.</sub></p>

## Highlights

**Liquid Glass that stays out of your way**
- **Pure AppKit + Core Animation**: Native Swift for Apple Silicon Macs on macOS 26+ (zero SwiftUI overhead), pairing crisp native `NSMenu` / `NSPopover` controls with 120Hz ProMotion frame pacing.
- **HDR & SDR adaptive glass**: Switch between **Clear** and **Soft Adaptive** glass in Settings, with continuous EDR headroom calibration and Display P3 group tints that remain legible on both XDR HDR and IPS SDR displays in Light and Dark modes.
- **Floating panel & compact bubble**: Keep the window pinned at the edge of your desktop or collapse it into a compact bubble displaying remaining tasks. Hover the bubble to reveal a sleek strip with your current focused task (with one-click completion) or next upcoming task.
- **3-state reminder bubble**: Scheduled reminders smoothly peek from the bubble with quick **Complete** and **Snooze** actions, then settle quietly into a pending state without repeated interruptions.

**Focus & everyday structure**
- **Full-bleed Focus bookmark band**: Hover any task and click **Focus** (or press `F` / right-click) to pin it as a translucent Liquid Glass bookmark band across the top of the panel, synced live with the floating bubble and menu bar text modes.
- **Today’s Top 3 & pure Today view**: Star up to 3 daily priorities (rolling over automatically at midnight, with gentle yesterday-priority badges and one-click **Move All to Today** in Overdue). The **Today** view stays uncluttered, placing a centered toggle at the bottom for tasks completed today.
- **Reminders & recurrence**: Schedule due times, flexible repeat rules (daily, weekdays, weekly, monthly, yearly, or custom — including subtasks), and an optional daily summary notification.
- **Clear hierarchy & smooth motion**: Up to 5 levels of subtasks, 8 pt visual indentation under group headers, 0.5 s animated fold-hide on completion with a 2 s concentric Liquid Glass Undo pill (synchronizing empty group header color fades), staggered cascade group collapse, subtree drag-and-drop reordering, and multi-select batch actions.
- **Auto-hiding floating side rail**: Groups live in a concentric Liquid Glass pill rail along the left edge — hidden cleanly on **All** and gliding out on left-edge hover or task drag.
- **Tags, date filters & Task Views**: Inline `#tag` suggestions, quick date filters (All, Today, Tomorrow, This Week, Next Week, Next 7 Days, Overdue, No Date, Completed, or custom range), plus a dedicated **Task Views** window for **Calendar**, **Board**, and **Gantt** planning.

**Keyboard-first & calm**
- **Guarded interactions**: `⌘K` command palette, 100-step undo/redo, IME-safe hierarchical `Esc` unwinding, auto-collapse guards while typing or editing, and automatic stripping of Markdown `- [ ]` prefixes on new tasks.
- **Customizable shortcuts & toolbar**: Configure five actions as global, in-app, or off; set toolbar icons to always show, show on hover, hide, or `⌘`-drag to reorder.
- **Unified sans-serif typography & 3 languages**: Pick Latin and CJK sans-serif fonts independently, with built-in English, Simplified Chinese, and French localization.
- **Accessibility**: Respects macOS Reduce Motion, Reduce Transparency, and Increase Contrast.

**Local-first by design**
- **Private SQLite storage**: All tasks and settings live locally on your Mac. No accounts, no cloud sync lock-in.
- **Optional local MCP server**: Disabled by default with zero bundled AI models; when enabled, local AI tools can read and write tasks over stdio.

## Task Views

Open **Task Views** from the toolbar to switch seamlessly between **Calendar**, **Board**, and **Gantt** layouts over the exact same local task store.

<p align="center">
  <img src="docs/images/dotist-calendar-en.png" width="860" alt="Dotist Calendar view with daily task inspector">
</p>

<p align="center">
  <img src="docs/images/dotist-board-en.png" width="424" alt="Dotist Board view with To do, In progress, and Done columns">
  &nbsp;
  <img src="docs/images/dotist-gantt-en.png" width="424" alt="Dotist Gantt timeline view showing multi-day task bars">
</p>

<p align="center"><sub>Calendar, Board, and Gantt layouts in the standalone Task Views window (same demo dataset).</sub></p>

## Usage

### Adding tasks
- Type in the bottom composer bar and press `Return`. Pasted or typed Markdown unchecked prefixes (`- [ ]`, `* [ ]`, `[ ]`) are cleaned automatically on creation.
- Pick a target group on the left of the composer bar, and use the calendar icon on the right to set dates, reminders, or repeat rules.
- In an empty list, click the center plus button to jump straight into the composer with the current group or date pre-selected.
- Keep adding continuously after a task: press `Return` for a sibling, `Tab` to indent as a subtask, `Shift-Tab` to outdent, or `Esc` to step back cleanly.

### Focusing, editing & completing
- Hover any open task and click **Focus** (or press `F`) to pin it to the top Focus bookmark band, floating bubble, and menu bar; click **Focusing** on the band to clear.
- Click a task title to edit inline; press `Space` or `⌘Return` to complete; `⌘Z` undoes and `Shift-⌘Z` redoes.

### Organizing
- **Drag**: Hold and drag any task to reorder, nest, or move across groups (carrying its full subtree).
- **Multi-select**: `Shift`-click selects a range, `⌘`-click toggles rows, and `Shift-↑/↓` extends the selection. Press `Tab` to indent together.
- **Groups**: Hover the left edge (when on **All**) or click the floating side rail to switch groups, drag tabs to reorder, or open **Manage Groups…** to create, rename, recolor, or delete groups (deleted groups move their tasks safely to ungrouped).
- **Collapse**: Click any group header to collapse or expand smoothly with a staggered per-row fade.

### Finding & filtering
- Press `⌘K` to open the command palette and search tasks, groups, and views.
- Open the top date filter strip to switch between All, Today, Tomorrow, This Week, Next Week, Next 7 Days, Overdue, No Date, Completed, or a custom range.
- Click **Task Views** in the toolbar for Calendar, Board, and Gantt scheduling.

### Panel & bubble
- Click the rightmost toolbar button to collapse into a floating bubble, and click the bubble to expand.
- Drag any empty area to move the panel, and drag any edge to resize it.
- Hold `⌘` and drag toolbar buttons to customize their order.

### Settings
Press `⌘,` to open searchable Settings:
- **Appearance**: theme (Light / Dark / System), Liquid Glass material (Clear / Soft Adaptive), unified Latin & CJK sans-serif fonts, accent & group colors, side-tab entrance preview, and unfocused window fade.
- **General & Notifications**: language, Dock / menu bar presence, auto-collapse, local reminders, sound, and daily digest.
- **Filters, Menu Bar, Shortcuts & Toolbar**: default filter, menu bar count/text modes, shortcut scopes, and toolbar visibility/order.
- **MCP**: toggle the optional local stdio MCP interface.

## Installation & Code Signing

1. Download the latest release from [GitHub Releases](https://github.com/Naastek/Dotist/releases/latest). Prefer `Dotist-arm64.dmg` when available, or fall back to `Dotist_darwin_aarch64.app.tar.gz`.
2. Install the app:
   - **DMG (preferred)**: Open the disk image, drag `Dotist.app` into `Applications`, and eject the image.
   - **Archive fallback**: Extract the `.tar.gz` archive and move `Dotist.app` into `/Applications`.
3. Launch Dotist; the floating panel appears near the top-right corner of your screen.

> **Requirements**: Apple Silicon Mac (M-series) running macOS 26 or later.

### Gatekeeper & Security

- **Ad-hoc signing**: Packaged releases currently use ad-hoc signing without Apple Developer ID notarization.
- **First launch**: If macOS Gatekeeper blocks the first launch, open **System Settings > Privacy & Security** and click **Open Anyway**.
- **Sparkle updates**: Release archives and `appcast.xml` are signed independently with Sparkle EdDSA keys. Automatic update checks are on by default; automatic installation stays off.

## Data, Privacy, and MCP

### Local Storage & Privacy

Dotist requires no account or cloud sign-in. Everything stays on your Mac:
- **Tasks database**: `~/Library/Application Support/com.dotist.app/tasks.sqlite`
- **Preferences**: `~/Library/Application Support/com.dotist.app/settings.json`
- **Network**: No iCloud, CloudKit, or telemetry. Only update checks contact GitHub Releases.

### Optional Local MCP (Model Context Protocol)

Dotist includes a local MCP interface that is **disabled by default** and bundles **no AI models**. Once enabled in **Settings > MCP**, external MCP clients connect directly to the app binary over stdio:

```bash
/Applications/Dotist.app/Contents/MacOS/dotist --mcp
```

- **Focus & sessions**: Standard task reads and writes run silently without stealing focus; only `focus_task` brings Dotist forward. Each client runs an isolated session against the shared SQLite store.
- **Network disclosure**: Connected third-party MCP clients may send task content to their own upstream AI providers.

## Development

Dotist is built with pure Swift, AppKit, Core Animation, GRDB/SQLite, and the official Swift MCP SDK (zero SwiftUI, Rust, Tauri, or web runtimes).

### Prerequisites

- Apple Silicon Mac running macOS 26 or later
- Xcode with macOS 26 SDK
- Swift & Python 3

### Build Commands

```bash
# Run Swift core, MCP, and AppKit test suites
bash native/scripts/test-native.sh

# Build isolated QA app
bash native/scripts/build-qa.sh

# Build local release candidate (does not publish a release)
bash native/scripts/build-local.sh

# Safely back up and install locally to /Applications/Dotist.app
bash native/scripts/install-local.sh
```

## Documentation

- [UI decisions](docs/ui-decisions.md): Interaction guidelines and visual contracts.
- [Native macOS app](docs/native-macos.md): Data layers, window architecture, QA, signing, and updates.
- [Native consolidation](docs/native-consolidation.md): Technical architecture, Swift task service, and MCP contracts.
