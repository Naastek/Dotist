# 原生技术链路与交互收敛

当前支持的应用由 SwiftPM 构建：纯 AppKit + Core Animation 界面与应用内 MCP 共用 Swift `TaskStore`，GRDB 管理 SQLite 事务与变更观察。应用不链接 Rust、C ABI、网页运行时或 `SwiftUI.framework`。

## 数据基线

- 直接承接 schema v5（含 `reminder_at`、`repeat_rule`、`repeat_next_id` 增量列）；启动不重写任务、分组、ID、父子关系、状态、日期、位置、修订、删除墓碑、`remote_revision` 或既有 outbox 记录。新数据库直接创建同一完整基线，不再包含 v1–v4 升级链。高于或不属于当前基线的数据库拒绝打开。真实数据库的安装前备份由 `native/scripts/install.sh` 自动完成并滚动保留最近 3 份。
- 完成父任务只向下级联，子任务不会反向完成父任务；最多支持 5 层任务（`0..4`），主任务与子任务均支持提醒与重复规则。软删除按批次恢复；恢复任务须确认原分组 ID 仍有效。日期采用严格本地 `YYYY-MM-DD`，新增带日期和批量新增在一个事务提交。
- 设置保存在数据库同目录的 `settings.json`，使用原子写入。历史兼容字段以 `// LEGACY-MIGRATION:` 显式标记，保留静默反序列化兼容但不作为活跃 UI 暴露。

## 原生入口与 MCP

- 应用可执行文件的 `--mcp` 模式仅代理 stdio 与本机 Unix socket。实际服务使用官方 Swift MCP SDK 在应用内运行，每个客户端拥有独立会话。默认关闭，设置中展示启用、运行状态与连接数。
- 冷启动 MCP 使用 `--background` 打开应用；普通读写不激活窗口，仅 `focus_task` 明确导航并聚焦。客户端写入共用 `TaskStore`，由 GRDB `ValueObservation` 驱动界面刷新，不做全量定时轮询。批量输入遇到任一非法项整体回滚，未知输入字段返回错误。
- GUI 和 `--mcp` 入口均校验 QA 专属 `DOTIST_DATA_DIR`，避免测试包误连正式数据库。socket 权限为 `0600`，仅接受当前用户连接；停止仅回收本服务创建的资源。

## 主面板与交互

- 主面板顶部仅保留右侧工具栏（收起常驻，其余工具项可在设置中配置常驻/悬停/隐藏及顺序）；左侧外缘以悬浮 28 pt Liquid Glass 胶囊便签轨切换分组；日期筛选条默认隐藏，点击筛选图标后从顶栏下方平滑推开。设置通过 `⌘,`、菜单栏或自定义快捷键进入，不在主面板放重复入口。
- 悬浮横条优先显示当前聚焦任务（否则显示下一件未完成任务），数量仅由 48 pt 悬浮球表达；到点提醒时悬浮球自动展开横条提供完成/推迟操作。
- 已有任务 `Return` 保存并结束编辑，连续新建保持原输入上下文；悬停说明使用系统 tooltip，不显示底部提示行。底部输入栏在隐式 `inbox` 下将分组按钮显示为「全部」，其余界面保持「无分组」语义；点击空状态提示直接将焦点交给底部输入框。`⌘K` 唤出极简命令面板，支持搜索任务、分组与任务视图。
- 内部 `inbox` 是隐式无分组桶，不在分组列表、侧边便签或管理中出现；删除分组时任务迁移至无分组，不删除任务。
- 每个分组可打开独立浮动面板并单独收成悬浮球，共用 `AppModel` 与 `TaskStore`，`TaskPanelState` 独立持有分组、日期筛选、标签、展开/折叠与草稿状态。所有面板复用同一套 `PanelMotion` 与 `FloatingPanelView`，在气泡拖动结束后自动夹回屏内并按左右侧决定横条展开方向。任务视图打开时与主面板同步窗口层级并置前。
- 分组、父子关系、标签与悬浮球统计在数据变更时建立索引；拖动期间暂存外部快照，在原生 AppKit 拖拽会话结束回调中统一落盘或还原。

## 构建、版本与更新

- 版本、系统要求和公开更新密钥统一维护在 `native/app.json`，SwiftPM 平台版本亦由此读取。最低系统基线为 macOS 26；材质与控件使用公开 Liquid Glass API，并完整遵守系统减少透明度、提高对比度与减少动态效果偏好。
- 唯一官方命令入口位于 `native/scripts/`：
  - `bash native/scripts/test.sh`（支持 `--full` / `--filter`）
  - `bash native/scripts/build.sh --qa` / `--local`
  - `bash native/scripts/install.sh`（含安装前备份）
  - `bash native/scripts/release.sh`（校验版本、构建、签名与发布）
  - `bash native/scripts/hygiene.sh --check`
- 版本号采用 `X.Y.Z` 每段两位数进位规则（0–99），由 `native/scripts/package.py` 统一计算与校验。
- 更新仅发布原生 Sparkle `appcast.xml` 与原生归档。`SPARKLE_SIGNING_PRIVATE_KEY` 须与 `native/app.json` 中的公开密钥匹配，通过 stdin 交给官方 `sign_update`。
- 多语言文案统一收敛在单一资源文件 `native/Sources/DotistApp/Resources/locales.json`（覆盖 `en` 与 `fr`，以中文源码为基准键）。

## 来源

窗口、编辑、MCP 代理及部分交互机制参考 [Tic](https://github.com/kasvith/tic)。依赖为 [GRDB](https://github.com/groue/GRDB.swift)、[官方 Swift MCP SDK](https://github.com/modelcontextprotocol/swift-sdk) 与 [Sparkle](https://github.com/sparkle-project/Sparkle)，各自许可证随发布依赖维护。
