# Dotist

<p align="right"><strong>English</strong> · <a href="README.zh-CN.md">简体中文</a></p>

**A native, local-first task window for macOS.** Dotist stays within reach as a lightweight Liquid Glass floating panel, stores tasks in a local SQLite database, and exposes the same task service to the native UI and an optional local MCP interface.

<p align="center">
  <img src="docs/images/dotist-main-en.png" width="360" alt="Dotist floating task panel">
</p>

<p align="center"><sub>The floating task panel keeps groups, dates, focus, and quick entry together (fictional English sample data).</sub></p>

## Features

**A sheet of Liquid Glass on your desktop**
- **Pure AppKit + Core Animation**: Built natively with AppKit and Core Animation (zero SwiftUI overhead) for Apple Silicon Macs running macOS 26+, delivering instant clicks, crisp native `NSMenu` / `NSPopover` controls, and smooth 120Hz ProMotion frame pacing.
- **HDR & SDR calibrated Liquid Glass**: Choose between **Clear** and **Soft Adaptive** glass materials in Settings, with continuous EDR headroom calibration and Display P3 group tints that stay crisp and legible across both XDR HDR and IPS SDR monitors in Light and Dark modes.
- **Always-present floating panel & compact bubble**: Keep the panel at the edge of your screen or collapse it into a compact floating bubble showing remaining tasks. Hover the bubble to reveal a sleek strip with your current focused task (with one-click completion) or next upcoming task.
- **3-state reminder bubble**: Due reminders gently peek from the bubble with quick Complete / Snooze actions, then settle into an unobtrusive pending state until addressed.

**Focus & organizing tasks**
- **Single-task Focus bookmark band**: Hover any task and click **Focus** (or press `F` / right-click) to pin it as a full-bleed translucent Liquid Glass bookmark band at the top of the panel, synced live with the floating bubble and menu bar text modes.
- **Today’s Top 3 & pure Today view**: Star up to 3 daily priorities (automatically rolling over at midnight with gentle yesterday-priority cues and one-click Move All to Today in Overdue). The Today view stays focused on today, with a centered toggle for tasks completed today.
- **Reminders & recurrence**: Schedule due times, repeating rules (daily, weekdays, weekly, monthly, yearly, or custom — including subtasks), and an optional daily summary notification.
- **Hierarchy & clean visual structure**: Up to 5 levels of subtasks, 8 pt visual nesting beneath group headers, staggered cascade group collapse, drag-and-drop subtree reordering, and multi-select batch actions.
- **Floating side-tab rail**: Groups live in a concentric Liquid Glass pill rail along the left edge — auto-hiding cleanly on **All** and gliding out on left-edge hover or task drag.
- **Tags, date filters & task views**: Inline `#tag` suggestions, quick date filters (Today, Tomorrow, This Week, Next Week, Next 7 Days, Overdue, No Date, Completed, custom range), plus a separate **Task Views** window with List, Calendar, Board, and Gantt layouts.

**Fast & calm to use**
- **Keyboard first & guarded interactions**: Full keyboard navigation, `⌘K` command palette, 100-step undo/redo, IME-safe hierarchical `Esc` unwinding, auto-collapse guards while typing or editing, and automatic stripping of Markdown `- [ ]` prefixes on new tasks.
- **Configurable shortcuts & toolbar**: Set global, in-app, or off scope for each shortcut; show, hover-reveal, hide, and `⌘`-drag toolbar buttons.
- **Unified sans-serif typography & 5 languages**: Customize Latin and CJK sans-serif fonts separately, with native Simplified Chinese, Traditional Chinese, English, French, and German localization.
- **Accessibility**: Respects macOS Reduce Motion, Reduce Transparency, and Increase Contrast.

**Your data stays with you**
- **Local-first**: Tasks and preferences live in a SQLite database on your Mac. No account, and no cloud lock-in.
- **Optional local MCP interface**: Off by default, with no bundled AI models. When enabled, local AI tools can read and write tasks through a stdio proxy.

<p align="center">
  <img src="docs/images/dotist-calendar-en.png" width="900" alt="Dotist task views">
</p>

<p align="center"><sub>Task views provide Calendar, Board, and Gantt layouts for scheduled work (fictional English sample data).</sub></p>

## Usage

### Adding tasks
- Type in the bottom input bar and press `Return`. Pasted or typed Markdown unchecked prefixes (`- [ ]`, `* [ ]`, `[ ]`) are automatically cleaned on creation.
- Choose the destination group on the left of the input bar, and use the calendar icon on the right to set a due date, reminder, or repeat schedule.
- When a list is empty, click the plus in the middle to focus the input bar with the current group or date already applied.
- To keep adding after a task: press `Return` for a new sibling, `Tab` to indent as a subtask, `Shift-Tab` to outdent, or `Esc` to cancel step by step. Empty tasks are not saved.

### Focusing, editing & completing
- Hover any open task and click **Focus** (or press `F`) to pin it to the top Liquid Glass focus band, floating bubble, and menu bar; click **Focusing** on the band to clear.
- Click a task title to edit it inline; press `Space` or `⌘Return` to complete; `⌘Z` undoes and `Shift-⌘Z` redoes.

### Organizing
- **Drag**: Hold and drag a task to reorder, indent, or move it across groups (including its entire subtree).
- **Multi-select**: `Shift`-click selects a range, `⌘`-click toggles individual rows, and `Shift-↑/↓` extends the selection. Press `Tab` to indent together.
- **Groups**: Hover the left edge (when on **All**) or click the floating side rail to switch groups, drag tabs to reorder, or choose **Manage Groups…** to create, rename, recolor, or delete groups (deleting a group moves its tasks safely to ungrouped).
- **Collapse**: Click any group header to collapse/expand smoothly with a staggered fade.

### Finding & filtering
- Press `⌘K` to open the command palette and search tasks, groups, and task views.
- Use the date filter strip at the top to switch between All, Today, Tomorrow, This Week, Next 7 Days, Overdue, No Date, Completed, or a custom range.
- Open **Task Views** from the toolbar for Calendar, Board, and Gantt scheduling.

### Panel & bubble
- Click the rightmost toolbar button to collapse into a floating bubble, and click the bubble to expand.
- Drag any empty area to move the panel, and drag any edge to resize it (minimum 408×440 pt for the main panel, 432×440 pt for independent group panels).
- Hold `⌘` and drag toolbar buttons to reorder them.

### Settings
Press `⌘,` to open searchable Settings:
- **Appearance**: theme, Liquid Glass material (Clear / Soft Adaptive), unified Latin & CJK sans-serif fonts, accent & group colors, side-tab entrance preview, and unfocused window fade.
- **General & Notifications**: language, Dock / menu bar presence, auto-collapse, local reminders, sound, and daily digest.
- **Filters, Menu Bar, Shortcuts & Toolbar**: default scope, menu bar count/text modes, shortcut scopes, and toolbar visibility/order.
- **MCP**: toggle the optional local stdio MCP server.

## Installation & Code Signing

1. Download the latest build from [GitHub Releases](https://github.com/Naastek/Dotist/releases/latest). Prefer `Dotist-arm64.dmg` when available, or fall back to the `.tar.gz` archive.
2. Install the application:
   - **DMG (preferred)**: Open the disk image, drag `Dotist.app` to `Applications`, and eject the image.
   - **Archive fallback**: Extract the `.tar.gz` archive and move `Dotist.app` into `/Applications`.
3. Launch Dotist; the panel opens near the top-right corner of your screen.

> **Requirements**: macOS 26 or later on an Apple Silicon Mac (M-series).

### Gatekeeper & Security

- **Ad-hoc signing**: Current packaging scripts produce ad-hoc signed bundles without Developer ID signing or notarization.
- **First launch**: If macOS Gatekeeper blocks execution on first launch, open **System Settings > Privacy & Security** and choose **Open Anyway**.
- **Sparkle updates**: Release archives and `appcast.xml` are signed independently with Sparkle EdDSA keys. Automatic update checks are enabled by default; automatic installation is off.

## Data, Privacy, and MCP

### Local Storage & Privacy

Dotist requires no accounts or online registration. All data is stored locally on your Mac:
- **Tasks database**: `~/Library/Application Support/com.dotist.app/tasks.sqlite`
- **Preferences**: `~/Library/Application Support/com.dotist.app/settings.json`
- **Sync**: There is no iCloud, CloudKit, or cloud synchronization. Update checks contact GitHub.

### Optional Local MCP (Model Context Protocol)

Dotist provides a local MCP interface that is **disabled by default** and includes **no bundled AI models**. When enabled in **Settings > MCP**, external MCP clients can connect directly to the application executable via stdio:

```bash
/Applications/Dotist.app/Contents/MacOS/dotist --mcp
```

- **Focus & sessions**: Standard task read/write calls run silently without stealing window focus; only `focus_task` brings the app forward. Each client runs an isolated MCP session against the shared SQLite database.
- **Network disclosure**: While Dotist itself runs locally without user accounts, connected MCP clients may transmit task content to their own upstream AI providers.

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
