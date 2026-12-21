## English <!-- lang:en -->

- **Inline task actions while typing & reliable menu bar toggle**: Right-side actions (Focus, Add Subtask, Schedule, and Delete/Cancel) now stay visible and clickable during both inline task editing and inline new-task drafts, and the bottom composer adds a quick Focus toggle; fixed native `NSSwitch` sizing and rebuild interruption in General settings so toggling “Show in the menu bar” works reliably, and added `⌘,` and blank-area context menu entry points for Settings/Quit.
- **Pantone editorial Liquid Glass & fluid toolbar reveal**: Curated an 8-color Pantone mineral-glass Display P3 palette (Living Coral, Peach Fuzz, Cream Gold, Celadon, Aqua Glass, Cerulean, Very Peri, Rose Quartz) with continuous HDR/SDR calibration, harmonized accent inks, theme-linked hover lenses, and a fluid staggered GPU toolbar reveal animation.
- **Cleaner task rows, date-only due labels & deduplicated crosshair Focus**: Simplified overdue and recurring date metadata, replaced weekday names with direct calendar dates, unified all Focus triggers onto a single crosshair icon (removing “Focusing” text pills), deduplicated the active focused task from the list below, and stabilized Views window dragging and layout.
- **Animated task completion hide & concentric Undo toast**: Completing any task or subtask now pauses briefly (0.5 s) before smoothly folding away—synchronizing empty group header color fades—and immediately presents a concentric Liquid Glass Undo pill (2 s, pause on hover) to unfold and restore tasks cleanly.
- **Full-bleed Liquid Glass focus band & hover Focus trigger**: Focus any task via the hover crosshair button, `F` shortcut, or context menu to pin a translucent edge-to-edge focus bookmark band at the top of the panel—synced in real time with the floating bubble (with quick-complete) and menu bar text modes.
- **Task reminders, recurrence & 3-state reminder bubble**: Added due-time reminders, recurring schedules (daily, weekdays, weekly, monthly, yearly, and custom—including subtasks), daily digest notifications, a dedicated Notifications settings page, and a 3-state reminder bubble.
- **Pure Today view, Today’s Top 3 & overdue quick defer**: Added up to 3 daily priorities with automatic midnight rollover, subtle yesterday-priority cues with one-click Move All to Today in Overdue, and a cleaner Today view with a centered completed toggle.

## 简体中文 <!-- lang:zh-CN -->

- **输入任务期间常驻右侧操作与修复菜单栏开关**：行内编辑已有任务与行内新建草稿期间，右侧「聚焦 / 添加子任务 / 设置时间 / 删除或取消」按钮保持可见可点且输入框自动避让，底部输入栏同步支持快捷聚焦；修复 macOS 原生开关裁切与切换重建打断问题，确保「通用 → 显示在菜单栏」开关稳定生效，并补齐无 Dock/菜单栏时的 `⌘,` 与空白处右键「设置…」入口。
- **潘通（Pantone）高级琉璃色系与流畅工具栏交错动效**：引入 8 组经典潘通建筑/编辑琉璃广色域配色（珊瑚琉璃、柔桃蜜杏、香槟晨光、青瓷玉露、冰川天青、静谧天蓝、长春花紫、粉晶蔷薇）及 HDR/SDR 双屏自适应曲线，前景色、悬停光圈、筛选条与输入框全面联动主题色，并升级工具栏为流畅的 GPU 交错展开动效。
- **更精简的任务行、纯日期到期显示与准星去重专注**：精简逾期与重复任务的右侧元信息，到期日统一直接显示日期（不再显示周几）；所有专注入口统一为简洁准星图标并去掉多余「专注中」文字，已置顶专注的任务自动从下方列表去重；同时修复任务视图窗口拖拽跳动与布局抖动。
- **任务完成平滑折叠隐藏与同心撤销提示**：点击完成任意任务或子任务后停留 0.5 秒即平滑折叠隐藏（空分组标题同步渐变柔化），并立即在底部弹出同心药丸液态玻璃「撤销」提示（持续 2 秒、悬停暂停），一键顺滑恢复。
- **通栏液态玻璃专注带与悬停聚焦入口**：悬停任意任务点击准星图标、按 `F` 键或右键即可将其置顶为贴边通栏的淡绿液态玻璃专注带，并与桌面悬浮球（支持一键完成）和菜单栏文字模式实时联动。
- **任务提醒、重复周期与三态悬浮球提醒**：新增定时提醒、灵活重复周期（每天、工作日、每周、每月、每年及自定义，支持子任务重复）、每日待办摘要、独立「通知」设置模块以及三态悬浮球到点提醒。
- **纯净「今天」视图、今日重点与逾期一键顺延**：支持每日最多 3 条「今日重点」及跨日自动重置，昨日未完重点在「已逾期」中以轻标提示并支持单条或一键顺延今天；「今天」视图底部精简为居中的「显示今日已完成」轻开关。

## Français <!-- lang:fr -->

- **Actions de ligne pendant la saisie et bascule fiable de la barre des menus** : Les actions à droite (Focus, Ajouter une sous-tâche, Échéance et Supprimer/Annuler) restent visibles et cliquables pendant l’édition en ligne et les brouillons, avec un bouton Focus dans la barre de saisie ; correction de la taille et du rafraîchissement des interrupteurs natifs dans Général pour désactiver la barre des menus de façon fiable, plus accès aux Réglages via `⌘,` et le menu contextuel.
- **Palette Liquid Glass Pantone et apparition fluide de la barre d’outils** : Nouvelle palette éditoriale Display P3 de 8 teintes Pantone (Living Coral, Peach Fuzz, Cream Gold, Celadon, Aqua Glass, Cerulean, Very Peri, Rose Quartz) calibrée HDR/SDR, contrôles liés au thème et apparition GPU fluide et échelonnée de la barre d’outils.
- **Lignes épurées, dates directes et focus unifié par réticule** : Métadonnées de retard et de récurrence allégées, dates calendaires directes sans jours de la semaine, icône réticule unique pour le focus sans texte redondant, déduplication de la tâche focalisée dans la liste et fenêtre Vues stabilisée.
- **Masquage replié fluide et toast Annuler concentrique** : Terminer une tâche ou une sous-tâche la maintient brièvement (0,5 s) avant de la replier en douceur—avec fondu synchronisé de l’intitulé de groupe vide—et affiche immédiatement une pilule Annuler Liquid Glass concentrique (2 s, pause au survol) pour la restaurer.
- **Bandeau de focus Liquid Glass et accès rapide** : Mettez n’importe quelle tâche au premier plan via l’icône réticule, la touche `F` ou le menu contextuel pour afficher un bandeau translucide bord à bord synchronisé avec la bulle flottante et la barre des menus.
- **Rappels, récurrence et bulle d’alerte à 3 états** : Ajout des rappels horaires, des tâches récurrentes (quotidiennes, jours ouvrés, hebdomadaires, mensuelles, annuelles et personnalisées, y compris pour les sous-tâches), du résumé quotidien, d’une section Notifications dédiée et de la bulle de rappel à 3 états.
- **Vue Aujourd’hui épurée, Priorités du jour et report rapide** : Jusqu’à 3 priorités quotidiennes réinitialisées automatiquement à minuit, repère discret des priorités de la veille avec report en un clic dans En retard, et bascule centrée pour afficher les tâches terminées aujourd’hui.
