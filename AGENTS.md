# AGENTS.md

Dotist 为原生 macOS AppKit + Core Animation 应用（零 SwiftUI 依赖）。现行架构与 UI 决策详见 [docs/native-macos.md](docs/native-macos.md)、[docs/native-consolidation.md](docs/native-consolidation.md) 与 [docs/ui-decisions.md](docs/ui-decisions.md)（历史迁移与阶段验收记录已归档至 `docs/archive/`）。

## 1. 设计品味与材质方向

- **原生组件优先原则（2026-12-13 更新）**：非必须优先使用 macOS 原生组件（如 `NSMenu`、`NSPopover`、系统原生控件与材质），仅在原生外观明显不达标或无法实现目标交互时才自定义绘制。
- **材质方向（2026-11-05 更新）**：正常表面为「玻璃主体 + 染色层 + 边缘反射 + 独立前景文字」，**禁止再用“纸色 / 纸底 / 便签纸”语义推导表面材质**；染色层承担分组色、明暗与密度，不透明表面仅作降低透明度或提高对比度时的回退态。
- **形状、同心圆角与对比度铁律（2026-12-13 更新）**：
  - Liquid Glass 一级分段切换器与紧凑悬浮控制条**优先采用药丸形（Pill，`R = H / 2`）**；普通容器遵循设计系统连续圆角（`6 / 8 / 12 / 20px`），正圆用于勾选圆圈、图标按钮与悬浮球。
  - **同心圆角硬公式**：所有嵌套圆角容器必须满足 `R_内 = R_外 - P`，且相邻边内边距 `P` 严格等距（`P_左 = P_右 = P_上 = P_下`），禁止凭感觉手填偏心圆角或不等距留白。
  - **状态对比度**：选中态与未选中态在浅/深色下都必须有清晰可辨的明暗、投影与字重层级（严禁白底叠近白等无层次做法）；分组颜色用小圆点或材质染色标识，不用彩色文字。
- **透明度与阴影**：保持工程安全透明，不得遮挡阅读与工作；通过染色、柔光晕、稳固表面与闲置淡出保证可读性。菜单与独立浮窗使用系统原生柔和阴影，禁用深色硬边框（改用原生玻璃高光边缘）。
- **色彩、入口与禁忌（Hard No）**：
  - 不使用黄/奶油色，遵循 Design System v3.1（中性冷白、炭灰、竹绿/原生系统强调色）；一级玻璃分段切换采用平滑滑动的同心药丸液态玻璃滑块（高对比滑块 + 柔投影，禁用 2px 下划线），二级轻量切换仅用字重与文字对比度区分（pin 开启态保留填充/直立以明确区分开关状态）。
  - 设置置于独立窗口（菜单栏、快捷键、`Cmd+,`），不在主窗口内放置设置按钮。
  - 明确禁止：左侧竖向选中条、编辑中任务下划线、填充选中底板、气泡/胶囊/耳翼的弹簧过冲回弹（spring / overshoot bounce），以及任何 macOS 窗口平铺行为（窗口须禁用 tiling）。
  - 无法在无辅助功能/屏幕录制权限时自行截取原生窗口截图，未实测的视觉结果须明确标示“未验证”。

## 2. 全交互动效要求

- 任何显隐、hover 展开（日期筛选条、工具栏图标、行操作、popover）与状态切换都必须有动画，禁止生硬跳变。
- 使用 `withAnimation` / `.animation`（约 `0.14–0.16s easeOut`）与视图插入过渡 `transition`，且必须遵守 `accessibilityReduceMotion`（开启减少动态效果时将动画设为 `nil`）。

## 3. 产物、备份与环境卫生约束

- **白名单落地路径**：所有构建产物、快照、隔离数据、备份与缓存一律写入项目内的 `.cache/` 子目录；除用户明确授权替换正式版 `/Applications/Dotist.app` 外，**严禁**向 `~/Applications/`、`~/Desktop/`、`~/Downloads/`、`~/DevProjects/` 同级、`~/Library/Caches/Dotist*` 或 `/tmp/` 写入候选 `.app`、备份、源码拷贝或临时脚本。
- **唯一官方入口**：构建、测试、打包、本机安装与直发必须使用 `native/scripts/` 下的标准脚本（`test.sh`、`build.sh`、`install.sh`、`package.py`、`release.sh`、`hygiene.sh`），禁止临场手搓备份/安装命令，禁止运行无 `--scratch-path` 的 `swift build` / `swift test` 生成冗余 `native/.build/`。
- **版本号两位数进位规则（2026-12-17 确认）**：版本号 `X.Y.Z` 每一段最大值均为 **99**（禁止出现三位数），满 99 自动向高位进 1 并归零（如 `0.4.99` → `0.5.0`、`0.99.99` → `1.0.0`）；所有本地安装、打包、直发与 CI 统一通过 `native/scripts/package.py` 的 `next-version` / `validate-version` 计算与硬校验。
- **滚动保留上限**：安装前备份由 `install.sh` 写入 `.cache/install-backups/<YYYYMMDDTHHMMSS>` 并仅保留最近 **3** 份；QA/候选/UI/Updater 临时目录由脚本自动裁剪至最近 **2** 份。
- **改完即构建独立 QA 测试包并灌入样例数据（2026-12-17 确认）**：本项目每次代码修改完成后，必须通过 `bash native/scripts/build.sh --qa` 构建独立的隔离测试应用（`.cache/native-migration/qa-build-*/Dotist-Native-QA.app`，**禁止直接替换正式版 `/Applications/Dotist.app`**，仅在用户明确要求安装/发布时才使用 `install.sh` / `release.sh`），并在其隔离 `data/` 目录中预置典型样例任务（涵盖无分组/分组、单任务分组、父子任务、今日/逾期任务等），再用 `open -n --env DOTIST_DATA_DIR=<qa-dir>/data <qa-dir>/Dotist-Native-QA.app` 拉起供用户直接实测；若同时存在两个或以上并行改动（如多分支/多 worktree/多任务），须先合并到一个工作树再统一构建一个带样例数据的 QA 测试包供用户一次测试。
- **任务收尾门禁（Leave Clean）**：每次交付结束前，必须运行 `bash native/scripts/hygiene.sh --check` 通过，并确保 `git status` 无未跟踪临时文件；除留给用户正在实测的独立 QA 应用外，停掉多余的临时 QA/候选进程。

## 4. 代码与文档退役规范

- **同步退场（One-In, One-Out）**：替换旧架构、旧材质或旧配置时，必须在同一次变更中删除退役代码、死测试、未引用本地化 key、失效 `.gitignore` 规则与空目录；过时设计或阶段性迁移文档及时迁入 `docs/archive/`。
- **老用户兼容显式标记**：为现网数据或设置升级保留的兼容逻辑须标注 `// LEGACY-MIGRATION:` 说明保留目的与边界，不与死代码混淆。
- **调试代码隔离**：实验性调试面板与压测探针禁止无条件编入 Release 包（须使用 `#if DEBUG` 或专用编译宏隔离），验证定型后应及时清理。
- **测试零宿主机污染**：测试使用 `UserDefaults` 时必须调用 `makeTestDefaults(prefix:)`，调试截图/测量导出须通过 `TestArtifacts.optionalDirectory(...)` 受控启用，禁止默认向 `~/Library/Preferences/` 或 `/tmp/` 写文件。
