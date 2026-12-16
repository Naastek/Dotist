# 已锁定的 UI 决定与防回退清单

本文件记录已确认的界面与交互约定。**修改任何一条前须先与用户确认，并同步更新本文件及 `native/Tests/` 下对应的守护测试**（标注「暂无测试」表示暂无专项守护；桌面实拍归档见[报告目录](reports/README.md)）。

## 布局与结构

- **顶栏与侧边分组便签**：顶部第一行仅保留右侧工具栏，无分组标题、下拉菜单及箭头。分组便签始终依附面板左缘并随面板移动，不翻到右侧：静止普通项宽 10 pt，当前面板 `TaskPanelState.groupID` 对应项（含 `nil`「全部」）宽 15 pt 且不显示文字，使用更清晰的主题色／中性色实面染色，展开态保留选中字重、无轮廓描边（白／黑底可见合成色差阈值 1/255）。左侧空间足够时向左展开（子窗口在面板下方）；空间不足完整展开宽度时，窄边尽可能露在左侧，其余贴面板左缘内侧，悬停向右展开覆盖面板内容，连接面板一侧为直角、外侧两角为圆角，展开及收回动画期间子窗口置于面板上方，完全收回后恢复下方。按最大展开宽度判断方向，回到向外模式需额外 80 pt 迟滞，拖动跨阈值不反复跳变。便签列从面板顶部下方 40 pt 起，宽度适配完整组名不省略，间距 6 pt，「全部」固定第一，与管理分组共享上下拖动顺序；窗口、绘制与命中区域共用同一动画采样。拖动任务（含子任务整块与多选）移入便签时复用 `CADisplayLink` 时钟展开并高亮落点，松手归组（拖入「全部」归入隐式无分组 `inbox`）并支持 ⌘Z／⇧⌘Z 撤销重做。面板展开完成后，便签按顺序从连接边伸出 8 pt 并淡入（每项 180 ms ease-out，常规间隔 35 ms，大量分组总起始延迟上限 280 ms、最晚 460 ms 完成），收起与快速重开从当前呈现连续衔接，未呈现项不参与命中或 AX，降低动态效果时立即呈现／隐藏。
  - 守护：`SideTabGeometryTests.swift`、`SideTabAppearanceTests.swift`、`SideTabEntranceTests.swift`、`SideTabAndDateDropTests.swift`；顶部无标题专项暂无测试。
- **非便签按压冻结**：拖动或缩放主窗口期间，冻结便签当前展开目标并取消待执行的悬停收起，松开后恢复悬停判断；便签自身点击／排序不受影响。
  - 守护：`SideTabEntranceTests.swift`。
- **工具栏与命令面板**：工具栏仅「收起为悬浮球」常驻且最右；颜色、任务视图、置顶窗口、保持展开默认悬停显示，可在设置中配置常驻／悬停／隐藏及顺序。「保持展开」沿用锁形图标，仅暂停自动收起与失焦淡出、不锁定窗口位置或尺寸，归于设置「通用 > 展开与收起」。按住 ⌘ 拖动排序时相邻图标实时挤开。无搜索按钮；⌘K 切换命令面板，面板仅含输入框与结果，无标题、快捷键提示与关闭按钮。颜色按钮为填充当前色的圆，色板为圆形色块，选中用外圈不用对勾。
  - 守护：`ToolbarConfigTests.swift`、`PanelInteractionRevisionTests.swift`、`SearchDragTests.swift`、`SettingsLayoutTests.swift`、`SettingsSearchTests.swift`；命令面板外观和色板选中专项暂无测试。
- **提示与输入栏**：所有悬停提示使用系统 tooltip（`.help`，约 1 秒），无底部提示行。输入栏组名与日历图标无下箭头；输入栏分组菜单标签及首项将隐式 `inbox` 显示为「全部」（`model.text("全部")`），仅此入口使用该显示名，其它界面保留「无分组」语义；日历仅悬停或聚焦显示，日期文字仅在显式设日期后显示。
  - 守护：`ComposerAlignmentTests.swift`；其余专项暂无测试。
- **隐式无分组与管理**：内部 ID `inbox` 是隐式「无分组」桶，不出现在分组列表、便签或管理中。「全部」视图的无分组任务置顶且无组头。删除分组将任务迁移至无分组、不删除任务；删除标签仅移除标题中的 `#标签`。分组和标签均支持按住拖动排序，管理窗口与便签共享分组顺序。
  - 守护：`GroupTagThemeTests.swift`、`GroupPanelTypographyTests.swift`、`SideTabGeometryTests.swift`；标签拖动手势专项暂无测试。
- **材质、主题色与无障碍表面**：分组可选 `none` 加 8 色，「全部」有默认颜色。展开态主面板、compact 悬浮球与悬停横条统一同步提供「清透水滴」（`NSGlassEffectView.Style.clear`）与「柔和自适应」（`NSGlassEffectView.Style.regular`，默认，由系统按窗口背后明暗自动调节模糊与对比度）两档原生玻璃材质切换（存储键 `panel_material`），不再叠加独立 `NSVisualEffectView` 或手写 wash 平面底纱；三态按当前分组统一着色（`NSGlassEffectView.tintColor` 加柔和内羽化 tint，柔和自适应浅色 16%、深色 18%，清透水滴浅色 8%、深色 10%，无分组色时不加 tint）。历史 `settings.json` 仅含旧 `opacity`/`frost` 时兼容读取不报错，旧透明/极致组合（`opacity <= 40 && frost <= 25`）内存推断为清透水滴，其余推断为柔和自适应且不改写磁盘文件。三态共用精确连续圆角 SDF 的物理光学边缘层（外唇高光峰值在半像素内向抗锯齿下完整保留且全分辨率严格零角外溢出，左上细亮、向两侧衰减、窄幅内侧光边、中心透明，球到横条按宽度连续插值）。compact 保留 48 pt 点击区与原有几何，普通玻璃轮廓四周内收 2 pt（球可见 44 × 44 pt、圆角 22 pt，240 × 48 pt 横条可见 236 × 44 pt、圆角 22 pt），展开态同样保留 2 pt 光学留白（圆角 18 pt），`NSGlassEffectView` 宿主不加 0 pt 贴边裁切以放开 2 pt 留白内的原生立体折光边缘，由外层窗口同心连续圆角与内部 `pigmentView` 裁切共同保证全窗口四角外侧零漏玻璃；无障碍实底不内收；原生 regular glass 在窗口失焦时可能随系统 key 状态变灰，保留上述材质内收与定向光边。不绘制人工黑色内缘；提高对比度或降低透明度时，展开态、compact 与便签均使用不透明回退表面并关闭装饰边缘。便签背景使用半透明染色层，存储键 `sideTabOpacity`（默认 85%，范围 0…100%），界面反向显示为「分组便签背景透明度」（默认 15%），随分组 `themeColor` 实时变化。玻璃调试仅在环境变量 `DOTIST_GLASS_DEBUG=1` 时启用，参数仅驻留进程内存，不写入 `UserDefaults` 或 `settings.json`。设置「颜色主题」动态列出所有分组，面板可用颜色按钮或组头右键改色。
  - 守护：`GlassCornerContainmentTests.swift`、`GlassEdgePolishTests.swift`、`CompactGlassPerimeterTests.swift`、`TransientGlassTests.swift`、`TransientGlassDebugTests.swift`、`PanelColorTests.swift`、`GroupTagThemeTests.swift`、`SettingsLayoutTests.swift`、`SideTabAppearanceTests.swift`、`SideTabSettingsTests.swift`。

## 任务与交互

- **五层层级与几何**：最多 5 层（`0..4`）。正文左缘 `textX(d) = 42 + 22d`；圆左缘 `circleX(0) = 16`、`circleX(d≥1) = textX(d-1)`；顶层圆直径 16 pt、子层 13 pt；正文左对齐，圆心与整块文字垂直居中，右缘对齐 348 pt。
  - 守护：`TaskHierarchyTests.swift`、`TaskInteractionTests.swift`、`OpticalAlignmentTests.swift`。
- **进度圆与分组折叠**：有直接子任务的任务圆按直接子任务数分段（间隙约 8°，`N=1` 为整圆，超过 12 段封顶按比例表示，完成段 `accent`、未完成段 `checkStroke`）；行尾 `1/3` 仅为文字不可点击；悬浮球不显示进度环或弧，仅显示剩余数字。父任务不可折叠、子任务始终展开；仅分组可点击组头折叠并持久化，组头为单一右箭头连续旋转 0…90° 预留固定槽位，不挤占标题，真实内容按固有高度连续裁切并渐显（220 ms 平滑时钟，支持反向衔接，降低动态效果时立即切换）；「已完成」区亦可折叠。
  - 守护：`TaskInteractionTests.swift`、`PanelFeedbackRevisionTests.swift`、`GroupHeaderRenderingTests.swift`；悬浮球无进度环专项暂无测试。
- **键盘操作、多选、聚焦与防误触保护**：`Return` 新建同级并继续录入（空任务丢弃）；`Tab` 缩进到前一个未选中同级任务，`⇧Tab` 提升；空格或 `⌘Return` 完成；选中任务按 `F` 切换「当前聚焦」。`Shift+点击` 选范围、`⌘+点击` 增减、`Shift+↑/↓` 扩展选择；选中态圆描边 `accent`、正文 Medium；多选 `Tab` 整体归入选中集之前最近的未选中同级。`⌘Z`／`⇧⌘Z` 会话内通用撤销／重做（上限 100 步，文本框内交由文本框处理），撤销提示 7 秒自动消失、悬停暂停。**统一 `Esc` 分层回退**严格避开输入法组词（`hasMarkedText`），每次按优先级退一层（取消拖拽 → 关闭管理覆盖层 → 关闭弹窗 → 收起日期筛选条 → 取消行内编辑或草稿 → 隐藏标签补全 → 退出输入栏焦点并保留草稿 → 清空行选中与焦点），到达最底层后不自动收起主面板。**自动收起保护**：存在行内编辑、行内草稿、输入栏聚焦或非空草稿、拖拽排序、打开的弹窗／右键菜单或管理覆盖层时暂停自动收起与失焦淡出计时。**新建任务前缀剥离**：通过输入栏、快速添加或行内草稿新建任务时自动剥离行首 Markdown 未勾选复选框前缀（`- [ ] `、`* [ ] `、`[ ] `、`[] `，且仅当正文非空时剥离，不干预编辑已有任务）。
  - 守护：`TaskInteractionTests.swift`、`TaskHierarchyTests.swift`、`AppModelUndoTests.swift`、`ComposerAlignmentTests.swift`、`PanelInteractionRevisionTests.swift`、`FocusAndGuardTests.swift`；完整快捷键端到端专项暂无测试。
- **手势拖动排序与跨区归类**：浮起块直接跟随指针，内容固定一行 32 pt，子树／多选数量以 `+N` 表示；被拖头行保持挂载但不可见，作为唯一占位。标题与任务位于同一 SwiftUI 布局树；仅槽位或层级变化时以 0.16 秒 snappy 过渡，松手以 0.18 秒 snappy 一次提交并撤去占位。折叠组内及未完全展开／裁剪的行排除在拖动拾取、鼠标保护几何和无障碍树之外。水平移动超过 22 pt 缩进步长的 70% 才改变层级；层级 > 0 时绘制同组父任务至占位的圆角 L 形连接线（不穿过标题）。`Esc` 取消，支持多选整组拖、上下边缘 24 pt 自动滚动、折叠目标组自动展开，降低动态效果时立即切换。单分组视图拖动时输入栏位置变为分组架（含「无分组」落点）；全视图支持拖入左侧分组便签归组。按日期分节的视图（「今天」「未来 7 天」「本周」「下周」及自定义日期范围）支持跨具体日期分区拖拽改到期日（原开始日晚于新到期日时同步收紧开始日）及 `⌘Z`／`⇧⌘Z` 原子撤销重做；不可确定单一日期的分区（「已逾期」「接下来 7 天」「已完成」）拒绝跨区落点。
  - 守护：`TaskReorderPresentationTests.swift`、`TaskDragFlowTests.swift`、`TaskGestureGeometryTests.swift`、`FeedbackFourRegressionTests.swift`、`TaskReorderEngineTests.swift`、`SideTabAndDateDropTests.swift`。
- **任务行悬停与行内编辑**：任务行是无底色悬停规则的唯一例外：整行 `rule` 10% 背景、圆角 6 pt、左右外扩 6 pt；多选 16%，编辑 18%。悬停操作「聚焦（`scope`）」「`＋`」「`×`」「日历（逾期未完成任务在同一互斥槽位显示 `accent` 着色 `sun.max` 按钮一键顺延到今天）」（22 × 22 pt，正圆悬停／按压反馈半径 11 pt）紧贴元信息左侧排列，浮在标题尾部上方，标题尾部 mask 渐隐、不画色块，行尾元信息始终可见可点；当前聚焦任务（复用 `hoverPreviewTaskId`，支持顶层与子任务，悬停按钮、右键菜单或选中按 `F` 切换，完成或删除时自动解除）在主列表最上方（顶部筛选摘要下方）显示一张 40 pt 高的精致圆角玻璃焦点卡（左侧复用 `TaskCheckmarkView` 直接勾选完成、中间干净任务标题点击定位、右侧全药丸 `• 专注中` 徽标点击取消聚焦，无聚焦时零占位），并与「今日重点」任务（独立于「今日计划」，最多 3 条、次日自动翻篇，右键菜单切换）分别在行尾元信息最左侧显示 18 × 18 pt `accent` 着色 `scope` 与 `star.fill` 图标按钮（点击取消／移出），不添加左侧竖线或色块；行尾到期按钮使用自适应外扩药丸悬停底（水平 7 pt、垂直 2 pt，圆角 12 pt，不改变静止 348 pt 右缘对齐），内可选并排显示 10.5 pt `exclamationmark.circle.fill`（逾期／提醒过期，`danger` 语义）、11 pt `repeat` 与 `bell.fill` 图标及重复频率摘要（即使隐藏到期日或无到期日亦清晰可见），点击弹出单日统一日程 popover（主任务与子任务均支持「提醒」与「重复」规则），且保持元信息右缘对齐 348 pt；整行除圆、元信息及按钮外均可点击编辑。
  - 守护：`TaskRowMetadataTests.swift`、`BubbleReminderTests.swift`、`FocusAndGuardTests.swift`、`TodayFocusAndCarryoverTests.swift`；背景、mask 及整行点击专项暂无测试。
- **日期筛选与范围定义**：日期筛选摘要固定预留 22 pt（顶部 `#标签` 筛选条仅在用户主动激活标签筛选时显示，平时零占位），结果切换用 0.16 秒短位移动画加交叉渐变（降低动态效果时立即切换）。筛选行高 34 pt，选中 17 pt Medium `ink`，未选中 14 pt Regular `faint`，槽宽按 17 pt Medium 预留；按与选中项槽位距离 0／1／2／3／≥4，文字不透明度为 1／0.78／0.58／0.42／0.32，悬停 ≥0.9 且转为 `muted`，键盘焦点为 `accent` 且全不透明，VoiceOver 或「提高对比度」开启时不衰减；保留光学居中及拖动窗口手势。「今天」视图不重复显示「今天」分区标题，面板分区为可选的「早间梳理」内联可折叠分组（当天未处理且存在昨日未完重点或逾期任务时呈现，默认折叠，组头右侧提供「全部顺延」与「忽略」，展开后每条直接支持顺延今天／加入今日重点／改期明天／取消日期，全部处理完或忽略后当天自动消失，不弹浮窗）、可选的「今日重点」区（最多 3 条、0 条完全无空槽占位、次日自动翻篇，并从下方已逾期／今日列表去重）、「已逾期」（分区头右侧提供「全部顺延今天」快捷动作）、「接下来 7 天」、「已完成」，筛选为逾期加今日到期（精确定义见 `native/Sources/DotistCore/TaskFiltering.swift`：`todaySections` 组合逾期与今日，底层 `filter(scope: "today")` 仅返回今日）。全部包含所有未完成任务；明天为次日；本周遵循系统周起始日；未来 7 天为 `T..T+6`；另有已逾期、无日期、已完成（无数量上限、按更新时间倒序）与自定义范围（含两端）；子任务命中时保留灰显祖先上下文。
  - 守护：`TaskFilteringTests.swift`、`DateFilterModelTests.swift`、`PanelFeedbackRevisionTests.swift`、`TaskEmptyStateTests.swift`、`TodayFocusAndCarryoverTests.swift`。
- **空状态**：筛选主结果为空时，空状态块中心位于列表视口高度约 38%，主文案 15 pt Semibold `ink`（按视图区分）、次文案 12 pt `faint` 单行省略，均为 Sans，无插图、emoji、装饰图标或卡片底。「已逾期」和「已完成」不显示提示及添加入口；其它视图在次文案下方 12 pt 显示水平居中加号（命中区 32 × 32 pt，AX 名称「在这里添加任务」），点击在原地展开行内输入框就地创建（视线不跳到底部、不建空任务、重入不清空已有草稿），回车按当前分组、视图日期与计划范围保存，Esc 或空内容失焦收起。空状态仅叠加于空白区，避让「今天」的辅助分区点击区，展开辅助任务时隐藏。
  - 守护：`TaskEmptyStateTests.swift`、`PanelFeedbackRevisionTests.swift`。

## 视觉规范

- **衬线与无衬线分工**：衬线体仅用于名字（组头、今天视图分区标题、便签、输入栏组名、拖动分组架、无组头跨组列表的行尾组名、管理窗口分组名、快速添加组名、甘特组名；已有可见组头包裹的任务行不在行尾重复显示组名）；日期大标题、设置标题、管理窗口切换标题、日历年月、悬浮球数字、任务正文等一律使用无衬线。统一经 `DotistDesign.nameFont`／`textFont` 调用，禁止绕过封装裸调系统字体（MCP 配置等宽文本除外）。
  - 守护：`GroupPanelTypographyTests.swift`；全调用点专项暂无测试。
- **默认字体与偏好**：全界面统一使用无衬线字体（西文默认 Atkinson Hyperlegible Next，中文默认思源黑体 Noto Sans SC／TC／JP，已停止在分组标题与标签中混用衬线宋体）。外观「字体」提供西文无衬线／中文无衬线两项菜单、即时混排预览与「恢复默认字体」（西文可选 Source Sans 3／SF Pro 等，中文可选苹方）；旧衬线设置键 `font_serif_latin`／`font_serif_cjk` 仅保留反序列化兼容。字体与度量缓存区分偏好、字重、区域和可变轴；光学偏移按实际墨迹校准（偏差 ≤0.5 pt）。字体文件仅使用官方固定版本并随包校验 SHA-256 与 OFL 许可证。
  - 守护：`FontPreferenceTests.swift`、`OpticalAlignmentTests.swift`。
- **可见墨迹对齐**：同行图标与文字以真实可见墨迹中心对齐（偏差 ≤0.5 pt），统一使用 `Design/DotistOptical.swift` 封装与实测偏移表，禁止零散手写 `offset` 补偿。
  - 守护：`OpticalAlignmentTests.swift`、`ComposerAlignmentTests.swift`。
- **本地化与标点**：中文使用全角标点（，。：；！？（）「」…——），中文与英文单词、数字单位间留一个半角空格；说明句加句号，按钮、标题、菜单不加句末标点。`en`／`ja`／`zh-TW` 按各自规范；`locales` 键与源码中文一致。
  - 守护：`LocalizationPunctuationTests.swift`。
- **设置窗口布局、透明度与局部动效**：采用系统设置式布局：214 pt 带 SVG 图标侧栏（10 个设置模块各配 `settings-*.svg` 单色矢量图标，含第 10 项「通知」`settings-notifications.svg`，图标槽 16 × 16 pt 起点 26 pt、绘制 15 pt、间距 8 pt、导航文字起点 50 pt，统一经 `Design/DotistOptical.swift` 的 `OpticalSVGIcon` 与 `OpticalText` 按实测偏移表对齐真实可见墨迹中心，偏差 ≤0.5 pt；顶部 Liquid Glass 搜索气泡，短文案「搜索」，完整「搜索设置」作 AX 标签与 tooltip），右侧 26 pt 内容边距、22 pt 组间距、10 pt 容器圆角、≥44 pt 表单行（长标签容不下时控件换行）、小开关；默认窗口 880 × 660、最小 800 × 540。外观按「外观／主面板材质／分组便签／字体／颜色主题／失焦淡出」组织，「主面板材质」仅保留「玻璃材质」两档分段切换（清透水滴 / 柔和自适应），材质说明紧邻该组并明确同步应用于主面板、悬浮球与悬浮横条；已移除原三档数字玻璃预设、「主表面透明度」、「磨砂程度」与无效的「分组便签背景透明度」滑块（`side_tab_opacity` 仅作老配置兼容保留）。失焦整窗透明度数值越大越透明（0…80% 且最低保留 20% alpha），界面以 `100 - opacity` 转换，保留原存储值不迁移。字体四行采用标签在上、下方 110 pt 混排预览与 244 pt 原生 picker 对齐列边缘；颜色主题动态列出分组，「全部」行显示「全部」／“All”，色板为圆形色块配选中外圈。动画仅作用于局部（悬停 100 ms、选中 120 ms、搜索定位 200 ms、强调停留 1.2 s 后 200 ms 消退、工具栏重排 180 ms），不加全局根动画；响应 `accessibilityReduceMotion`；搜索按目标行实际几何偏好定位并校验请求代际取消旧请求。分组便签内提供一次性「播放便签动画」原生按钮与紧凑示意，复用生产 `SideTabEntrance`、`SideTabGeometry.snapshot` 与 `SideTabsCanvas`（不写设置、不循环或悬停自动播放，降低动态效果时禁用播放并展示静态终态）。
  - 守护：`SettingsLayoutTests.swift`、`SettingsSearchTests.swift`、`SettingsMotionTests.swift`、`SettingsPolishRenderingTests.swift`、`OpticalAlignmentTests.swift`、`ResourceLoadingTests.swift`。
- **Logo 与菜单栏图标**：Logo 为 D 内点（100 viewBox 外圆 `(50,50) r34`，透明孔 `(56,60) r11`，源资产在 `design-system/logo/`）；macOS 安装图标固定使用浅色版，保留深色资源不自动切换，通过 `python3 native/scripts/generate-icons.py --check` 校验 PNG 与 10 表示位 ICNS 一致性。菜单栏为 16／22 pt 黑色透明孔模板（`MenuBarImage` 用 16 pt 路径居中于 18 pt 高度，`isTemplate = true`）；出厂默认 `tray_mode = "icon"`（仅图标）、`tray_filter = "today"`（今天，含逾期）。`count`（待办数量）模式与文字／轮播模式共用 `TaskFiltering` 与「统计范围」「分组」设置：选「全部」时按顶层未完成任务数计（与悬浮球一致），选「今天（含逾期）」时按 `todaySections.openMatches` 计，其余日期范围按对应 `TaskFiltering.filter` 命中数计；文字模式（`next`／`next_date`）全局优先显示当前聚焦的未完成任务，轮播模式（`rotate`）将其置顶；count 模式在标记右侧间隔 3 pt 绘制 11 pt 等宽数字（不放入孔中，含 1 pt 尾部余量，无外置 title），数量为 0 时仅显示图标，99+ 的 tooltip／AX 保留完整数量并反映当前统计范围；文字模式上限 24 字符。设置「菜单栏」按模式条件显隐控件：「仅图标」隐藏统计范围／分组／轮播间隔，非「仅图标」显示统计范围与分组，仅「轮播」显示轮播间隔。
  - 守护：`MenuBarTests.swift`、`SettingsSearchTests.swift`。
- **输入栏与渲染所有者**：输入栏 placeholder 与 editor 同一时刻仅有一个原生绘制所有者，保留幂等 `drawingRect`、IME、marked text 与 undo；组名模板按最终 muted 着色与深浅外观测墨迹框；52 pt 输入栏按外层布局 bounds 校验共同中心与上下余白（覆盖 454 × 568、320 × 440、364 × 620 路径）。
  - 守护：`FeedbackFourRegressionTests.swift`、`ComposerRenderingRegressionTests.swift`。
- **任务面板阴影策略**：主任务面板与分组任务面板在初建、展开态、悬浮球、悬停横条及全部转换生命周期均关闭额外 AppKit 整窗阴影（`hasShadow = false`），取消或降低动态效果也不恢复，依赖原生 glass 光缘；快速添加、命令面板、设置与任务视图沿用各自系统阴影。玻璃调试阴影开关不覆盖任务面板策略；禁止独立阴影子窗口及玻璃外自绘实心阴影层。
  - 守护：`PanelShadowTests.swift`、`PanelMotionLifecycleTests.swift`。
- **悬浮横条宽度与对齐**：48 pt 圆保持原位，宽度按标题／单行元数据较宽者加 78 pt（圆 48、间距 18、外边距 12），上限 440 pt 或屏幕可用宽度一半，无 250 pt 下限。圆在左或右时文字均左对齐，标题与可选元数据整体按截断后 CoreText 墨迹边界对齐圆心，数字按实际墨迹居中；无元数据时仅居中显示标题。**当前聚焦单任务联动**：存在未完成的当前聚焦任务且非到点提醒态时，悬停横条全局优先展示该聚焦任务（不受分组或筛选切换影响，球内剩余数字仍反映当前视图），元数据首段以 `accent` 显示「聚焦中」，横条内侧预留 34 pt 展示 24 × 24 pt 圆形「完成聚焦任务」按钮（点击直接完成并自动解除聚焦，不展开面板）。
  - **三态悬浮球提醒（`.idle` / `.peeking` / `.pending`）**：任务到点且悬浮球可见时自动从 `.idle` 进入 `.peeking`（无视 `hoverExpand == false` 限制并恢复整窗不透明度），球内数字 140 ms easeOut 淡出、16 pt `accent` 铃铛图标淡入，横条内侧展开 64 pt「完成 / 推迟」24 pt 圆形操作区（临时省略筛选宽度，总宽仍封顶 440 pt），默认停留 7 秒（指针悬停期间暂停收回，离开后 0.22 秒收回）；超时后转入 `.pending` 收回横条，球内恢复 `accent` 着色剩余数字并向 `accent` 柔和染色玻璃（首次进入仅播放一次 1.2 秒单次光晕缓升，严禁循环脉冲；无障碍实底改用 1.5 pt `accent` 边框），点击提醒横条直接定位对应任务并消除提醒，完成／推迟／外部变更即时回到 `.idle`；当日超过 5 分钟错过的未完成提醒静默归入 `.pending` 不连环弹窗。空闲态存在逾期任务时球内数字使用 `danger` 着色，横条元数据按需展示逾期标记（`danger`）与重复频率摘要；严禁添加进度环或弹簧过冲。
  - 守护：`BubbleLayoutTests.swift`、`BubbleReminderTests.swift`、`BubbleContentTests.swift`、`FocusAndGuardTests.swift`。
- **顶部液态玻璃通栏专注带、悬停「专注」入口与层级对齐**：主面板顶部 `FocusDeckView` 采用无二次边框、无卡片套框的通栏极淡竹绿液态玻璃书签带（上下 0.5 pt 细线，透出底层原生液态玻璃折射），仅在存在当前专注任务时呈现：左侧勾选圈与外层左脊柱（`16 pt`）对齐，右侧以无框竹绿文字「专注中」支持一键取消；未开启专注时彻底隐藏、零空槽。任意未完成任务行悬停右侧显示简洁「专注」轻字药丸按钮（同时支持 `F` 快捷键与右键菜单）；「今日重点」保留在所属任务行内以轻星标标识，不再另开顶部卡片堆砌。取消独立「早间梳理」模块，昨日未完重点在「已逾期」内显示安静的 `昨日重点` 轻标并配合「全部顺延今天」。分组标题位于 `16 pt` 左边距，分组内任务（含内联草稿）统一右缩进 `8 pt`（`TaskRowMetrics.groupChildIndent`），形成清晰的父子视觉层级。
  - **纯净「今天」视图、分组错峰折叠与极净左缘**：默认视图恒为「全部（`all`）」；切到「今天」视图时默认移除底部「接下来 7 天」折叠行（未来 7 天统一通过日期筛选条查看），仅在存在今日已完成任务时于底部居中呈现安静的「显示今日已完成 · N」轻按钮。分组折叠采用逐行阶梯错峰渐隐（先在满高度下由底向上淡出，再平滑回收高度，杜绝切字）；「全部」视图下左侧分组轨自动隐藏时不留任何竖向提示条，悬停左边缘即滑出完整液态玻璃分组条。
  - 守护：`TodayFocusAndCarryoverTests.swift`、`FocusAndGuardTests.swift`、`OpticalAlignmentTests.swift`、`FeedbackFourRegressionTests.swift`、`EditDragAndInteractionRegressionTests.swift`。
- **视觉禁项与同心圆角铁律**：非必须优先使用 macOS 原生组件（如 `NSMenu`、`NSPopover`）。Liquid Glass 一级分段切换器与紧凑悬浮控制条优先使用同心药丸形（`R = H / 2`）；所有嵌套圆角容器必须满足 `R_内 = R_外 - P` 且相邻边 `P` 严格等距，选中态与未选中态在浅/深色下必须有清晰明暗与投影对比。允许便签耳朵形状及玻璃、任务行悬停背景、编辑态底、分段进度圆。禁止悬浮球进度环／弧、按钮或标签下划线指示、条目前小圆点、选中项左侧竖线、编辑时放大字号加下划线、分组色点。
  - 守护：上述相关测试；其余禁项暂无专项测试。

### 展开与折叠的几何连续性

- 窗口动画由 `PanelMotion` 持有的 `PanelFrameAnimation` 驱动：同一进度插值四条边后重建矩形，避免位置与尺寸分别量化导致顶边或右边逆向；可见窗口跟随显示刷新，保留展开 0.34 秒、折叠 0.28 秒及 `easeInEaseOut`，降低动态效果时同步完成；停止、关闭与释放时取消驱动，禁止晚到回调继续写窗口。
- compact 的 2 pt 材质内缩与窗口几何共同过渡，通过 `PanelSurfaceTransition` 按实际 frame 推导 `surfaceInsets` 并经同窗移动／缩放通知发布，不使用独立内缩计时器；降低透明度或提高对比度时保持零内缩实底。
- 守护：`PanelFrameQuantizationTests.swift`、`PanelMotionLifecycleTests.swift`、`BubbleClickTransitionTests.swift`。

## 常见回退陷阱

- 不要把输入栏或顶部的菜单改回带箭头的 Menu，不要恢复顶部组名和搜索按钮。
- 不要恢复父任务折叠或让 `1/3` 成为按钮，不要给悬浮球加进度环。
- 不要把隐式 `inbox` 展示成分组，不要在删除分组时删除任务。
- 不要绕过 `nameFont`／`textFont` 直接使用系统字体，不要在 SwiftUI 中零散用 `offset` 补居中。
- 不要修改 `locales` 键而不同步源码中文，不要恢复底部悬停提示行。
- 拖动必须遵循上述一行浮起块与单一占位契约。
