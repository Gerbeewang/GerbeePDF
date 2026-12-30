# GerbeePDF 功能使用教程

> 适用版本：v1.4.1（macOS Universal 与 Windows x64 双端全功能齐平；Issue #29 自动 OCR 划词复制为 Windows 专属）。所有功能均本地离线运行，不上传文件、不需要账号（在线 API 为可选功能，首次使用需明确确认上传）。
> 快捷键对照：macOS 使用 `⌘`（如 `⌘O`/`⌘S`/`⌘Z`/`⌃⌘F`/`⇧⌘E`），Windows 使用 `Ctrl`（如 `Ctrl+O`/`Ctrl+S`/`Ctrl+Z`/`F11` 全屏/`Ctrl+Shift+E`）。
> 下文从打开 GerbeePDF 开始：打开 App 后点击工具栏「打开」或把 PDF / 图片拖进窗口，即可看到左侧缩略图侧栏与中间阅读区。

## 一、查看与阅读

| 功能 | 怎么使用（使用教程） |
|---|---|
| 打开 PDF / 图片 / Office | 工具栏点「打开」，或按 `⌘O` / `Ctrl+O` 选择文件；也可以把 PDF、图片（JPG / PNG / HEIC / HEIF / WebP / 多页 TIFF / BMP / GIF / ICO / AVIF / SVG）或 Office / 文档（DOC / DOCX / PPT / PPTX / XLS / XLSX / CSV / RTF / ODT / MD / TXT / HTML）直接拖进窗口，或在访达/资源管理器右键 → 用 GerbeePDF 打开。多页 TIFF 自动展开全部页，ICO 取最大帧，GIF 取首帧；Office 高保真转换优先检测本机 LibreOffice（未安装时 CSV / RTF / MD / TXT / HTML 等走内置离线排版，PPT/Excel 等给出安装引导提示）。 |
| 阅读与翻页 | 打开后中间是连续滚动阅读区。点左侧缩略图可跳到对应页；上方「视图」切换「阅读 / 组织」两种模式。 |
| 全文搜索 | 右上角搜索框输入关键词，会实时显示命中数与匹配片段，自动跳到第一处匹配位置；按 `⌘G` 跳到下一处、`⇧⌘G` 跳到上一处（也可点标题栏的上下箭头）。 |
| 缩略图浏览 | 左侧侧栏显示每页缩略图（大文档按需异步渲染），滚动时自动虚拟加载。 |
| 放大查看与抓手拖动 | 支持最高 **6400%** 缩放查看小字细节：可用顶栏 `- / 百分比菜单 / +`、按 `⌘+` / `⌘-` / `⌘0`（100%）/ `⌘9`（适合页面，Windows 为 `Ctrl+9`）、按住 `⌘`/`Ctrl` 或 `⌥`/`Alt` + 滚轮以指针为中心缩放，以及 macOS 触控板双指捏合；放大后可点顶栏「抓手」图标、按住空格键拖动或鼠标中键拖动平移画布。 |
| 查看当前页尺寸 | 将鼠标移到阅读区**左下角**自动弹出当前页尺寸浮层（毫米 mm / 纸型方向如 A4 纵向 / pt / 英寸 / 页码与缩放比例，仿 Adobe Acrobat 体验）；翻页时也会短暂展示，标题栏同步显示当前页尺寸。 |
| 全屏显示 | 点击窗口左上角绿色全屏按钮，或按 `⌃⌘F`（菜单栏「显示 → 进入全屏幕」）即可进入/退出 macOS 原生全屏模式。 |
| 多标签页与多窗口（打开多份 PDF 各自保留） | 一次打开多份 PDF 不再互相覆盖：多选打开、把多个文件拖进窗口、资源管理器多选、`open -a a.pdf b.pdf` 或命令行传入多文件时，**每份文件开一个标签页**；窗口顶部出现标签栏，每个标签独立保留页码/缩放/搜索/密码/撤销历史与未保存标记。切换：点标签，或按 `⌃Tab` / `⌃⇧Tab`（Windows 为 `Ctrl+Tab` / `Ctrl+Shift+Tab`）；新建标签 macOS `⌘T` / Windows `Ctrl+T`；关闭标签 macOS `⌘W` / Windows `Ctrl+W`（未保存会逐标签确认）。**拖出独立窗口**：按住标签向外拖出标签栏松手（或标签右键「在新窗口中打开」/ 标签栏「在新窗口打开」按钮）即可把该文档变成独立窗口，仍可打开多个标签；支持把标签拖回/重排。合并多个文件仍走显式「合并」按钮/面板。 |
| Windows 划词复制（打开自动 OCR 透明文字层，不改字体排版） | Windows 专属：打开任意 PDF 后默认在后台自动为无文本层的扫描页执行 `Windows.Media.Ocr`（状态栏显示进度，可在 设置 → 通用 关闭「自动 OCR」）；原页面仍按原样渲染，不改文档字体和排版、不重写 PDF。鼠标按住拖动即可划词高亮选择，双击选词、三击选行、`Shift`+点击扩展、支持跨页选择、`Ctrl+A` 全选当前页、`Ctrl+C` 或右键「复制」、`Ctrl+Shift+C` 复制整页文字、`Esc` 清除选区；抓手/空格/中键平移优先不触发选区；缩放或切换标签后选区自动重算。OCR 语言包缺失时文字型 PDF 仍可正常划词复制，扫描页在状态栏提示。 |

## 二、页面组织

| 功能 | 怎么使用（使用教程） |
|---|---|
| 合并多个 PDF / 图片 | 工具栏点「合并」→ 点「添加文件…」按顺序加入 PDF / JPG / PNG / HEIC / WebP / 多页 TIFF / BMP / GIF / ICO / AVIF / SVG（可混合，多页 TIFF 自动展开全部页）→ 用上下箭头调整顺序 → 可点「选择输出…」指定保存位置，或直接点「开始合并」（默认保存到同目录、自动防重名）。 |
| 拆分 PDF | 工具栏点「拆分」→ 选择「每页拆成一个文件」、「每 N 页一个文件」或「按页范围分组（如 1-3,5）」→ 可勾选「在所选目录下新建独立子文件夹」→ 点「选择输出目录并拆分…」选定保存文件夹，完成后自动在访达打开目标目录。 |
| 删除页面 | 左侧缩略图右键 →「删除此页」，或在「组织」网格视图多选后点「删除选中」。修改先暂存于当前会话（不往原目录散落中间文件），按 `⌘Z` 可撤销、按 `⌘S` 保存或 `⇧⌘S` 另存为。 |
| 旋转页面 | 左侧缩略图右键 →「旋转 90°」，或在「组织」网格视图多选后点「旋转 90°」。支持 `⌘Z` 撤销，最终按 `⌘S` 保存。 |
| 选中页面 | 切到「组织」视图，点击页面卡片多选或点「全选 / 清空」，双击任意卡片可返回阅读该页；很多面板的「范围」可直接选「选中页」。 |
| 跳转到指定页 | 缩略图上右键 →「跳转到此页」；或在侧栏直接点对应缩略图。 |
| 奇偶页交错合并（单面打印） | 点「更多」→「奇偶交错合并」→ 分别选择「奇数页（正面）」「偶数页（背面）」两份 PDF → 可选「背面翻转 180°」、页数不等策略（补空白页 / 截断 / 报错）→ 查看**页序预览**（奇1→偶1→奇2→偶2…）→ 点「开始交错合并」，生成同目录 `-交错合并.pdf`。也支持单文件先拆奇偶再交错（CLI `interleave --split`）。 |
| 重排 / 提取页面 | **直接拖拽调序**：在左侧缩略图栏或「组织」多列网格视图中，按住任意页面（或已多选的页面）拖动到页间横线或目标位置松手即可实时调整页序（右键菜单亦提供「上移一页 / 下移一页」），支持 `⌘Z` 撤销、`⌘S` 保存。<br>**拖出任意位置快捷提取**：在左侧缩略图栏或「组织」网格中选中单页或多页后，直接拖到桌面、访达文件夹或任意其它应用松手，即可自动提取生成独立的 `.pdf` 文件（不改动原文档）；也可通过「提取选中」/右键「提取此页」弹出保存框自选输出位置。命令行亦支持 `gerbeepdf extract` / `gerbeepdf reorder`。 |
| 拖入外部 PDF / 图片插入页面 | 左侧缩略图栏相邻页之间（如第 1 页与第 2 页之间）常驻横线分隔。把访达 / 资源管理器里的 PDF 或图片（JPG / PNG / BMP / TIFF / GIF / WebP 等）直接拖到左侧缩略图栏或「组织」网格的对应位置：拖到第 1 页下半区、第 1/2 页间横线或第 2 页上半区都会亮起蓝色插入线并插到第 1 页下方，拖到列表底部空白处则追加到末尾；多页 PDF 按页展开、图片自动转为一页。插入后按 `⌘S`/`Ctrl+S` 保存，`⌘Z`/`Ctrl+Z` 可撤销。 |
| 多选页面（⌘ / ⇧ · Ctrl / Shift） | 在左侧缩略图栏或「组织」网格中：macOS 按住 `⌘`（Windows 按住 `Ctrl`）点击页面可逐个加选 / 减选；按住 `⇧` / `Shift` 点击页面会从上一次点击的页面连续选中到当前页（例如先点第 1 页，再按住 `Shift` 点第 5 页，即同时选中 1–5 页）；侧栏多选时仍保留当前阅读视图，可直接拖出提取或右键批量旋转 / 提取 / 删除。 |

## 三、导出与压缩

| 功能 | 怎么使用（使用教程） |
|---|---|
| 导出为图片 | 工具栏点「导出图片」→ 选格式（PNG / JPG）→ 拖 DPI 滑块（72–600）→ 选 JPEG 质量 → 选范围（当前页 / 选中页 / 全部页面）→ 可勾选灰度、透明背景 → 点「选择输出目录并导出」。 |
| 压缩 PDF | 工具栏点「压缩」→ 选档位（无损 / 轻度 / 均衡 / 强力 / 极限）→ 可勾选「按目标体积自动调整」并填 MB / KB；或勾选「**精确目标体积**（±2% 求解）」并设误差策略（±% / 严格 ≤ 目标）、容差、是否保留文本层与优先级（清晰 / 体积）→ 点「开始压缩」。压缩采用多核并行渲染加速（Windows 端采用单句柄流水线渲染+并行编码）；精确模式对每个分辨率只渲染一次并缓存位图、连续调节 JPEG 质量与 DPI 快速逼近目标，达成目标时显示误差 / DPI / 质量 / 耗时；达不到时给出最接近体积与建议；若压缩后反而更大，保留原文件并提示。 |
| 提取内嵌图片 | 点「更多」→「提取内嵌图片」→ 选输出格式（PNG / JPG / TIFF / **保持原始格式**（JPEG 逐字节原样导出））、最小像素过滤、去重（记录重复图片全部页码）、保留透明（/SMask 与 /Mask 色键）、跳过未引用对象 → 点「扫描图片列表」查看缩略图/页码/尺寸/格式/位深/色彩空间/是否被引用（可勾选）→ 点「选择输出目录并导出」。支持 1/2/4/16 位与 Indexed 索引色；JPEG2000/JBIG2 等不支持的编码会在清单标注「不支持的编码，已跳过」。 |

## 四、页面版面（v0.2.0 新增）

| 功能 | 怎么使用（使用教程） |
|---|---|
| 裁剪页面 | 点「更多」→「裁剪页面」→ 先选**裁剪语义**（真裁剪 / 仅改页面框可恢复，后者同时写 MediaBox+CropBox）→ 选单位（pt / mm / cm / in）与输入方式（坐标 x,y,w,h 或四边边距）→ 在页面预览上**直接拖动裁剪框 / 右下角手柄**实时同步数值 → 选范围（当前页 / 选中页 / 全部）→ 点「执行裁剪」；也可点「添加多个文件…」批量裁剪到指定目录。真裁剪后矢量文字仍可搜索。 |
| 修改页面尺寸 | 点「更多」→「修改页面尺寸」→ 选目标纸张（A4 / A3 / A5 / Letter / Legal / 自定义，自定义可用 mm/cm/pt/in 输入）→ 选**内容处理**（适应 contain / 填充 cover / 拉伸 stretch / 不缩放 none）→ 设内容**九宫格对齐**、**方向统一**（保持 / 统一纵向 / 统一横向）、**叠加旋转**（90/180/270）与页边距 → 预览目标纸与内容框 → 点「应用」；也可添加多个文件批量应用到指定目录。 |
| N 合 1（每张纸多页） | 点「更多」→「N 合 1」→ 设置每行页数 × 每列页数、纸张（A4/A3/A5/Letter/自定义 mm）与方向、页间距/外边距（**mm** 输入）→ 勾选「自动旋转」（横页竖格自动转 90°）、「页框」「页码」「裁切线」「套准标记」；可选页范围（全部 / 自定义如 `1-3,5`）→ 下方**实时排布预览**（每张纸格子与页码）+ 页序表 → 点「生成 N 合 1 PDF」。 |
| 小册子（对折装订） | 点「更多」→「小册子」→ 选 **2 页/张（对折）或 4 页/张（2×2，页序 8,1,2,7 / 6,3,4,5）**、纸张方向、页间距/外边距 mm、页范围 → 勾选折线 / 裁切线 / 自动旋转 → 查看**页序预览** → 点「生成小册子」。页数自动补足；原文件不修改。 |
| 海报分块 | 点「更多」→「海报分块」→ 拖动「放大倍数」（如 2× 得 2×2 = 4 块）→ 可关闭自动行列改填列 / 行、设分块重叠 → 下方**实时预览**显示整页与分块网格/块号 → 点「生成海报分块」，得到可拼接打印的 PDF。 |
| 一页拆两半 | 点「更多」→「一页拆两半」→ 选「左右对半（竖切）」或「上下对半（横切）」→ 查看**两半预览**（第 1 页 / 第 2 页与虚线切线）→ 点「拆分为两页/原页」。 |
| 出血位与裁切线 | 点「更多」→「出血与裁切线」→ 设出血宽度（mm，默认 3）、模式（扩出血 / 只加标记）、出血填充（边缘延展 / 放大裁切 / 留白）→ 设标记区留白（mm，默认 5；带标记时会在出血外保留该区域，确保裁切线完整落在页面内）→ 勾选裁切线 / 折线（可设位置 mm）/ 套准十字 / 色标条 / 页面信息 → 查看几何预览 → 点「生成出血/裁切线 PDF」。输出会写入 TrimBox / BleedBox，成品区内容保持矢量不变。 |

## 五、批注、表单与签章

| 功能 | 怎么使用（使用教程） |
|---|---|
| 编辑 PDF 文字（含智能字体匹配） | 在顶栏点「编辑文字」（macOS 按 `⇧⌘E`，Windows 按 `Ctrl+Shift+E`，也可从「更多」面板进入），页面上的文字行会显示虚线框。点击任意文字块即可直接改写文本、拖动位置或拉宽换行；顶部属性栏会显示 PDF 原字体与当前系统匹配状态（系统已安装显示「完美匹配」，缺失时按语种/字重/衬线风格自动「近似匹配」并标注原字体名），可自由更换系统字体、粗斜体、字号、字色与遮盖底色，也可点「添加文字」新建文本框；可选勾选「清除旧字底稿」防搜索命中旧字。编辑后点「应用修改」暂存，`⌘Z`/`Ctrl+Z` 可撤销、`⌘S`/`Ctrl+S` 保存。 |
| 添加批注（高亮 / 便签 / 自由文本） | 阅读界面点「批注」→ 选「高亮」或「便签」、选颜色 → 输入批注内容 → 点「添加并保存」，自动生成 `原文件名-批注.pdf`。 |
| 填表 | 点「更多」→「填表与签章」→ 在列出字段的输入框填写 → 点「保存表单值」。 |
| 本地签章 / 签名 | 同一面板里填「签章位置：第 N 页」→ 点「选择签章图片并盖章…」选 PNG / JPG 签章图，自动盖到指定页。 |
| 书签（无损写入 / 目录解析 / 侧边栏树） | 点「更多」→「书签」：可「读取现有书签」/「从目录页解析」（点线+页码自动识别，可设页码偏移，自动按缩进推断层级）/「从标题层级生成」/手工添加（含子书签）/ 导入导出 TXT·CSV；写入默认勾选「**无损写入**（保留批注/表单/元数据，外观流可能变化）」。左侧侧边栏切换「**书签**」标签可查看树形书签：点击跳转、搜索、右键改名/改页/删除、拖拽排序，点右上角保存图标写回文档。 |
| 水印 | 点「更多」→「水印」→ 输入水印文字、字号、透明度、布局（居中斜向 / 平铺 / 四角）、颜色、范围 → 点「添加水印」。 |
| 页眉页脚 | 点「更多」→「页眉页脚」→ 在页眉 / 页脚的左、中、右输入文字，可用占位符 `{page}` 当前页、`{pages}` 总页数、`{title}` 标题、`{date}` 日期 → 点「应用」。 |
| 批量盖章 | 点「更多」→「批量盖章」→ 添加多个 PDF 与一枚或多枚章图 → 选定位方式（**九宫格** 距页边 mm / **绝对坐标** x,y,w,h / **关键词定位** 如「签章处」右侧、下方、左侧、覆盖，扫描件可选 OCR）→ 页选择（first/last/all/odd/even/1-3,5）与章宽（mm）→ 可「预览第一份文件」→「开始批量盖章」输出到指定目录（`原名-盖章.pdf`，可覆盖或自动重名）；单文件失败不影响其余文件。 |
| 骑缝章（跨页印章） | 点「更多」→「骑缝章」→ 选择章图（建议透明 PNG）→ 选装订边（左 / 右 / 顶）、章总宽/高（mm）、距装订边偏移、参与页（全部 / 奇数 / 偶数 / 自定义如 `1-10`）→ 预览分段示意 → 点「盖骑缝章」。每页只贴一段，打印装订后拼成完整印章；不使用私有 AP key，透明背景保留，页面内容保持矢量。 |
| 拍平批注与表单 | 点「更多」→「拍平批注表单」→ 勾选需要保留的内容（**保留/叠加文本层**：扫描件先离线 OCR 后可搜索；**固化表单当前值**；**保留链接**：勾选后链接批注按原位置重建为可点击外链/文内跳转，不勾选则链接一并拍平消失；书签 / 文档元数据）→ 可点「预览对比」查看处理前后缩略图 → 点「开始拍平」。批注外观保留、文字仍可搜索，表单域被移除。 |

## 六、安全与隐私

| 功能 | 怎么使用（使用教程） |
|---|---|
| 加密 PDF | 点「更多」→「加密 / 解密」→ 选「加密（设置密码）」→ 填打开密码（必填）和所有者密码（可选）→ 点「执行」。 |
| 解密 PDF | 同一面板选「解密（移除密码）」→ 输入当前打开密码 → 点「执行」，输出无密码的新文件。 |
| 真涂黑脱敏 | 点「更多」→「真涂黑脱敏」→ 填 X、Y、宽、高（pt，页面左下角为原点，针对当前页）→ 点「执行涂黑」。整页栅格化并覆盖黑块，底层文字不可再提取。 |
| 清理元数据 | 点「更多」→「清理元数据」，一键清空标题、作者、主题、关键词等文档属性并生成新文件。 |
| 编辑文档属性 | 点「更多」→「编辑文档属性」→ 填写标题 / 作者 / 主题 / 关键词 / 创建器 / 生成器，可设置**创建日期与修改日期**；文档含书签时会提示并**自动保留书签**；可勾选「批量应用到多个文件…」→ 点「保存属性」。 |
| 生成可搜索 PDF / 离线 OCR | 点「更多」→「离线 OCR」→ 填识别语言（默认 `zh-Hans,en-US`）、DPI，可勾选去背景增强 → 选「提取文本」或「生成可搜索 PDF」→ 点对应按钮。全程本地 Vision 识别。 |

## 七、转换、对比与修复

| 功能 | 怎么使用（使用教程） |
|---|---|
| 导出 Word | 点「更多」→「导出 Word」→ 选策略（可编辑 RTF / 保版面需可选 LibreOffice 扩展）→「选择输出并导出」。 |
| 导出为 Markdown（结构化提取） | 点「更多」→「导出 Markdown」→ 选页范围、表格格式（Markdown / HTML / 纯文本）、是否扫描件 OCR、是否加页码注释 → 点「生成预览」查看左原文 / 右 Markdown 对照（标题层级、段落、列表、表格、代码块与页码注释）→ 点「导出 .md…」。 |
| 导入并转为 PDF | 文件菜单 →「导入文档并转为 PDF…」→ 可多选文件或选文件夹（批量按扩展名分派）→ 选纸张（A4/A3/A5/Letter/自定义 mm）、方向、页边距（mm/cm/pt/in）、字号、缩放、页码 → HTML 默认用 **WebKit 高保真**（离线：拦截全部 http(s) 外链、限制只读 HTML 目录，默认禁用 JS）/ 可切「快速文本排版」回退；Word 可勾「LibreOffice 高保真」（需已安装）；图片可选适配（contain/原始尺寸/cover）；Markdown 支持表格、围栏代码块、嵌套列表、引用块 → 可点「生成首页预览」→ 点「转换并打开」或「批量转换」，失败项显示原因并可重试。 |
| 对比两个 PDF | 点「更多」→「对比 PDF」（或文件菜单 →「对比两个 PDF…」）→ 选对比文件 → 选模式（文字 / 视觉 / 两者）、智能配对（按内容相似度自动对齐错位页）、抗噪去锯齿、容忍位移 px、扫描件 OCR 对比、阈值/DPI → 点「开始对比」。结果左侧列出每页状态与差异；右侧可切换**并排 / 叠加 / 差异掩码**预览（红=旧有、绿=新增、黄=变化），下方列出**行级差异**（`+` 新增 / `-` 删除 / `~` 修改及字符级标记），可导出 Markdown / JSON / 高亮批注 PDF 报告。视觉对比会先按低分辨率页面指纹快速跳过完全一致的页（结果中显示「指纹跳过 N 页」），对比过程中可点「取消对比」中止。 |
| 修复 PDF | 点「更多」→「修复 PDF」（或文件菜单 →「修复 PDF…」）→ 先点「诊断当前文档」查看**问题清单**（xref 损坏 / 增量更新残留 / xref 流与对象流 / 未嵌入字体 / 加密 / 空白页 / 无法渲染页 / 扫描件歪斜 / 尺寸异常，含严重度与涉及页）→ 选**修复强度**（轻度 / 标准 / 尽力抢救）、可选「扫描件纠偏」「仅诊断」「允许绕过仅权限限制（仅限自有文档）」→ 点「修复当前文档」或「选择文件诊断/修复…」。修复后显示结构化报告（页数前后、跳过页、栅格化页、警告），**绝不静默丢页**，原文件只读。对于现代 PDF（`/Type /ObjStm` 对象流 + `/Type /XRef` 交叉引用流），重建 xref 时会真正解压并展开对象流中的压缩对象（Catalog/Pages/Page/内容流等），重写为标准间接对象与经典 xref。 |
| 颜色与色域 | 点「更多」→「颜色与色域」→ 选模式（转为灰度 / 反色 / 调整色彩 / 转换为 CMYK）→ 灰度可勾「**保持矢量**（文字仍可选中/搜索）」与「**二值化**阈值」；反色可勾「**仅背景反色**（文字保持黑色）」→ 可点「预览对比」看前后缩略图 → 调到需要的亮度 / 对比度 / 饱和度与输出 DPI → 点「开始转换」。 |
| 印前处理链（拍平 + 转色 + 改属性） | 点「更多」→「印前处理链」→ 勾选要组合的步骤（拍平含保留文本层/固化表单/书签/元数据；颜色转换含矢量灰度/二值化/仅背景反色；文档属性）→ 点「执行印前处理链」，一次输出单个新文件。 |
| 元素体积分析 | 点「更多」→「元素体积分析」，列出文档中体积最大的对象（图片、字体、内容流等），可帮你判断该怎么压缩。 |
| AI 助手（本地大模型 / 在线 API 问答与总结） | macOS：点「更多」→「AI 助手」（或按 `⇧⌘A`）；Windows：点「更多」→「AI 助手」（或设置 → 通用 →「AI 助手设置」）。**首次使用**会弹出引导：可一键下载推荐本地模型（Qwen3.5-4B，约 3GB，全程离线）；不想安装可直接选「去配置 API…」或「暂不设置」。顶部切换 **本地模型 / 在线 API**，同一行可选择已安装的本地 GGUF 模型或已配置的 API（未装本地模型且已配好在线 API 时自动默认切到在线 API）。**在线 API 模式下默认勾选「直接上传 PDF 原件给 API」**：无需本地 OCR 或提取等待，直接把 PDF 原件和你的提示词（支持多轮对话与清空）发给服务商模型直接阅读回答；若该服务商不支持 PDF 原件则自动改为发送完整文档内容（扫描页直传图片，仅不支持看图时按需 OCR），调用失败会直接显示清晰报错原因，**绝不静默退回抽取式兜底**。本地模型模式下会自动提取文字（文本层优先，扫描页自动离线 OCR）。功能含：① **AI 问答**：按自定义提示词问答/翻译/提取/分析，回答带页码引用（点击跳转）；② **长文档总结**：生成「一句话总结 / 核心要点 / 分章概述 / 结论」并可导出 Markdown；③ **智能目录**：从标题层级生成目录树，可编辑并写入 PDF 书签。**AI 设置**（助手顶部按钮）：本地模型下载/导入/切换/删除（独立于 App 存放）；在线 API 多配置（内置 OpenAI、DeepSeek、通义千问、硅基流动、智谱 GLM、Kimi、OpenRouter、MiniMax、本地 Ollama 预设，支持获取模型列表、测试连接、设默认；首次启用按服务商确认上传，更换 Base URL 需重填 Key，API Key 仅存系统钥匙串/DPAPI 加密存储）；推理参数与内存管理。 |
| 发票识别与拼版 | 点「更多」→「发票识别拼版」→ 添加 PDF/文件夹 → 点「识别发票」查看每张类型（专票/普票/电子发票/行程单）、发票号、日期、金额（可手工修正）→ 选每张张数（2/4/6/8）、纸张（A4/A5）、方向、排序（原顺序/金额/日期）、裁白边/汇总行/发票标签 → 点「生成拼版 PDF…」。横向发票会自动旋转，页脚显示本页合计与总计。 |
| 表格与键值结构化导出 | 点「更多」→「表格/键值导出」→ 选「表格导出」或「键值对导出」→ 选格式（CSV / Excel 2003 XML(.xls) / JSON）、范围、是否 OCR 与跨页合并（键值可选发票/合同/运单规则）→ 点「识别表格 / 提取键值」→ 表格可逐格修改列名/删行 → 点「导出…」。CSV 带 UTF-8 BOM 兼容 Excel 中文；JSON 保留合并单元格 rowspan/colspan 与来源页码。 |

## 八、批量工作流

| 功能 | 怎么使用（使用教程） |
|---|---|
| 批量工作流（可保存流水线） | 点「更多」→「批量工作流」→ 顶部可用**内置模板**（发票归档（OCR→提取字段→重命名→压缩）/ 合同脱敏 / 扫描件转可搜索 / 印前转曲）或**导入/导出/保存 JSON**、从已保存列表加载 → 添加多个输入 PDF 或文件夹 → 右侧**步骤库**点按添加（压缩 / 水印 / 页眉页脚 / 属性 / 灰度 / 反色 / 拍平 / OCR / 导出图片 / Word / **按内容重命名** / 提取字段 / **批量盖章** / 修复 / 文字转曲 / 加密 / 解密 / 涂黑 / 拆分 / **合并附加输入** / **移动到** / **复制到**；右侧可填合并附加输入路径、移动/复制目标目录与盖章章图路径）→ 上下箭头或拖拽排序 → 选输出目录、命名策略（原名 / -处理后缀 / 覆盖）、是否失败继续、失败自动重试、并发数、是否试运行 → 点「试运行预览」不写文件，或「运行工作流」逐文件显示进度/耗时/状态，失败项可单独「重试」，完成后可导出 CSV / JSON 报告。重命名步骤只按模板改输出文件名、不改动原输入；盖章步骤复用批量盖章（九宫格 + 页选择 + mm 尺寸）。 |
| 文字转曲（Create Outlines） | 点「更多」→「文字转曲」→ 确认「我已了解转曲后文字不可搜索」→ 选范围（全部 / 选中页 / 当前页）与缺失字体策略（中止 / 近似系统字体 / 占位方框）→ 可选像素差校验与保留隐藏文本层 → 点「开始转曲」。生成的新文件文字为矢量轮廓不可选中/搜索，线条/图片/页面尺寸与旋转保持不变；结果列出字体清单与像素差。 |
| 按外部清单批量改名与编号 | 点「更多」→「按清单改名」→ 选择清单 CSV/TSV（GBK/UTF-8 自动识别；XLSX 请先另存为 CSV）→ 添加 PDF 文件夹 → 选匹配方式（**顺序一一对应** / **按关键字匹配文件名**（自动忽略空白/大小写/数字前导零）/ **按提取字段匹配**）→ 设模板（可用清单列名 `{客户}`、`{序号:3}`、`{原文件名}`）→ 点「生成预览」（未匹配项标记「待确认」不会误改）→「执行重命名」→ 可撤销上次。 |
| 按内文规则批量重命名 | 入口就在主界面「合并」旁：macOS 工具栏点「重命名」（欢迎页「批量重命名…」，Finder 右键「按内容批量重命名…」也可）；Windows 工具栏点「重命名」（或欢迎页「批量重命名…」）→ 添加文件夹 / 文件 → 选**场景预设**（发票报销 / 合同协议 / 物流运单 / 通用标题 / 学术论文 / 银行回单 / 医疗单据 / 工程图纸 / HR 档案，共 9 套，选中自动填默认模板）→ 选**识别方式**（优先 AI（失败回退规则）/ 仅 AI / 仅规则；AI 用本地模型或在线 API，API 模式扫描件直传图片免 OCR）→ 编辑**命名模板**（默认发票：`{发票类型}-{发票号码}-{销售方名称}-{价税合计}元`，生成如 `专票-46566-销售方全称-19999元`；占位符支持 `{开票日期:yyyyMMdd}`、`{金额}`、`{序号:3}`、`{原文件名}`，也可填自定义正则）→ 默认「保存到指定文件夹（保留原文件）」自动新建「已重命名」子目录（可点「更改…」自选目录；取消勾选则原地改名）→ 点「生成预览」查看原名→新名、字段来源与置信度（缺失字段标「待确认」不会处理，可手改新名/取消勾选）→ 点「导出重命名副本 / 执行重命名」→ 原地改名模式可「撤销上次原地重命名」还原。 |

## 九、打印

| 功能 | 怎么使用（使用教程） |
|---|---|
| 打印当前文档（实时预览与布局） | **macOS**：按 `⌘P`、文件菜单 →「打印…」或工具栏「打印」直接弹出 macOS 原生系统打印面板（左侧实时预览与页码勾选，右侧可选打印机/份数/页数/「布局」每张页数·布局方向·边框·颠倒页面方向·水平翻转/「纸张处理」/左下角「PDF ▾」）；需要自定义边距或导出排版 PDF 时可走文件菜单 →「打印排版 / 另存为 PDF…」。**Windows**：按 `Ctrl+P` 或工具栏「打印」直接打开带左侧实时预览的打印面板（点击纸张下方「✓ 页码：k/M」可跳过单张），右侧提供打印机/份数/页数（所有/范围/所选页）/纸张与方向·缩放/可折叠「布局」（每张 1·2·4·6·9·16 页、4 种布局方向、5 档边框、颠倒页面方向、水平翻转）/可折叠「纸张处理」，左下角「PDF ▾」支持另存为排版 PDF 或切换系统打印对话框。 |
| N 合 1 拼版后打印 | macOS：原生打印面板展开「布局 → 每张页数」即可实时预览并打印（或走「文件 → 打印排版 / 另存为 PDF…」选择 N 合 1 模式）。Windows：打印面板展开「布局 → 每张页数」即可选择 1/2/4/6/9/16 页、布局方向与边框并实时预览后直接打印或另存 PDF。 |
| 批量打印（新通道，与现有打印不冲突） | 入口：首页/欢迎页「批量打印…」按钮（在打开/合并/批量重命名旁）、顶部菜单栏「批量打印…」（macOS；Windows 为顶部工具栏「批量打印」按钮，快捷键可在「设置 → 快捷键」自由绑定），以及「更多」面板中的「批量打印」卡片。承接页点「添加文件…」可多选 PDF/JPG/PNG 等（可混合），点「添加整个文件夹…」递归导入整个文件夹，也可直接把多个文件或文件夹拖进列表；每行显示文件名与页数（图片算 1 页），可上移/下移/移除/清空，底部实时显示「N 个文件 · 共 M 页」（例如 5 页 PDF + 1 张 JPG + 1 张 PNG = 7 页）；不限制文件数量与大小。点「开始打印」后在后台按列表顺序**静默合并为系统临时目录中的临时 PDF**（不写用户目录、不弹保存框、不产生新文件），合并完成直接弹出系统打印面板（`⌘P`/`Ctrl+P` 同一界面，按顺序显示全部页面），打印结束自动清理临时文件。加密 PDF 可在列表中输入密码解锁。 |

## 十、系统右键菜单（macOS Finder / Windows 资源管理器）

| 功能 | 怎么使用（使用教程） |
|---|---|
| 用 GerbeePDF 打开 | 在 Finder 或 Windows 资源管理器选中文件右键 →「用 GerbeePDF 打开」。 |
| 快速合并为 PDF | 多选文件（PDF / JPG / PNG）右键 →「快速合并为 PDF」，按顺序合并或进入合并列表。 |
| 压缩 PDF | 选中 PDF 右键 →「压缩 PDF」，自动用均衡档位压缩到同目录。 |
| 导出为图片 | 选中 PDF 右键 →「导出为图片」，在文件同目录生成 `原文件名-图片/` 文件夹。 |
| 批量打印（Windows 右键） | 在 Windows 资源管理器选中一个或多个 PDF / 图片右键 →「GerbeePDF：批量打印…」，自动聚合所选文件并打开批量打印面板。 |
| 设为默认 PDF 阅读器（Windows，自动 + 每周巡查） | 安装/启动后自动把 GerbeePDF 设为 `.pdf` 默认打开方式（免 UAC 注册 `GerbeePDF.PDF` + 写入当前用户关联；若 Windows 11 新版系统保护拦截写入，会自动打开「默认应用」设置页引导手动选择）；默认**每周日 09:00 自动巡查**（Windows 计划任务「GerbeePDF Default App Guard」），若被其它软件改掉会自动改回。可在 App「设置 → 右键与默认应用」随时勾选/取消「开启每周巡查」（关闭后同时删除计划任务），也可点「立即设为默认并巡查」手动触发一次。 |
| 启用扩展 / 注册菜单 | macOS：工具栏点「右键菜单」（或设置 → 访达扩展）→ 系统设置 → 通用 → 登录项与扩展 → 文件扩展 勾选 GerbeePDF。Windows：安装向导勾选「资源管理器右键菜单」，或随时在 App 右上角点「关于 → 右键与默认应用」（或「更多 ▾ → 右键菜单管理」）免管理员权限一键启用/移除。 |

## 十一、其他

| 功能 | 怎么使用（使用教程） |
|---|---|
| 保存 / 另存为 | 所有对当前文档的编辑操作（拖拽调序、删页、旋转、压缩、水印、页眉页脚、书签、批注、裁剪、改尺寸、N 合 1、涂黑、拍平、色彩、工作流等）均先暂存于当前编辑会话，**不会在原目录散落多个中间文件**；编辑完毕后按 `⌘S`（或点工具栏/标题栏「保存」）写回当前文件，按 `⇧⌘S` 另存为新文件。加密文档或临时转换文档自动走另存为；退出或切换文件前若有未保存修改会弹窗提醒。 |
| 撤销 / 重做 | 对文档进行任意编辑后，按 `⌘Z`（或点工具栏「撤销」）可逐级撤销（最多保留 25 步），按 `⇧⌘Z`（或点「重做」）恢复；焦点在搜索框或弹窗文本框内时 `⌘Z` 自动优先撤销文字输入，互不冲突。 |
| 检查更新 | 「关于」弹窗或设置 → 更新（macOS 菜单栏 GerbeePDF →「检查更新…」）→ 点「检查更新」，优先连接 GitHub Releases（**10 秒超时或失败自动切换至官方国内镜像站** `www.gerbee.top:18888/mirror/`），对比版本号后**先弹出更新说明窗**（显示来源、更新日志与安装包大小，可「跳过此版本」/「稍后再说」/「立即下载并自动更新」）→ 确认后下载（GitHub 下载超时或中断时亦自动切镜像源续下），自动校验 SHA-256 与签名（镜像源强制要求 `SHA256SUMS.txt` 校验通过；macOS 另校验 Bundle ID 与 codesign），通过后**自动覆盖替换并重启**（macOS 后台替换 `.app`；Windows 安装版静默运行安装程序 / 便携版解压覆盖并保留 `.portable`），无需手动拖拽；若运行在只读/开发路径则回退为保存安装包并提示手动替换。 |
| 设置 | 菜单栏 GerbeePDF → 设置（Windows 工具栏「设置」），包含「通用」「外观」「访达扩展」「快捷键」「更新」标签页。 |
| 自定义快捷键与老板键 | 打开「设置 → 快捷键」标签页：顶部「隐藏/显示窗口（老板键）」区域点击录制框后按下组合键（如 `⌃⌥H` / `Ctrl+Alt+H`）即绑定，按一下隐藏窗口、再按一下恢复显示（Windows 隐藏后系统托盘也有图标可双击恢复）；下方按分类列出全部功能（主工具栏、菜单与「更多」里的全部工具），点录制框按新组合键即可绑定，按 `Esc` 取消、`Backspace` 清除。**首次启动自动预置常用通用快捷键**（`⌘O`/`Ctrl+O` 打开、`⌘S`/`Ctrl+S` 保存、`⇧⌘S`/`Ctrl+Shift+S` 另存为、`⌘Z` 撤销、`⇧⌘Z` 重做、`⌘P`/`Ctrl+P` 打印、`⇧⌘P`/`Ctrl+Shift+P` 批量打印、`⌘G`/`⇧⌘G` 查找等 40+ 项，老板键仍默认不预设）；保存时自动检测冲突（同键位占用会提示替换/取消，系统保留组合会拒绝），支持搜索、逐个清除与「恢复推荐键位」（覆盖/仅补充/清空全部，随时可重新写回预设）。修改后立即生效；以后新增功能也会自动出现在此列表。 |
| 暗黑模式 / 页面显示模式 | 菜单栏 GerbeePDF → 设置 →「外观」：外观三档（跟随系统 / 浅色 / 深色，切换即时生效并记住）→ 界面控件/侧边栏/工具栏自动适配；「PDF 页面显示」可选原样 / 反色（夜间阅读）/ 灰度 / 纸张灰（顶栏缩放菜单旁也可快速切换）。页面滤镜仅作用于显示层（非破坏性），缩略图、导出图片、打印始终按原文档颜色输出。CLI 可用 `gerbeepdf appearance show` / `set system|light|dark` / `mode original|inverted|grayscale|papergray` / `reset` 查看与设置。 |
| 请作者喝咖啡 | 「关于」→「请作者喝咖啡 ☕️」，展示微信 / 支付宝打赏收款码。 |
| 查看更新日志 | 「关于」→「更新日志」查看版本历史。 |

## 十二、命令行工具 `gerbeepdf`（打包后名为 `gerbeepdf-cli`）

| 功能 | 怎么使用（使用教程） |
|---|---|
| 查看文档信息 | `gerbeepdf info file.pdf` |
| 提取文本 | `gerbeepdf text file.pdf --pages 1-3` |
| 全文搜索 | `gerbeepdf search file.pdf 关键词` |
| 合并 | `gerbeepdf merge out.pdf a.pdf b.png` |
| 拆分 | `gerbeepdf split file.pdf --mode each --out ./out` |
| 奇偶页交错合并 | `gerbeepdf interleave odd.pdf even.pdf --out out.pdf [--flip-back] [--uneven pad|truncate|error]`；单文件：`gerbeepdf interleave one.pdf --split --out out.pdf [--odd-pages 1,3] [--even-pages 2,4]` |
| 删页 / 旋转 / 提取 / 重排 | `gerbeepdf delete file.pdf --pages 2,4 --out out.pdf`；`gerbeepdf rotate file.pdf --pages 1 --degrees 90 --out out.pdf`；`gerbeepdf extract file.pdf --pages 1,3 --out out.pdf`；`gerbeepdf reorder file.pdf --order 3,1,2 --out out.pdf` |
| 导出图片 | `gerbeepdf images file.pdf --out ./imgs --format jpg --dpi 150` |
| 压缩 | `gerbeepdf compress file.pdf --out small.pdf --preset balanced --target 2MB`；精确目标：`gerbeepdf compress file.pdf --out small.pdf --exact 2MB [--tolerance 2%] [--strict-below] [--keep-text] [--priority size|quality]` |
| 打印（打印版 / 另存为 PDF） | `gerbeepdf print file.pdf --out print.pdf --pages 1-3 --fit fit --paper a4 --landscape --margins 10,10,10,10 --copies 2`（`--fit fit|width|actual|custom --scale 80`、`--no-rotate`；CLI 静默打印默认关闭） |
| 水印 / 页眉页脚 | `gerbeepdf watermark file.pdf --text "机密" --out wm.pdf`；`gerbeepdf headerfooter file.pdf --out hf.pdf --header "左|中|右" --footer "左|中|右"` |
| 加密 / 解密 | `gerbeepdf encrypt file.pdf --password secret --out enc.pdf`；`gerbeepdf decrypt enc.pdf --password secret --out dec.pdf` |
| 清理元数据 | `gerbeepdf clean-meta file.pdf --out clean.pdf` |
| 真涂黑 | `gerbeepdf redact file.pdf --page 1 --rect 40,740,200,40 --out red.pdf` |
| 书签（目录解析/导入导出/无损写入） | `gerbeepdf bookmarks file.pdf --out out.pdf [--from-toc] [--offset +1] [--from-headings] [--import toc.txt] [--export toc.csv] [--lossless]` |
| 骑缝章 | `gerbeepdf straddle-seal file.pdf --seal seal.png --out out.pdf [--edge left|right|top] [--width 40mm] [--height 40mm] [--offset 5mm] [--pages all|odd|even|1-10]` |
| 发票识别与拼版 | `gerbeepdf invoice-pack a.pdf b.pdf --out packed.pdf [--per-sheet 4] [--paper a4|a5] [--landscape] [--sort order|amount|date] [--json info.json]` |
| 批量盖章 | `gerbeepdf stamp a.pdf b.pdf --seal seal.png --out ./stamped [--pos bottom-right] [--margin 15mm] [--page last] [--size 40mm]`（也支持 `--keyword 签章处 --keyword-side right`、`--rect x,y,w,h`、`--overwrite`、`--ocr`） |
| 体积分析 | `gerbeepdf analyze file.pdf` |
| OCR | `gerbeepdf ocr scan.pdf --out searchable.pdf` |
| 导出 Word | `gerbeepdf word file.pdf --out out.rtf` |
| 提取内嵌图片 | `gerbeepdf extract-images file.pdf --out ./imgs [--format png|jpg|tiff|original] [--min 16] [--no-dedup] [--pages 1-3] [--skip-unused] [--no-alpha] [--list]` |
| 裁剪 | `gerbeepdf crop file.pdf --rect 50,50,300,400 --out cropped.pdf`（或 `--insets 10mm`、`--mode box|hard`、`--pages 1-3`；批量用 `--out-dir ./out a.pdf b.pdf`） |
| 修改页面尺寸 | `gerbeepdf pagesize file.pdf --size a4 --out a4.pdf`（也可 `a3/a5/letter/legal/595x842`；支持 `--fit contain|cover|stretch|none`、`--align center|top-left|...`、`--orientation keep|portrait|landscape`、`--rotate 0|90|180|270`、`--margin 10mm`、`--out-dir ./out a.pdf b.pdf` 批量） |
| N 合 1 | `gerbeepdf nup file.pdf --out nup.pdf --cols 2 --rows 2 [--paper a4|210x297mm] [--landscape] [--gap 3mm] [--margin 8mm] [--marks] [--rotate auto] [--pages 1-3]` |
| 小册子 | `gerbeepdf booklet file.pdf --out booklet.pdf [--per-sheet 2|4] [--paper a4] [--landscape] [--marks] [--fold] [--pages 1-8]` |
| 海报分块 | `gerbeepdf poster file.pdf --out poster.pdf --scale 2` |
| 一页拆两半 | `gerbeepdf halve file.pdf --out half.pdf --vertical` |
| AI 摘要 / 目录 / 问答 | `gerbeepdf summary file.pdf --out summary.md [--engine local|api] [--model path.gguf] [--ocr]`；`gerbeepdf toc file.pdf --out toc.md [--write-bookmarks out.pdf]`；`gerbeepdf ask file.pdf --question "营收多少" [--engine local|api] [--model path.gguf] [--json]`（安装本地模型后默认走本地大模型） |
| 出血位与裁切线 | `gerbeepdf bleed file.pdf --out out.pdf [--bleed 3mm] [--mode extend|marks] [--fill edge|scale|white] [--marks crop,fold,register,colorbar,info] [--fold-at 105mm] [--mark-area 5mm]` |
| 修复 PDF | `gerbeepdf repair broken.pdf --out fixed.pdf [--diagnose-only] [--strength light|standard|salvage] [--report report.json] [--deskew] [--allow-permission-bypass]` |
| 拍平批注表单 | `gerbeepdf flatten file.pdf --out flat.pdf [--keep-text] [--bake-forms] [--keep-links] [--keep-bookmarks] [--keep-metadata]` |
| 颜色与色域 | `gerbeepdf color file.pdf --mode grayscale --out gray.pdf [--keep-vector] [--binarize 180] [--background-only]`（`invert/adjust/cmyk`） |
| 编辑文档属性 | `gerbeepdf metadata file.pdf --out meta.pdf --title "标题" --author "作者" --keywords "k1,k2" --created 2026-01-01 --modified 2026-02-01`（批量：`gerbeepdf metadata --out-dir ./out --title "标题" a.pdf b.pdf`） |
| 印前处理链 | `gerbeepdf prepress file.pdf --out out.pdf --flatten --keep-text --bake-forms --keep-bookmarks --grayscale --keep-vector --title "标题"` |
| 对比 PDF | `gerbeepdf compare a.pdf b.pdf --mode both --threshold 0.01 --out report.md --json report.json --pdf-highlight report.pdf`（支持 `--pair smart|index`、`--dpi 150`、`--no-denoise`、`--shift 1`、`--ocr`、`--pages`） |
| 导出 Markdown | `gerbeepdf md file.pdf --out out.md [--pages 1-3] [--ocr] [--table md|html|plain] [--images] [--no-page-comments]` |
| 表格导出 | `gerbeepdf table file.pdf --out out.csv [--format csv|xls|json] [--pages 1-3] [--ocr] [--no-merge-pages] [--sheet-per-table]` |
| 键值导出 | `gerbeepdf kv file.pdf --out out.json [--rule invoice|contract|waybill|title] [--format json|csv|xls] [--pages 1-3]` |
| 导入转 PDF | `gerbeepdf import page.html --out page.pdf [--html-engine webkit|text] [--paper a4] [--margin 10mm] [--scale 1.0] [--libreoffice] [--fit contain|original|cover]`（批量：`gerbeepdf import --out-dir ./out --retry a.html b.docx c.png`） |
| 批量工作流（单文件快速） | `gerbeepdf workflow file.pdf --out out.pdf --steps "compress:balanced;watermark:机密;flatten;rename:invoice:{发票号码}_{开票日期:yyyyMMdd}:suffix;stamp:/path/seal.png:bottom-right:15:last:40;repair;outline;encrypt:pw;decrypt:pw;redact:1:40,700,200,40"` |
| 批量工作流（JSON 流水线） | `gerbeepdf run workflow.json ./files --out ./out [--dry-run] [--jobs 4] [--continue-on-error] [--retry] [--report report.csv]`（也可 `--template 发票归档` 用内置模板） |
| 文字转曲 | `gerbeepdf outline file.pdf --out outlined.pdf [--pages 1-3] [--missing-font abort|approx|box|rasterize] [--no-verify] [--keep-text]` |
| 按清单批量改名 | `gerbeepdf rename-from list.csv ./dir --match order|key|field [--key-col 名称] [--field-col 发票号 --field-name 发票号码] --template "{序号:3}_{客户}" [--dry-run] [--apply] [--csv map.csv]`（`rename --undo` 撤销） |
| 批量重命名（按内文） | `gerbeepdf rename ./dir --rule invoice --template "{发票号码}_{开票日期:yyyyMMdd}" --dry-run`（`--apply` 执行；`--regex "字段=正则"` 自定义；`--conflict suffix|skip`；`--csv map.csv` 导出对照表；`rename --undo` 撤销上次） |

> 提示：命令行完整用法可随时运行 `gerbeepdf help` 查看；所有命令的 `--out` 均写入新文件，不会修改源文件。
