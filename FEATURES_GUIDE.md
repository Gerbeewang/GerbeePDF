# GerbeePDF 功能使用教程

> 适用版本：v0.2.0。所有功能均本地离线运行，不上传文件、不需要账号。
> 下文默认从 **Finder 打开 GerbeePDF** 开始：打开 App 后点击工具栏「打开」或把 PDF / 图片拖进窗口，即可看到左侧缩略图侧栏与中间阅读区。

## 一、查看与阅读

| 功能 | 怎么使用（使用教程） |
|---|---|
| 打开 PDF / 图片 | 工具栏点「打开」，或按 `⌘O` 选择文件；也可以把 PDF / JPG / PNG 拖进窗口，或在 Finder 里对文件右键 → 用 GerbeePDF 打开。密码加密的 PDF 会弹出解锁框，输入打开密码后点「解锁」。 |
| 阅读与翻页 | 打开后中间是连续滚动阅读区。点左侧缩略图可跳到对应页；上方「视图」切换「阅读 / 组织」两种模式。 |
| 全文搜索 | 右上角搜索框输入关键词，会实时显示命中数与匹配片段，自动跳到第一处匹配位置。 |
| 缩略图浏览 | 左侧侧栏显示每页缩略图（大文档按需异步渲染），滚动时自动虚拟加载。 |
| 放大查看 | 用 PDF 阅读区的手势或触控板缩放（双指捏合）查看细节。 |

## 二、页面组织

| 功能 | 怎么使用（使用教程） |
|---|---|
| 合并多个 PDF / 图片 | 工具栏点「合并」→ 点「添加文件…」按顺序加入 PDF / JPG / PNG（可混合）→ 用上下箭头调整顺序 → 可点「选择输出…」指定保存位置，或直接点「开始合并」（默认保存到同目录、自动防重名）。 |
| 拆分 PDF | 工具栏点「拆分」→ 选择「每页拆成一个文件」、「每 N 页一个文件」或「按页范围分组（如 1-3,5）」→ 点「开始拆分」，结果按 `原文件名-split-xxx.pdf` 保存到原文件目录。 |
| 删除页面 | 左侧缩略图上右键 →「删除此页」，生成新文件（原文件不修改）。 |
| 旋转页面 | 左侧缩略图上右键 →「旋转 90°」，生成新文件。 |
| 选中页面 | 切到「组织」视图，点击缩略图右上角圆圈多选，或点「全选 / 清空」；很多面板的「范围」可以直接选「选中页」。 |
| 跳转到指定页 | 缩略图上右键 →「跳转到此页」；或在侧栏直接点对应缩略图。 |
| 重排 / 提取页面 | 目前 App 界面提供的是「从图片/PDF 合并」和「拆分 / 删页 / 旋转」；按选中页单独提取、重排等能力在命令行可用：`gerbeepdf extract file.pdf --pages 1,3 --out out.pdf`、`gerbeepdf reorder file.pdf --order 3,1,2 --out out.pdf`。 |

## 三、导出与压缩

| 功能 | 怎么使用（使用教程） |
|---|---|
| 导出为图片 | 工具栏点「导出图片」→ 选格式（PNG / JPG）→ 拖 DPI 滑块（72–600）→ 选 JPEG 质量 → 选范围（当前页 / 选中页 / 全部页面）→ 可勾选灰度、透明背景 → 点「选择输出目录并导出」。 |
| 压缩 PDF | 工具栏点「压缩」→ 选档位（无损 / 轻度 / 均衡 / 强力 / 极限）→ 可勾选「按目标体积自动调整」并填 MB / KB → 点「开始压缩」。结果保存为 `原文件名-压缩.pdf`；若压缩后反而更大，会保留原文件并提示。 |
| 提取内嵌图片 | 点「更多」→「提取内嵌图片」→ 选输出格式（PNG / JPG）、最小像素过滤、是否去重 → 点「选择输出目录并提取」。JPEG 原图保持原样，其余无损导出为 PNG。 |

## 四、页面版面（v0.2.0 新增）

| 功能 | 怎么使用（使用教程） |
|---|---|
| 裁剪页面 | 点「更多」→「裁剪页面」→ 填写左边距 / 下边距 / 裁剪宽 / 裁剪高（单位 pt，左下角为原点，可点「使用当前页整页尺寸」参考）→ 选范围（当前页 / 选中页 / 全部页面）→ 点「执行裁剪」。矢量文字仍可搜索。 |
| 修改页面尺寸 | 点「更多」→「修改页面尺寸」→ 选目标纸张（A4 / A3 / A5 / Letter / Legal / 自定义）→ 可勾选「内容等比缩放并居中」「保持每页原本横竖方向」并设页边距 → 点「应用」。 |
| N 合 1（每张纸多页） | 点「更多」→「N 合 1」→ 设置每行页数 × 每列页数（如 2×2 = 每张 4 页）→ 选 A4 纵向 / 横向、页间距、外边距 → 可勾选「绘制页框」「显示每页页码」→ 点「生成 N 合 1 PDF」。 |
| 小册子（对折装订） | 点「更多」→「小册子」→ 选 A4 横向（对折成 A5）→ 点「生成小册子」。页数自动补足到 4 的倍数；每张纸左右各一页，按双面打印后对折的顺序排列。 |
| 海报分块 | 点「更多」→「海报分块」→ 拖动「放大倍数」（如 2× 得 2×2 = 4 块）→ 可关闭自动行列改填列 / 行、设分块重叠 → 点「生成海报分块」，得到可拼接打印的 PDF。 |
| 一页拆两半 | 点「更多」→「一页拆两半」→ 选「左右对半（竖切）」或「上下对半（横切）」→ 点「拆分为两页/原页」。 |

## 五、批注、表单与签章

| 功能 | 怎么使用（使用教程） |
|---|---|
| 添加批注（高亮 / 便签 / 自由文本） | 阅读界面点「批注」→ 选「高亮」或「便签」、选颜色 → 输入批注内容 → 点「添加并保存」，自动生成 `原文件名-批注.pdf`。 |
| 填表 | 点「更多」→「填表与签章」→ 在列出字段的输入框填写 → 点「保存表单值」。 |
| 本地签章 / 签名 | 同一面板里填「签章位置：第 N 页」→ 点「选择签章图片并盖章…」选 PNG / JPG 签章图，自动盖到指定页。 |
| 书签 | 点「更多」→「书签」→ 点「读取现有书签」或输入新书签标题 → 点「添加到当前页（第 N 页）」→ 点「保存书签」。注意：写入书签会重建 PDF，批注/表单可能丢失，建议先做书签再批注。 |
| 水印 | 点「更多」→「水印」→ 输入水印文字、字号、透明度、布局（居中斜向 / 平铺 / 四角）、颜色、范围 → 点「添加水印」。 |
| 页眉页脚 | 点「更多」→「页眉页脚」→ 在页眉 / 页脚的左、中、右输入文字，可用占位符 `{page}` 当前页、`{pages}` 总页数、`{title}` 标题、`{date}` 日期 → 点「应用」。 |
| 拍平批注与表单 | 点「更多」→「拍平批注表单」→ 点「开始拍平」。批注外观保留、文字仍可搜索，表单/链接等交互元素被移除。 |

## 六、安全与隐私

| 功能 | 怎么使用（使用教程） |
|---|---|
| 加密 PDF | 点「更多」→「加密 / 解密」→ 选「加密（设置密码）」→ 填打开密码（必填）和所有者密码（可选）→ 点「执行」。 |
| 解密 PDF | 同一面板选「解密（移除密码）」→ 输入当前打开密码 → 点「执行」，输出无密码的新文件。 |
| 真涂黑脱敏 | 点「更多」→「真涂黑脱敏」→ 填 X、Y、宽、高（pt，页面左下角为原点，针对当前页）→ 点「执行涂黑」。整页栅格化并覆盖黑块，底层文字不可再提取。 |
| 清理元数据 | 点「更多」→「清理元数据」，一键清空标题、作者、主题、关键词等文档属性并生成新文件。 |
| 编辑文档属性 | 点「更多」→「编辑文档属性」→ 填写标题 / 作者 / 主题 / 关键词 / 创建器 / 生成器（留空即清除）→ 点「保存属性」。 |
| 生成可搜索 PDF / 离线 OCR | 点「更多」→「离线 OCR」→ 填识别语言（默认 `zh-Hans,en-US`）、DPI，可勾选去背景增强 → 选「提取文本」或「生成可搜索 PDF」→ 点对应按钮。全程本地 Vision 识别。 |

## 七、转换、对比与修复

| 功能 | 怎么使用（使用教程） |
|---|---|
| 导出 Word | 点「更多」→「导出 Word」→ 选策略（可编辑 RTF / 保版面需可选 LibreOffice 扩展）→「选择输出并导出」。 |
| 导入并转为 PDF | 文件菜单 →「导入文档并转为 PDF…」→ 点「选择文件…」选 HTML / Word（.doc/.docx/.odt）/ RTF / 纯文本 / Markdown → 可设纸张方向、页边距、字号、页码 → 点「转换并打开」。 |
| 对比两个 PDF | 点「更多」→「对比 PDF」（或文件菜单 →「对比两个 PDF…」）→ 点「选择对比文件…」选另一份 PDF → 调整差异阈值 → 点「开始对比」，面板列出每页差异比例与文本差异。 |
| 修复 PDF | 点「更多」→「修复 PDF」（或文件菜单 →「修复 PDF…」）→ 点「修复当前文档」或「选择损坏文件…」。会先尝试逐页重写，失败时扫描对象重建交叉引用表。 |
| 颜色与色域 | 点「更多」→「颜色与色域」→ 选模式（转为灰度 / 反色 / 调整色彩 / 转换为 CMYK）→ 调到需要的亮度 / 对比度 / 饱和度与输出 DPI → 点「开始转换」。 |
| 元素体积分析 | 点「更多」→「元素体积分析」，列出文档中体积最大的对象（图片、字体、内容流等），可帮你判断该怎么压缩。 |

## 八、批量工作流

| 功能 | 怎么使用（使用教程） |
|---|---|
| 批量工作流 | 点「更多」→「批量工作流」（或文件菜单 →「批量工作流…」）→ 用下方按钮添加步骤（压缩 / 水印 / 页眉页脚 / 设置属性 / 灰度 / 反色 / 拍平 / OCR / 导出图片 / 导出 Word）→ 用上下箭头调整顺序、垃圾桶删除 → 点「运行工作流」，按顺序一次完成全部步骤。 |

## 九、打印

| 功能 | 怎么使用（使用教程） |
|---|---|
| 打印当前文档 | 按 `⌘P`（文件菜单 →「打印…」），打开系统打印对话框，可选打印机、页码范围、份数、纸型缩放。 |
| N 合 1 拼版后打印 | 工具栏点「打印」→ 选「N 合 1 拼版后打印（省纸）」→ 填每行 × 每列、纸张方向 → 点「打印…」，自动生成拼版并弹出系统打印对话框。 |

## 十、Finder 右键菜单

| 功能 | 怎么使用（使用教程） |
|---|---|
| 用 GerbeePDF 打开 | 在 Finder 选中文件右键 →「用 GerbeePDF 打开」。 |
| 快速合并为 PDF | 在 Finder 多选文件（PDF / JPG / PNG）右键 →「快速合并为 PDF」，按自然排序合并到同目录并自动防重名。 |
| 压缩 PDF | 在 Finder 选中 PDF 右键 →「压缩 PDF」，自动用均衡档位压缩到同目录。 |
| 导出为图片 | 在 Finder 选中 PDF 右键 →「导出为图片」，在文件同目录生成 `原文件名-图片/` 文件夹。 |
| 启用扩展 | App 工具栏点「右键菜单」（或设置 → 访达扩展）→ 若未启用，点「打开系统设置引导」，在系统设置 → 通用 → 登录项与扩展 → 文件扩展 中勾选 GerbeePDF；也可点「重新注册扩展」/「重启访达」；或安装快速操作兜底。 |

## 十一、其他

| 功能 | 怎么使用（使用教程） |
|---|---|
| 检查更新 | 「关于」弹窗或设置 → 更新 → 点「检查更新」，会对比 GitHub Releases 版本号并显示更新日志，可下载新版本。 |
| 设置 | 菜单栏 GerbeePDF → 设置，包含「通用」「访达扩展」「更新」三个标签页。 |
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
| 删页 / 旋转 / 提取 / 重排 | `gerbeepdf delete file.pdf --pages 2,4 --out out.pdf`；`gerbeepdf rotate file.pdf --pages 1 --degrees 90 --out out.pdf`；`gerbeepdf extract file.pdf --pages 1,3 --out out.pdf`；`gerbeepdf reorder file.pdf --order 3,1,2 --out out.pdf` |
| 导出图片 | `gerbeepdf images file.pdf --out ./imgs --format jpg --dpi 150` |
| 压缩 | `gerbeepdf compress file.pdf --out small.pdf --preset balanced --target 2MB` |
| 水印 / 页眉页脚 | `gerbeepdf watermark file.pdf --text "机密" --out wm.pdf`；`gerbeepdf headerfooter file.pdf --out hf.pdf --header "左|中|右" --footer "左|中|右"` |
| 加密 / 解密 | `gerbeepdf encrypt file.pdf --password secret --out enc.pdf`；`gerbeepdf decrypt enc.pdf --password secret --out dec.pdf` |
| 清理元数据 | `gerbeepdf clean-meta file.pdf --out clean.pdf` |
| 真涂黑 | `gerbeepdf redact file.pdf --page 1 --rect 40,740,200,40 --out red.pdf` |
| 体积分析 | `gerbeepdf analyze file.pdf` |
| OCR | `gerbeepdf ocr scan.pdf --out searchable.pdf` |
| 导出 Word | `gerbeepdf word file.pdf --out out.rtf` |
| 提取内嵌图片 | `gerbeepdf extract-images file.pdf --out ./imgs [--format png|jpg] [--min 16] [--no-dedup]` |
| 裁剪 | `gerbeepdf crop file.pdf --rect 50,50,300,400 --out cropped.pdf` |
| 修改页面尺寸 | `gerbeepdf pagesize file.pdf --size a4 --out a4.pdf`（也可 `a3/a5/letter/legal/595x842`） |
| N 合 1 | `gerbeepdf nup file.pdf --out nup.pdf --cols 2 --rows 2` |
| 小册子 | `gerbeepdf booklet file.pdf --out booklet.pdf` |
| 海报分块 | `gerbeepdf poster file.pdf --out poster.pdf --scale 2` |
| 一页拆两半 | `gerbeepdf halve file.pdf --out half.pdf --vertical` |
| 修复 PDF | `gerbeepdf repair broken.pdf --out fixed.pdf` |
| 拍平批注表单 | `gerbeepdf flatten file.pdf --out flat.pdf` |
| 颜色与色域 | `gerbeepdf color file.pdf --mode grayscale --out gray.pdf`（`invert/adjust/cmyk`） |
| 编辑文档属性 | `gerbeepdf metadata file.pdf --out meta.pdf --title "标题" --author "作者" --keywords "k1,k2"` |
| 对比 PDF | `gerbeepdf compare a.pdf b.pdf` |
| 导入转 PDF | `gerbeepdf import page.html --out page.pdf` |
| 批量工作流 | `gerbeepdf workflow file.pdf --out out.pdf --steps "compress:balanced;watermark:机密;flatten"` |

> 提示：命令行完整用法可随时运行 `gerbeepdf help` 查看；所有命令的 `--out` 均写入新文件，不会修改源文件。
