# 已锁定的 UI 决定与防回退清单

本文件记录已确认的界面与交互约定。**修改任何一条前须先与用户确认，并同步更新本文件及 `native/Tests/` 下对应的守护测试**（标注「暂无测试」表示暂无专项守护）。

## 布局与结构

- **顶栏与侧边分组便签**：顶部第一行仅保留右侧工具栏，无分组标题、下拉菜单及搜索按钮。分组便签始终依附面板左缘并随面板移动，采用悬浮 28 pt Liquid Glass 药丸胶囊轨（「全部」视图静止自动隐藏且左缘不留任何竖向提示条，悬停左边缘滑出完整分组条；选中具体分组时保持可见）：「全部」固定第一，与管理分组共享上下拖动顺序；窗口、绘制与命中区域共用同一 `CADisplayLink` 动画采样。拖动任务（含子任务整块与多选）移入便签时展开并高亮落点，松手归组（拖入「全部」归入隐式无分组 `inbox`）并支持 `⌘Z`／`⇧⌘Z` 撤销重做。降低动态效果时立即呈现／隐藏。
  - 守护：`SideTabGeometryTests.swift`、`SideTabAppearanceTests.swift`、`SideTabEntranceTests.swift`、`SideTabAndDateDropTests.swift`。
- **非便签按压冻结**：拖动或缩放主窗口期间，冻结便签当前展开目标并取消待执行的悬停收起，松开后恢复悬停判断；便签自身点击／排序不受影响。
  - 守护：`SideTabEntranceTests.swift`。
- **工具栏与命令面板**：工具栏仅「收起为悬浮球」常驻且最右；日期筛选、查看已完成、日历、颜色、任务视图、置顶窗口、保持展开可在设置中配置常驻／悬停／隐藏及顺序。「保持展开」沿用锁形图标，仅暂停自动收起与失焦淡出、不锁定窗口位置或尺寸，归于设置「通用 > 展开与收起」。按住 `⌘` 拖动排序时相邻图标实时挤开。无搜索按钮；`⌘K` 切换命令面板，面板仅含输入框与结果，无标题、快捷键提示与关闭按钮。颜色按钮为填充当前色的圆，色板为圆形色块，选中用外圈不用对勾。
  - 守护：`ToolbarConfigTests.swift`、`PanelInteractionRevisionTests.swift`、`SearchDragTests.swift`、`SettingsLayoutTests.swift`、`SettingsSearchTests.swift`。
- **提示与输入栏**：所有悬停提示使用系统 tooltip（约 1 秒），无底部提示行。底部输入栏采用物理光学内凹槽（`recessedWell`：微沉槽底 + 顶部柔和内阴影 + 底缘受光高光唇边，遵循同心圆角硬公式 `R_内 = 18 - 8 = 10 pt`）；输入栏组名与日历图标无下箭头；输入栏分组菜单标签及首项将隐式 `inbox` 显示为「全部」（`model.text("全部")`），仅此入口使用该显示名，其它界面保留「无分组」语义；日历仅悬停或聚焦显示，日期文字仅在显式设日期后显示。
  - 守护：`ComposerAlignmentTests.swift`、`TaskEmptyStateTests.swift`。
- **隐式无分组与管理**：内部 ID `inbox` 是隐式「无分组」桶，不出现在分组列表、便签或管理中。「全部」视图的无分组任务置顶且无组头。删除分组将任务迁移至无分组、不删除任务；删除标签仅移除标题中的 `#标签`。分组和标签均支持按住拖动排序，管理窗口与便签共享分组顺序。
  - 守护：`GroupTagThemeTests.swift`、`GroupPanelTypographyTests.swift`、`SideTabGeometryTests.swift`、`GroupManagerInputTests.swift`。
- **材质、主题色与无障碍表面**：分组可选 `none` 加 8 色，「全部」有默认颜色。展开态主面板、compact 悬浮球与悬停横条统一使用公开 `NSGlassEffectView`（默认柔和自适应材质，不再使用“纸色 / 便签纸”材质语义），按当前分组统一着色（无分组色时不加 tint）。三态共用精确连续圆角 SDF 的物理光学边缘层（外唇高光峰值在半像素内向抗锯齿下完整保留且全分辨率严格零角外溢出）。compact 保留 48 pt 点击区，玻璃轮廓四周内收 2 pt（球可见 44 × 44 pt、圆角 22 pt，横条圆角 22 pt），展开态保留 2 pt 光学留白（圆角 18 pt），外层窗口同心连续圆角与内部 `pigmentView` 裁切共同保证四角外侧零漏玻璃；提高对比度或降低透明度时，展开态、compact 与便签均使用不透明回退表面（`DotistDesign.solidFallbackSurface`）并关闭装饰边缘。历史 `settings.json` 中的旧 `opacity`/`frost`/`panel_material`/`side_tab_opacity` 仅保留静默反序列化兼容。
  - 守护：`GlassCornerContainmentTests.swift`、`GlassEdgePolishTests.swift`、`CompactGlassPerimeterTests.swift`、`TransientGlassTests.swift`、`PanelColorTests.swift`、`GroupTagThemeTests.swift`、`SideTabAppearanceTests.swift`。

## 任务与交互

- **五层层级与几何**：最多 5 层（`0..4`）。正文左缘 `textX(d) = 42 + 22d`；圆左缘 `circleX(0) = 16`、`circleX(d≥1) = textX(d-1)`；分组标题位于 `16 pt` 左边距，分组内任务（含内联草稿）统一右缩进 `8 pt`（`TaskRowMetrics.groupChildIndent`）；顶层圆直径 16 pt、子层 13 pt；正文左对齐，圆心与整块文字垂直居中，右缘对齐 348 pt。
  - 守护：`TaskHierarchyModelTests.swift`、`TaskInteractionTests.swift`、`OpticalAlignmentTests.swift`。
- **进度圆与分组折叠**：有直接子任务的任务圆按直接子任务数分段（间隙约 8°，`N=1` 为整圆，超过 12 段封顶按比例表示，完成段 `accent`、未完成段 `checkStroke`）；行尾 `1/3` 仅为文字不可点击；悬浮球不显示进度环或弧，仅显示剩余数字。父任务不可折叠、子任务始终展开；仅分组可点击组头折叠并持久化，组头为单一右箭头连续旋转 0…90° 预留固定槽位，不挤占标题；分组折叠采用逐行阶梯错峰渐隐（先在满高度下由底向上淡出，再平滑回收高度，杜绝切字，降低动态效果时立即切换）。
  - 守护：`TaskInteractionTests.swift`、`PanelFeedbackRevisionTests.swift`、`GroupHeaderRenderingTests.swift`。
- **键盘操作、多选、聚焦与防误触保护**：`⌘N` 新建任务（聚焦底部输入栏）；`Return` 新建同级并继续录入（空任务丢弃）；`Tab` 缩进到前一个未选中同级任务，`⇧Tab` 提升；空格或 `⌘Return` 完成；选中任务按 `F` 切换「当前聚焦」；非编辑态按 `⌫` 或 `⌘⌫` 删除当前选中任务（支持多选批量删除与 `⌘Z` 撤销）；`⌘,` 为固定系统标准打开设置快捷键。`Shift+点击` 选范围、`⌘+点击` 增减、`Shift+↑/↓` 扩展选择；选中态圆描边 `accent`、正文 Medium；多选 `Tab` 整体归入选中集之前最近的未选中同级。`⌘Z`／`⇧⌘Z` 会话内通用撤销／重做（上限 100 步，文本框内交由文本框处理），撤销提示 7 秒自动消失、悬停暂停。**统一 `Esc` 分层回退**严格避开输入法组词（`hasMarkedText`），每次按优先级退一层（取消拖拽 → 关闭管理覆盖层 → 关闭弹窗 → 收起非常驻日期筛选条 → 取消行内编辑或草稿 → 隐藏标签补全 → 退出输入栏焦点并保留草稿 → 清空行选中与焦点），到达最底层后不自动收起主面板。**自动收起保护**：存在行内编辑、行内草稿、输入栏聚焦或非空草稿、拖拽排序、打开的弹窗／右键菜单或管理覆盖层时暂停自动收起与失焦淡出计时。**新建任务前缀剥离**：通过输入栏、快速添加或行内草稿新建任务时自动剥离行首 Markdown 未勾选复选框前缀（`- [ ] `、`* [ ] `、`[ ] `、`[] `，且仅当正文非空时剥离，不干预编辑已有任务）。
  - 守护：`TaskInteractionTests.swift`、`TaskHierarchyModelTests.swift`、`AppModelUndoTests.swift`、`ComposerAlignmentTests.swift`、`PanelInteractionRevisionTests.swift`、`FocusAndGuardTests.swift`。
- **手势拖动排序与跨区归类**：浮起块直接跟随指针，内容固定一行 32 pt，子树／多选数量以 `+N` 表示；被拖头行保持挂载但不可见，作为唯一占位。标题与任务位于同一纯 AppKit `NSTableView` 列表树；仅槽位或层级变化时以 0.16 秒 snappy 过渡，松手以 0.18 秒 snappy 一次提交并撤去占位。折叠组内及未完全展开／裁剪的行排除在拖动拾取、鼠标保护几何和无障碍树之外。水平移动超过 22 pt 缩进步长的 70% 才改变层级；层级 > 0 时绘制同组父任务至占位的圆角 L 形连接线（不穿过标题）。`Esc` 取消，支持多选整组拖、上下边缘 24 pt 自动滚动、折叠目标组自动展开，降低动态效果时立即切换。单分组视图拖动时输入栏位置变为分组架（含「无分组」落点）；全视图支持拖入左侧分组便签归组。按日期分节的视图（「今天」「未来 7 天」「本周」「下周」及自定义日期范围）支持跨具体日期分区拖拽改到期日（原开始日晚于新到期日时同步收紧开始日）及 `⌘Z`／`⇧⌘Z` 原子撤销重做；不可确定单一日期的分区（「已逾期」「已完成」）拒绝跨区落点。
  - 守护：`TaskReorderPresentationTests.swift`、`TaskDragDropTests.swift`、`TaskGestureGeometryTests.swift`、`FeedbackFourRegressionTests.swift`、`TaskReorderEngineTests.swift`、`SideTabAndDateDropTests.swift`。
- **任务行悬停、顶部通栏专注带与行内编辑**：任务行是无底色悬停规则的唯一例外：整行 `rule` 10% 背景、圆角 6 pt、左右外扩 6 pt；多选 16%，编辑 18%。悬停操作（准星聚焦图标、「`＋`」「`×`」「日历」；逾期未完成任务在同一互斥槽位显示 `accent` 着色 `sun.max` 按钮一键顺延到今天）紧贴元信息左侧排列，静止浏览时浮在标题尾部上方且标题尾部 mask 渐隐、不画色块，行尾元信息始终可见可点；非悬停/非键盘聚焦/非编辑态默认完全隐藏，切换分组或失焦时自动清掉残留焦点。**行内编辑已有任务与行内新建草稿（含同级、子任务与分组草稿）期间，右侧操作按钮与元信息保持常驻可见且可点击**，输入框宽度自动避让右侧操作区（不遮挡按钮，长文案自动换行）；在编辑或草稿态点击「聚焦」直接切换并保活输入，点击「日历」弹出日程 popover 且不因失焦关闭当前输入，点击「`＋`」先保存当前任务并立即在其下方开启子任务草稿，点击「`×`」删除任务或取消草稿。底部固定输入栏右侧同样提供「聚焦」与「日历」快捷操作。主面板顶部 `FocusDeckView` 采用无二次边框、无卡片套框的通栏极淡竹绿液态玻璃书签带（上下 0.5 pt 细线），仅在存在当前专注任务时呈现：左侧勾选圈与外层左脊柱（`16 pt`）对齐，右侧以无框竹绿文字「专注中」支持一键取消；未开启专注时彻底隐藏、零空槽。「今日重点」（最多 3 条、次日自动翻篇）保留在所属任务行内以轻星标标识，昨日未完重点在「已逾期」内显示安静的 `昨日重点` 轻标并配合「全部顺延今天」，不设独立早间梳理模块或额外顶部堆叠卡片。行尾到期按钮使用自适应外扩药丸悬停底（水平 7 pt、垂直 2 pt，圆角 12 pt，不改变静止 348 pt 右缘对齐），逾期日期直接以 `danger` 语义色文字表达（仅在非逾期日期但提醒已过期时显示 `exclamationmark.circle.fill` 徽标），有到期日时重复任务仅以轻量 `repeat` 图标搭配日期（完整重复摘要放于悬停 tooltip，避免「每天 · 昨天」堆叠拥挤；无到期日或「今天」隐藏日期时再显示重复文字摘要），点击弹出单日统一日程 popover（主任务与子任务均支持「提醒」与「重复」规则）；整行除圆、元信息及按钮外均可点击编辑。
  - 守护：`TaskRowMetadataTests.swift`、`BubbleReminderTests.swift`、`FocusAndGuardTests.swift`、`TodayFocusAndCarryoverTests.swift`、`EditDragAndInteractionRegressionTests.swift`。
- **日期筛选与纯净「今天」视图**：默认视图恒为「全部（`all`）」。日期筛选条支持在设置「筛选器」中配置展开方式（点击展开自动收起／点击展开手动收起／常驻显示）与 8 个筛选项的拖拽排序及显隐开关；行高 34 pt，选中 17 pt Medium `ink`，未选中 14 pt Regular `faint`，槽宽按 17 pt Medium 预留；按与选中项槽位距离 0／1／2／3／≥4，文字不透明度为 1／0.78／0.58／0.42／0.32，悬停 ≥0.9 且转为 `muted`，键盘焦点为 `accent` 且全不透明，VoiceOver 或「提高对比度」开启时不衰减；顶部 `#标签` 筛选条仅在用户主动激活标签筛选时显示，平时零占位。切到「今天」视图时不重复显示「今天」分区标题，保留可选「今日重点」（最多 3 条、从下方列表去重）与「已逾期」（含「全部顺延今天」快捷动作），默认不显示底部「接下来 7 天」折叠行（未来 7 天统一通过日期筛选条查看），仅在存在今日已完成任务时于底部呈现「显示今日已完成 · N」轻按钮。全部包含所有未完成任务；明天为次日；本周遵循系统周起始日；未来 7 天为 `T..T+6`；另有已逾期、无日期、已完成（按更新时间倒序、时间分桶）与自定义范围（含两端）；子任务命中时保留灰显祖先上下文。
  - 守护：`TaskFilteringTests.swift`、`DateFilterModelTests.swift`、`DateFilterAnimationTests.swift`、`PanelFeedbackRevisionTests.swift`、`TaskEmptyStateTests.swift`、`TodayFocusAndCarryoverTests.swift`。
- **空状态**：筛选主结果为空时，空状态块中心位于列表视口高度约 38%，主文案 15 pt Semibold `ink`（按视图区分）、可点击引导提示 12.5 pt `muted` 并配极淡虚线引导指向底部输入框，无插图、emoji 或卡片底。「已逾期」和「已完成」不显示引导提示；点击引导提示直接聚焦底部输入框（不创建空任务、重入不清空已有草稿），回车按当前分组与筛选日期范围保存。
  - 守护：`TaskEmptyStateTests.swift`、`PanelFeedbackRevisionTests.swift`。

## 视觉规范

- **统一无衬线排版与按需下载字体偏好**：全界面统一使用无衬线字体，安装包默认仅随包内置轻量西文无衬线 `Atkinson Hyperlegible Next`（216 KB）并使用 macOS 原生中日文无衬线字体（`PingFang SC／TC／HK`、`Hiragino Sans`），已停止混用衬线宋体并移除随包冗余字体。其余精选开源无衬线字体（`Plus Jakarta Sans`、`Figtree`、`Source Sans 3`、`Public Sans`、`Work Sans`、`Rubik`、`Quicksand` 及思源黑体 `Noto Sans SC／TC／JP`）可在设置「外观 > 字体」中通过原生双行下拉菜单按需从 Google Fonts 官方 GitHub 仓库固定版本拉取，经 SHA-256 与 OFL 许可证校验后存入本地数据目录 `Fonts/` 并热加载生效（无需重启，支持一键清理缓存）。所有文字经 `DotistDesign.font` / `textFont` / `nameFont` / `nativeFont` 调用，禁止绕过封装裸调系统字体（MCP 配置等宽文本除外）。旧衬线设置键 `font_serif_latin`／`font_serif_cjk` 仅保留反序列化兼容。字体与度量缓存区分偏好、字重、区域和可变轴；光学偏移经 CoreText 矢量墨迹轮廓直读校准（偏差 ≤0.5 pt）。
  - 守护：`FontPreferenceTests.swift`、`GroupPanelTypographyTests.swift`、`OpticalAlignmentTests.swift`。
- **可见墨迹对齐**：同行图标与文字以真实可见墨迹中心对齐（偏差 ≤0.5 pt），统一使用 `Design/Optical/`（`OpticalMetrics.swift`、`OpticalViews.swift`）封装与实测偏移表，禁止零散手写 `offset` 补偿。
  - 守护：`OpticalAlignmentTests.swift`、`ComposerAlignmentTests.swift`。
- **本地化与标点**：中文使用全角标点（，。：；！？（）「」…——），中文与英文单词、数字单位间留一个半角空格；说明句加句号，按钮、标题、菜单不加句末标点。翻译统一存放在单一文件 `native/Sources/DotistApp/Resources/locales.json`，支持 `en` 与 `fr`（按各自标点规范），键与源码中文严格一致。
  - 守护：`LocalizationPunctuationTests.swift`、`ResourceLoadingTests.swift`。
- **设置窗口布局与局部动效**：采用系统设置式布局：214 pt 带 SVG 图标侧栏（10 个设置模块各配 `settings-*.svg` 单色矢量图标：外观、通用、通知、筛选器、菜单栏、工具栏、快捷键、MCP、数据、关于；图标槽 16 × 16 pt 起点 26 pt、绘制 15 pt、文字起点 50 pt，按实测偏移表对齐可见墨迹中心，偏差 ≤0.5 pt；顶部 Liquid Glass 搜索胶囊），右侧 26 pt 内容边距、22 pt 组间距、10 pt 容器圆角、≥44 pt 表单行、小开关；默认窗口 880 × 660、最小 800 × 540。外观模块按「外观（主题）／强调色／字体／颜色主题／失焦淡出」5 组组织；失焦整窗透明度数值越大越透明（0…80% 且最低保留 20% alpha）。动画仅作用于局部（搜索定位 200 ms、强调停留 1.2 s 后 200 ms 消退、工具栏重排 180 ms），响应 `accessibilityReduceMotion`。
  - 守护：`SettingsLayoutTests.swift`、`SettingsSearchTests.swift`、`SettingsMotionTests.swift`、`SettingsPolishRenderingTests.swift`、`OpticalAlignmentTests.swift`、`ResourceLoadingTests.swift`。
- **Logo 与菜单栏图标**：Logo 为 D 内点（100 viewBox 外圆 `(50,50) r34`，透明孔 `(56,60) r11`，源资产在 `design-system/logo/`）；macOS 安装图标固定使用浅色版，保留深色资源不自动切换，通过 `python3 native/scripts/generate-icons.py --check` 校验 PNG 与 10 表示位 ICNS 一致性。菜单栏为 16／22 pt 黑色透明孔模板（`isTemplate = true`）；出厂默认 `tray_mode = "icon"`（仅图标）、`tray_filter = "today"`（今天，含逾期）。`count`（待办数量）模式与文字／轮播模式共用 `TaskFiltering` 与「统计范围」「分组」设置；文字模式（`next`／`next_date`）全局优先显示当前聚焦的未完成任务，轮播模式（`rotate`）将其置顶；数量为 0 时仅显示图标，99+ 的 tooltip／AX 保留完整数量；设置「菜单栏」按模式条件显隐控件。
  - 守护：`MenuBarTests.swift`、`SettingsSearchTests.swift`。
- **输入栏与渲染所有者**：输入栏 placeholder 与 editor 同一时刻仅有一个原生绘制所有者，保留幂等 `drawingRect`、IME、marked text 与 undo；52 pt 输入栏按外层布局 bounds 校验共同中心与上下余白。
  - 守护：`FeedbackFourRegressionTests.swift`、`ComposerRenderingRegressionTests.swift`。
- **任务面板阴影策略**：主任务面板与分组任务面板在初建、展开态、悬浮球、悬停横条及全部转换生命周期均关闭额外 AppKit 整窗阴影（`hasShadow = false`），取消或降低动态效果也不恢复，依赖原生 glass 光缘；快速添加、命令面板与设置沿用各自系统阴影；任务视图窗口由 `ViewsWindowShadow` 统一管理无标题圆角系统阴影。禁止独立阴影子窗口及玻璃外自绘实心阴影层。
  - 守护：`PanelShadowTests.swift`、`PanelMotionLifecycleTests.swift`。
- **悬浮横条同轴单行画廊（1C）、同心微凹表盘与清透提醒**：48 pt 圆保持原位，展开横条采用同轴单行画廊排版（左对齐标题 + 右侧等宽 `分组 · MM.dd` 或提醒 `分组 · HH:mm` 刻度，上限 440 pt 或屏幕可用宽度一半），圆在左或右时均保持同一条水平 CoreText 墨迹中轴线（`midY = 24 pt`），横条内不堆叠前置小圆点、彩色状态词或内嵌胶囊按钮。展开态在 48 pt 球位中心浮现 `36 × 36 pt`（`R_内 = 22 - 4 = 18 pt`）同心微凹光学表盘承载墨色数字（静止球态淡出表盘保持纯净单球）；当前聚焦任务或待处理提醒仅以表盘极细竹绿镜圈克制标识，球内数字恒为安静 `ink` 墨色（绝不染红）。任务到点时默认同步发送 macOS 原生系统时效通知（`notifications_always_system = true`），悬浮球可见时自动从 `.idle` 进入 `.peeking`，表盘内数字 140 ms easeOut 淡出、15 pt 线性 `bell` 图标淡入，默认停留 7 秒（悬停暂停），超时后转入 `.pending` 收回横条且玻璃底色保持清透不染暗绿；点击横条定位任务并消除提醒，右键横条可调用原生菜单执行完成、推迟或忽略。
  - 守护：`BubbleLayoutTests.swift`、`BubbleReminderTests.swift`、`BubbleContentTests.swift`、`FocusAndGuardTests.swift`。
- **视觉禁项与同心圆角铁律**：非必须优先使用 macOS 原生组件（如 `NSMenu`、`NSPopover`）。Liquid Glass 一级分段切换器与紧凑悬浮控制条优先使用同心药丸形（`R = H / 2`）；所有嵌套圆角容器必须满足 `R_内 = R_外 - P` 且相邻边 `P` 严格等距，选中态与未选中态在浅/深色下必须有清晰明暗与投影对比。禁止悬浮球进度环／弧、按钮或标签下划线指示、选中项左侧竖线、编辑时放大字号加下划线、气泡／胶囊／耳翼的弹簧过冲回弹及任何 macOS 窗口平铺行为。
  - 守护：`AstraAuditRegressionTests.swift` 及上述相关测试。

### 展开与折叠的几何连续性

- 窗口动画由 `PanelMotion` 持有的 `PanelFrameAnimation` 驱动：同一进度插值四条边后重建矩形，避免位置与尺寸分别量化导致顶边或右边逆向；可见窗口跟随显示刷新，保留展开 0.34 秒、折叠 0.28 秒及 `easeInEaseOut`，降低动态效果时同步完成；停止、关闭与释放时取消驱动，禁止晚到回调继续写窗口。
- compact 的 2 pt 材质内缩与窗口几何共同过渡，通过 `PanelSurfaceTransition` 按实际 frame 推导 `surfaceInsets` 并经同窗移动／缩放通知发布，不使用独立内缩计时器；降低透明度或提高对比度时保持零内缩实底。
- 守护：`PanelFrameQuantizationTests.swift`、`PanelMotionLifecycleTests.swift`、`BubbleClickTransitionTests.swift`。

## 常见回退陷阱

- 不要把输入栏或顶部的菜单改回带箭头的 Menu，不要恢复顶部组名和搜索按钮。
- 不要恢复父任务折叠或让 `1/3` 成为按钮，不要给悬浮球加进度环。
- 不要把隐式 `inbox` 展示成分组，不要在删除分组时删除任务。
- 不要绕过 `DotistDesign` 字体封装裸调系统字体，不要零散手写像素偏移补居中，不要引入 SwiftUI 依赖。
- 不要修改 `locales.json` 键而不同步源码中文，不要恢复底部悬停提示行。
- 拖动必须遵循一行浮起块与单一占位契约。
