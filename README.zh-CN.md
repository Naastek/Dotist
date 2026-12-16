# Dotist

<p align="right"><a href="README.md">English</a> · <strong>简体中文</strong></p>

**macOS 原生、本地优先的液态玻璃浮动待办小窗。** 完全基于纯原生 AppKit 与 Core Animation 构建（零 SwiftUI 依赖），常驻桌面随时记录，数据保存在本机 SQLite 数据库中，原生界面与可选的本地 MCP 接口共用同一套任务引擎。

<p align="center">
  <img src="docs/images/dotist-main-en.png" width="265" alt="Dotist 浅色模式主面板：通栏专注带与今日重点">
  &nbsp;
  <img src="docs/images/dotist-today-en.png" width="265" alt="Dotist 纯净今天视图与底部居中已完成开关">
  &nbsp;
  <img src="docs/images/dotist-dark-en.png" width="265" alt="Dotist 深色模式液态玻璃浮动面板">
</p>

<p align="center"><sub>主浮动面板在「全部」、纯净「今天」视图与深色模式下的真实界面效果（虚构英文示例任务）。</sub></p>

## 核心特性

**常驻桌面的一块液态玻璃**
- **纯原生 AppKit + Core Animation**：专为 Apple 芯片、macOS 26+ 打造（零 SwiftUI 开销），点击响应跟手，菜单与弹窗保持系统原生质感，支持 120Hz ProMotion 高刷平滑驱动。
- **HDR / SDR 自适应液态玻璃**：可在设置中切换「清透水滴」与「柔和自适应」两档玻璃材质，结合连续 EDR 动态余量校准与 Display P3 分组染色，在 XDR 与普通 SDR 显示器的浅/深色下都通透清晰。
- **浮动面板与紧凑悬浮球**：常驻屏幕边缘或一键收起为紧凑悬浮球显示剩余任务数；悬停悬浮球平滑展开横条，优先显示当前专注任务（支持一键完成）或下一条待办。
- **三态悬浮球提醒**：任务到点时从悬浮球柔顺展开提醒横条，支持一键「完成」或「推迟」，超时后安静转入待处理状态不连环打扰。

**专注与清晰秩序**
- **通栏液态玻璃专注带**：悬停任意任务点击「专注」（或按 `F` 键 / 右键），即可将其置顶为贴边通栏的淡绿液态玻璃专注带，并与桌面悬浮球和菜单栏文字模式实时联动。
- **今日重点与纯净「今天」视图**：支持每日最多 3 条「今日重点」及跨日自动重置，昨日未完重点在「已逾期」中以轻标提示并支持一键顺延今天；「今天」视图保持纯粹，底部以居中轻开关查看今日已完成。
- **任务提醒与重复周期**：支持定时提醒、灵活重复周期（每天、工作日、每周、每月、每年及自定义，支持子任务重复）与可选每日待办摘要通知。
- **清晰层级与错峰折叠**：支持最多 5 层子任务、分组下任务 8 pt 父子缩进、逐行阶梯错峰分组折叠、整棵子树拖拽排序与多选批量操作。
- **自动隐藏的浮动侧边分组轨**：左侧同心药丸液态玻璃分组条在默认「全部」视图下自动隐藏，鼠标移近左边缘或拖拽任务时顺滑浮现。
- **标签、日期筛选与多视图**：标题内输入 `#标签` 自动补全；支持全部、今天、明天、本周、下周、未来 7 天、已逾期、无日期、已完成与自定义区间；独立「任务视图」窗口提供**日历、看板与甘特图**三种排期视角。

**顺手且克制**
- **键盘优先与防误触保护**：支持 `⌘K` 命令面板、100 步撤销/重做、不误吞中文输入法的安全分层 `Esc` 返回、输入/编辑/弹窗期间防自动收起，以及新建任务自动剥离 Markdown `- [ ]` 前缀。
- **可配置快捷键与工具栏**：五项操作可分别设为全局、仅应用内或关闭；工具栏图标支持常驻、悬停显示、隐藏与 `⌘` 拖拽排序。
- **统一无衬线字体与五语界面**：全界面统一采用清爽无衬线字体（中西文可分别自选），内置简体中文、繁体中文、英语、法语和德语。
- **辅助功能**：完整遵循系统的「减少动态效果」「降低透明度」与「提高对比度」设置。

**数据完全留在你手里**
- **本地优先**：任务与偏好全部存在本机 SQLite 数据库，无需注册账号，没有云端绑定。
- **可选本地 MCP 接口**：默认关闭且不捆绑任何 AI 模型；开启后本地 AI 工具可通过 stdio 代理安全读写任务。

## 任务视图

点击工具栏的「任务视图」打开独立排期窗口，在同一份本地任务数据上随时切换**日历**、**看板**与**甘特图**。

<p align="center">
  <img src="docs/images/dotist-calendar-en.png" width="860" alt="Dotist 日历视图与右侧当日任务检查器">
</p>

<p align="center">
  <img src="docs/images/dotist-board-en.png" width="424" alt="Dotist 看板视图：待办、进行中与已完成三列">
  &nbsp;
  <img src="docs/images/dotist-gantt-en.png" width="424" alt="Dotist 甘特图时间线视图">
</p>

<p align="center"><sub>独立「任务视图」窗口中的日历、看板与甘特图（同一套演示数据）。</sub></p>

## 使用指南

### 添加任务
- 在底部输入框键入内容后按 `Return` 创建；粘贴或输入的 Markdown 未勾选前缀（`- [ ]`、`* [ ]`、`[ ]`）会自动清理。
- 输入框左侧选择目标分组，右侧日历图标设置截止日期、提醒或重复周期。
- 列表为空时点击中央加号，即可直接带上当前分组或日期条件聚焦输入框。
- 连续录入：按 `Return` 新建同级任务，`Tab` 缩进为子任务，`Shift-Tab` 取消缩进，`Esc` 逐层退出。

### 专注、编辑与完成
- 悬停未完成任务点击「专注」（或按 `F` 键）即可置顶到顶部专注带、悬浮球和菜单栏；点击专注带右侧「专注中」取消专注。
- 点击任务标题即可行内编辑；按 `Space` 或 `⌘Return` 完成；`⌘Z` 撤销，`Shift-⌘Z` 重做。

### 整理与分组
- **拖拽**：按住拖拽调整顺序、缩进层级或跨分组移动（自动携带整棵子树）。
- **多选**：`Shift` 点击连选、`⌘` 点击多选、`Shift-↑/↓` 扩展选区，按 `Tab` 批量缩进。
- **分组**：在「全部」视图下将鼠标移到左边缘，或直接点击左侧浮动分组条切换分组；可拖拽重排分组顺序，或打开「管理分组…」新建、重命名、改色与删除分组（删除后任务安全归入未分组）。
- **折叠**：点击任意分组标题，以逐行错峰淡出/淡入平滑收起或展开。

### 查找与筛选
- 按 `⌘K` 打开命令面板，快速检索任务、分组与视图。
- 展开顶部日期筛选条，在全部、今天、明天、本周、下周、未来 7 天、已逾期、无日期、已完成和自定义区间间切换。
- 点击工具栏「任务视图」进入日历、看板与甘特图。

### 面板与悬浮球
- 点击工具栏最右侧按钮收起为悬浮球，点击悬浮球展开。
- 拖拽任意空白处移动面板，拖拽任意边缘调整尺寸。
- 按住 `⌘` 拖拽工具栏按钮自定义排序。

### 设置
按 `⌘,` 打开支持实时搜索的设置窗口：
- **外观**：浅/深色/跟随系统主题、液态玻璃材质（清透水滴 / 柔和自适应）、统一中西文无衬线字体、强调色与分组配色、侧边分组栏入场预览与失焦淡出。
- **通用与通知**：界面语言、程序坞 / 菜单栏常驻、自动收起、本地定时提醒、提示音与每日待办摘要。
- **筛选、菜单栏、快捷键与工具栏**：默认筛选视图、菜单栏计数/文字模式、快捷键作用域、工具栏显隐与排序。
- **MCP**：启停可选本地 stdio MCP 接口。

## 安装与签名说明

1. 前往 [GitHub Releases](https://github.com/Naastek/Dotist/releases/latest) 下载最新版本（优先下载 `Dotist-arm64.dmg`，也提供 `Dotist_darwin_aarch64.app.tar.gz` 备选）。
2. 安装应用：
   - **DMG（推荐）**：打开磁盘映像，将 `Dotist.app` 拖入 `Applications`，完成后推出映像。
   - **压缩包备选**：解压 `.tar.gz` 并将 `Dotist.app` 移入 `/Applications`。
3. 启动 Dotist，浮动面板默认出现在屏幕右上角附近。

> **系统要求**：搭载 Apple 芯片（M 系列）并运行 macOS 26 或更高版本的 Mac。

### Gatekeeper 与更新机制

- **临时签名（Ad-hoc）**：当前发布包采用本地临时签名，未进行 Apple Developer ID 公证。
- **首次打开**：若 macOS 提示拦截，请前往 **系统设置 > 隐私与安全性** 点击「仍要打开」。
- **Sparkle 自动更新**：更新包与 `appcast.xml` 由独立的 Sparkle EdDSA 密钥签名；默认开启自动检查更新，默认关闭静默自动安装。

## 数据、隐私与 MCP

### 本地存储与隐私

Dotist 无需注册账号，所有数据均保存在本机：
- **任务数据库**：`~/Library/Application Support/com.dotist.app/tasks.sqlite`
- **偏好配置**：`~/Library/Application Support/com.dotist.app/settings.json`
- **网络说明**：不含 iCloud、CloudKit 或遥测统计；仅检查更新时连接 GitHub Releases。

### 可选本地 MCP（Model Context Protocol）

Dotist 内置本地 MCP 接口，**默认关闭**且**不捆绑任何 AI 模型**。在 **设置 > MCP** 开启后，外部 MCP 客户端可通过 stdio 直接连接：

```bash
/Applications/Dotist.app/Contents/MacOS/dotist --mcp
```

- **聚焦与独立会话**：常规读写静默执行不抢焦点，仅 `focus_task` 会唤醒窗口；各客户端独立会话共享本地 SQLite。
- **网络说明**：接入的第三方 MCP 客户端可能会将读取的任务内容发往其自身模型服务商。

## 本地开发

Dotist 采用纯原生 Swift 技术栈（AppKit、Core Animation、GRDB/SQLite 与官方 Swift MCP SDK），不依赖 SwiftUI、Rust、Tauri 或 Web 运行时。

### 环境要求

- 搭载 Apple 芯片的 Mac（macOS 26+）
- 安装 macOS 26 SDK 的 Xcode
- Swift 与 Python 3

### 构建与测试

```bash
# 运行 Swift 核心、MCP 与 AppKit 测试套件
bash native/scripts/test-native.sh

# 构建隔离的 QA 验收包
bash native/scripts/build-qa.sh

# 构建本地发布候选包（不会自动上传发布）
bash native/scripts/build-local.sh

# 安全备份并安装到本地 /Applications/Dotist.app
bash native/scripts/install-local.sh
```

## 相关文档

- [UI 决策](docs/ui-decisions.md)：交互设计与视觉约定说明。
- [macOS 原生应用](docs/native-macos.md)：数据模型、窗口管理、测试验收、签名与更新机制。
- [原生架构](docs/native-consolidation.md)：Swift 任务服务、MCP 协议契约与架构设计。
