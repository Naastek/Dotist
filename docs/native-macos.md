# macOS 原生应用

Dotist 的界面、任务服务与 MCP 全部使用 Swift 实现。界面（主面板、任务列表、日历、看板、甘特、设置、搜索、快速添加、悬浮气泡与侧边分组胶囊轨）由纯原生 AppKit + Core Animation 构建，零 SwiftUI 依赖；GRDB 管理 SQLite 事务与变更观察。应用不链接 Rust/C ABI、Tauri、网页运行时或 `SwiftUI.framework`。

## 数据与窗口基线

- 数据库位于 `~/Library/Application Support/com.dotist.app/tasks.sqlite`，偏好设置为同目录的 `settings.json`。原生基线直接读取 schema v5（含提醒与重复规则增量列），不重建任务 ID，不重写已有记录，不提供更早版本的升级链。删除按批次恢复；日期和状态在同一任务服务验证。Android 与 CloudKit 同步未实现。
- 主面板顶栏仅保留右侧工具栏（左侧不显示组名与搜索按钮）；日期筛选条默认隐藏，点击日期筛选图标后从顶栏下方平滑推开。搜索通过应用内 `⌘K` 打开；设置通过 `⌘,`、菜单栏或自定义快捷键打开。
- 分组通过主面板左缘的悬浮 Liquid Glass 胶囊便签轨切换，每组可打开独立浮动面板并收成独立悬浮球；任务数据共享，分组、日期筛选、标签、展开/折叠和草稿按面板独立保留。未分类任务使用内部 `inbox` 作为隐式无分组桶，不作为分组展示；拖动可归类，删除分组时任务迁移至无分组。
- 最低系统基线为 macOS 26。窗口材质与控件统一使用公开 Liquid Glass API，遵守系统减少动态效果、减少透明度与提高对比度偏好。当前构建与实机验收面向 Apple Silicon。

## 模块目录结构

`native/Sources/DotistApp/` 按领域分包组织：

- `App/`：应用入口、窗口编排、快捷键路由、`AppModel` 状态与写入管线、菜单栏与 Sparkle 更新器
- `Design/`：设计 tokens、主题、`LiquidGlassOptics`/`TransientGlass`、Core Animation 动效时钟、光学对齐视图与共享控件
- `Panel/`：主面板/分组面板容器、悬浮球与悬停横条、窗口形变动画与缩放边界
- `SideTabs/`：左侧分组便签轨几何、动画与交互控制器
- `MainPanel/`：主面板布局、任务列表（`List/`）、底部与行内输入（`Input/`）、手势重排（`Reorder/`）、顶栏工具与筛选条（`Toolbar/`）、日程日历与提示浮层（`Overlays/`）
- `Views/`：多视图窗口（日历、看板、甘特、任务调整弹窗）
- `Settings/`：10 模块原生设置窗口、搜索索引、MCP 配置页与快捷键录制器
- `Managers/`：分组与标签管理器
- `Overlays/`：快速添加窗与 `⌘K` 命令面板
- `MCP/`：本机 Unix socket 服务、stdio 代理与工具定义
- `Notifications/`：系统通知与悬浮球到点提醒调度

## 构建、测试与验收

需要 macOS 26 或更高版本的 Apple Silicon Mac、支持 macOS 26 或更新 SDK 的 Xcode、Swift、Python 3。所有构建产物、缓存与隔离数据统一落在项目内 `.cache/` 目录，统一通过 `native/scripts/` 标准脚本执行：

```sh
bash native/scripts/test.sh --full        # 全量单元与渲染回归测试
bash native/scripts/build.sh --qa         # 构建独立隔离 QA 测试包（写入 .cache/native-migration/）
bash native/scripts/build.sh --local      # 构建正式候选包（不替换 /Applications/Dotist.app）
bash native/scripts/hygiene.sh --check    # 检查仓库与产物卫生
python3 native/scripts/generate-icons.py --check  # 校验应用图标一致性
```

- QA 包启动和 `--mcp` 都必须显式提供其专属 `DOTIST_DATA_DIR`，缺失或不匹配时拒绝运行，避免污染正式任务数据。
- 当前打包维护路径隐私不变量：`build.sh` 使用编译器前缀映射并移除链接器调试映射；`DOTIST_PACKAGED_BUILD=1` 仅供打包脚本内部使用，使应用直接从 `Contents/Resources` 读取 `locales.json`，避免 SwiftPM 生成包含绝对构建目录回退；日常测试保留常规 `Bundle.module` 资源且保持该变量未设置。

## 本地 MCP

设置中启用服务后，客户端以应用可执行文件的 `--mcp` 模式启动 stdio 代理。服务运行在应用内的本机 Unix socket，每个客户端有独立会话，共用同一 `TaskStore` 与 GRDB 观察。普通操作不抢焦点，`focus_task` 才明确聚焦。批量新增整体提交或回滚。

## 自动更新与发布

- 公开配置与版本集中在 `native/app.json`。版本号遵循 `X.Y.Z` 每段两位数上限（0–99，满 99 向高位进 1 归零），由 `native/scripts/package.py` 的 `next-version` / `validate-version` 统一计算与校验。
- 更新仅使用原生 Sparkle `appcast.xml` 和原生归档。CI 从 `SPARKLE_SIGNING_PRIVATE_KEY` 读取原生 Sparkle 密钥，通过 stdin 交给官方 `sign_update`，并用公开密钥独立回验。应用包使用 ad hoc 签名。

完整的技术约束与锁定 UI 决定详见 [原生技术链路](native-consolidation.md) 与 [已锁定的 UI 决定](ui-decisions.md)。
