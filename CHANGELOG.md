# 更新日志 / Changelog

所有重要变更都会记录在此文件。版本号遵循 `vX.Y.Z`。

## v1.7.5 — 2027-01-02
<!-- release-platforms: both -->

**[双端] 修复富媒体视频／音频在 Adobe Acrobat 与 WPS PDF 中弹窗报错的 ISO 32000-1 兼容性问题。** 移除 `/Subtype /Screen` 批注上非法混写的 `/RichMediaContent` 与 `/RichMediaSettings`（读取端仍完整兼容第三方 `/RichMedia` 与旧版文档）；补齐 `/Type /MediaClip`、`/P << /Type /MediaPermissions /TF (TEMPALWAYS) >>`（防止默认 `TEMPNEVER` 阻止阅读器提取临时文件播放）与 `/Alt`；补齐 `/Type /Rendition`、`/Type /MediaPlayParams` 与 `/Type /MediaScreenParams` 并将播放与窗口参数统一放入 `/BE`（Best Effort），修复 macOS 此前写入 `/B true`（应为 RGB 三元数组）、`/W 1`（改为 `/W 3` 批注矩形内播放）与 `/O 0`（改为 `/O 1` 不透明）以及 Windows 缺失 `/SP` 的问题；`Filespec /F` 保证纯 ASCII 文件名（中文等非 ASCII 文件名保留在 `/UF` 与 `/Names /EmbeddedFiles`），停止／暂停动作（`OP=1/2`）按 Table 245 不再携带冗余 `/R`。注：Chrome、Edge、macOS 预览等内置 PDF 引擎原生不支持播放内嵌视频批注，仅显示静态封面；跨全平台浏览器播放需使用封面／按钮 + `OpenURL` 网页链接。Windows 自 `v1.7.3` 直接跟进至 `v1.7.5`（跳过仅 macOS 的 `v1.7.4`）。

**[Dual-Platform] Fix ISO 32000-1 compatibility bugs causing embedded rich media video/audio to pop up errors in Adobe Acrobat and WPS PDF.** Stop mixing `/RichMediaContent` and `/RichMediaSettings` (which belong only to `/Subtype /RichMedia`) onto `/Subtype /Screen` annotations while preserving full read compatibility for third-party `/RichMedia` and legacy documents. Add `/Type /MediaClip`, `/P << /Type /MediaPermissions /TF (TEMPALWAYS) >>` (preventing the default `TEMPNEVER` restriction from blocking temp-file extraction during playback), and `/Alt`. Add `/Type /Rendition`, `/Type /MediaPlayParams`, and `/Type /MediaScreenParams` with parameters moved under `/BE` (Best Effort), fixing macOS writing `/B true` (must be a 3-number RGB array), `/W 1` (changed to `/W 3` for annotation rect), and `/O 0` (changed to `/O 1` opaque), as well as Windows missing `/SP`. Keep `Filespec /F` strictly ASCII-safe (preserving Unicode filenames in `/UF` and `/Names /EmbeddedFiles`), and omit redundant `/R` on stop/pause rendition actions (`OP=1/2`) per Table 245. Note: Chrome, Edge, and macOS Preview built-in PDF viewers do not natively play embedded video annotations and only render the static cover appearance; use a cover/button with an `OpenURL` link for universal browser playback. Windows advances directly from `v1.7.3` to `v1.7.5` (skipping macOS-only `v1.7.4`).

## v1.7.4 — 2027-01-02
<!-- release-platforms: macos -->

**[仅 macOS] 收紧顶部为两行、彻底隔离正文与顶栏，保留苹果原生玻璃边缘高光，并上线按平台独立更新通道。** 删除标签下方重复的文件信息栏，改为标签悬停查看完整文件名、页数、文件大小、当前页尺寸及未保存状态；将搜索匹配计数与上下导航、抓手／缩放／显示模式及「阅读／组织」移至标签行右侧并适配窄窗紧凑布局。移除阅读态穿顶覆盖与 `NSScrollView.contentInsets` 伪留白，`.fullSizeContentView` 仅服务于 `.behindWindow` 背景延伸，新增 `PDFViewportContainerView` 共同裁剪 `PDFView` 与富媒体叠层，滚动与回弹时正文和黄色高亮始终停留在标签行下方；普通对比度下移除压暗原生 `.glassEffect` 亮边的平面描边，并拆分滚动标签区与右侧控件的 `GlassEffectContainer` 防止窄窗重叠。同步上线按平台筛选的更新器（跳过草稿／预发布及缺包版本，回退镜像 `latest-macos.json`）。Windows 本次未发布，最新可用 Windows 安装包仍为 `v1.7.3`。

**[macOS only] Compact the top chrome to two rows, strictly isolate document content below the top bar, preserve native Liquid Glass specular edges, and enable per-platform update channels.** Remove the duplicate file-info bar below tabs and show full filename, page count, file size, page dimensions, and unsaved status in the tab tooltip. Move search hit count/navigation, hand/zoom/display controls, and Reader/Organizer mode switching onto the tab row with compact narrow-window menus. Remove top-overlay PDF penetration and fake `NSScrollView.contentInsets` padding; `.fullSizeContentView` now extends only the `.behindWindow` background while `PDFViewportContainerView` clips both `PDFView` and the rich-media overlay strictly below the tab row. Remove flat borders obscuring native `.glassEffect` specular edges in standard contrast, isolate scrollable tabs in their own `GlassEffectContainer` to prevent narrow-window overlap, and ship platform-filtered updates via `/releases?per_page=30` and mirror `latest-macos.json`. Windows is not released in this version; the latest available Windows installer remains `v1.7.3`.

## v1.7.3 — 2027-01-02

**[仅 macOS] 修复旧系统原生事件回归的测试宿主，恢复双平台自动发布。** 色井真实点击改为命中控件 alignment rect 内的外框，避免 macOS 15 上点到 SwiftUI 宿主；保留连续三次 ⌘W 关闭重开、与允许 Alpha 的色井交替及实际拆卸验证。工具栏测试窗口与真实主窗口统一使用 `.unified`，避免旧系统在 `.automatic` + 隐藏标题时把显示模式强制限制为仅图标；保留取消／Esc 恢复、完成保存、间距和多窗口同步断言，并新增显隐标题下三种显示模式的回归。不跳过旧系统、不放宽断言。

**[macOS only] Fix native-event test hosts on older systems and restore dual-platform automated releases.** Real color-well clicks now target the border inside its alignment rect instead of hitting the SwiftUI host on macOS 15. Retain three consecutive Cmd+W/reopen cycles, alternating alpha-enabled wells, and actual teardown coverage. Match toolbar test windows to the real main window's `.unified` style, avoiding the older system's icon-only restriction with `.automatic` and a hidden title. Retain Cancel/Esc rollback, Done persistence, spacing and multi-window synchronization assertions, and add regression coverage for all three display modes with visible and hidden titles. Do not skip older systems or relax assertions.

本版包含此前 v1.7.2 的工具栏定制、液体玻璃前景清晰度、连续强度与无 Alpha 选色改进（详见下节）；`v1.7.2` Tag 保持原样，该版本未生成正式安装包。统一版本号为 `1.7.3`（Build 30），同一个 Release 发布 macOS Universal 与 Windows x64 安装包；Windows 源码及功能不变，Windows 用户可跳过本版。

This release includes the toolbar customization, sharper Liquid Glass foreground, continuous strength and alpha-free color-picker improvements recorded under v1.7.2 below. The existing `v1.7.2` tag is unchanged; that version did not produce a published installer. Set the unified version to `1.7.3` (Build 30), with macOS Universal and Windows x64 installers in one release. Windows source and functionality are unchanged; Windows users may skip this patch.

## v1.7.2 — 2027-01-02

### 中文（`[仅 macOS]` · 工具栏定制稳定性、液体玻璃与集成测试隔离）

- 修复原生工具栏定制面板「取消」按钮依赖固定短延时及单一视图层级的问题：按面板实际就绪状态重试注入，兼容普通底部容器；取消／Esc 恢复打开前布局与显示模式，原生「完成」仍按系统行为保存。
- 收拢定制会话生命周期，隔离不同窗口的 Esc、延迟同步和关闭回调，避免快速完成、取消后重开或关窗时重复收尾及临时布局落盘；仅更改图标／文字显示模式也会同步至其他已打开窗口，取消不落盘；保持 macOS 14 兼容与原生弹性间距行为。
- 液体玻璃强度采用 **0%–100% 连续映射**：0% 仍保留可读性保护底色而非全透明，100% 为实际不透明实底；固定使用原生 `Glass.regular`，不再中途硬切 `clear` / `regular`。窗口、侧栏、标签与胶囊统一曲线，不因 85% / 99% 阈值切换布局。
- 沿用「设置 → 外观」入口，玻璃颜色默认「跟随系统」浅深中性色，也可选「自定义」并使用无 alpha 通道的颜色选择器；Hex 解析、混色与选色往返统一使用 sRGB，避免偏色和重复保存漂移。自定义色适量混合系统中性底色以保护对比度，「恢复默认」同时重置颜色与强度。仅影响界面外观，不改变 PDF 内容、页面滤镜、导出与打印；开启「减少透明度」时回退为不透明系统外观，开启「提高对比度」时增强底色与边界，窗口测试显式覆盖玻璃启用与辅助功能回退。
- 修复顶部标签、文件标题、缩放与视图切换控件被玻璃材质覆盖而发虚的问题：原生玻璃直接承载真实前景，保护底色位于文字下方，不再把独立空玻璃背景交给融合容器提升层级；强度调节不淡化文字与图标。
- 修复玻璃颜色面板关闭后再次打开会显示透明度滑块的问题：原生色井在激活和鼠标跟踪完成后，仅为仍活动的自身关闭 Alpha，不影响文档颜色控件的透明度支持；增加真实点击、连续三次 ⌘W 关闭重开、交替选色、SwiftUI 拆卸和 sRGB 往返回归。
- 工具栏定制前确保布局就绪，定制期间装饰层不拦截拖放；原生面板没有公开拉宽接口，保留系统管理的尺寸，不强制拉宽。
- 真实本地 GGUF 集成测试使用独立设置、模型注册表及临时日志目录；富媒体对象流／xref stream 往返测试改用自包含合法夹具，同时覆盖无压缩与 Flate 压缩输入，不再因未安装 qpdf 而跳过核心验证；真实扫描发票测试默认不保留私有输出，显式导出时拒绝覆盖旧结果。
- 统一版本号为 `1.7.2`（Build 29），通过同一版本 Tag 触发 macOS Universal 与 Windows x64 双平台打包发布；本轮仅 macOS 改进，Windows 源码及功能不变，Windows 用户可跳过本版。

### English (`[macOS only]` · Toolbar Customization Stability, Liquid Glass & Isolated Integration Tests)

- Fix Cancel-button injection in the native toolbar customization palette: retry when the palette is actually ready instead of relying on two short delays or a single footer hierarchy. Cancel/Esc restores the original layout and display mode; native Done retains its system action and save behavior.
- Unify customization-session cleanup and scope Escape, delayed synchronization and close callbacks to their owning window, avoiding duplicate completion and temporary-layout persistence during fast completion, cancellation/reopening or window closure. Synchronize icon/text display-mode-only changes to other open windows on Done, without persisting cancelled drafts. Preserve macOS 14 support and native flexible spaces.
- Map glass strength **continuously from 0% to 100%**: 0% retains a readability-protecting base rather than becoming fully transparent, while 100% is actually opaque. Keep native `Glass.regular` throughout instead of abruptly switching between `clear` and `regular`. Windows, sidebars, tabs and capsules share one curve, with no layout transitions at 85% or 99%.
- Reuse Settings → Appearance: glass color defaults to system light/dark neutrals, with Follow System / Custom selection and a color picker without an alpha channel. Use sRGB consistently for Hex parsing, mixing and picker round trips to prevent color shifts and repeated-save drift. Blend custom colors moderately with a system-neutral base to protect contrast; Restore Defaults resets both color and strength. These settings affect interface appearance only, not PDF content, page filters, exports or printing. Reduce Transparency falls back to an opaque system appearance; Increase Contrast strengthens backgrounds and boundaries, with explicit window-test coverage for active glass and accessibility fallbacks.
- Fix glass covering and blurring document tabs, titles, zoom and view-switching controls: let native glass host the actual foreground with a protective fill below it, rather than promoting an independent empty glass background inside the merging container. Strength adjustments no longer fade text or icons.
- Fix the alpha slider reappearing when the glass color panel is closed and reopened: after native activation and mouse tracking, disable alpha only while the glass well remains active, without affecting document color controls. Add real-click, three consecutive Cmd+W/reopen, alternating-color-control, SwiftUI teardown and sRGB round-trip regressions.
- Ensure layout is ready before toolbar customization and prevent decorative layers from intercepting drag-and-drop during customization. The native palette has no public width-expansion API; retain its system-managed size rather than forcing it wider.
- Isolate real-GGUF integration settings, model registration and temporary logs. Use self-contained valid ObjStm/xref-stream fixtures for both uncompressed and Flate-compressed inputs so core rich-media round-trip coverage runs without qpdf. Real-invoice tests discard private outputs by default and refuse to overwrite existing explicitly exported results.
- Set the unified version to `1.7.2` (Build 29), with one version tag triggering macOS Universal and Windows x64 packaging and release. This patch improves macOS only; Windows source and functionality are unchanged, and Windows users can skip this patch.

## v1.7.1 — 2027-01-01

### 中文（`[双端]` · 扫描件文字编辑与合并保存流程修复）

修复扫描文字在选中或进入活动编辑态时被重新排版的问题：未修改的文字、仅删除后保留的字符维持原扫描像素及位置；重复字符按实际选区/删除范围（range）处理，避免删错同字；保存重开后可继续编辑，并同步刷新 GerbeePDF 自有透明搜索层。插入/替换文字使用系统可用字体匹配，不承诺还原扫描稿中无法取得的原字体。合并默认先在系统临时目录生成工作副本，并以未保存新标签打开，确认结果后按 `⌘S` / `Ctrl+S` 选择位置保存；取消或关闭并放弃不会在原文件夹写入正式结果。显式「合并并保存」须先选择并确认目标；Finder 快速合并同样默认未保存。真正的 N 合 1 拼版与插页继续复用现有入口及编辑会话，不新增重复入口。统一版本号升至 `1.7.1`（Build 28），Windows 继续读取根目录 `VERSION`。

[仅 Windows] 修复扫描页首次识别期间缩放或切页返回导致重复 OCR/样式匹配，以及字体模板并发请求可能永久等待的问题；同页复用进行中的提取任务，并缓存固定字体测量。保留中英双语择优、原有分辨率与字体候选，不通过降低识别质量提速。

### English (`[Dual-Platform]` · Scanned Text Editing & Merge/Save Workflow Fixes)

Fix scanned text reflow when selected or actively edited: unchanged text and characters retained after deletion keep their original scanned pixels and positions. Delete repeated characters using the actual selection/deletion range rather than matching text alone. Preserve editability after saving and reopening, and refresh GerbeePDF's own invisible search layer. Inserted or replacement text uses available system-font matching; this does not promise exact recovery of an unavailable original scan font. By default, merge into a working copy in the system temporary directory and open it in a new unsaved tab; press `⌘S` / `Ctrl+S` to choose a destination and save. Cancelling or closing and discarding does not write a final result into the source folder. Explicit Merge and Save requires choosing and confirming a destination first; Finder quick merge also defaults to an unsaved result. Actual N-up imposition and page insertion reuse their existing entry points and editing sessions without duplicate tools. Align the unified version to `1.7.1` (Build 28); Windows continues to read the root `VERSION` file.

[Windows only] Fix duplicate OCR/style matching when zooming or returning to a page during its initial extraction, and a font-template concurrency race that could leave requests waiting indefinitely. Reuse in-flight page extractions and cache fixed font measurements, while retaining dual-language selection, existing resolution and font candidates without trading recognition quality for speed.

## v1.7.0 — 2026-12-31

### 中文（`[双端 + macOS 专属]` · 扫描件文字编辑与近原字体还原、macOS 液体玻璃外观、macOS 自定义工具栏）

> **平台说明**：Issue #36「扫描件文字编辑」为 **macOS + Windows 双端齐平**；Issue #35「液体玻璃外观」与 Issue #37「自定义工具栏」为 **macOS 专属**（按 issue 约定 Windows 外观与工具栏保持现状，Windows 用户本次升级可获得扫描件文字编辑能力）。
> 关联 Issue：#35、#36、#37。

- **扫描件文字编辑与近原字体还原（#36 · 双端）**：
  - 在「编辑文字」中自动识别扫描页（无文本层或原生文本极少且含大面积图像）与混合页（完整支持加密扫描件密码传递），按需运行本地离线 OCR（macOS 使用 Vision、Windows 使用 `Windows.Media.Ocr`，双端均采用英文 + 中文语言包双通道识别合并择优），全程本地处理不上传；混合页自动与原生文本层按框重叠去重，原生文本型 PDF 不触发 OCR。
  - **仅删字不改其余原字（仿 Adobe Acrobat）**：当只删除一行中的部分字符（前缀、后缀或中间词段）且未改字体、字号、颜色或位置时，未删除部分的原始扫描图像 100% 保持原稿不变，仅对被删字符范围做局部背景修复擦除，并写入不可见可搜索文本层确保搜索/复制结果准确；画布预览同步所见即所得；真正改字、新增或调整样式时自动走整行修复 + 近原相似字体矢量重绘。
  - **字形连通域去倾斜与近原还原**：自动剔除微倾表格横线、竖线与贴边邻行碎片，线性回归行倾斜角（±3.5°）并去倾斜估算精确基线、字号、字重与墨色（20%–55% 分位暗像素均值），写回时按原行倾斜角贴合旋转；严格校验贯通表格竖线与微倾横线保护，消除字母竖笔画误判残影与长行字号塌缩。
  - **属性栏支持手动输入字号数值（双端）**：文字编辑属性栏字号支持直接键盘输入自定义数值（`6`–`144` pt，支持整数或一位小数，回车/失焦即时生效并合法夹紧，支持撤销），旁侧保留 `-`/`+` 与常用字号下拉预设。
  - 编辑体验与撤销重做：双端画布实时呈现背景修复后的局部擦除与删除预览（页面位图缓存流畅无残影）；新增草稿级撤销/重做与「重置本页」，应用后进入文档级历史栈（⌘Z / Ctrl+Z 撤销、⌘S / Ctrl+S 保存）；低置信度或复杂背景及 OCR 失败均给出明确提示。
- **macOS 外观新增「液体玻璃（Liquid Glass）」模式（#35 · 仅 macOS）**：
  - 「设置 → 外观」新增第四档「液体玻璃」（菜单栏「显示 → 外观」与 CLI `gerbeepdf appearance set glass` 同步支持），并提供 **0%~100% 玻璃透明度滑块** 与独立可拖动设置窗口；选择即时生效并持久化。
  - 在 macOS 26+ 且未开启「减少透明度」时，采用纯原生 Apple Liquid Glass 悬浮胶囊（`Glass.clear` / `Glass.regular` / `NSGlassEffectView`），PDF 阅读区延伸至顶栏胶囊下方产生真实光学镜面折射，并自动跟随系统深浅色；低版本系统或开启「减少透明度」时安全回退为标准外观，PDF 内容、打印、导出与缩略图完全不受影响。
- **macOS 原生自定义工具栏（#37 · 仅 macOS）**：
  - 主窗口工具栏升级为真正的原生 `NSToolbar`（自研侧栏折叠开关、原生窄窗口 `»` 溢出收纳、全中文右键菜单、内置可自由移动的 `NSSearchToolbarItem` 原生搜索框，支持多处弹性/固定间距持久化），并精简文档头栏冗余按钮。
  - 从「显示 → 自定义工具栏…」或工具栏右键菜单直接唤起 macOS 原生工具栏定制面板（`runToolbarCustomizationPalette`），底部注入「取消」按钮并拦截 `Esc` 回滚快照；定制期间自动暂停 `.fullSizeContentView` 保证拖拽热区无遮挡；文档相关命令按打开/加密/撤销状态实时启用或禁用。

### English (`[Dual-Platform + macOS-only]` · Editable Scanned Text with Font Matching, macOS Liquid Glass & Custom Toolbar)

> **Platform scope**: Issue #36 (scanned text editing) ships on **both macOS and Windows**; Issue #35 (Liquid Glass appearance) and Issue #37 (customizable toolbar) are **macOS-only** per the issue specs (Windows appearance and toolbar remain unchanged).
> Closes #35, closes #36, closes #37.

- **Editable scanned text with close font matching (#36 · macOS & Windows)**:
  - Edit Text automatically detects scanned and mixed pages (with full password propagation for encrypted scans) and runs local offline OCR on demand (Vision on macOS, dual-language `Windows.Media.Ocr` on Windows). Mixed pages deduplicate OCR boxes against existing PDF text; native text PDFs skip OCR.
  - **Pure deletion keeps untouched original glyphs intact (Adobe Acrobat-style)**: when characters are only deleted from a scanned line without changing font, size, color, or position, untouched glyphs remain 100% original scanned pixels while only the deleted character bounds are locally inpainted and backed by an invisible searchable text layer (with WYSIWYG canvas preview). Modifying/inserting text or changing style falls back to full-line inpainting and close-match vector redraw.
  - **Glyph-component de-skew & precise rule protection**: filters out slightly tilted horizontal rules, vertical bars, and neighbor-line fragments, regresses line skew angle (±3.5°) to de-skew before measuring baseline/cap-height/ink color, and applies rotation on writeback; strict continuous vertical-rule and tilted-rule protection eliminates vertical-stripe artifacts and preserves angled table lines.
  - **Manual numeric font size input (both platforms)**: type any custom font size (`6`–`144` pt, integer or 1 decimal place) directly in the text editor inspector with Enter/blur commit, clamping, and undo support alongside `-`/`+` and preset dropdowns.
  - Adds draft-level Undo/Redo and page Reset in both editors, cached live inpainting/deletion preview, document-level undo after applying edits, and explicit prompts for low-confidence OCR, complex backgrounds, or recognition failure.
- **Liquid Glass appearance on macOS (#35 · macOS only)**:
  - New "Liquid Glass" option under Settings → Appearance and View → Appearance (also `appearance set glass` in CLI) with a **0%–100% opacity slider** and standalone draggable Settings window, persisted across launches.
  - Uses pure native Apple Liquid Glass floating capsules (`Glass.clear` / `Glass.regular` / `NSGlassEffectView`) on macOS 26+ with the PDF viewport extending beneath the top bar for real optical refraction while following system light/dark mode; safely falls back to standard appearance on unsupported OS versions or when Reduce Transparency is enabled, without affecting PDF content, printing, exports, or thumbnails.
- **Native customizable toolbar on macOS (#37 · macOS only)**:
  - Upgraded the top toolbar to a real native `NSToolbar` (collapsible sidebar toggle, native narrow-window `»` overflow, localized Chinese context menu, movable `NSSearchToolbarItem`, persistent multiple flexible/fixed spaces) and streamlined the document header bar.
  - Opens macOS's native toolbar customization palette (`runToolbarCustomizationPalette`) with an injected Cancel button and `Esc` rollback snapshot, automatically pausing `.fullSizeContentView` while customizing so drag hit-testing is unobstructed, with live document-dependent enable/disable states.
  - Unified version bumped to `1.7.0` (Build 27).

## v1.6.0 — 2026-12-31

### 中文（`[双端]` · 启动自动更新提醒弹窗、顶栏绿色更新圆标与悬停更新日志）
- **老版本启动自动检测与弹窗提醒（macOS + Windows 双端齐平）**：
  - 应用启动 2.5 秒后自动静默检查新版本（优先 GitHub Releases，10 秒超时或失败自动切官方国内镜像站），并每 12 小时在后台轻量化巡检；已是最新或离线时完全静默不打扰；
  - 检测到更新正式版且未被跳过时，自动弹出全新卡片式「发现新版本 vX.Y.Z」弹窗，展示品牌图标、版本号、中文发布日期（如 `2026年12月31日`）、来源标记与精简可展开中文更新日志，底部提供 **「跳过此版本 / 稍后 / 下载更新」** 三态按钮。
- **「以后自动下载并安装更新」一键省心开关（双端）**：
  - 弹窗与「设置 → 更新」均提供「启动时自动检查新版本并弹窗提醒」与「以后自动下载并安装更新」开关（持久化保存）；勾选自动下载后，后续检测到新版将自动拉取安装包、强校验 SHA-256（macOS 同步验签名）并覆盖更新重启。
- **顶栏绿色圆形更新提醒图标 + 悬停更新日志浮层（双端）**：
  - 当有可用更新（含点击「稍后」暂缓后）时，窗口顶部左上角常驻**绿色圆形下载图标**（macOS 位于主工具栏左上角导航组，下载时带进度环；Windows 位于标题栏版本胶囊旁）；
  - 鼠标悬停在绿色图标上自动弹出「vX.Y.Z 更新日志」浮层卡片展示中文核心要点，点击图标随时重新打开更新弹窗；选择「跳过此版本」后自动隐藏该版本的绿标与自动弹窗。
- **版本同步**：统一版本号升至 `1.6.0`（Build 26）。

### English (`[Dual-Platform]` · Automatic Update Popup, Green Toolbar Update Badge & Hover Changelog)
- **Automatic update check & popup on launch (macOS & Windows parity)**:
  - Silently checks for updates 2.5s after startup (GitHub Releases with automatic 10s fallback to the official domestic mirror) and every 12 hours while running; stays completely silent when up-to-date or offline;
  - Automatically displays a modern card-style "New Version vX.Y.Z Available" dialog showing app icon, release date, source badge, concise expandable Chinese changelog, and **Skip This Version / Later / Download Update** actions.
- **"Automatically download and install future updates" option (both platforms)**:
  - Added persisted toggles in both the update dialog and Settings → Updates for startup auto-check and automatic download/install (with full SHA-256 and signature verification before replacing and restarting).
- **Top-left green circular update badge + hover changelog popover (both platforms)**:
  - Keeps a green circular download badge visible in the top-left bar whenever an update is available (including after clicking "Later");
  - Hovering the green badge displays a compact changelog popover card, and clicking re-opens the update dialog; choosing "Skip This Version" hides both the badge and future auto-popups for that release.
- **Version alignment**: bumped unified version to `1.6.0` (Build 26).

## v1.5.3 — 2026-12-31

### 中文（`[双端]` · 修复 Word / Excel 拖入转 PDF 中文乱码与豆腐块问题）
- **修复 macOS 拖入 Word / Excel 转 PDF 大量中文变成豆腐块（`□`/`⊠`）或符号错乱的 Bug**：
  - 根因定位：macOS 端 LibreOffice（特别是 26.x 无头 Fontconfig 构建）默认配置缺失 `/System/Library/Fonts` 等系统字体目录与缓存目录，导致只加载其内置纯西文/符号字体（`LinuxLibertineG`/`OpenSymbol`），所有中文全部退化为 `.notdef` 豆腐块、`+` 被错映为 `✦`；同时空白隔离 `lo-profile` 未启用 CJK 配置与中文字体替换表，且部分 `python-docx` / Office 文档声明 `w:eastAsia="en-US"` 或纯西文字体（`Cambria`/`Calibri`/`Times New Roman`）。
  - 修复方案：
    - 调用 LibreOffice 时自动生成并注入 `FONTCONFIG_FILE`（显式扫描 `/System/Library/Fonts`、`/System/Library/Fonts/Supplemental`、`/Library/Fonts`、`~/Library/Fonts` 与 LibreOffice 内置字体，启用持久化缓存 `~/Library/Caches/GerbeePDF/fontconfig`，并映射常见 Windows/Office 中文字体至 `Hiragino Sans GB` / `Heiti SC` / `Songti SC`）；
    - 在隔离 `lo-profile/user/registrymodifications.xcu` 中关闭 Skia（规避 macOS 15/26 `PingFang` `hvgl` 渲染缺陷）、开启 `CJKFont` 与 `DefaultLocale_CJK=zh-CN`，并按 CoreText 本地化族名注入中文字体替换表；同时为桌面端无 `LANG` 环境补齐 `zh_CN.UTF-8`；
    - 对含 CJK 字符的 `.docx`/`.xlsx`/`.pptx` 在临时副本上进行无损 OOXML 字体规范化（保留原 `w:lang` 以防 Writer 东亚字符网格撑大行高溢页，不改动原文件），纯西文文档原样直通；
    - 同步修复双端「PDF 导出保版面 Word（LibreOffice）」未传 `--infilter=writer_pdf_import` 导致 `no export filter`（退出码 1）的缺陷，并补齐 macOS 侧独立 profile 与 `FONTCONFIG_FILE`；
    - 同步补齐 `WordExporter.findLibreOffice()` 对 Homebrew 路径的支持，并让「拖入合并」与「导入转 PDF」弹窗默认启用已检测到的 LibreOffice。
- **修复 Windows 端 Word / Excel / CSV 转 PDF 中文缺字与排版问题**：
  - 修复内置排版引擎 `RenderBlocksToPdf` 在渲染含中文的 CSV 或 Markdown 代码块时误用纯西文等宽字体 `consola.ttf` 导致中文全变豆腐块的 Bug（含非 ASCII 字符自动切至 CJK 字体）；
  - 同步为 Windows 端 `TryConvertWithLibreOffice` 补齐隔离 profile 的 CJK `registrymodifications.xcu`（支持 macOS 字体如 `PingFang SC`/`Hiragino Sans GB`/`Songti SC` 自动映射至 Windows `Microsoft YaHei`/`SimSun`）与 OOXML 临时副本字体/语言规范化；
  - 改进未装 LibreOffice 时的 `.docx` 内置回退解析，保留 `w:tab` 制表符、`w:br` 换行与表格行结构（`w:tbl`）。
- **版本同步**：统一版本号升至 `1.5.3`（Build 25）。

### English (`[Dual-Platform]` · Fixed Garbled/Tofu Chinese Text When Dragging Word & Excel to PDF)
- **Fixed Chinese characters turning into tofu boxes (`□`/`⊠`) and broken symbols on macOS when converting Word / Excel to PDF**:
  - Root cause: headless macOS LibreOffice (notably 26.x Fontconfig builds) shipped without macOS system font directories in its Fontconfig setup, falling back exclusively to bundled Western/symbol fonts (`LinuxLibertineG`/`OpenSymbol`); in addition, blank isolated `lo-profile` directories lacked CJK settings and font substitution rules, and many `python-docx`/Office files declare `w:eastAsia="en-US"` or Western-only fonts (`Cambria`/`Calibri`/`Times New Roman`).
  - Fix:
    - Inject a generated `FONTCONFIG_FILE` referencing `/System/Library/Fonts`, `/System/Library/Fonts/Supplemental`, `/Library/Fonts`, `~/Library/Fonts`, and LibreOffice's bundled fonts with a persistent cache under `~/Library/Caches/GerbeePDF/fontconfig` and CJK alias mappings (`Hiragino Sans GB` / `Heiti SC` / `Songti SC`);
    - Pre-seed `lo-profile/user/registrymodifications.xcu` with `UseSkia=false`, `CJKFont=true`, `DefaultLocale_CJK=zh-CN`, and CoreText-localized CJK font substitution pairs, and ensure `LANG`/`LC_ALL=zh_CN.UTF-8` when launched from GUI;
    - Non-destructively normalize CJK OOXML (`.docx`/`.xlsx`/`.pptx`) font declarations on a temp copy (preserving `w:lang` to avoid Writer East-Asian grid pagination drift) while leaving pure-ASCII documents untouched;
    - Fixed layout-preserving PDF-to-Word export via LibreOffice on both platforms by passing `--infilter=writer_pdf_import` (plus isolated profile and `FONTCONFIG_FILE` on macOS) instead of failing with `no export filter` (exit code 1);
    - Added Homebrew `soffice` lookup paths and enabled LibreOffice by default in drag-to-merge and the Import-to-PDF sheet when installed.
- **Fixed Windows Word / Excel / CSV to PDF CJK font & layout issues**:
  - Fixed `RenderBlocksToPdf` using Latin-only `consola.ttf` for Chinese CSV / Markdown code blocks (now automatically selects the CJK sans font whenever a block contains non-ASCII characters);
  - Added CJK `registrymodifications.xcu` (mapping macOS/Linux CJK fonts to `Microsoft YaHei`/`SimSun`) and temp-copy OOXML normalization to `TryConvertWithLibreOffice`;
  - Improved the built-in `.docx` fallback parser to preserve `w:tab`, `w:br`, and table rows (`w:tbl`).
- **Version alignment**: bumped unified version to `1.5.3` (Build 25).

## v1.5.2 — 2026-12-30

### 中文（`[双端]` · 富媒体播放体验与 Windows 播放器缺陷修复）
- **移除多余播放按钮，仅指针悬停时显示单个播放按钮（双端）**：
  - 不再将静态蓝色播放圆钮烘焙进 PDF `/AP /N` 外观流（`RichMediaAppearanceBuilder` / `PdfRichMediaAppearance`），同时双端阅读叠加层始终以干净的「封面图 + 顶部标题栏」完整覆盖底层外观流（兼容旧版 v1.5.0/v1.5.1 已保存 PDF 中烘焙的旧播放按钮）；
  - 鼠标未指向视频区域时不再显示任何播放按钮，仅当指针悬停在视频上方时浮现唯一居中蓝色播放按钮（编辑态视频卡片同步改为仅悬停显示）。
- **修复 Windows 页内播放器下方出现白色圆角条及偶发叠画面问题**：
  - 修复 `PositionActiveReaderPlayer` / `RepositionInlinePlayerIfAny` 在较高缩放倍率下误用 `viewportH` 截断播放器高度（导致播放器短于原视频框、底部露出原容器边缘）的问题，确保播放器始终 1:1 完整覆盖视频区域并应用精确圆角裁剪，播放期间自动隐藏底层命中卡片；
  - 将阅读区页面 `DropShadowEffect` 迁至独立兄弟阴影层，彻底消除 WPF `ShaderEffect` 离屏缓存包裹 `MediaElement` 引起的残影与叠帧。
- **修复 Windows 时间线只能拖动、不能点击跳转播放问题**：为 `InlineRichMediaPlayerControl`（页内与全屏共用）及封面选帧弹窗 `VideoPosterPickerDialog` 的进度条/音量条包裹全区域透明命中容器，点击时间线轨道任意位置立即精准跳转并支持顺势拖拽。
- **修复 Windows 退出全屏播放倒回进入全屏前进度的问题**：在 `FloatingMediaPlayerWindow` 的 `Closing` 阶段（窗口与 `MediaElement` 卸载前）捕获实时进度并保留有效时间戳兜底；`ApplyState` 恢复播放时先 `Play()` 切入运行态再设置 `Position` 并附 130ms 一次性纠偏校验，确保无论点按钮还是按 `Esc` 退出全屏，页内播放都严格从退出全屏时的位置无缝续播。
- **版本同步**：统一版本号升至 `1.5.2`（Build 24）。

### English (`[Dual-Platform]` · Rich Media Playback & Windows Inline Player Bug Fixes)
- **Eliminated duplicate play button & hide play button when not hovered (both platforms)**:
  - Removed the statically baked blue play button from PDF `/AP /N` appearance streams (`RichMediaAppearanceBuilder` / `PdfRichMediaAppearance`), and updated reader overlays on both macOS and Windows to paint the clean cover + top title bar over the annotation rect (also covering legacy baked-in buttons in existing v1.5.0/v1.5.1 PDFs);
  - No play button is shown unless the pointer hovers over the video, at which point a single centered blue play button appears (edit-mode video cards match this hover-only behavior).
- **Fixed white strip & occasional frame overlap below inline video player (Windows)**:
  - Fixed `PositionActiveReaderPlayer` / `RepositionInlinePlayerIfAny` clamping player height to `viewportH` below the annotation's `rectH` at higher zoom levels, added exact rounded `RectangleGeometry` clipping, and hid the underlying hit card while playing;
  - Moved the reader page `DropShadowEffect` to an independent sibling shadow `Border` so `MediaElement` is never rendered through an ancestor WPF `ShaderEffect` offscreen surface.
- **Fixed click-to-seek on the video timeline (Windows)**: Wrapped `PositionSlider` (inline + fullscreen) and `VideoPosterPickerDialog`'s scrubber in a full-height transparent hit container (`TimelineHitArea`) with direct click-and-drag seek calculation so clicking anywhere along the timeline jumps immediately.
- **Fixed exiting fullscreen jumping back to pre-fullscreen position (Windows)**: Captured `FinalState` in `FloatingMediaPlayerWindow.Closing` before window/player teardown with a `_lastKnownPosition` fallback, updated `ApplyState` to transition `MediaElement` to `Play()` before setting `Position`, and added a one-shot 130ms seek verification guard so inline playback reliably resumes from the exact fullscreen exit position.
- **Version alignment**: bumped unified version to `1.5.2` (Build 24).

## v1.5.1 — 2026-12-30

### 中文（`[双端]` · 富媒体 Bug 修复与体验升级：无限视频大小 / 居中播放与页内控制条 / 精准移动缩放 / 封面引导与选帧）
- **移除 512 MB 视频体积上限（双端流式读写）**：重构 `PDFIncrementalUpdater` / `PdfIncrementalUpdater` 支持 `FileByteSource`、`fileStream` 与 64 位偏移量（超 4 GB 自动切换 `/W [1 8 2]` 交叉引用表），嵌入和读取任意大小的视频/音频/3D 文件均不再爆内存或受 `512 MB` / `2 GB` 限制；同时移除了 `inflateFlateData` 中隐藏的 `512 MB` 解压上限。
- **播放器界面与点击热区统一重做（双端）**：
  - 移除阅读态右上角旧版「▶ 播放视频」小角标，改为**点击视频中间蓝色播放按钮或视频卡片任意区域直接播放**；
  - 统一将**视频标题栏移至顶部**（同步更新 PDF `/AP /N` 外观流、编辑卡片、内联播放器与全屏窗口）；
  - 底部提供完整控制条：**进度条、播放/暂停/重播、快退/快进 10 秒、倍速（`0.5×`–`3.0×`）、静音/音量滑块、全屏按钮**。
- **Windows 阅读态改为页内播放（不再一点击就弹窗）**：点击播放直接在 PDF 页面内嵌 `InlineRichMediaPlayerControl` 播放，方便边讲解边播放；仅在用户主动点击「全屏」按钮或双击视频画面时才打开全屏播放窗口，退出全屏无缝交还当前帧与播放状态；缩放页面时自动保留正在播放的内联播放器。
- **修复 Windows 跨电脑 / x86 缺失播放按钮与黑蓝占位封面**：
  - 取消阅读态 `ListObjects` 的静默吞错 `catch { }`，增加 `%LOCALAPPDATA%\GerbeePDF\logs\richmedia.log` 诊断日志与错误 Toast 提示；
  - `FileByteSource` 使用 `FileShare.ReadWrite | FileShare.Delete`，`PdfRenderService` 改用 `FPDF_LoadDocument`（中文长路径自动走 8.3 短路径或硬链接，>1.5 GB 不再因 `AllocHGlobal` 溢出或 OOM 失败）；
  - 封面提取由 `ShellThumbnailHelper` 升级为 WinRT `MediaComposition` 真实视频帧智能采样（避开纯黑帧），并为旧版缺失 `/Im0` 封面的 PDF 后台自动补提取真实画面。
- **修复移动与缩放不精准问题（双端）**：
  - macOS 修复缩放手柄 `.position().contentShape(Circle().scale(2.5))` 覆盖整张卡片导致拖动被 `w` 手柄劫持的 Bug，改用 8 个 `20×20pt` 独立热区手柄（不裁切）、`@GestureState` 追踪、悬停光标、等比缩放开关（`Shift` 临时切换）、属性栏 `X`/`Y`/`W`/`H` 精确数值、实时 `X, Y · W × H pt` 坐标 HUD 与方向键微调（`1pt` / `Shift` `10pt`）；
  - Windows 改为原地更新选中框与手柄（不再在 `MouseDown` 重建 `Canvas` 打断鼠标捕获），补齐 `20×20` 独立热区手柄、等比缩放开关、坐标 HUD 与方向键微调。
- **默认真实视频封面 + 暂停严格停留当前帧（双端）**：自动避开黑帧抽取真实静帧作为封面；暂停与播放结束严格保持当前/末帧显示（macOS `actionAtItemEnd = .pause` + 容差视口判断，Windows `MediaEnded` 调 `Pause()` 且不再 `Stop()` 重置）。
- **上传视频后新增「设置视频封面」引导弹窗（双端）**：支持①**从视频选帧**（展开视频并带进度条、`±0.1s` / `±1s` 精确微调与播放/暂停）、②**上传自定义封面图片**（JPG / PNG / HEIC / WebP 等自动转码 JPEG）、③直接使用自动提取的默认封面；编辑器与属性栏也新增「更换封面…」入口。
- **版本同步**：统一版本号升至 `1.5.1`（Build 23）。

### English (`[Dual-Platform]` · Rich Media Bug Fixes & UX Upgrade: Unlimited Video Size / Center Play & Inline Controls / Precise Transform / Guided Cover Picker)
- **Removed 512 MB video size limit (streaming I/O on both platforms)**: Added file-backed streaming `FileByteSource`, `fileStream` objects, and 64-bit offsets (auto-switching xref streams to `/W [1 8 2]` past 4 GB) in both `PDFIncrementalUpdater` and `PdfIncrementalUpdater`, and removed the hidden 512 MB cap in `inflateFlateData`.
- **Unified play trigger & control bar layout (both platforms)**: Removed the old top-right play badge so clicking the **centered blue play button / video card** starts playback directly. Moved the **title bar to the TOP** across PDF `/AP /N` appearance streams, editor cards, inline players, and fullscreen windows, with a full bottom control bar (**scrubber, play/pause/replay, ±10s, `0.5×`–`3.0×` speed, mute/volume, fullscreen**).
- **Windows inline playback (no popup on play)**: Clicking play in Windows reader mode now mounts `InlineRichMediaPlayerControl` directly inside the PDF page (surviving zooms); the fullscreen window opens only when clicking Fullscreen or double-clicking the video, handing the exact frame and playback state back on close.
- **Fixed missing play button on other x86 Windows machines**: Eliminated silent `catch { }` around reader `ListObjects`, added diagnostics to `%LOCALAPPDATA%\GerbeePDF\logs\richmedia.log` plus visible error toasts, switched `FileByteSource` to `FileShare.ReadWrite | FileShare.Delete`, moved `PdfRenderService` to `FPDF_LoadDocument` (with 8.3 short path / hardlink handling for non-ASCII paths), and replaced `ShellThumbnailHelper` with WinRT `MediaComposition` real-frame sampling plus background poster recovery for legacy PDFs missing `/Im0`.
- **Fixed inaccurate move & resize (both platforms)**: Fixed macOS `.position().contentShape(Circle().scale(2.5))` intercepting drags and Windows rebuilding the overlay `Canvas` during `MouseDown` (breaking `CaptureMouse()`). Both platforms now use unclipped `20×20` hit boxes, aspect-ratio lock (`Shift` toggle), `X`/`Y`/`W`/`H` numeric fields, live transform HUD, and arrow-key micro-nudging (`1pt` / `Shift+Arrow 10pt`).
- **Real video cover frame & pause holds current frame (both platforms)**: Smart non-black frame sampling provides real covers by default; pausing or reaching video end strictly holds the current/final frame without snapping back to the cover.
- **Guided video cover picker after upload (both platforms)**: Added a cover picker dialog triggered on video upload and via "Change Cover…" in the inspector, offering **(1) Pick still frame from video** (with scrubber, `±0.1s` / `±1s` stepping, and play/pause), **(2) Upload custom cover image**, or using the auto-extracted default cover.
- **Version alignment**: bumped unified version to `1.5.1` (Build 23).

## v1.5.0 — 2026-12-30

### 中文（`[双端]` · 新增功能：富媒体独立编辑通道 — 3D / 按钮 / 声音 / 视频）
- **富媒体独立编辑模式（macOS + Windows 同步上线）**：在顶栏「编辑文字」旁新增 **「富媒体」** 入口（菜单栏「编辑 → 富媒体」、快捷键面板可自定义 `富媒体` 快捷键），进入独立富媒体工具条：`添加 3D` / `添加按钮` / `添加声音` / `添加视频` / `选择对象`，与「阅读」「组织」「编辑文字」模式严格互斥，每个标签页独立保留编辑草稿与状态。
- **添加视频**：选择本地视频（MP4 / MOV / M4V / MKV / WebM / AVI 等，单文件上限 512 MB）嵌入 PDF 为 ISO 32000 标准 `/Screen` 批注（Rendition 动作 + MediaClipData + EmbeddedFile），并同步写入 `/RichMediaContent` 与自动生成的封面海报 `/AP` 外观流（macOS 自动截取首帧，Windows 使用系统原生缩略图）；GerbeePDF 阅读态点击对象旁「▶ 播放视频」角标可弹出播放器原位/浮动播放，双击富媒体框也可预览。
- **添加声音**：嵌入 MP3 / WAV / M4A 等音频文件（`/Screen` + `audio/*` Rendition 同时兼容 PDF.js `<audio>` 与 Acrobat），阅读态点击「🔊 播放声音」角标播放；兼容解析老式 `/Sound` PCM 样本批注（自动封装 WAV 播放）。
- **添加 3D**：嵌入标准 U3D / PRC 三维模型为 `/Subtype /3D` 批注 + `/3DD` 模型流 + `/3DA` 激活字典，生成 2D 海报外观流，支持在 GerbeePDF 中管理（移动/缩放/删除/提取模型到本地）；在 Adobe Acrobat / 福昕等阅读器中可直接交互旋转查看 3D 模型。
- **添加按钮（Pushbutton）**：写入标准 `/Widget` + `/FT /Btn` + `/Ff 65536` 按钮批注并注册到 `AcroForm`；按钮中文文案用 **矢量字形轮廓路径** 写入 `/AP` 外观流（不依赖任何字体资源，在任意阅读器中文都不变方框）。按钮可配置 **播放/暂停/停止指定富媒体、打开网页链接、跳转到指定页、打开绑定附件** 等动作，支持自定义文字与填充颜色；在 GerbeePDF 中单击按钮即可执行对应动作。
- **对象选择与无损增量写回**：「选择对象」工具下点击对象可点选、拖动移动、8 向手柄缩放（或属性栏精确输入宽高），支持 `Delete` 键或右键菜单删除、双击编辑详细属性；编辑态画布只绘制页面内容（不画批注层），拖动时无残影。点击「应用修改」或 `⌘S`/`Ctrl+S` 时一次性通过 **标准 PDF 增量更新（Incremental Update）** 写回：原文件字节、书签大纲（Outlines）、原有批注与普通表单字段、元数据 **100% 保留**；写入器兼容 classic xref、xref stream 与 `/ObjStm` 对象流，输出经 `qpdf --check` 与 PDFKit / PDFsharp 双重验证。移动/缩放已嵌入媒体时直接复用原内嵌流，绝不重复追加膨胀文件。
- **全新透明底品牌图标（双端）**：全面替换 macOS（全规格 `.icns` 16–1024px）与 Windows（全规格 `.ico` 16–256px 及安装包图标）软件图标，并同步更新双端标题栏/任务栏、系统托盘、欢迎页、二级工具面板及设置/关于弹窗品牌标。
- **第十三轮发版前全量审计加固（双端）**：修复 macOS 视频封面 `/AP /N` `bytesPerRow` 失败、阅读态按钮不可点击与浮层定时停播隔离、原地压缩保留原文件误删原档及更新器续体泄露与安全校验；修复 Windows 富媒体按钮编辑器逻辑父级冲突、点画布/拖拽/背景渲染第 0 页与阅读态点击穿透、PDFium 无锁/单句柄渲染、增量写入 `/ID` 十六进制与间接 `/Names`/`/Fields` 保护、按钮链接/外部打开协议与扩展名白名单校验等 50+ 项双端缺陷。
- **版本同步**：统一版本号升至 `1.5.0`（Build 22）。

### English (`[Dual-Platform]` · New Feature: Rich Media Editing Mode — 3D / Buttons / Sound / Video)
- **Dedicated Rich Media editing channel (macOS + Windows)**:
  - Added a **"Rich Media" (富媒体)** button next to "Edit Text" in the top toolbar (also in the Edit menu and customizable in Shortcuts settings) that opens a dedicated Rich Media toolbar: **Add 3D / Add Button / Add Sound / Add Video / Select Object**.
  - Strictly mutually exclusive with Reader, Organizer, and Text Edit modes; each document tab keeps its own independent draft and state.
- **Add Video & Sound**: Embed MP4 / MOV / M4V / MKV / WebM and MP3 / WAV / M4A files into PDF pages as ISO 32000 `Screen` annotations with Rendition actions, MediaClipData, and `EmbeddedFile` streams, plus companion `RichMediaContent` and cover poster `/AP` appearance streams (video first frame on macOS, native thumbnail on Windows). Click the in-page play badge to play in place or in a floating media player (WPF `MediaElement` / `AVPlayerView`). Legacy `/Sound` PCM annotations are also parsed and wrapped into WAV on the fly.
- **Add 3D**: Embed U3D / PRC models into `/3D` annotations (`/3DD` stream + `/3DA` activation dictionary) with a 2D poster `/AP` stream. Interactive playback in Acrobat/Foxit and model export management inside GerbeePDF.
- **Add Button (Pushbutton)**: Create standard pushbutton widgets (`/FT /Btn`, `/Ff 65536`, registered in `AcroForm`) with vector-outlined button captions (Chinese text renders identically in every viewer without font dependencies). Configurable actions include **Play / Pause / Stop a rich media object, Open URL, Go to Page, and Open Attachment**, plus custom caption and fill color.
- **Object selection & lossless incremental save**: Drag to move, 8-handle resize, Delete key or context menu to remove, and double-click to edit properties. The edit canvas renders page content without annotation overlays to prevent ghosting while dragging. Applying changes (or `Ctrl+S` / `⌘S`) writes via standard **PDF Incremental Update**, preserving **100% of original bytes, bookmarks, annotations, form fields, and metadata**. Supports classic xref, xref streams, and `/ObjStm` compressed object streams, and reuses existing embedded streams when moving/resizing so media is never duplicated.
- **New transparent brand icon (both platforms)**: replaced the macOS app icon (full 16–1024px `.icns`), Windows app/installer icon (full 16–256px `.ico`), and all in-app brand marks across titlebars, taskbar, system tray, welcome screens, tool panels, and Settings/About dialogs.
- **Pre-release Round 13 dual-platform audit hardening**: fixed 50+ verified issues across both platforms, including macOS video poster `/AP /N` `bytesPerRow`, clickable reader buttons & overlay timer isolation, in-place compression `keptOriginal` safety, updater cancellation/URL/TeamIdentifier checks; Windows button editor crash, canvas click/drag/background rendering & reader click-through, single-handle locked PDFium rendering, binary hex `/ID` & indirect `/Names`/`/Fields` preservation, and strict URL scheme & media extension allowlists.
- **Version alignment**: bumped unified version to `1.5.0` (Build 22).

## v1.4.2 — 2026-12-30

### 中文（`[双端]` · 性能优化：PDF 压缩与精确目标体积压缩大幅提速）
- **PDF 压缩算法与精确目标体积求解器双端重构（解决压缩尤其精确压缩极慢的问题）**：
  - **macOS 并行化与位图复用**：新增 `RasterCompressionSession`（`engines/compress/Sources/PDFCompressKit/`），每个 worker 独立打开文档并行渲染、并行 JPEG 编码，文本层 `CTLine` 只提取一次；同一 DPI 位图有界缓存（≤512MB，超过则自动分批流式处理），多档位重试与精确求解共享缓存，不再反复光栅化整本。
  - **Windows 消除 O(N²) 文档重开开销**：新增 `PdfRasterCompressionSession`（`apps/windows-app/src/GerbeePDF.Core/`），不再每渲染一页就重开 PDFium 并复制整份 PDF 字节；单档位采用「单句柄流水线渲染 + 有界队列多线程并行 JPEG 编码」，隐藏文本 `XFont` 按字号缓存复用。注：实测当前 PDFiumCore 原生库不支持进程内并发 `LoadPage`（会内存访问冲突），故 PDFium 调用统一加锁串行化，并行放在 JPEG 编码侧。
  - **精确求解器智能预估与局部精修**：两端的 `SizeTargetSolver` / `PdfSizeTargetSolver` 改为「同一分辨率只渲染一次 + 并行编码 + JPEG 去重字节和预估成品体积 + 首次组装校准容器开销」，避免旧版每轮二分都整本重渲染并写盘 8–15 次；若因量化表跳变偏离窗口，自动在邻近质量与 DPI 上联合细扫收敛，直接复用已编码 JPEG 写出最终文件。
  - **实测提速（40 页 24MB 扫描 PDF）**：macOS 均衡档 1.38s → 0.36s（约 3.8 倍），精确压缩至 8MB 由 9.17s → 0.67s（约 13.7 倍，误差 +1.5%）；Windows 均衡档 3.55s → 2.23s（含进程冷启动），精确压缩至 8MB 由 34.19s → 2.4s（含进程冷启动，算法内约 2.3s，**约 14 倍提速**，误差 +0.4%）。精度保持在 ±2% 内，严格 ≤ 目标模式可逼近目标 -0.6%~-1.4% 且不超目标，完整保留隐藏文本层与不膨胀保护。
- **版本同步**：统一版本号升至 `1.4.2`（Build 21）。

### English (`[Dual-Platform]` · Performance: Major Speedup for PDF Compression & Exact Target Size Solver)
- **Overhauled compression engine and exact size-target solver on macOS and Windows**:
  - **macOS parallel rendering and bitmap reuse**: added `RasterCompressionSession` with per-worker `PDFDocument` instances, parallel rendering, parallel JPEG encoding, prebuilt invisible-text `CTLine`s, and bounded per-DPI bitmap caching (≤512MB, falling back to chunked streaming for huge documents).
  - **Windows elimination of O(N²) PDFium reopens**: added `PdfRasterCompressionSession` so pages no longer reopen PDFium and re-copy the entire PDF byte array per page; single-preset mode uses a pipelined single-handle render + parallel WIC JPEG encoder queue, with cached `XFont` instances for the invisible text layer. PDFium calls are serialized under lock because the bundled PDFium binary does not support concurrent in-process `LoadPage` calls.
  - **Surrogate-predicted exact solver**: `SizeTargetSolver` / `PdfSizeTargetSolver` now render each DPI at most once, encode JPEGs in parallel, estimate PDF size from deduplicated JPEG byte totals plus calibrated container overhead, and only assemble once for verification with a local quality/DPI refinement fallback.
  - **Measured speedups (40-page 24MB scan PDF)**: macOS Balanced 1.38s → 0.36s (~3.8x), exact 8MB target 9.17s → 0.67s (~13.7x, +1.5% error); Windows Balanced 3.55s → 2.23s (including cold start), exact 8MB target 34.19s → ~2.4s wall time including process cold start (~14x faster, +0.4% error). Accuracy stays within ±2%, strict ≤ target converges to -0.6% to -1.4% without exceeding the target, and searchable text layers and no-bloat protection are preserved.
- **Version alignment**: bumped unified version to `1.4.2` (Build 21).

## v1.4.1 — 2026-12-29

### 中文（`[双端]` · 重大 Bug 修复：AI 助手在线 API 直传 PDF 原件 & 彻底移除静默抽取式兜底）
- **彻底移除 AI 助手的静默「本地抽取式兜底」**：修复 macOS 与 Windows 双端在 AI 问答和长文档总结调用在线 API（或本地模型）失败、未确认上传或未切换引擎时，静默退回「本地抽取式兜底」并输出答非所问摘录的问题；现在失败时直接清晰展示具体错误原因（自动提取服务端 `error.message`）与「AI 设置」入口，绝不伪造抽取式假回答。
- **在线 API 优先直接上传 PDF 原件（免本地 OCR）**：双端在线 API 模式默认勾选「直接上传 PDF 原件给 API」，打开文档无需等待本地 OCR 或提取，直接通过 OpenAI 兼容 `type: "file"` 内联附件把 PDF 原件和用户提示词/多轮对话历史发送给 API 服务商直接阅读；若所选服务商或模型不支持 PDF 原件（返回 400/415/422），再自动改为发送完整文档内容（上下文窗口由 12,000 字扩大至 80,000 字，不再截碎成 180 字片段；扫描页直传图片，仅在模型既不支持 PDF 原件也不支持看图时才按需 OCR）。
- **修复「填好 Key、测试连接通过但仍用本地模型/无法生效」的状态同步 Bug（双端）**：
  - 本机未安装本地模型时，保存可用在线 API 或测试连接成功后自动将默认引擎切换为「在线 API」并持久化；
  - macOS：修复关闭「AI 设置」弹窗后 AI 助手页面未同步引擎偏好、新增/切换服务商未刷新上传确认状态，以及点击发送/总结时未弹窗引导上传确认的问题；
  - Windows：修复引擎下拉框切换未持久化到 `ai-providers.json`、从「AI 设置」返回后未自动切换为「在线 API」的问题；
  - 增强 OpenAI 兼容响应解析：支持 `message.content` 内容块数组、深度思考模型 `reasoning_content` 与 `gpt-5` 推理参数，并将连接测试 `max_tokens` 由 16 放宽至 64。
- **Windows 端 UI 布局与设计系统统一返工（仅 Windows）**：
  - 统一抽离 `WinUiTokens` / `WinUiControls` 设计系统与通用控件工厂，显式隔离 WPF-UI 隐式 `Button` 样式（消除卡片 hug-content 参差与禁用灰雾）；
  - 二级「全部 PDF 工具」面板改为真正的 `Grid` 4 列 `1*` 等宽弹性网格 + 12px 固定间距（同一行卡片严格等宽等高、垂直基准线对齐、左右对称留白）；Header/Footer 改为可收缩 `Grid` + `ClipToBounds`，彻底修复右上 `×` 与右下「关闭」按钮贴边裁切；恢复清晰高对比度文字与饱和图标（需文档工具改为轻盈琥珀色「需打开文档」胶囊标识，不再整卡蒙灰）；
  - 按设计稿彻底重构双栏「设置 / 关于 GerbeePDF」与快捷键页：顶部品牌栏与版本胶囊、左侧 212px 导航栏 + 底部离线状态卡（无上下截断）、老板键专属蓝卡、独立按键键帽表格（固定表头 + 独立滚屏）与底部「取消 / 保存并关闭」操作栏；同步对齐主界面欢迎页 2×3 卡片拉伸宽度。

### English (`[Dual-Platform]` · Critical Bug Fix: Direct PDF Upload for Online AI APIs & Removal of Silent Extractive Fallback)
- **Eliminated silent local extractive fallback in AI Assistant**: fixed a critical bug on both macOS and Windows where failed API calls, unconfirmed providers, or unswitched engine preferences silently fell back to the local extractive matcher and produced irrelevant snippet answers. Errors are now surfaced clearly with parsed server `error.message` and quick access to AI Settings.
- **Direct PDF upload to Online APIs (no local OCR required)**: Online API mode now defaults to "Upload original PDF directly to API", sending the PDF via OpenAI-compatible `type: "file"` inline attachment along with the user's prompt and multi-turn chat history without running local OCR first. If a provider/model does not support direct PDF files (HTTP 400/415/422), it transparently falls back to sending full extracted document content to the same API (with the text window raised from 12,000 to 80,000 characters, and page images for scans).
- **Fixed engine preference & upload-confirmation sync bugs after passing Test Connection (both platforms)**:
  - Automatically switches default engine to Online API when a ready API config is saved or passes Test Connection while no local GGUF model is installed;
  - macOS: synced `enginePreference` when dismissing AI Settings, added reactive `confirmedProviderIDs` updates, and prompted for upload confirmation inline before sending;
  - Windows: persisted `engineCombo` changes to `ai-providers.json` and synced back when closing AI Settings;
  - Improved OpenAI-compatible parsing for structured content arrays, `reasoning_content`, `gpt-5` reasoning parameters, and increased test-connection `max_tokens` from 16 to 64.
- **Windows UI layout & design-system unification rework (Windows only)**:
  - Centralized shared tokens and button/input/badge/keycap factories in `WinUiTokens` / `WinUiControls` with explicit `Style = null` to isolate WPF-UI's implicit `Button` style;
  - Rebuilt the "All PDF Tools" overlay on a true `Grid` with equal `1*` columns and fixed 12px gaps (uniform card widths/heights aligned to vertical guides with balanced side margins), switched Header/Footer to shrinkable `Grid` + `ClipToBounds` so the top-right `×` and bottom-right Close button never clip, and restored crisp `#0F172A` / `#64748B` contrast and saturated icons (using subtle amber "Requires document" pills instead of washing cards out);
  - Redesigned the Settings / About GerbeePDF window into a two-pane layout matching the design spec (top header bar, 212px sidebar with offline status card, boss-key card, fixed-header shortcut table with individual keycaps and scrollable rows, and bottom Cancel / Save & Close bar); aligned welcome-screen cards to full-width stretch.

## v1.4.0 — 2026-12-29

### 中文（`[双端]` · Issue #34 扩展图片与 Office 拖入转换 + Windows 视觉与动效重构 + 第十二轮审计修复）
- **Issue #34 扩展支持的图片格式与 Office 拖入转 PDF（双端）**：
  - 支持直接拖入、打开、合并与批量打印更多图片格式：**JPG / PNG / HEIC / HEIF / WebP / 多页 TIFF / BMP / GIF / ICO / AVIF / SVG**（多页 TIFF 自动展开全部页、ICO 自动选取最高分辨率帧、GIF 取首帧；Windows 缺少 HEIC/AVIF 解码器时给出 Microsoft Store 免费扩展安装引导）。
  - 支持直接拖入与打开 **Office 及常见文档（DOC / DOCX / PPT / PPTX / XLS / XLSX / CSV / RTF / ODT / MD / TXT / HTML）** 自动转为 PDF：优先检测本机 LibreOffice 进行高保真静默转换（带独立 `UserInstallation` 配置目录隔离，不与已运行的 LibreOffice 冲突），未安装时 CSV / RTF / MD / TXT / HTML / DOCX / ODT 走内置离线排版，PPT / Excel 等给出清晰引导。
- **Windows 端界面重构与动效系统（仅 Windows）**：
  - 全新浅色冷灰蓝视觉语言与统一矢量线框图标，主工具栏改为单行自适应布局（窄屏自动收入 `»` 溢出菜单，移除重复按钮，右上角收敛为统一「关于」窗口集成关于 / 通用设置 / 右键与默认应用 / 检查更新 / 快捷键）。
  - 新增窗内动画二级「全部 PDF 工具」覆盖层（`Ctrl+K` 一键呼出、自动聚焦搜索、分类胶囊滑块、4/3/2/1 列响应式网格与方向键导航）。
  - 重构欢迎页（品牌图标、拖拽区高亮动效、2×3 快捷入口卡片），并用底部非遮挡 Toast（3 秒淡出、内置「撤销」）与状态栏 3px 细线进度条 + 彩色状态点取代阻塞整窗的模态遮罩，自动遵循系统「减少动态效果」与高对比度设置。
- **第十二轮源码审计与回归修复（15 项）**：
  - **macOS（7 项）**：修复多页 TIFF 在合并、批量打印、拖入插页、奇偶合并中丢失第 2..N 页与页数统计错误的问题；修复超宽/超高 SVG（>4096px）被压扁变形的问题；重构 `writeImagePDF` 与 `importToPDF` 实现多页 TIFF 逐帧流式释放（消除重复全量解码与内存峰值）；修复并发拖入文件进度提示竞态；修复 CSV UTF-8 BOM 剥离与 LibreOffice 管道死锁/配置隔离；补齐合并与批量打印文件选择器的新格式类型。
  - **Windows（8 项）**：修复去遮罩后后台任务进行中关闭标签/窗口可能引发的会话释放竞态与二次触发静默失败，改用串行打开队列并汇总批量失败提示（避免连环弹窗）；修复 `BatchPrintPlanner` 对多页 TIFF 页数永远按 1 页统计的问题；将 `Ctrl+K` 加入 `ReservedKeys.WinReserved` 防止快捷键冲突；将 `MoreToolsOverlayControl` 与 `ToastBanner` 拆分为独立兄弟阴影层避免文字模糊；修复搜索框焦点画刷重复创建、胶囊滑块首帧布局同步、卡片悬停动画回退、LibreOffice 配置隔离与 CSV UTF-8 BOM 处理。

### English (`[Dual-Platform]` · Issue #34 expanded image & Office drag-in conversion + Windows UI/motion redesign + Round 12 audit fixes)
- **Issue #34 expanded image formats & Office drag-in conversion (both platforms)**:
  - Open, drag-in, merge, and batch-print a wider set of image formats: **JPG / PNG / HEIC / HEIF / WebP / multi-page TIFF / BMP / GIF / ICO / AVIF / SVG** (multi-page TIFF expands every frame into separate pages, ICO picks the highest-resolution frame, GIF uses the first frame; Windows shows clear Microsoft Store codec guidance when HEIC/AVIF extensions are missing).
  - Drag in or open **Office & text documents (DOC / DOCX / PPT / PPTX / XLS / XLSX / CSV / RTF / ODT / MD / TXT / HTML)** to auto-convert to PDF: detects a local LibreOffice installation for high-fidelity headless conversion (using an isolated `UserInstallation` profile so it never conflicts with an open LibreOffice window), falls back to built-in offline layout for CSV / RTF / MD / TXT / HTML / DOCX / ODT, and shows clear guidance for PPT / Excel when LibreOffice is absent.
- **Windows UI & motion system redesign (Windows only)**:
  - Unified light cool-slate visual system and vector line icons; single-row responsive main toolbar with automatic `»` overflow menu on narrow windows and a consolidated About dialog (About / General Settings / Context Menu & Default Apps / Check for Updates / Shortcuts).
  - New in-window animated "All PDF Tools" overlay (`Ctrl+K` shortcut, auto-focused search, sliding category pills, 4/3/2/1-column responsive card grid, and arrow-key navigation).
  - Redesigned welcome screen (brand badge, animated drop zone, 2×3 quick-action cards), non-blocking bottom Toast (3s auto-dismiss with inline Undo), and a 3px hairline status-bar progress indicator with animated status dot replacing the blocking modal overlay — honoring OS reduced-motion and high-contrast settings.
- **Round 12 source audit & regression fixes (15 fixes)**:
  - **macOS (7 fixes)**: fixed multi-page TIFF dropping frames 2..N and miscounting pages across Merge, Batch Print, Insert Pages, and Interleave; fixed oversized SVG (>4096px) aspect-ratio distortion; switched `writeImagePDF` / `importToPDF` to per-frame `autoreleasepool` streaming to eliminate duplicate full decoding; fixed concurrent drag-in progress race; fixed UTF-8 BOM stripping for CSV and isolated LibreOffice profile / null pipes to avoid pipe deadlocks; updated Merge & Batch Print open-panel content types.
  - **Windows (8 fixes)**: guarded tab/window close while background tasks are running, serialized multi-file opening with aggregated failure reporting (no stacked modal popups); fixed `BatchPrintPlanner` counting multi-page TIFF as 1 page; added `Ctrl+K` to `ReservedKeys.WinReserved`; moved `DropShadowEffect` onto sibling background layers in `MoreToolsOverlayControl` and `ToastBanner` to avoid blurred text; reused search border brush, synced category pill slider on load, fixed card hover color revert, isolated LibreOffice user profile, and stripped UTF-8 BOM in CSV import.

## v1.3.2 — 2026-12-29

### 中文（`[双端]` · Issue #32/#33：默认快捷键预设 + Windows 默认打开方式自动设置与每周巡查）
- **Issue #32 快捷键默认预设（双端）**：快捷键不再全部留空——首次启动自动预置 40+ 项通用快捷键（macOS：`⌘O` 打开、`⌘S` 保存、`⇧⌘S` 另存为、`⌘Z` 撤销、`⇧⌘Z` 重做、`⌘P` 打印、`⇧⌘P` 批量打印、`⌘G`/`⇧⌘G` 查找、`⌘=`/`⌘-` 缩放、`⌘1`/`⌘2` 阅读/组织、`⇧⌘M` 合并等；Windows：对应 `Ctrl+...` 组合），老板键仍默认不预设；用户清空或自定义后不再覆盖，可随时在「设置 → 快捷键 → 恢复推荐键位」写回（覆盖当前 / 仅补充 / 清空全部）。
- **Issue #33 Windows 默认打开方式自动设置 + 每周巡查（仅 Windows）**：启动/安装后自动把 GerbeePDF 设为 `.pdf` 默认打开方式（注册 `GerbeePDF.PDF`、写入当前用户 `.pdf` 关联、尝试用户选择哈希）；默认创建每周日 09:00 的 Windows 计划任务「GerbeePDF Default App Guard」巡查一次，若被其它软件改掉会自动改回；若 Windows 11 新版系统保护拦截 UserChoice 写入，则自动引导打开「默认应用」设置页由用户点选。设置 →「右键与默认应用」新增「开启每周巡查」开关（关闭即删除计划任务）与「立即设为默认并巡查」按钮。
- **Bug 修复：macOS 检查更新重启覆盖安装卡死**：修复 `UpdateChecker` 在 `UpdatePromptSheet` / `AboutView` / `SettingsView` 仍挂载为窗口 sheet 时直接调用 `NSApp.terminate(nil)` 导致 AppKit 静默忽略退出、应用卡住而后台脚本 30 秒后强行覆盖 `.app` 的问题；现改为先确认未保存修改 → 置位退出已确认 → 关闭全部弹窗并递归 `endSheet` 等待全部 `attachedSheet` 清空 → 再 `NSApp.terminate(nil)`；更新脚本改为等待旧 PID 完全退出才执行替换与重启（超时则安全中止并卸载 DMG，绝不覆盖运行中进程），同时关闭 `standardInput`、避免在关于页/设置页内重复叠放兄弟 `.sheet`。
- **Bug 修复与加固：Windows 打印预览画布 & 第十一轮代码审计修复**：
  - `PrintPreviewDialog` / `PrintService`：`PreviewPageCache._inFlight` 由 `HashSet<int>` 改为等待回调列表 `Dictionary<int, List<Action>>`，避免 `RebuildPreview` 或 `ListBox` 虚拟化重建元素时丢回调导致永久空白；将 `DropShadowEffect` 移至独立兄弟阴影层（并冻结效果与画刷），避免 `ShaderEffect` 离屏缓存包裹 `SheetPreviewSurface` 导致部分显卡/缩放比例下预览空白；使用 `DispatcherPriority.Render` 并在 `Loaded` / `IsVisibleChanged` 触发重绘；批注渲染失败自动回退无批注模式并记录日志，预览区增加「正在渲染… / 渲染失败」占位提示（不影响实际打印）；新增 `PdfRenderService.GetAllPageDimensions(byte[], password)` 消除打开预览/导出时对 PDF 的 `2×N` 次重复解析。
  - 修复 `CommandShortcutService.CreateDefaultService()` 无条件调用 `SeedIfFirstRun()` 导致用户「清空全部快捷键」后重启被重新写回预设的 Bug，并合并重复读盘。
  - 修复 Windows `App.xaml.cs` 在 `--guard-default-app` 巡查模式下并发双跑 `RunGuard` 的问题。
  - 修复 `DefaultAppGuardService` 中 `schtasks.exe` 先 `WaitForExit` 后 `ReadToEnd` 的管道死锁风险，并让 `TryWriteUserChoice` 同时计入 Win11 24H2+ `UserChoiceLatest` 写入结果。

### English (`[Dual-Platform]` · Issues #32/#33: default shortcut presets + Windows default PDF app auto-set & weekly guard)
- **Issue #32 default shortcut presets (both platforms)**: shortcuts are no longer empty by default — first launch seeds 40+ common shortcuts (macOS: `⌘O` Open, `⌘S` Save, `⇧⌘S` Save As, `⌘Z` Undo, `⇧⌘Z` Redo, `⌘P` Print, `⇧⌘P` Batch Print, `⌘G`/`⇧⌘G` Find, `⌘=`/`⌘-` Zoom, `⌘1`/`⌘2` Reader/Organizer, etc.; Windows uses the matching `Ctrl+...` combos). The boss key remains unset. Clearing or customizing is respected and never overwritten; Settings → Shortcuts → Restore recommended keys can write them back (overwrite / fill missing / clear all).
- **Issue #33 Windows default PDF handler auto-set + weekly guard (Windows only)**: on install/startup GerbeePDF registers itself and attempts to become the `.pdf` default handler (ProgID `GerbeePDF.PDF`, per-user `.pdf` association, UserChoice hash), and installs a weekly Sunday 09:00 Scheduled Task "GerbeePDF Default App Guard" that re-asserts the default if another app takes over. On Windows 11 builds where UserChoice writes are protected by the OS, it falls back to opening the Windows Default Apps settings page for a one-click user selection. Settings → Right-click & Default Apps gains an "Enable weekly guard" checkbox (removing the scheduled task when off) and a "Set default & guard now" button.
- **Bug fix: macOS auto-updater hang during restart-and-replace**: fixed `UpdateChecker` calling `NSApp.terminate(nil)` while `UpdatePromptSheet` / `AboutView` / `SettingsView` was still attached as a window sheet — AppKit silently ignored termination, leaving the app hung while the background shell script overwrote `.app` after 30s. Now it confirms unsaved changes first, dismisses all sheets (recursively ending any attached AppKit sheets and waiting until cleared), then terminates; the updater script now aborts cleanly without touching `.app` if the old PID is still alive, closes `standardInput`, and avoids stacking sibling `.sheet` modals when updating from About/Settings.
- **Bug fixes & hardening: Windows print preview canvas & Round 11 audit fixes**:
  - `PrintPreviewDialog` / `PrintService`: changed `PreviewPageCache._inFlight` from `HashSet<int>` to `Dictionary<int, List<Action>>` so recreated/virtualized `SheetPreviewSurface` elements never miss render-complete notifications; moved `DropShadowEffect` onto a sibling background layer (frozen effects/brushes) so `ShaderEffect` offscreen caching never wraps `SheetPreviewSurface`; invalidated with `DispatcherPriority.Render` and on `Loaded`/`IsVisibleChanged`; added annotation-free fallback on render errors with logging and visible "Rendering… / Failed" preview placeholders (preview only); added `PdfRenderService.GetAllPageDimensions(byte[], password)` to eliminate `2×N` redundant PDF parses on the UI thread.
  - Fixed `CommandShortcutService.CreateDefaultService()` unconditionally calling `SeedIfFirstRun()`, which overwrote a user's cleared shortcut table on relaunch, and eliminated the duplicate file read on init.
  - Fixed `App.xaml.cs` launching `DefaultAppGuardService.RunGuard` twice concurrently when invoked with `--guard-default-app`.
  - Fixed potential `schtasks.exe` pipe deadlock in `DefaultAppGuardService` by draining stdout/stderr asynchronously before waiting, and accounted for Win11 24H2+ `UserChoiceLatest` write results in `TryWriteUserChoice`.

## v1.3.1 — 2026-12-29

### 中文（`[双端]` · 打印界面与实时预览修复）
- **macOS**：修复 v1.3.0 接入自定义快捷键后，`⌘P` / 菜单「打印…」/ 工具栏「打印」被误切到表单弹窗 `PrintSheet` 的回归——现已恢复为直接弹出 macOS 原生系统打印面板（左侧实时预览 + 「布局」每张页数/4 种布局方向/边框/颠倒页面方向/水平翻转 + 「纸张处理」+ 「PDF ▾」）；原 `PrintSheet`（自定义边距 / N 合 1 拼版输出 / 另存为 PDF）仍保留在菜单「文件 → 打印排版 / 另存为 PDF…」。
- **Windows**：替换原先无预览、无布局选项的简易 `PrintModeDialog` + 系统 `PrintDialog` 流程——新增与 macOS 原生打印面板 1:1 对齐的实时预览打印对话框（`PrintPreviewDialog`）：左侧分页实时预览（点击纸张下方「✓ 页码：k/M」胶囊可跳过单张），右侧提供打印机、份数、页数（所有 / 范围 / 所选页）、纸张与方向/缩放、可折叠「布局」（每张 1/2/4/6/9/16 页、4 种布局方向图标、无/单细线/单粗线/双细线/双粗线边框、颠倒页面方向、水平翻转）及可折叠「纸张处理」（逐份打印、仅奇数/偶数张、正序/逆序），底部支持「PDF ▾」（另存为排版 PDF / 使用系统打印对话框）；预览、打印输出与另存 PDF 共用同一核心引擎 `PrintSheetLayout`，所见即所得，批量打印亦同步接入。

### English (`[Dual-Platform]` · Print dialog & live preview fix)
- **macOS**: fixed a v1.3.0 regression introduced by the custom shortcuts wiring where `⌘P`, File → Print…, and the toolbar Print button opened the `PrintSheet` form instead of the native macOS print panel. Printing now directly opens the system `NSPrintPanel` again (live left preview, Layout with pages per sheet / 4 layout directions / border / reverse orientation / flip horizontally, Paper Handling, and PDF menu), while `PrintSheet` remains accessible under File → Print Layout / Save as PDF….
- **Windows**: replaced the bare `PrintModeDialog` + WPF `PrintDialog` flow (which had no preview or layout controls) with a new `PrintPreviewDialog` modeled after the macOS print panel: live sheet-by-sheet preview on the left with clickable per-sheet inclusion pills, and right-side cards for printer, copies, page range (All / Range / Selected), paper/orientation/scaling, collapsible Layout (1/2/4/6/9/16 pages per sheet, 4 vector layout-direction buttons, None/Single/Double hairline & thick borders, reverse orientation, horizontal flip), and collapsible Paper Handling (collate, odd/even sheets, normal/reverse order), plus a bottom `PDF ▾` menu (Save Layout PDF / Use System Print Dialog). Preview, printer pagination, and PDF export share the same `PrintSheetLayout` core engine for WYSIWYG parity, and batch printing uses it as well.

## v1.3.0 — 2026-12-29

### 中文（`[双端]` · Issue #28–#31 新功能：自定义快捷键/老板键、多文档标签页、批量打印、Windows 自动 OCR 划词复制）
- **自定义快捷键 + 老板键（Issue #28，双端）**：新增集中动作注册表（macOS 88 个动作、Windows 91 个动作），覆盖主工具栏、菜单与「更多」面板全部功能（含「更多」里 38/40+ 项工具），**所有快捷键默认留空、不预设任何绑定**，由用户在「设置 → 快捷键」中自行录制；支持搜索与分类浏览、冲突检测（同一键位占用提示替换/取消，保留系统组合拒绝设置）、清除绑定、一键「恢复推荐键位」（用户主动点击才写入）。**老板键**独立成区：macOS 使用 Carbon `RegisterEventHotKey`（无需辅助功能权限）、Windows 使用 Win32 `RegisterHotKey` + 托盘图标兜底，按一下隐藏窗口、再按一下恢复显示（类似微信/企业微信）。新增功能只要在注册表登记即自动出现在快捷键设置页。
- **多文档标签页 + 拖出独立窗口（Issue #30，双端）**：打开第二份 PDF 不再覆盖第一份——同一窗口内提供标签栏，每个标签独立保存文档、当前页、缩放、选区、搜索状态、密码、撤销/重做栈与未保存标记；多文件打开（多选 / 拖入多个文件 / `open -a a.pdf b.pdf` / 资源管理器多选 / 命令行）默认**每份文件开一个标签**，合并仍走显式「合并」入口。支持标签切换（macOS `⌘T` 新建标签、`⌘W` 关闭标签、`⌃Tab`/`⌃⇧Tab` 切换；Windows `Ctrl+T` / `Ctrl+W` / `Ctrl+Tab`），**按住标签拖出到标签栏外即可变为独立窗口**（也可右键或按钮「在新窗口打开」），支持拖回合并/重排；关闭标签、关闭窗口或退出应用时逐标签确认保存/放弃/取消；macOS 打印/通知按标签隔离，Windows 活动标签会话与异步任务防串档。
- **批量打印新通道（Issue #31，双端）**：新增独立于现有单文档打印的「批量打印」入口——首页/欢迎页第 4 个按钮「批量打印…」、顶部菜单栏（macOS「批量打印…」/ Windows 顶部工具栏「批量打印」）与「更多」面板均可进入（快捷键遵循 #28 约定，可在「设置 → 快捷键」自定义）。承接页支持「添加文件…」「添加整个文件夹…」（递归收集 PDF/JPG/PNG 等）与直接拖入多个文件/文件夹，列表显示每个文件页数、支持上移/下移/移除/清空，底部实时统计「N 个文件 · 共 M 页」（如 5 页 PDF + JPG + PNG = 7 页）；不限制文件数量/体积，后台静默按顺序合并为系统临时目录下的临时 PDF（不写用户目录、不弹保存框、打印后自动清理）并直接弹出系统打印面板（`⌘P`/`Ctrl+P` 同一系统界面，按顺序显示全部页面）；Windows 端支持 AES-256/权限受限 PDF 自动回退 PDFium 栅格合并，资源管理器右键同步新增「GerbeePDF：批量打印…」。
- **Windows 专属：打开 PDF 自动 OCR + 透明文本选择层（Issue #29）**：保持 PDFium 位图渲染完全不变（不改 PDF 文件、不重排字体、不改排版），在阅读区每页叠加透明文本选择层——文本型页面用 PDFium `FPDFText_*` + `FPDF_PageToDevice` 获取字符框（正确处理旋转页与 CropBox），扫描页打开后默认后台自动调用 `Windows.Media.Ocr` 识别词框（按页缓存、可取消、当前页优先；OCR 语言包缺失时安静降级）；支持鼠标拖动划词、双击选词、三击选行、Shift 扩展、跨页选择、`Ctrl+A` 全选、`Ctrl+C` / 右键「复制」、`Ctrl+Shift+C` 复制整页文字、`Esc` 取消；抓手/空格/中键平移优先不触发选区，缩放/窗口尺寸变化/切换标签后选区位置自动重算；状态栏显示 OCR 进度。可在设置 →「通用」关闭「自动 OCR」。
- **Windows 默认应用 / 打开方式注册修复**：修复此前版本在 Windows 10/11「设置 → 默认应用」与右键「打开方式 → 选择其他应用」中找不到 GerbeePDF 的问题——安装程序（Inno Setup）与运行期启动均免 UAC 向 `HKCU` 注册 `GerbeePDF.PDF` ProgID、`.pdf\OpenWithProgids`、`Applications\GerbeePDF.exe`、`App Paths`、`Capabilities` 与 `RegisteredApplications` 并发送 `SHChangeNotify` 刷新外壳（不强抢用户已有默认关联，安装版与便携版均生效），设置页新增「打开 Windows 默认应用设置…」快捷入口。
- **v1.3.0 深度审计与稳定性加固（双端 36 项缺陷修复）**：
  - **macOS（14 项）**：修复多标签下菜单栏命令常驻置灰与快捷键显示被清空、`⌘Z`/`⇧⌘Z` 在文本框内失效、多窗口重复弹出全局弹窗与空态状态丢失、空态菜单/批量打印快捷键无响应与硬编码 `⇧⌘P`、加密 PDF 预排版打印忽略密码参数、批量打印并发添文件漏项/密码竞态/合并不可取消、快捷键录制遮挡错误提示与老板键劫持录制/占用回滚、老板键恢复复活已关闭窗口、跨窗口页面拖拽错乱、文字编辑未应用草稿关闭前静默丢失等；
  - **Windows（22 项）**：修复单标签拖出变隐藏僵尸进程、切标签未保存滚动/草稿、多窗口老板键 1409 冲突与隐藏后重启无法唤醒（改应用级 `BossKeyCoordinator`）、`Ctrl+Shift+C` 被 `Ctrl+C` 遮蔽与硬编码快捷键抢键、忙碌遮罩未覆盖标签栏导致非活动标签状态错乱、关闭最后标签后台 OCR 仍在跑、关闭自动 OCR 后扫描页死循环入队、切标签丢 OCR 缓存与旧代际回调竞态、`\r\n` 双换行、批量打印对话状态与密码解锁阻塞、资源管理器多选管道跨线程与并发弹窗聚合（260ms 合并）等。

### English (`[Dual-Platform]` · GitHub issues #28–#31: custom shortcuts/boss key, multi-tab documents, batch printing, Windows auto-OCR text selection, Windows Default Apps registration & audit hardening)
- **Custom shortcuts + boss key (Issue #28, both platforms)**: a centralized command registry (88 actions on macOS, 91 on Windows) covers the toolbar, menus, and every tool in the More panel (including all 38/40+ tools). **All shortcuts start empty — nothing is pre-assigned**; users record their own bindings in Settings → Shortcuts, with search/category filtering, conflict detection (prompt to replace/cancel; reserved system combos rejected), clear binding, and an explicit "Restore recommended keys" button (only written when clicked). A dedicated **boss key** hides the window on first press and restores it on the next (WeChat/Enterprise WeChat style): Carbon `RegisterEventHotKey` on macOS (no Accessibility permission needed) and Win32 `RegisterHotKey` + system-tray fallback on Windows. New features automatically appear in the shortcut settings once registered.
- **Multi-document tabs + drag-out windows (Issue #30, both platforms)**: opening a second PDF no longer replaces the first — the window now has a tab bar where each tab keeps its own document, page, zoom, selection, search state, password, undo/redo stack, and unsaved marker. Opening multiple files (multi-select, drag-in, `open -a a.pdf b.pdf`, Explorer multi-select, CLI) creates one tab per file by default; merging stays on the explicit Merge action. Tab switching uses `⌘T`/`⌘W`/`⌃Tab` on macOS and `Ctrl+T`/`Ctrl+W`/`Ctrl+Tab` on Windows; **dragging a tab outside the tab bar detaches it into a standalone window** (also via context menu or button), with drag-back/reorder support. Closing tabs/windows or quitting asks Save/Discard/Cancel per tab; printing and notifications are per-tab on macOS and Windows guards async callbacks against tab switching.
- **New batch printing channel (Issue #31, both platforms)**: an independent batch-print entry point sits on the welcome screen (4th button), top menu bar (macOS menu item / Windows toolbar button), and More panel (shortcuts follow #28 and can be customized in Settings → Shortcuts). The staging sheet accepts "Add files…", "Add entire folder…" (recursively collecting PDFs/images), and drag-and-drop of files/folders; each row shows its page count with move up/down/remove/clear, and a live total such as "N files · M pages" (5-page PDF + JPG + PNG = 7 pages). No file-count or size limit: files are silently merged in order into a temporary PDF in the system temp folder (never written to user folders, no save dialog, auto-cleaned after printing) and the system print panel opens directly with all pages in order (same `⌘P`/`Ctrl+P` dialog). On Windows, AES-256 / permission-locked PDFs automatically fall back to PDFium raster embedding, and Explorer's context menu gains "GerbeePDF: Batch Print…".
- **Windows-only: auto-OCR on open + transparent text selection layer (Issue #29)**: the PDFium bitmap rendering stays untouched (no PDF rewriting, no font/layout changes) and a transparent selection layer is overlaid per page — text pages use PDFium `FPDFText_*` with `FPDF_PageToDevice` (rotation and CropBox handled), scanned pages are OCR'd automatically in the background via `Windows.Media.Ocr` (cached per page, cancellable, current page first; degrades quietly when OCR language packs are missing). Supports drag selection, double-click word, triple-click line, Shift-extend, cross-page selection, `Ctrl+A`, `Ctrl+C` / right-click Copy, `Ctrl+Shift+C` copy page text, `Esc` clear; hand/space/middle-button panning takes precedence; selection is re-mapped after zoom/resize/tab switch; OCR progress appears in the status bar. Toggle under Settings → General ("Auto OCR").
- **Windows Default Apps / "Open With" registration fix**: fixed an issue where GerbeePDF could not be found in Windows 10/11 Settings → Default Apps or Explorer's "Open with → Choose another app". Both the Inno Setup installer and runtime startup now register HKCU `GerbeePDF.PDF` ProgID, `.pdf\OpenWithProgids`, `Applications\GerbeePDF.exe`, `App Paths`, `Capabilities`, and `RegisteredApplications` (no UAC required, never hijacks existing defaults, works for both Installed and Portable builds) with `SHChangeNotify`, plus an "Open Windows Default Apps Settings…" shortcut in Settings.
- **v1.3.0 deep audit & stability hardening (36 fixes across both platforms)**:
  - **macOS (14 fixes)**: fixed disabled menu-bar commands and shortcut label wipes across tabs, broken `⌘Z`/`⇧⌘Z` in text fields, duplicate global sheets across windows and orphaned empty-state `AppState`, empty-state menu/batch-print shortcut no-ops and hardcoded `⇧⌘P`, encrypted PDF print preparation dropping password, batch-print concurrent add/password race/uncancellable merge, recorder hiding validation errors & boss-key hijacking/rollback, boss key resurrecting closed windows, cross-window page drag reordering target window, and unapplied text-edit drafts silently lost on close/quit;
  - **Windows (22 fixes)**: fixed single-tab detach leaving a hidden zombie process, tab switching dropping scroll/draft state, multi-window boss key error 1409 & unrecoverable hide on relaunch (replaced with app-level `BossKeyCoordinator`), unreachable `Ctrl+Shift+C` & hardcoded shortcut conflicts, `BusyOverlay` not covering the tab bar / stale inactive-tab metadata, background OCR continuing after closing the last tab, infinite re-queue loop on scanned pages when Auto-OCR is off, lost OCR cache & generation race across tabs, `\r\n` double newlines, batch-print dialog state & blocking password unlock, and Explorer pipe cross-thread dispatch & 260 ms multi-select coalescing.

## v1.2.0 — 2026-12-28

### 中文（`[双端]` · Issue #25–#27 新功能 + 第七轮审计问题修复）
- **AI 助手：在线 API 扫描页免 OCR 直传图片（Issue #25）**：使用在线 API 时打开 PDF 自动秒读文本层；无文字层的扫描页直接渲染为 JPEG 发给多模态视觉模型（免等待本地 OCR，问答/长文档总结/批量重命名均支持），状态栏实时提示「N 页扫描件将直传 API 看图（免 OCR）」。若所选模型不支持看图（HTTP 400/422），自动回退本地 OCR 并重试一次；新增「扫描页直传图片（免 OCR）」开关可随时关闭改走 OCR。
- **批量重命名升级（Issue #26）**：入口前置到主界面工具栏「合并」旁（欢迎页「批量重命名…」同步新增）；支持 **9 套行业预设**（发票报销 / 合同协议 / 物流运单 / 通用标题 / 学术论文 / 银行回单 / 医疗单据 / 工程图纸 / HR 档案），选中自动填默认模板；**支持 AI 识别**（优先 AI / 仅 AI / 仅规则，本地模型或在线 API，API 模式扫描件直传图片免 OCR）；发票默认命名格式改为 `{发票类型}-{发票号码}-{销售方名称}-{价税合计}元`（如 `专票-46566-销售方全称-19999元`，自动规范化「增值税专用发票→专票」「¥19999元→19999」）；默认保存到源目录下新建的「已重命名」子文件夹并保留原文件，也可自选目录或切换原地改名。
- **检查更新改为下载后自动覆盖更新（Issue #27）**：检查到新版本后**先弹出更新说明窗**（展示更新日志、安装包大小，可「跳过此版本」/「稍后再说」/「立即下载并自动更新」）→ 下载完成后自动校验 SHA-256 与签名（macOS 挂载 DMG 校验 Bundle ID 与 codesign；Windows 校验 SHA256SUMS.txt）→ 通过后**自动覆盖替换并重启**（macOS 后台脚本原子替换 `.app` 并重开；Windows 安装版静默运行安装程序，便携版由 PowerShell 脚本替换并保留 `.portable`）；只读/开发路径自动回退为保存安装包并提示手动替换。
- **第七轮审计问题修复（双端）**：
  - Windows API 配置编辑不再预填/复用旧 Key：Base URL 变更后「获取列表」「测试连接」「保存」均强制重填，保存时清除旧 Key（R7-01）；
  - Windows 推理参数生效：本地温度/最大 tokens 与 API 温度/最大 tokens 均尊重用户设置（R7-02）；
  - Windows 文档文字提取改为可取消的异步任务，问答/总结不再静默吞请求（R7-03）；取消后丢弃抽取式兜底结果（R7-09）；
  - macOS 上传确认 UI 改读按服务商隔离状态，升级用户旧全局确认只迁移给默认服务商（R7-04）；Windows 同样改为按 `provider.Id` 隔离（R7-05）；
  - macOS 修复 `LLMDownloadManager.cancel` 跨隔离域访问 warning（R7-06）、`build.sh` 缺失 `.llm-lib.stamp` 时自动补建（R7-07）、导出总结 Markdown 保留分章页码与显式第 1 页（R7-08）；
  - Windows `JobObject` 改懒初始化容错，失败仅记 `[warn]` 不再让 LLMHelper 启动崩溃（R7-10）；补齐越界引用过滤、按请求规模自适应超时、`truncated` 截断提示、GGUF 后台导入、下载区不重叠、`设为默认` 不再强切引擎偏好、激活窗口不再重置临时选择、`ai-error.log` 改走 `AiPaths.Log` 2MB 轮转（R7-11）；
  - 双端 `o1/o3/o4` 推理模型改用 `max_completion_tokens` 且不发 `temperature`（R7-12）；
  - macOS CLI 新增 `--version` / `version` 子命令（R7-13）；`packaging/macos/Info.plist` 版本与 `VERSION` 对齐；重新生成双端安装包与 `SHA256SUMS`。
- 补充回归测试：macOS 276 项全绿（2 项本地 GGUF 集成跳过）、Windows 47 项全绿；Windows 修复发票拼版金额回归（优先读「价税合计」）。
- 已知遗留（不在本轮范围，记录于审计报告 R6 遗留项）：Windows 模型下载尚无断点续传；`R6-P2-03/12/29/34/35/37` 与 Swift 测试目标 5 处非致命编译警告仍待后续处理。

### English (`[Dual-Platform]` · GitHub issues #25–#27 features + Round 7 audit fixes)
- **AI assistant: scanned pages bypass local OCR and go straight to vision APIs (Issue #25)**: with the online API engine, opening a PDF instantly reads the text layer; pages without a text layer are rendered to JPEG and sent directly to the multimodal model (for Q&A, long-document summaries, and batch rename), with a live status hint "N scanned pages will be sent to the API as images (no OCR)". If the model rejects images (HTTP 400/422), it automatically falls back to local OCR and retries; a "Send scanned pages as images (skip OCR)" toggle lets users revert at any time.
- **Batch rename upgrade (Issue #26)**: the entry point now sits in the main toolbar next to Merge (plus the welcome-screen "Batch rename…" button); includes **9 industry presets** (invoice, contract, waybill, generic title, academic, bank receipt, medical, engineering, HR) that auto-fill the template; **AI-assisted recognition** (AI-first / AI-only / rules-only; local model or online API, with scanned pages sent as images in API mode); the default invoice template is now `{发票类型}-{发票号码}-{销售方名称}-{价税合计}元` (e.g. `专票-46566-Seller Co-19999元`, normalizing "增值税专用发票→专票" and "¥19999元→19999"); output defaults to a new "已重命名" subfolder keeping originals, with a custom directory option or in-place rename.
- **Check for updates now auto-installs (Issue #27)**: after finding a new version, an update-notes sheet appears first (release notes, asset size, with "Skip this version" / "Later" / "Download and auto-update"); after download it verifies SHA-256 and signatures (macOS mounts the DMG and checks Bundle ID + codesign; Windows checks SHA256SUMS.txt), then **replaces the app in place and relaunches** (macOS background script atomically swaps `.app`; Windows runs the installer silently or, for portable builds, replaces files via a PowerShell script while keeping `.portable`); read-only/development paths fall back to saving the package with manual instructions.
- **Round 7 audit fixes (both platforms)**:
  - Windows API config editing no longer pre-fills or reuses the old key: changing the Base URL requires re-entering the key for "List models", "Test", and "Save", and clears the old key on save (R7-01);
  - Windows inference parameters now take effect: local temperature/max tokens and API temperature/max tokens all respect user settings (R7-02);
  - Windows text extraction is a cancellable async task so Q&A/summary no longer silently drop requests (R7-03), and cancelled runs no longer overwrite output with the extractive baseline (R7-09);
  - macOS upload-confirmation UI reads per-provider state and migrates the legacy global flag only to the default provider (R7-04); Windows now also isolates confirmation per `provider.Id` (R7-05);
  - macOS fixed the cross-isolation warning in `LLMDownloadManager.cancel` (R7-06), the missing `.llm-lib.stamp` rebuild check in `build.sh` (R7-07), and summary Markdown export dropping section page numbers / explicit page 1 (R7-08);
  - Windows `JobObject` is lazily initialised with error handling (failed creation only logs `[warn]`) so LLMHelper never crashes before `Main()` (R7-10); added out-of-range citation filtering, adaptive request timeouts, `truncated` notices, background GGUF import, non-overlapping download controls, "Set default" no longer forcing the engine preference, window activation preserving temporary selection, and `ai-error.log` routed through `AiPaths.Log` 2 MB rotation (R7-11);
  - both platforms send `max_completion_tokens` and omit `temperature` for `o1/o3/o4` reasoning models (R7-12);
  - macOS CLI gained `--version` / `version` (R7-13); `packaging/macos/Info.plist` synced with `VERSION`; both platform installers and `SHA256SUMS` regenerated.
- Regression tests: macOS 276 passing (2 local-GGUF integration tests skipped), Windows 47 passing; fixed the Windows invoice-pack amount regression (prefer "价税合计").
- Known remaining items (out of scope, recorded under Round 6 leftovers in the audit report): Windows model download has no resume yet; `R6-P2-03/12/29/34/35/37` and 5 non-fatal Swift test-target warnings still pending.

## v1.1.1 — 2026-12-28

### 中文（`[双端]` · AI 助手 P0/P1 缺陷修复）
- **修复长文档 AI 总结必然失败（重要）**：约 3 万字以上的文档，分块摘要拼接后超出模型上下文，本地推理组件直接拒绝（`输入超出上下文长度`），总结**静默退回抽取式**——用户拿到一份"假总结"却无法分辨。修复后最终汇总输入受上下文预算约束，超长文档自动多轮分组压缩。已在真实 9B 模型上验证：3.4 万字文档从"必然失败"变为正常完成。
- **修复上传确认文案与实际行为不符**：原确认弹窗承诺"只发送与问题相关的文档片段，不含整份文件"，实际会把**整篇文档提取出的全部文字**发送到外部服务。现已改为如实告知（不含原始 PDF 与图片，长文档分块上传）。
- **修复更换服务商后旧 API Key 外泄**：编辑 API 配置时改 Base URL 且 Key 留空，旧服务商的 Key 会被发送到新地址。现已按地址变更强制重新填写并清除旧 Key（"获取模型列表"同样受保护）。
- **修复在线 API 硬编码 30 秒超时**：长文档总结必然超时并静默降级；现按请求规模自适应（60~600 秒）。
- **修复推理参数设置项无效**：本地模型的「温度」「最大输出 tokens」与在线 API 的「温度」「最大 tokens」共 4 个设置项此前被硬编码覆盖，滑块完全不起作用；现已生效。
- **修复「停止」按钮不生效**：停止后答案仍会被追加；现已真正取消在途任务并丢弃结果。
- **修复分块中途失败仍输出"全文总结"**：单块失败后仍按完整页数生成总结，可能让用户把只覆盖开头几段的内容当作全文结论；现记录失败块、失败过半直接放弃，并在提示词中如实告知模型。
- **修复本地模型加载超时写死 120 秒**：大模型冷盘读取 + 首次 Metal 编译常超时被误杀；现放宽到 900 秒。
- **Windows 端修复**：
  - API Key 主密钥改用 Windows DPAPI 绑定当前登录用户（此前密钥与密文同目录明文共存，加密形同虚设）；
  - 修复推理期间打开「AI 设置」/关闭窗口导致界面冻结最长 300 秒；
  - 修复下载 3GB 模型时产生约 3.8 万个进度控件导致界面卡死；
  - 修复下载失败/取消后 `.partial` 残留造成 GB 级磁盘泄漏；
  - 修复未处理异常直接导致整个应用崩溃（补全局异常兜底）；
  - 修复模型加载超时倒挂（父进程 120 秒 < 子进程 180 秒）导致的永久失败死循环；
  - llama-server 启动时启用随机 API Key 鉴权（此前本机任意进程与浏览器页面均可驱动模型）；
  - 移除发布版中残留的开发机硬编码路径。
- 补充回归测试：macOS 269 项全绿（+3）、Windows 42 项全绿（+3），含真实模型长文档端到端验证。

### English (`[Dual-Platform]` · AI assistant P0/P1 bug fixes)
- **Fixed long-document AI summary always failing (important)**: for documents over ~30k characters, the concatenated chunk summaries exceeded the model context and the local inference helper rejected the request (`input exceeds context length`), so the summary **silently fell back to extractive mode** — users got a fake summary with no way to tell. The final aggregation input is now bounded by a context budget, with automatic multi-round grouped reduction for very long documents. Verified on a real 9B model: a 34k-character document now completes instead of always failing.
- **Fixed upload confirmation text not matching actual behavior**: the dialog promised to send "only document snippets relevant to the question, not the whole file", while the implementation sent **the entire extracted text of the document**. The wording now describes the real behavior (no original PDF or images; long documents are uploaded in chunks).
- **Fixed API key leaking to a different provider**: editing a config's Base URL while leaving the key field empty sent the previous provider's key to the new endpoint. Changing the endpoint now requires re-entering the key and clears the old one (model listing is protected the same way).
- **Fixed hardcoded 30-second timeout for online APIs**: long-document summaries always timed out and silently degraded; the timeout now scales with request size (60–600 s).
- **Fixed inference parameter settings being ignored**: four settings (local temperature, local max tokens, API temperature, API max tokens) were overwritten by hardcoded values; all now take effect.
- **Fixed the "Stop" button doing nothing**: answers were still appended after stopping; in-flight tasks are now truly cancelled and results discarded.
- **Fixed partial chunk failures being presented as a "full-document summary"**: a single failed chunk still produced a summary claiming to cover the whole document; failures are now recorded, a majority failure aborts, and the prompt tells the model the coverage is incomplete.
- **Fixed hardcoded 120-second model load timeout**: large models were killed during cold-disk reads and first-time Metal shader compilation; raised to 900 s.
- **Windows fixes**:
  - The API key master key is now protected with Windows DPAPI bound to the current user (previously stored in plaintext next to the ciphertext);
  - Fixed UI freezes of up to 300 s when opening AI settings or closing the window during inference;
  - Fixed ~38k progress controls being created while downloading a 3GB model;
  - Fixed GB-scale disk leaks from `.partial` files left behind after failed or cancelled downloads;
  - Fixed unhandled exceptions crashing the whole app (added global exception handlers);
  - Fixed the inverted load timeouts (parent 120 s vs child 180 s) that caused an endless failure loop;
  - llama-server now starts with a random API key (previously any local process or browser page could drive the model);
  - Removed development-machine hardcoded paths from release builds.
- Added regression tests: macOS 269 passing (+3), Windows 42 passing (+3), including a real-model long-document end-to-end check.

## v1.1.0 — 2026-12-28

### 中文（`[双端]` · AI 助手接入本地大模型与在线 API）
- **AI 助手真正接入大模型（macOS + Windows 双端对齐）**：新增本地 GGUF 模型运行时（llama.cpp b13068，独立 Helper 进程 + Metal/CPU，空闲自动退出释放内存），把 PDF 文本层或扫描件 OCR 文本整篇喂给大模型生成「一句话总结 / 核心要点 / 分章概述 / 结论」与带页码引用（点击跳转）的问答；超长文档自动分块总结再汇总；彻底替代原先的抽取式拼凑总结。
- **首次使用引导**：首次打开 AI 助手自动弹出引导（仅一次）——可一键下载推荐本地模型（Qwen3.5-4B，约 3GB，全程离线）、或去配置在线 API、或暂不设置；**不强制安装**。
- **本地模型 / 在线 API 切换**：AI 助手顶部一键切换并选择具体模型/配置；AI 设置面板支持本地模型下载（内置 Qwen3.5-4B/4B-Q8/9B、Qwen3-4B，支持导入任意 GGUF，模型独立存于 `~/Library/Application Support/GerbeePDF/LLMModels`）、推理参数（上下文/温度/最大 tokens/GPU 层数）、内存管理、多 API 配置（OpenAI / DeepSeek / 通义千问 / 硅基流动 / 智谱 GLM / Kimi / OpenRouter / MiniMax / 本地 Ollama 预设，选中自动填 Base URL 与推荐模型；获取模型列表、测试连接、设默认；API Key 仅存系统钥匙串；首次上传确认）。
- **已移除** Apple 设备端模型（FoundationModels）与「快速抽取」用户入口，只保留本地模型与在线 API 两种引擎（内部抽取式仅作失败兜底）；文档打开即自动提取文字（文本层优先、扫描页自动 OCR），无需手动勾选或点击索引。
- CLI `gerbeepdf summary|ask` / `gerbeepdf-cli summary|ask` 新增 `--engine local|api` 与 `--model path.gguf`，安装本地模型后默认走本地大模型。
- **Windows 端对齐**：新增 Windows CPU x64 的 `LLMHelper.exe`（托管 llama.cpp `llama-server.exe`）、本地模型目录/下载/导入/推理参数/内存管理、多 API 配置与主流服务商预设（OpenAI / DeepSeek / 通义千问 / 硅基流动 / 智谱 GLM / Kimi / OpenRouter / MiniMax / Ollama）、首次使用引导、自动 OCR 文本喂给大模型总结/问答（OpenAI 兼容 + Ollama 风格响应解析）。
- 打包脚本纳入 LLMHelper 与 llama.cpp 双架构运行库（arm64+x86_64；Metal 仅 arm64），新增 `scripts/bootstrap-llm.sh` / `scripts/build-llm-helper.sh`。

### English (`[Dual-Platform]` · AI Assistant with local LLM & online API)
- **Real LLM-powered AI assistant (macOS + Windows parity)**: added a local GGUF runtime (llama.cpp b13068 helper process with Metal/CPU, auto-exit on idle) feeding the whole PDF text (text layer or vision OCR for scans) into the model to produce a structured summary (one-line summary / key points / section overview / conclusion) and grounded Q&A with clickable page citations; long documents are summarized chunk-by-chunk then merged.
- **First-run onboarding** (shown once): one-click download of the recommended local model (Qwen3.5-4B, ~3 GB, fully offline), configure an online API, or skip — local model installation is never forced.
- **Local / Online API switch** in the AI assistant header, with an AI Settings panel: local model catalog download (plus import any GGUF; stored under `~/Library/Application Support/GerbeePDF/LLMModels`), inference parameters, memory controls, and multi-provider OpenAI-compatible API configs with presets (OpenAI, DeepSeek, Qwen/DashScope, SiliconFlow, Zhipu GLM, Kimi, OpenRouter, MiniMax, local Ollama), model listing, connection test, default selection, Keychain-only API keys, and first-use upload confirmation.
- Removed the Apple FoundationModels engine and the user-facing "quick extract" mode; only local model and online API remain (extractive fallback is internal only). Documents are auto-extracted on open (text layer first, automatic OCR for scans).
- CLI `gerbeepdf summary|ask` (and Windows `gerbeepdf-cli`) adds `--engine local|api` and `--model path.gguf`.
- **Windows parity**: CPU x64 `LLMHelper.exe` hosting llama.cpp `llama-server.exe`, local model catalog/download/import/inference settings/memory controls, multi-provider OpenAI-compatible API configs with presets, first-run onboarding, automatic OCR text feeding into LLM summary/Q&A.

## v1.0.0 — 2026-12-27

### 中文（`[双端正式大版本]` · macOS Universal + Windows x64 全面齐平发布）
- **GerbeePDF 首个双端全功能 `v1.0.0` 正式版**：一次性完整交付路线图全部 23 项核心需求（macOS Universal 与 Windows x64 桌面端 + 命令行 `gerbeepdf-cli` / `gerbeepdf-cli.exe` 全面对齐），全部能力本地离线运行，不上传文档。
- **打印与版面印前（#1 / #4 / #5 / #6 / #7）**：
  - 完整打印面板与另存排版 PDF（页范围、缩放三档/自定义%、纸张、方向、四边距、份数、自动旋转）。
  - 奇偶页交错合并（双文件与单文件 `--split`、背面翻转 180°、补白/截断/报错策略）。
  - 文字转曲（Create Outlines）：转为矢量轮廓防止印刷缺字，保留图片与矢量线条，支持缺失字体策略（`abort`/`approx`/`box`/`rasterize`）、像素差校验与可选隐藏文本层。
  - 裁剪/尺寸/N 合 1/小册子全面增强：新增软裁剪（`CropBox`，保留书签）、缩放对齐/旋转、N 合 1 印前标记与 `4-up` 小册子（8 页生成 2 面 / 1 张双面纸）。
  - 出血位与裁切线（扩出血、TrimBox/BleedBox、裁切/折线/套准/色标/信息标记与标记区留白）。
- **压缩、提取与转换（#3 / #9 / #11 / #12 / #20）**：
  - 精确目标体积求解器（连续二分调节 DPI 与 JPEG 质量，±2% 或严格 ≤ 目标，支持保留文本层与取消）。
  - 增强型内嵌图片提取（原样导出 JPEG、PNG/JPG/TIFF 重编码、保留透明通道、去重并记录全部页码、`/Do` 引用检测与跳过未引用对象）。
  - 结构化导出 Markdown（标题/段落/列表/代码/表格、MD/HTML/纯文本表格、页码注释）。
  - 表格与键值结构化导出（跨页合并、CSV UTF-8 BOM、Excel XML `.xls`、JSON，支持发票/合同/运单键值规则）。
  - PDF 深度诊断与修复（仅诊断模式、xref 流/对象流/增量更新/对象计数与 JSON 报告）。
- **签章、发票、书签与自动化（#2 / #8 / #10 / #15 / #16 / #17 / #18 / #19 / #21）**：
  - 骑缝章（跨页切分透明章图盖装订边）与批量盖章（多文件九宫格/绝对坐标/关键词定位，单文件失败不影响其余）。
  - 发票识别与拼版（识别号码/日期/金额，裁白边、排序、合计页脚与 2/4/6/8 张拼版）。
  - 书签无损写入、目录页自动解析与导入导出（TXT/CSV）。
  - 按内文规则批量重命名与按外部 CSV/TSV 清单批量改名（UTF-8/GBK 自动识别、预览与撤销）。
  - 批量工作流（高级）：内置模板、JSON 流水线、多文件并发、失败重试、试运行预览、22 种步骤与临时文件原子替换保护源文件；修复 Windows CLI `workflow --out` 与源文件同目录时误移动源文件的问题。
  - 增强对比 PDF、导入转 PDF、拍平批注表单、颜色与色域（保持矢量灰度/二值化/仅背景反色）、印前处理链与元数据编辑。
- **AI 助手与外观体验（#13 / #14）**：
  - 本地优先 AI 助手（文档内问答附页码引用与拒答、摘要、智能目录写入书签；macOS 26+ 可用设备端 FoundationModels，Windows 与其他环境使用本地抽取式引擎，外部 API 默认关闭且需显式授权）。
  - 暗黑模式与非破坏性 PDF 页面显示滤镜（原样/反色/灰度/纸张灰，启动时自动恢复已保存主题，缩略图/导出/打印保持原色）。
- 统一双端版本号 `v1.0.0`（macOS Build 12），同步发布 `GerbeePDF-macOS-Universal.dmg`、`GerbeePDF-Windows-x64-Setup.exe`、`GerbeePDF-Windows-x64-Portable.zip` 与统一 `SHA256SUMS.txt`。

### English (`[Major Dual-Platform Release]` · macOS Universal + Windows x64)
- **First full-parity dual-platform `v1.0.0` release**: ships all 23 roadmap features across macOS Universal and Windows x64 desktop apps plus `gerbeepdf-cli` / `gerbeepdf-cli.exe`, running offline and locally without uploading user files.
- **Printing & Prepress (#1 / #4 / #5 / #6 / #7)**:
  - Print preparation & Save-as-PDF (page ranges, fit/width/actual/custom scale, paper sizes, orientation, margins, copies, auto-rotate).
  - Odd/even interleave merge (dual-file and single-file `--split`, 180° flip-back, pad/truncate/error handling).
  - Text to vector outlines (Create Outlines) with missing-font policies (`abort`/`approx`/`box`/`rasterize`), pixel-diff verification, and optional invisible text layer.
  - Upgraded crop (soft `CropBox` preserving bookmarks), resize (fit/align/rotate), N-up marks, and `4-up` booklet imposition (8 pages → 2 faces / 1 duplex sheet).
  - Bleed & prepress marks (extend/marks modes, TrimBox/BleedBox, crop/fold/register/colorbar/info marks with mark-area padding).
- **Compression, Extraction & Conversion (#3 / #9 / #11 / #12 / #20)**:
  - Exact target file-size solver (binary search over DPI & JPEG quality, ±2% tolerance or strict-below, optional text layer).
  - Enhanced embedded image extractor (original JPEG passthrough, PNG/JPG/TIFF, alpha preservation, dedup tracking all pages, `/Do` reachability & skip-unused).
  - Structured Markdown export (headings/paragraphs/lists/code/tables, MD/HTML/plain tables, page comments).
  - Table & key-value export (cross-page merge, UTF-8 BOM CSV, SpreadsheetML `.xls`, JSON for invoice/contract/waybill).
  - PDF diagnostics & repair (`--diagnose-only`, xref/ObjStm/incremental checks, JSON report).
- **Stamping, Invoices, Bookmarks & Automation (#2 / #8 / #10 / #15 / #16 / #17 / #18 / #19 / #21)**:
  - Straddle seal (cross-page edge splitting) & batch stamping (9-grid/rect/keyword positioning with continue-on-error).
  - Invoice recognition & packing (number/date/amount parsing, whitespace trimming, sorting, summary totals, 2/4/6/8-up).
  - Lossless bookmark writing, TOC parsing, and TXT/CSV import/export.
  - Content-based & CSV/TSV list-based batch renaming (UTF-8/GBK auto-detect, preview, undo log).
  - Advanced batch workflows (templates, JSON pipelines, concurrency, retry, dry-run, 22 step types, atomic temp-file replacement protecting sources); fixed Windows CLI `workflow --out` moving the source file when placed in the same directory.
  - Upgraded PDF compare, import-to-PDF, flatten, color conversion (vector grayscale/binarize/background-only invert), prepress chain, and metadata editing.
- **AI Assistant & Appearance (#13 / #14)**:
  - Local-first AI assistant (grounded Q&A with page citations & refusal, summary, smart TOC to bookmarks; optional external OpenAI-compatible API disabled by default).
  - Dark mode & non-destructive PDF display filters (original/inverted/grayscale/paper gray), restoring saved theme at startup while keeping thumbnails/export/print untouched.
- Unified version `v1.0.0` (macOS Build 12) publishing `GerbeePDF-macOS-Universal.dmg`, `GerbeePDF-Windows-x64-Setup.exe`, `GerbeePDF-Windows-x64-Portable.zip`, and combined `SHA256SUMS.txt`.

## v0.4.0 — 2026-12-26

### 中文（`[双端功能齐平]` · macOS Universal + Windows x64 同步发布）
- **Windows x64 桌面端全面对齐 macOS 最新基础与高阶交互能力**：
  - **仿 Adobe Acrobat 页间横线与拖入 PDF / 图片直接插页**：左侧缩略图栏页间常驻细横线分隔；将外部 PDF 或图片从资源管理器拖入左侧缩略图栏或「组织」网格任意位置（包括第 1/2 页间或底部空白区），蓝色插入线精准高亮并就地插入页面（支持 25 步 `Ctrl+Z` 撤销与 `Ctrl+S` 保存）。
  - **拖出页面到任意位置快捷提取 PDF**：从左侧缩略图栏或「组织」网格直接将单页或多选页面拖到桌面、资源管理器、微信或浏览器，立即生成独立提取的 PDF（如 `文档-第2页.pdf` / `文档-第1-3,5页.pdf`），不影响原文档。
  - **左侧缩略图与「组织」网格支持 `Ctrl+单击` / `Shift+单击` 多选及批量操作**：侧栏多选时保持阅读模式并实时同步滚动；多选状态下拖动可整批重排/拖出提取，右键菜单同步按已选页面执行批量旋转、提取与删除。
  - **突破窗口宽度限制，新增最高 6400% 无级放大与抓手平移**：Windows 阅读区支持 `5%–6400%` 无级缩放（预设百分比下拉 / `Ctrl++` / `Ctrl+-` / `Ctrl+0` / `Ctrl+9` 适合页面 / `Ctrl` 或 `Alt` + 滚轮指针居中缩放），并新增顶栏「抓手」工具 / `空格+拖动` / 鼠标中键拖动画布。
  - **新增交互式「编辑 PDF 文字」与 Windows 系统/近似字体匹配（`Ctrl+Shift+E`）**：顶栏点击「编辑文字」或按 `Ctrl+Shift+E` 进入就地文字编辑，自动提取页面文本行与 PDF 原字体特征（剥离 `ABCDEF+` 子集前缀），智能命中已安装 Windows TrueType 系统字体（「完美匹配」）或推荐最接近的 CJK/衬线/无衬线/等宽近似字体（「近似匹配」），支持移动/拉宽文本框、添加文字框、切换系统字体、B/I 粗斜体、字号、轻量无阻塞颜色色板、自动采样背景遮盖及「清除旧字底稿」防搜索残留。
- 统一双端版本号为 `v0.4.0`（macOS Build 11），同步提供 `GerbeePDF-macOS-Universal.dmg`、`GerbeePDF-Windows-x64-Setup.exe`、`GerbeePDF-Windows-x64-Portable.zip` 与统一 `SHA256SUMS.txt`。

### English (`[Dual-Platform Parity]` · macOS Universal + Windows x64)
- **Full Windows x64 parity with all recent macOS core & advanced interactions**:
  - **Adobe Acrobat-style inter-page dividers & drag-in PDF/image insertion**: permanent subtle horizontal lines appear between adjacent sidebar thumbnails; dragging external PDFs or images from Explorer into any slot in the thumbnail sidebar or Organizer grid highlights a live blue insertion bar and inserts pages at that exact position (`Ctrl+Z` undo / `Ctrl+S` save).
  - **Drag pages out anywhere to extract standalone PDFs**: drag single or multi-selected pages from the sidebar or Organizer grid directly onto Desktop, Explorer folders, chat apps, or browsers to extract clean `.pdf` files (`name-第2页.pdf` / `name-第1-3,5页.pdf`) without modifying the open document.
  - **`Ctrl`-click / `Shift`-click multi-selection & batch actions**: multi-selecting in the thumbnail sidebar keeps Reading mode intact while syncing scroll; drag-reorder, drag-extract, and context menus act on all selected pages together.
  - **Up to 6400% zoom & hand panning**: unlocked `5%–6400%` continuous zooming via the top bar preset menu, `Ctrl++` / `Ctrl+-` / `Ctrl+0` / `Ctrl+9` (Fit Page), and `Ctrl`/`Alt` + wheel pointer-centered zoom, alongside the Hand Pan button, `Space`-drag, and middle-mouse canvas panning.
  - **Interactive PDF Text Editor with exact & approximate Windows system font matching (`Ctrl+Shift+E`)**: click "编辑文字" or press `Ctrl+Shift+E` to edit PDF lines in-place, move/resize frames, or add new text boxes; extracts raw PDF fonts & descriptor traits to match installed Windows TrueType fonts ("Exact Match") or substitute closest CJK/serif/sans/mono & bold/italic variants ("Approximate Match"), complete with font/B/I/size selectors, non-blocking swatch/RGB color popover, sampled background masking, and "清除旧字底稿" mode.
- Unified version `v0.4.0` (macOS Build 11) releasing `GerbeePDF-macOS-Universal.dmg`, `GerbeePDF-Windows-x64-Setup.exe`, `GerbeePDF-Windows-x64-Portable.zip`, and combined `SHA256SUMS.txt`.

## v0.3.6 — 2026-12-26

### 中文（`[仅 macOS]` · Windows 用户可跳过本版）
- **新增仿 Adobe Acrobat 页间横线与拖入 PDF / 图片插入页面**：左侧缩略图栏每两页之间常驻清晰横线分隔；将外部 PDF 或图片（JPG / PNG / HEIC / TIFF / BMP / GIF / WebP）直接拖入左侧缩略图栏或「组织」网格任意位置（含第 1/2 页间横线、某页下半区或底部空白区），高亮蓝色插入线精准指示落点并在该位置展开插入页面（支持 `⌘Z` 撤销与 `⌘S` 保存）。
- **新增拖出页面到任意位置快捷提取 PDF**：从左侧缩略图栏或「组织」网格直接把单页或多选页面拖到桌面、访达文件夹、邮件、微信、浏览器或其它应用中，松手即按页码生成并提取为独立 PDF（如 `文档-第2页.pdf` / `文档-第1,3-5页.pdf`），不影响原文档。
- **突破窗口宽度限制，新增最高 6400% 无级放大与抓手平移**：修复阅读区此前只能跟随机身窗口大小放大的问题，现支持 `5%–6400%` 缩放（顶栏 `- / 百分比下拉 / +`、`⌘+` / `⌘-` / `⌘0` / `⌘9`、`⌘` 或 `⌥` + 滚轮指针居中缩放及触控板捏合），并支持抓手模式 / 空格+拖动 / 鼠标中键拖动画布查看小字。
- **新增交互式「编辑 PDF 文字」与系统/近似字体匹配（`⇧⌘E`）**：点击顶栏「编辑文字」即可点选页面任意文本行原地修改、拖拽移位、加宽换行或「添加文字」；自动读取 PDF 底层 `BaseFont` 与字型特征（剥离 `ABCDEF+` 子集前缀），系统已安装时精确命中（显示「完美匹配」），系统未安装时按 CJK/衬线/无衬线/等宽/粗斜体智能推荐最接近的系统字体（显示「近似匹配」），并支持自由切换系统字体、字号、粗斜体、颜色、自动采样底色遮盖及「清除旧字底稿」防搜索残留，修改走会话暂存 + `⌘Z` 撤销 + `⌘S` 保存。
- **优化页面多选与右键批量操作（⌘ / ⇧）**：在左侧缩略图栏按住 `⌘` 加选/减选或 `⇧` 连续选中时保持当前阅读视图不被强制切走，并实时同步滚动；缩略图与组织网格右键菜单（旋转、提取、删除）与拖拽调序/拖出自动作用于全部已选页面。
- 版本号 `v0.3.6`（Build 10），仅 macOS 变更。

### English (`[macOS only]` · Windows users can skip)
- **Adobe Acrobat-style inter-page dividers & drag-in PDF/image insertion**: thumbnail rows now display horizontal divider lines between pages (e.g. between pages 1 and 2); drag external PDFs or images into any slot in the thumbnail sidebar or Organizer grid (including below the last page) with a live blue insertion bar and full `⌘Z` undo / `⌘S` save support.
- **Drag pages out anywhere to extract PDFs**: drag single or multi-selected pages from the thumbnail sidebar or Organizer grid directly onto the Desktop, Finder folders, Mail, browsers, or any other app to instantly extract those pages as a standalone PDF (`name-第2页.pdf` / `name-第1,3-5页.pdf`) without modifying the open document.
- **Up to 6400% zoom & hand panning**: removed the viewport-bound feeling by unlocking `5%–6400%` zooming via header zoom controls (`- / % menu / +`), keyboard shortcuts (`⌘+` / `⌘-` / `⌘0` / `⌘9`), `⌘`/`⌥` + scroll wheel cursor-centered zoom, horizontal/vertical scrollbars, and hand-tool / `Space`-drag / middle-mouse panning.
- **Interactive PDF Text Editor with exact & approximate system font matching (`⇧⌘E`)**: click "编辑文字" to edit existing PDF text lines in-place, move/resize blocks, or add new text boxes; inspects raw PDF `BaseFont` & font descriptor traits, matching installed system fonts ("Exact Match") or selecting the closest installed CJK/serif/sans/monospace & weight/italic substitute ("Approximate Match"), with full font/style/size/color/background controls and `⌘Z` undo / `⌘S` save.
- **Refined `⌘`-click / `⇧`-click multi-selection & batch actions**: multi-selecting in the thumbnail sidebar keeps Reading mode intact while syncing scroll position; context menus and drag-reorder/drag-extract act on all selected pages together.
- Version `v0.3.6` (Build 10); macOS-only changes.

## v0.3.5 — 2026-12-26

### 中文（`[双端功能齐平]` · macOS + Windows x64 同步发布）
- **支持拖拽调换页面顺序与「组织」多列网格视图**：左侧缩略图栏与「组织」主工作区均支持直接按住页面拖动调整顺序（带蓝色插入线提示），右键同步支持「上移一页 / 下移一页 / 提取此页」，「组织」网格支持多选批量旋转、提取、删除与双击返回阅读。
- **全面改为「会话暂存编辑 + 25 步 `⌘Z` 撤销 / `⇧⌘Z` 重做」工作流**：拖拽调序、删页、旋转、压缩、水印、页眉页脚、书签、批注、裁剪、改页面尺寸、N 合 1、小册子、海报分块、拆半、涂黑、填表盖章、拍平、色彩、编辑属性、OCR 与纯 PDF 工作流均先暂存于会话快照，不再在原目录散落一堆中间文件；随时 `⌘Z` 撤销 / `⇧⌘Z` 重做，编辑完毕后按 `⌘S` 保存或 `⇧⌘S` 另存为；关闭或退出前若有未保存更改会弹窗提醒。
- **修复原生全屏显示与台前调度适配**：显式启用 macOS 15+ SwiftUI 单例 `Window` 的原生全屏能力与 `NSWindow` 全屏标志，点击绿灯按钮或按 `⌃⌘F` 均可正常进入/退出全屏；优化最小窗口尺寸并自动收回溢出边缘。
- **修复「更多」面板底部功能被遮挡**：重构为固定顶/底栏 + 4 列分组可滚动面板，完整展示全部 25 项工具与「关闭」按钮。
- **新增左下角当前页尺寸浮层（仿 Adobe Acrobat）**：鼠标移至阅读区左下角自动弹出高对比度尺寸浮层，显示毫米（mm）、纸型方向徽标（如 `A4 纵向`）、点（pt）、英寸（in）、页码与缩放比例，支持旋转页与 CropBox。
- **「拆分 PDF」改为自选输出目录**：点击后弹出目录选择器，默认勾选在所选目录下新建独立子文件夹防止文件散落，完成后自动在访达打开结果目录；提取页面、加密/解密同步改为弹出保存面板自选去向。
- **修复 Markdown 导入段落样式范围与 macOS 15 兼容**：修复引用段距与 `paragraphStyle` 覆盖换行符问题。
- **Windows x64 完整桌面客户端与命令行工具全面齐平 macOS v0.3.5**：基于 `.NET 8 + WPF + WPF-UI + PDFiumCore + PDFsharp-WPF 6.2.4 (MIT) + PdfPig + Windows.Media.Ocr` 完整交付全部 12 类能力（阅读/缩略图拖拽调序/组织多列网格/全文搜索高亮/左下角尺寸浮层/F11 全屏/25 步 `Ctrl+Z` 撤销重做与会话暂存/25 项可滚动工具面板/拆分自选目录/N 合 1 拼版打印/离线 OCR/真涂黑/导入转 PDF/导出 Word/批量工作流/全部 29 条 `gerbeepdf-cli.exe` 命令/免管理员 HKCU 四项资源管理器右键菜单与 GitHub 更新下载器），并在 Windows 11 实机通过全量回归与桌面实测打包为 `GerbeePDF-Windows-x64-Setup.exe` 与 `GerbeePDF-Windows-x64-Portable.zip`。
- 统一版本号 `v0.3.5`（macOS Build 9），附统一双端 `SHA256SUMS.txt`。

### English (`[Dual-Platform Parity]` · macOS + Windows x64)
- **Drag-and-drop page reordering & multi-column Organizer grid**: drag pages directly in both the thumbnail sidebar and the new Organizer grid view (with live drop indicator), plus context-menu move up/down/extract, batch rotate/extract/delete, and double-click to return to Reader mode.
- **Session-staged editing with 25-step Undo (`⌘Z`) / Redo (`⇧⌘Z`)**: in-place editing actions (reorder, delete, rotate, compress, watermark, header/footer, bookmarks, annotations, crop, resize, N-up, booklet, poster, halve, redact, forms/stamps, flatten, color, metadata, OCR, and PDF workflows) now stage into immutable session snapshots instead of cluttering the source folder with intermediate files. Undo (`⌘Z`) and Redo (`⇧⌘Z`) work across every step (while preserving text-field undo), save explicitly with `⌘S` / `⇧⌘S`, and prompt on unsaved changes before quitting or switching files.
- **Fixed native Full Screen & Stage Manager window fit**: explicitly enabled `.windowFullScreenBehavior(.enabled)` (macOS 15+) and `.fullScreenPrimary` on the singleton main `Window` so both the green traffic-light button and `⌃⌘F` enter/exit full screen reliably; clamped right/bottom overflow under Stage Manager.
- **Fixed clipped bottom tools in “More” sheet**: redesigned as a scrollable 4-column categorized grid (`700 × 560`) with pinned header and Close button so all 25 tools remain accessible on every screen height.
- **Added Adobe-style bottom-left page dimensions HUD**: hovering the bottom-left corner of the PDF canvas reveals a high-contrast floating badge showing mm, standard paper & orientation (e.g., `A4 纵向`), pt, inches, page number, and zoom scale (respecting CropBox and page rotation).
- **Folder picker for “Split PDF”**: splitting now prompts for an output directory (with an optional dedicated subfolder checked by default to prevent scattered files) and opens the folder upon completion; Extract Pages and Encrypt/Decrypt now prompt for save locations as well.
- **Fixed Markdown import paragraph spacing & macOS 15 compatibility**: ensured `NSParagraphStyle` covers trailing newlines and added blockquote paragraph spacing.
- **Full Windows x64 desktop & CLI parity with macOS v0.3.5**: powered by `.NET 8 + WPF + WPF-UI + PDFiumCore + PDFsharp-WPF 6.2.4 (MIT) + PdfPig + Windows.Media.Ocr`, delivering all 12 capability categories (PDFium reader, drag-to-reorder thumbnails & Organizer grid, live search highlights, Adobe-style bottom-left page dimensions HUD, F11 full screen, 25-step `Ctrl+Z`/`Ctrl+Shift+Z` session-staged undo/redo, scrollable 25-tool More dialog, Split folder picker, standard & N-up printing, offline Windows OCR, true redaction, document import/Word export, batch workflows, all 29 `gerbeepdf-cli.exe` commands, UAC-free HKCU 4-action Explorer context menu, and Windows-only GitHub updater), tested and packaged on Windows 11 as `GerbeePDF-Windows-x64-Setup.exe` and `GerbeePDF-Windows-x64-Portable.zip`.
- Unified version `v0.3.5` (macOS Build 9) with a combined dual-platform `SHA256SUMS.txt`.

## v0.3.4 — 2026-12-26

### 中文
- **修复水印透明度被双重叠加衰减**：此前颜色 Alpha 与绘制上下文 Alpha 相乘导致实际透明度变成设定值的平方（25% 仅剩 6.25%），现统一由绘制上下文控制透明度，效果与滑块一致。
- **修复「修改页面尺寸」选「保持当前尺寸」必报错及自定义横向尺寸被翻转**：支持 `.original` 按每页原尺寸处理，显式横/纵向按长短边归一化不再盲目交换宽高。
- **修复「一页拆两半」上下横切页序颠倒**：横切改为先输出上半页、再输出下半页，符合正常阅读顺序。
- **修复混拖 Markdown/Word 合并时默认落进系统临时目录**：记录原始源文件所在目录，默认合并产物直接保存在原文件旁，不再埋进临时目录。
- **修复检查更新下载流程与 CLI 参数解析**：更新下载新增 HTTP 2xx 校验、取消下载不再误报失败并释放会话；CLI `images` 补齐 `--transparent` / `--grayscale` 布尔开关白名单，不再误吞 `--out`。
- **补齐加密与体验边界**：仅所有者密码加密 PDF 可直接写书签；损坏加密 PDF 重建 xref 时先校验密码；非阅读态打印直接复用已解锁文档；修复导入分页 UTF-16 越界、工作流导出 RTF 防重名、拖放保序、主窗口最小化后打开文件自动恢复等细节。
- 版本号 `v0.3.4`（Build 8），主 App 与 Finder 扩展同步。

### English
- **Fixed watermark opacity being applied twice (squared)**: previously both the text color alpha and graphics context alpha were set to `opacity`, reducing 25% opacity to 6.25%; opacity is now applied once via the graphics context.
- **Fixed “Change Page Size” failing on “Keep Current Size” and flipping custom landscape dimensions**: `.original` now preserves each page's own size, and explicit portrait/landscape orientation normalizes by short/long sides instead of blindly swapping width and height.
- **Fixed horizontal “Halve Pages” outputting bottom half before top half**: horizontal halving now outputs the top half as page 1 and the bottom half as page 2 in natural reading order.
- **Fixed merged output landing in the system temporary folder when merging converted Markdown/Word files first**: the original source directory is preserved as the default output directory.
- **Fixed update downloader and CLI flag parsing**: update downloads now verify HTTP 2xx responses, ignore user-initiated cancellations instead of showing an error, and invalidate finished sessions; CLI `images` adds `--transparent` and `--grayscale` to `booleanSwitches` so `--out` is no longer consumed.
- **Hardened encryption and edge cases**: owner-password-only PDFs can now write bookmarks without prompting for a user password; xref-rebuilt repair unlocks encrypted PDFs before redrawing; printing falls back to the unlocked document; fixed UTF-16 fallback slicing in import pagination, unique naming for workflow RTF exports, ordered drag-and-drop, and restoring minimized windows on file open.
- Version bumped to `v0.3.4` (Build 8), main App and Finder extension stay in sync.

## v0.3.3 — 2026-12-26

### 中文
- **修复通过「打开方式 / `open -a` / 访达多选」打开文件时每次多弹出一个窗口**：主场景由 `WindowGroup` 改为单窗口 `Window`；文件打开回调二次去重，并在 150ms 内合并同批到达的 URL，多选文件稳定弹出预填好的合并面板（含 Markdown/HTML/Word 先转 PDF），不再产生重复窗口或重复弹窗。
- **修复多文件打开时合并面板只收到最后一个文件**：移除会截走文件 URL 的 `onOpenURL` 修饰器，统一由 `NSApplicationDelegate.application(_:open:)` 分发文件 URL 与 `gerbeepdf://` 扩展回调。
- 版本号 `v0.3.3`（Build 7），主 App 与 Finder 扩展同步。

### English
- **Fixed an extra window appearing every time a file is opened via Finder “Open With”, `open -a`, or a multi-file selection**: the main scene is now a single-window `Window` instead of `WindowGroup`; file-open callbacks are de-duplicated and URLs arriving within 150 ms are coalesced into one batch, so multi-file opens reliably bring up the pre-filled merge sheet (converting Markdown/HTML/Word to PDF first) with no duplicate windows or sheets.
- **Fixed the merge sheet receiving only the last file when opening multiple files at once**: removed the `onOpenURL` modifier that swallowed file URLs; file URLs and Finder-extension `gerbeepdf://` callbacks are now both routed through `NSApplicationDelegate.application(_:open:)`.
- Version bumped to `v0.3.3` (Build 7), main App and Finder extension stay in sync.

## v0.3.2 — 2026-12-26

### 中文
- **修复加密 PDF 保版面导出 Word 必报「LibreOffice 未能生成 DOCX 文件」**：加密输入会先临时解密为 `input.pdf` 再交给 LibreOffice，产物实际名为 `input.docx`；查找产物改为按实际传入的文件名（`inputURL`）推算，不再误用原始文件名。
- **新增回归测试**：`WordExporter.producedDocxURL` 路径校验、加密 PDF 可编辑导出、以及用桩脚本模拟 LibreOffice 的加密 PDF 保版面导出全链路测试。
- 版本号 `v0.3.2`（Build 6），主 App 与 Finder 扩展同步。

### English
- **Fixed layout-preserving Word export failing with “LibreOffice did not produce a DOCX” for encrypted PDFs**: an encrypted input is temporarily decrypted to `input.pdf` before conversion, so LibreOffice actually writes `input.docx`; the produced file is now resolved from the actual input passed to LibreOffice (`inputURL`) instead of the original file name.
- **Added regression tests**: `WordExporter.producedDocxURL` path check, encrypted editable export, and a stub-converter full-pipeline test for layout-preserving export of encrypted PDFs.
- Version bumped to `v0.3.2` (Build 6), main App and Finder extension stay in sync.

## v0.3.1 — 2026-12-25

### 中文
- **修复「导出 Word」完成后误把 `.rtf` / `.docx` 当 PDF 打开并报错**：完成后改为在访达中定位输出文件并交给系统默认应用打开。
- **修复栅格化压缩保留文本层在旋转页 / 非零原点页文字丢失**：隐藏文字按页面 `/Rotate` 角度与 `MediaBox` 原点一起旋转平移，文字位置与原页对齐；回归测试改为直接调用 `rasterizeCompress` 覆盖 `/Rotate 0/90/180/270` 与非零原点页，不再被「小文件原样拷贝」兜底掩盖。
- **修复加密 PDF 链路残余断点**：批量工作流、对比 PDF 补齐密码传递（对比左右文档可各用一个密码）；修复 PDF 对未解锁的加密文件先要求密码，不再静默产出空白文档；清理元数据 / 编辑文档属性 / 工作流 / 对比等面板重开带密码的产物时自动带入密码；保版面导出的临时解密改用逐页重建，不再保留加密标记。
- **修复导出图片防重名**：改为在用户选择的导出目录内逐文件防重名（`*-003.png` → `*-003-2.png`），单页导出、Finder 右键导出（自动用 `<名称>-图片-2` 新目录）与提取内嵌图片均不再覆盖旧图。
- **修复 OCR 质量与体积**：生成可搜索 PDF 每页只渲染一次；位图以 JPEG（`DCTDecode`）嵌入，体积大幅下降；无效语言代码直接报错而不是静默产出零文本层；纠正了侧向/倒置页面纠偏时的图像旋转方向，页面图像与隐藏文字框同步摆正。
- **补齐搜索快捷键与性能**：`⌘G` / `⇧⌘G` 在匹配项间前后跳转；切换命中改为用记录的页内 UTF-16 范围在单页直接构造选区，不再在主线程重搜整本 PDF。
- **合并面板拖放边界**：面板已打开时再拖入文件会追加到列表；混拖 Word/HTML/Markdown 等多文件时先转成 PDF 再合并，不支持的文件跳过并提示。
- **其他**：复用共享 `CIContext`；EXIF 1~8 测试增加红块严格位于左上象限的断言；测试消除 `Drawing a PDFPage when its PDFDocument is nil` 警告；编译零警告。
- 版本号 `v0.3.1`（Build 5），主 App 与 Finder 扩展版本同步。

### English
- **Fixed Word export opening the `.rtf` / `.docx` output as a PDF and erroring**: on success it now reveals the output in Finder and opens it with the system default app.
- **Fixed rasterized compression losing its text layer on rotated / offset-origin pages**: invisible text now follows the page `/Rotate` angle and `MediaBox` origin so it lines up with the original page; regression tests now call `rasterizeCompress` directly across `/Rotate 0/90/180/270` and offset-origin pages instead of being masked by the “copy original if not smaller” fallback.
- **Fixed remaining encrypted-PDF gaps**: batch workflow and PDF compare now pass passwords through (compare accepts separate passwords for each side); Repair asks for a password on locked files instead of silently writing a blank document; sheets that reopen password-protected outputs (clean metadata, edit metadata, workflow, compare, etc.) carry the password; the layout-preserving export temp-decrypt path rebuilds pages so encryption flags are gone.
- **Fixed export-image collision handling**: collision-safe naming now runs inside the user-chosen output directory per file (`*-003.png` → `*-003-2.png`), covering single-page export, Finder export (new `<name>-图片-2` directory) and embedded-image extraction.
- **Fixed OCR quality and file size**: “make searchable PDF” renders each page once; bitmaps are embedded as JPEG (`DCTDecode`), shrinking output dramatically; unsupported language codes now raise an error instead of silently producing a text-less PDF; corrected the rotation direction when straightening sideways/upside-down pages so the page image and the hidden text layer stay aligned.
- **Search shortcuts and performance**: `⌘G` / `⇧⌘G` jump between matches; switching hits builds the selection on the single page from the stored UTF-16 range instead of re-running a whole-document search on the main thread.
- **Merge sheet drag-and-drop edge cases**: dropping files while the sheet is already open appends them; mixed drops with Word/HTML/Markdown convert those to PDF first and skip unsupported files with a notice.
- **Other**: shared `CIContext`; EXIF 1–8 test now asserts the red block sits strictly in the top-left quadrant; eliminated the `Drawing a PDFPage when its PDFDocument is nil` test warning; zero compiler warnings.
- Version bumped to `v0.3.1` (Build 5), main App and Finder extension stay in sync.

## v0.3.0 — 2026-12-25

### 中文
- **修复「更多」文档工具面板完全无法打开**：补绑 `MetadataSheet` 的 `.sheet`，并在打开子工具前先关闭父弹窗，25 个文档工具入口全部恢复。
- **加密 PDF 全链路修复**：冷启动打开加密 PDF 弹出密码框；触发密码时不再改写当前文档路径（`⌘S` 不会覆盖毁坏加密文件）；解锁后保存密码供所有工具复用；`compose` 与删除/旋转/提取/重排补齐密码参数，合并/拆分加密 PDF 正常。
- **离线 OCR 修复**：生成可搜索 PDF 真正调用 Vision 识别并按识别框写入不可见文字层；提取文本不再关闭弹窗丢结果，支持复制文本与导出 TXT。
- **签章 / 水印 / 页眉页脚改为 CoreGraphics 写入页面内容流**：透明通道保留、居中斜向水印真正旋转、不可被阅读器一键删除；高亮批注坐标修正为局部坐标；批注面板补齐「自由文本」并在完成后自动打开带批注的新文件。
- **崩溃与覆盖修复**：统一页码范围解析（逆序/非法范围返回友好错误，不再触发 Swift Range 崩溃）；拆分与导出图片自动防重名。
- **图像与页面方向修复**：EXIF Orientation 1~8（iPhone 竖拍）改用 CoreImage 原生方向烘焙；带 `/Rotate` 或非零 MediaBox 原点的页面在导出图片、压缩、OCR、涂黑时按显示尺寸建画布，不再裁切；书签/修复保留页面旋转。
- **体验修复**：缩略图切换文档/旋转/删页后即时刷新；全文搜索自动跳转并支持上下切换与同页多处命中；导出图片「透明背景」真正生效且灰度+透明不变黑；导出 Word 保存类型随策略切换并修复 LibreOffice 误报；无损压缩不再有损重编码，栅格化压缩保留隐藏文本层并逐页流式处理防 OOM；Finder 右键请求按 ID 去重、多选全部处理；设置页「更新」显示完整检查/下载状态；CLI 全命令支持 `--password`、`--landscape` 生效、`headerfooter` 保留空段、`--` 开头的文本不再被吞；修复打包脚本版本号替换、Quick Action 脚本注入与多选问题。
- 版本号 `v0.3.0`（Build 4），主 App 与 Finder 扩展版本同步。

### English
- **Fixed the “More” document-tools sheet not opening at all**: bound the missing `MetadataSheet` `.sheet` and close the parent sheet before opening a sub-tool — all 25 tool entries work again.
- **Encrypted PDF end-to-end fixes**: cold-start encrypted PDFs now show the password prompt; requesting a password no longer rewrites the current document URL (so `⌘S` can no longer overwrite/corrupt the encrypted file); the unlocked password is retained for all tools; `compose` and delete/rotate/extract/reorder accept passwords so merging/splitting encrypted PDFs works.
- **Offline OCR fixes**: “Make searchable PDF” now actually runs Vision OCR and writes invisible text aligned to recognition boxes; “Extract text” no longer closes the sheet and loses the result — copy and export TXT are available.
- **Stamps / watermark / header-footer write into page content via CoreGraphics**: alpha preserved, centered diagonal watermark actually rotates, not deletable with one click; highlight annotation uses local quad-point coordinates; annotation sheet adds Free Text and reopens the annotated file automatically.
- **Crash & overwrite fixes**: unified page-range parsing (reversed/invalid ranges return a friendly error instead of a Swift Range crash); split and image export use collision-safe naming.
- **Image & page orientation fixes**: EXIF Orientation 1–8 (iPhone portrait) uses native CoreImage orientation baking; `/Rotate` and non-zero MediaBox origin pages build canvases from display size in image export, compression, OCR and redaction (no clipping); bookmarks/repair preserve page rotation.
- **UX fixes**: thumbnails refresh on document switch/rotate/delete; full-text search jumps automatically and supports prev/next plus multiple hits per page; Export Images “transparent background” actually works and grayscale+transparent keeps alpha; Word export save type follows strategy and LibreOffice false-negative is fixed; lossless compression no longer re-encodes lossily, raster compression keeps a hidden text layer and streams page-by-page to avoid OOM; Finder requests deduplicate by ID and process all selected files; Settings → Updates shows full check/download states; CLI supports `--password` on all commands, `--landscape` works, `headerfooter` keeps empty segments and `--`-prefixed text is not swallowed; packaging version replacement and Quick Action injection/multi-select issues fixed.
- Version bumped to `v0.3.0` (Build 4), main App and Finder extension stay in sync.

## v0.2.1 — 2026-12-25

### 中文
- **修复侧边栏右键「旋转 90°」看不到效果**：旋转/删页/提取后自动打开生成的新文件并保持当前页位置（此前只写新文件，界面仍显示旧文档，看起来像没反应）。
- **新增保存与另存为**：`⌘S` 保存（写回当前文件）、`⇧⌘S` 另存为；加密文档与临时转换文档自动走另存为；「文件」菜单新增对应菜单项。
- **修复最小化后 Dock 点击不弹出窗口**：`applicationShouldHandleReopen` 会恢复最小化/隐藏窗口；新增窗口离屏自愈（窗口完全在屏幕外或尺寸异常时自动居中恢复）。
- **修复系统「打开方式 / open -a 带文件 / 拖到 Dock」不打开文件**：`onOpenURL` 现在分发 `file://` 到打开逻辑（此前只处理 `gerbeepdf://`），并支持直接把 HTML / Word / RTF / 文本 / Markdown 自动转为临时 PDF 打开。
- 新增功能同步补充到 `FEATURES_GUIDE.md`。

### English
- **Fixed sidebar “Rotate 90°” having no visible effect**: rotate/delete/extract now reopen the generated file and keep the current page (previously only wrote the new file while the UI kept showing the old document).
- **Added Save & Save As**: `⌘S` saves in place, `⇧⌘S` opens Save As; encrypted and temporary documents automatically fall back to Save As; File menu items added.
- **Fixed Dock click not restoring a minimized window**: `applicationShouldHandleReopen` now deminiaturizes/hides properly, plus off-screen window self-healing (re-centers if completely off-screen or abnormally small).
- **Fixed system “Open With / open -a with file / drag to Dock” not opening files**: `onOpenURL` now routes `file://` to the open logic (previously only handled `gerbeepdf://`), and auto-converts HTML/Word/RTF/text/Markdown to a temporary PDF when opened.
- New features documented in `FEATURES_GUIDE.md`.

## v0.2.0 — 2026-12-25

### 中文
- **新增 PDF 工具箱（PDFExtrasKit，独立引擎模块）**：覆盖 PDF24 常见但原来缺失的 10+ 项能力，均为纯系统框架（PDFKit / CoreGraphics / CoreText / CoreImage）实现，不引入第三方引擎。
- **提取内嵌图片**：解析 PDF 内嵌图像对象（XObject /Image，支持嵌套 Form 与 ICCBased 色彩空间），统一解码后按所选格式重新编码导出（PNG 无损 / JPG 可调质量，非逐字节原样），支持最小像素过滤与去重。已知限制：暂不支持透明通道（SMask）与 1/2/4/16 位、索引色图片。
- **页面裁剪 / 改纸张 / 拼版**：裁剪页面（矢量保留、文字可搜索）；修改页面尺寸（A4/A3/A5/Letter/Legal/自定义 + 等比缩放居中）；N 合 1（2×1、2×2、3×2…）；小册子（骑马钉双面顺序，自动补 4 的倍数）；海报分块（放大后切块拼接打印）；一页拆两半。
- **修复损坏 PDF**：可读文件逐页重写；无法打开时纯字节扫描 `N G obj` 对象并重建经典 xref 表、重新生成 trailer。
- **拍平批注与表单**：通过重绘把批注/表单外观烘焙进页面，输出不可再编辑文档（文字仍可搜索）。
- **颜色与色域**：整本转灰度、反色（负片）、亮度/对比度/饱和度调整、CMYK 输出。
- **编辑文档属性**：标题/作者/主题/关键词/创建器/生成器可读可写。
- **文档对比**：逐页比较两个 PDF（像素差异 + 文本差异），列出差异页与差异比例。
- **导入转 PDF**：HTML、Word（.doc/.docx/.odt）、RTF、纯文本、Markdown 转矢量 PDF（含轻量 Markdown 渲染与中文编码兜底）。
- **批量工作流**：把压缩、水印、页眉页脚、置属性、灰度/反色、拍平、OCR、导出图片、导出 Word 串成流水线一次执行。
- **打印**：⌘P 直接打印当前文档；工具栏「打印」面板支持直接打印或 N 合 1 拼版后打印；文件菜单新增「导入文档并转为 PDF… / 批量工作流… / 对比两个 PDF… / 修复 PDF…」。
- **CLI 扩展**：新增 `extract-images`、`crop`、`pagesize`、`nup`、`booklet`、`poster`、`halve`、`repair`、`flatten`、`color`、`metadata`、`compare`、`import`、`workflow` 命令。
- **测试**：新增 11 个 Extras 冒烟测试（共 17 个全部通过）。

### English
- **New PDF toolbox (`PDFExtrasKit`, standalone engine module)** covering 10+ capabilities PDF24 has that were previously missing; implemented entirely with system frameworks (PDFKit / CoreGraphics / CoreText / CoreImage), no third-party engines.
- **Extract embedded images** from PDF image XObjects (nested forms + ICCBased color spaces supported); every image is decoded and re-encoded to the selected format (lossless PNG / adjustable-quality JPG — not byte-identical to the embedded stream), with min-size filter and dedup. Known limits: no SMask transparency, and 1/2/4/16-bit and Indexed images are skipped.
- **Crop / resize / imposition**: crop pages (vector preserved, text searchable); change page size (A4/A3/A5/Letter/Legal/custom, aspect-fit centered); N-up; booklet (saddle-stitch ordering, padded to multiple of 4); poster tiling; halve pages.
- **Repair broken PDFs**: rewrite readable files page-by-page; for unopenable files, byte-scan `N G obj` objects, rebuild the classic xref table and trailer.
- **Flatten annotations & forms** by redrawing pages into a fresh PDF; output is non-editable while text stays searchable.
- **Color & gamut**: grayscale, invert, brightness/contrast/saturation, CMYK.
- **Edit document metadata**: title/author/subject/keywords/creator/producer read & write.
- **Compare PDFs**: page-by-page pixel + text diff with per-page ratio and status.
- **Import to PDF**: HTML, Word (.doc/.docx/.odt), RTF, plain text, Markdown → vector PDF (lightweight Markdown renderer, Chinese encoding fallback).
- **Batch workflow**: chain compress, watermark, header/footer, metadata, grayscale/invert, flatten, OCR, export images, export Word in one run.
- **Printing**: ⌘P prints the current document; toolbar Print panel supports direct print or N-up print-then-print; File menu adds “Import document to PDF… / Batch workflow… / Compare PDFs… / Repair PDF…”.
- **CLI extensions**: `extract-images`, `crop`, `pagesize`, `nup`, `booklet`, `poster`, `halve`, `repair`, `flatten`, `color`, `metadata`, `compare`, `import`, `workflow`.
- **Tests**: 11 new extras smoke tests (17 total, all green).

## v0.1.0 — 2026-12-25

### 中文
- **P0 核心首发**：本地查看 / 搜索 / 缩略图虚拟滚动；页面组织（合并、拆分、删页、旋转、提取、重排）；导出图片（PNG/JPG/DPI/灰度/透明）；基础压缩调大小（无损/轻/均衡/强/极限 + 目标体积）。
- **Finder 右键菜单**：Finder Sync 扩展，选中 PDF/JPG/PNG 后展示「用 GerbeePDF 打开 / 快速合并为 PDF / 压缩 PDF / 导出为图片」，合并按自然排序输出到同目录并自动防重名；扩展状态检测、系统设置引导与 Quick Action 兜底。
- **系统集成**：`Info.plist` 完整声明 PDF/PNG/JPG/JPEG 文档类型与 UTType；URL Scheme `gerbeepdf://` 连接扩展与主 App。
- **检查更新**：请求 GitHub Releases API 对比版本号，展示更新日志、下载进度、离线兜底提示；下载完成提示可重新注册扩展/重启 Finder。
- **打赏**：关于弹窗「请作者喝咖啡」，展示微信支付 / 支付宝收款码（`assets/donate-qr-placeholder`）。
- **双架构胖包**：`packaging/macos/build.sh` 一键产出 `GerbeePDF.app`（arm64 + x86_64）与 `GerbeePDF-macOS-Universal.dmg`（含 Applications 拖拽布局与 `SHA256SUMS.txt`）；预留签名/公证钩子与 GitHub Actions 自动构建 Release。
- **P1/P2 引擎**：轻量批注、水印、页眉页脚、书签、加密/解密、清理元数据、真涂黑脱敏、表单填充与本地签章、元素体积分析；离线 OCR（Vision）与 Word 导出双策略（可编辑 RTF；保版面依赖可选 LibreOffice）。
- **协议**：主仓库 `LICENSE` 为 MITNC-1.1；GPL/AGPL 风险组件不进入主仓库，详见 `THIRD_PARTY_NOTICES.md`。

### English
- **P0 core launch**: local viewing / search / virtualized thumbnails; page organization (merge, split, delete, rotate, extract, reorder); image export (PNG/JPG, DPI, grayscale, transparency); basic compression (lossless/light/balanced/strong/extreme + target size).
- **Finder context menu**: Finder Sync extension exposing Open with GerbeePDF / Quick Merge to PDF / Compress PDF / Export as Images, natural-order merging to the same folder with collision-safe naming, extension status detection, System Settings guidance and Quick Action fallback.
- **System integration**: complete document types & UTTypes for PDF/PNG/JPG/JPEG in `Info.plist`; `gerbeepdf://` URL scheme bridges extension and main app.
- **Update checker**: GitHub Releases API version comparison, changelog, download progress, offline fallback; post-download hint to re-register the extension / restart Finder.
- **Donation**: “Buy the author a coffee” panel showing WeChat Pay / Alipay QR codes from `assets/donate-qr-placeholder`.
- **Universal fat bundle**: one-command `packaging/macos/build.sh` producing `GerbeePDF.app` (arm64 + x86_64) and `GerbeePDF-macOS-Universal.dmg` with Applications drop layout and `SHA256SUMS.txt`; signing/notarization hooks and GitHub Actions release workflow included.
- **P1/P2 engines**: lightweight annotations, watermark, header/footer, bookmarks, encrypt/decrypt, metadata cleanup, true redaction, form fill & local signature stamp, element size analysis; offline OCR (Vision) and dual-strategy Word export (editable RTF; layout-preserving requires optional LibreOffice).
- **Licensing**: root `LICENSE` is MITNC-1.1; GPL/AGPL-risky components stay outside the main repo — see `THIRD_PARTY_NOTICES.md`.
