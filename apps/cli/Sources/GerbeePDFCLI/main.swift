// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
import Foundation
import PDFCoreKit
import PDFCompressKit
import PDFConvertKit
import PDFOCRKit
import PDFExtrasKit
import PDFKit
import AppKit

// GerbeePDF 命令行伴侣工具（本地离线）。
// 用法：gerbeepdf <命令> [参数...]，详见 gerbeepdf help

func printUsage() {
    print("""
    GerbeePDF \(GerbeePDFInfo.version) 本地离线 PDF 工具

    用法: gerbeepdf <命令> [选项]
    通用: 加密 PDF 在各命令后加 --password <打开密码>

    只读:
      info <pdf>                         输出页数/尺寸/元数据
      text <pdf> [--pages 1-3]           提取文本
      summary <pdf> --out summary.md [--pages 1-10] [--ocr] [--engine local|api] [--model path.gguf]
      toc <pdf> --out toc.md [--write-bookmarks out.pdf] [--ocr]
      ask <pdf> --question "问题" [--top 4] [--json] [--engine local|api] [--model path.gguf]
      md <pdf> --out out.md [--pages 1-3] [--ocr] [--table md|html|plain] [--images] [--no-page-comments]
      table <pdf> --out out.csv [--format csv|xls|json] [--pages 1-3] [--ocr] [--no-merge-pages] [--sheet-per-table]
      kv <pdf> --out out.json [--rule invoice|contract|waybill|title] [--format json|csv|xls] [--pages 1-3]
      search <pdf> <关键词>              全文搜索

    页面组织:
      merge <输出pdf> <输入1> [输入2...]  合并 PDF/图片（支持混排）
      split <pdf> --mode each|n|ranges --out <目录> [--n 2] [--ranges "1-3,5"]
      delete <pdf> --pages 2,4 --out <pdf>
      rotate <pdf> --pages 1,3 --degrees 90 --out <pdf>
      extract <pdf> --pages 1,3 --out <pdf>
      reorder <pdf> --order 3,1,2 --out <pdf>
      interleave <odd.pdf> <even.pdf> --out <pdf> [--flip-back] [--uneven pad|truncate|error]
      interleave <one.pdf> --split --out <pdf> [--odd-pages 1,3] [--even-pages 2,4] [--flip-back] [--uneven pad|truncate|error]

    导出/压缩:
      images <pdf> --out <目录> [--format png|jpg] [--dpi 150] [--pages 1-3] [--transparent] [--grayscale]
      compress <pdf> --out <pdf> [--preset lossless|light|balanced|strong|extreme] [--target 2MB]
      compress <pdf> --out <pdf> --exact 2MB [--tolerance 2%] [--strict-below] [--keep-text] [--priority size|quality]
      print <pdf> --out <pdf> [--pages all|current|1-3,5] [--paper a4|a3|a5|letter|legal|WxH] [--portrait|--landscape] [--fit fit|width|actual|custom] [--scale 100] [--margins top,bottom,left,right] [--copies 1] [--no-rotate] [--printer <名称>]

    P1:
      watermark <pdf> --text "机密" --out <pdf>
      headerfooter <pdf> --out <pdf> [--header "左|中|右"] [--footer "左|中|右"]
      encrypt <pdf> --password <pw> --out <pdf>
      decrypt <pdf> --password <pw> --out <pdf>
      clean-meta <pdf> --out <pdf>
      redact <pdf> --page 1 --rect 40,740,200,40 --out <pdf>
      analyze <pdf>

    P2:
      bookmarks <pdf> --out out.pdf [--from-toc] [--from-headings] [--import toc.txt|csv] [--offset +2] [--export toc.txt|csv] [--lossless]
      ocr <pdf> [--pages 1-3] [--langs zh-Hans,en-US] [--out <pdf>] [--remove-bg]
      word <pdf> --out <rtf> [--strategy editable|layout]

    扩展工具:
      appearance [show | set system|light|dark|glass | mode original|inverted|grayscale|papergray | reset]
      extract-images <pdf> --out <目录> [--format png|jpg|tiff|original] [--min 16] [--no-dedup] [--pages 1-3] [--skip-unused] [--no-alpha] [--list]
      crop <pdf> --out <pdf> [--rect x,y,w,h | --insets 10mm] [--mode box|hard] [--pages 1-3] [--out-dir <目录>]
      pagesize <pdf> --size a4|a3|a5|letter|legal|WxH --out <pdf> [--fit contain|cover|stretch|none] [--align center|top-left|...] [--orientation keep|portrait|landscape] [--rotate 0|90|180|270] [--margin 0mm] [--no-scale] [--out-dir <目录>]
      nup <pdf> --out <pdf> [--cols 2 --rows 2] [--paper a4|a3|a5|letter|legal|210x297mm] [--landscape] [--gap 8] [--margin 24] [--marks] [--rotate auto] [--pages 1-3] [--no-border] [--page-numbers]
      booklet <pdf> --out <pdf> [--per-sheet 2|4] [--paper a4] [--landscape] [--gap 0] [--margin 0] [--marks] [--fold] [--pages 1-3] [--border]
      poster <pdf> --out <pdf> [--scale 2] [--cols N --rows N] [--overlap 0] [--pages 1-3]
      halve <pdf> --out <pdf> [--vertical]
      repair <pdf> --out <pdf> [--diagnose-only] [--report report.json] [--strength light|standard|salvage] [--allow-permission-bypass] [--deskew] [--password pw]
      flatten <pdf> --out <pdf> [--pages 1-3] [--keep-text] [--bake-forms] [--keep-links] [--keep-bookmarks] [--keep-metadata]
      color <pdf> --mode grayscale|invert|adjust|cmyk --out <pdf> [--keep-vector] [--binarize 180] [--background-only] [--brightness 0] [--contrast 1] [--saturation 1] [--dpi 150]
      invoice-pack <pdf...> --out packed.pdf [--per-sheet 4] [--paper a4|a5] [--landscape] [--sort order|amount|date] [--no-trim] [--no-summary] [--json info.json]
      stamp <pdf...> --seal seal.png --out <目录或pdf> [--pos bottom-right|center|top-left|...] [--margin 15mm] [--page last|first|all|odd|even|1-3] [--size 40mm] [--keyword 签章 --keyword-side right --keyword-gap 5mm] [--rect x,y,w,h] [--overwrite] [--ocr]
      straddle-seal <pdf> --seal seal.png --out <pdf> [--edge left|right|top] [--width 40mm] [--height 40mm] [--offset 5mm] [--pages all|odd|even|first|last|1-10]
      outline <pdf> --out outlined.pdf [--pages 1-3] [--missing-font abort|approx|box] [--no-verify] [--keep-text]
      bleed <pdf> --out <pdf> [--bleed 3mm] [--mode extend|marks] [--fill edge|scale|white] [--marks crop,fold,register,colorbar,info] [--fold-at 105mm] [--mark-area 5mm]
      metadata <pdf> --out <pdf> [--title T] [--author A] [--subject S] [--keywords "k1,k2"] [--created YYYY-MM-DD] [--modified YYYY-MM-DD] [--out-dir <目录>]
      prepress <pdf> --out <pdf> [--flatten] [--keep-text] [--bake-forms] [--keep-links] [--keep-bookmarks] [--grayscale|--invert] [--keep-vector] [--binarize 180] [--background-only] [--title T]
      compare <left.pdf> <right.pdf> [--mode both|text|visual] [--threshold 0.01] [--pages 1-10] [--dpi 150] [--pair index|smart] [--no-denoise] [--shift 1] [--ocr] [--out report.md] [--json report.json] [--pdf-highlight report.pdf]
      import <doc> --out <pdf> [--landscape] [--paper a4|a3|a5|letter|legal|210x297mm] [--margin 56] [--margin 10mm] [--font 14] [--scale 1.0] [--html-engine webkit|text] [--libreoffice] [--fit contain|original|cover] [--retry] [--out-dir <目录>]
      workflow <pdf> --out <pdf> --steps "compress:balanced;watermark:机密;grayscale;flatten;rename:invoice:{发票号码};stamp:/path/seal.png:bottom-right:15:last:40;repair;outline;encrypt:pw;decrypt:pw;redact:1:40,700,200,40"
      run <workflow.json> <输入文件或目录...> --out <输出目录> [--dry-run] [--jobs 4] [--continue-on-error] [--retry] [--report report.csv|report.json] [--template invoice|contract|scan|outline]
      rename-from <list.csv> <目录或文件...> [--match order|key|field] [--key-col 名称] [--field-col 发票号码] [--rule invoice] [--template "{序号:3}_{客户}"] [--dry-run] [--apply] [--undo] [--csv map.csv]
      rename <文件或目录...> [--rule invoice|contract|waybill|title] [--template "{发票号码}_{开票日期:yyyyMMdd}"] [--regex "字段=正则"] [--dry-run] [--apply] [--conflict suffix|skip] [--force] [--undo] [--csv map.csv]
    """)
}

// 参数解析（按子命令隔离布尔开关与带值选项，见 PDFCoreKit.CLIArgumentParser）
func parsePageList(_ s: String) -> [Int] {
    var out: [Int] = []
    for part in s.split(whereSeparator: { ",，;；".contains($0) }) {
        let t = part.trimmingCharacters(in: .whitespaces)
        if t.contains("-") {
            let nums = t.split(separator: "-").compactMap { Int($0) }
            // 逆序或非法区间（如 5-3）直接忽略/报错，避免 Swift Range 致命崩溃
            if nums.count == 2, nums[0] >= 1, nums[1] >= nums[0] {
                out.append(contentsOf: Array(nums[0]...nums[1]).map { $0 - 1 })
            }
        } else if let n = Int(t), n >= 1 { out.append(n - 1) }
    }
    return out.filter { $0 >= 0 }
}

func parseRect(_ s: String) -> CGRect {
    let p = s.split(separator: ",").compactMap { Double($0) }
    guard p.count == 4 else { return .zero }
    return CGRect(x: p[0], y: p[1], width: p[2], height: p[3])
}


func patchedMetadata(from flags: [String: String], base: MetadataService.DocumentMetadata) -> MetadataService.DocumentMetadata {
    var m = base
    if let v = flags["title"] { m.title = v }
    if let v = flags["author"] { m.author = v }
    if let v = flags["subject"] { m.subject = v }
    if let v = flags["keywords"] {
        m.keywords = v.split(whereSeparator: { ",;，；".contains($0) }).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }
    if let v = flags["creator"] { m.creator = v }
    if let v = flags["producer"] { m.producer = v }
    let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"
    if let v = flags["created"], let d = f.date(from: v) { m.creationDate = d }
    if let v = flags["modified"], let d = f.date(from: v) { m.modificationDate = d }
    return m
}

func fail(_ msg: String) -> Never {
    FileHandle.standardError.write(Data(("错误：" + msg + "\n").utf8))
    exit(1)
}

let all = Array(CommandLine.arguments.dropFirst())
guard let cmd = all.first else { printUsage(); exit(0) }
if cmd == "help" || cmd == "--help" || cmd == "-h" { printUsage(); exit(0) }

let rest = Array(all.dropFirst())
let parsedArgs = CLIArgumentParser.parse(command: cmd, args: rest)
let pos = parsedArgs.positionals
let flags = parsedArgs.flags
let switches = parsedArgs.switches
let password = flags["password"]

switch cmd {
case "version", "--version", "-v":
    print("GerbeePDF \(GerbeePDFInfo.version) (build \(GerbeePDFInfo.build))")
case "appearance":
    // 查看 / 设置应用外观（跟随系统/浅色/深色/液体玻璃）与 PDF 页面显示模式（仅显示层，不改文档）
    let sub = pos.first?.lowercased()
    switch sub {
    case nil, "show":
        print("appearance: \(AppAppearance.load().rawValue)（\(AppAppearance.load().displayName)）")
        print("display-mode: \(GerbeePDFDisplayMode.load().rawValue)（\(GerbeePDFDisplayMode.load().displayName)）")
    case "set":
        guard let value = pos.dropFirst().first, let a = AppAppearance.parse(value) else {
            fail("用法: gerbeepdf appearance set system|light|dark|glass（glass 为液体玻璃别名 liquidglass，仅 macOS 26+ 生效）")
        }
        a.save()
        print("appearance 已设为 \(a.rawValue)（\(a.displayName)）→ 下次启动 GerbeePDF 生效")
    case "mode":
        guard let value = pos.dropFirst().first, let m = GerbeePDFDisplayMode.parse(value) else {
            fail("用法: gerbeepdf appearance mode original|inverted|grayscale|papergray")
        }
        m.save()
        print("display-mode 已设为 \(m.rawValue)（\(m.displayName)）→ 下次启动 GerbeePDF 生效")
    case "reset":
        UserDefaults.standard.removeObject(forKey: AppAppearance.defaultsKey)
        UserDefaults.standard.removeObject(forKey: GerbeePDFDisplayMode.defaultsKey)
        print("外观与页面显示模式已重置为默认（跟随系统 / 原样）")
    default:
        fail("未知子命令 \(sub ?? "")；用法: gerbeepdf appearance [show | set system|light|dark|glass | mode original|inverted|grayscale|papergray | reset]")
    }

case "info":
    guard let path = pos.first else { fail("需要 PDF 路径") }
    let url = URL(fileURLWithPath: path)
    do {
        let s = try PDFDocumentService.summary(url: url, password: password)
        print("文件: \(path)")
        print("页数: \(s.pageCount)")
        if let sz = s.firstPageSize { print("首页尺寸: \(Int(sz.width)) x \(Int(sz.height)) pt") }
        print("大小: \(PDFCompressor.formatBytes(s.fileSizeBytes))")
        print("加密: \(s.isEncrypted ? "是" : "否")")
        print("标题: \(s.title ?? "-")")
        print("作者: \(s.author ?? "-")")
        print("创建器: \(s.creator ?? "-")")
        print("生成器: \(s.producer ?? "-")")
    } catch { fail(error.localizedDescription) }

case "text":
    guard let path = pos.first else { fail("需要 PDF 路径") }
    let url = URL(fileURLWithPath: path)
    let pages = flags["pages"].map(parsePageList)
    do {
        for t in try PDFDocumentService.extractText(url: url, pages: pages, password: password) {
            print("--- 第 \(t.pageIndex + 1) 页 ---")
            print(t.text)
        }
    } catch { fail(error.localizedDescription) }

case "summary":
    guard let inPath = pos.first, let outPath = flags["out"] else { fail("用法: gerbeepdf summary <pdf> --out summary.md") }
    do {
        let url = URL(fileURLWithPath: inPath)
        let opts = LayoutOptions(useOCR: switches.contains("ocr") || !switches.contains("no-ocr"))
        let doc = try LayoutAnalyzer.analyze(url: url, options: opts,
                                             password: password, pageIndices: flags["pages"].map(parsePageList))
        let chunks = DocumentIndexer.chunk(layout: doc)
        let summary: AISummary
        let engineOpt = flags["engine"]?.lowercased()
        if let modelPath = flags["model"], let installed = LLMModelRegistry.inspect(gguf: URL(fileURLWithPath: modelPath)) {
            await MainActor.run {
                LLMModelRegistry.shared.register(installed)
                LLMModelRegistry.shared.selectedModelID = installed.id
            }
        }
        let hasLocalModel = await MainActor.run { LLMModelRegistry.shared.selectedModel != nil }
        let pref: AIEnginePreference?
        switch engineOpt {
        case "local": pref = .local
        case "api": pref = .api
        case "none", "extractive": pref = nil
        default: pref = (flags["model"] != nil || hasLocalModel) ? .local : nil
        }
        if let pref {
            let extracted = try AIDocumentTextExtractor.extract(url: url, password: password)
            summary = await AIAssistantService.summarizeDocumentAsync(
                text: extracted.fullText, title: doc.titles.first?.text ?? url.deletingPathExtension().lastPathComponent,
                pageCount: doc.pageCount, preference: pref,
                onError: { msg in FileHandle.standardError.write(Data(("提示：" + msg + "\n").utf8)) })
        } else {
            summary = AIAssistantService.summarize(chunks: chunks)
        }
        let md = AIAssistantService.markdown(summary)
        try md.write(toFile: outPath, atomically: true, encoding: .utf8)
        print("摘要完成：\(summary.sections.count) 个章节（引擎：\(summary.engine.displayName)）-> \(outPath)")
    } catch { fail(error.localizedDescription) }

case "toc":
    guard let inPath = pos.first else { fail("用法: gerbeepdf toc <pdf> [--out toc.md] [--write-bookmarks out.pdf]") }
    do {
        let opts = LayoutOptions(useOCR: switches.contains("ocr"))
        let doc = try LayoutAnalyzer.analyze(url: URL(fileURLWithPath: inPath), options: opts, password: password)
        let toc = AIAssistantService.buildTOC(layout: doc)
        func render(_ items: [TOCOutline], depth: Int) -> String {
            var out = ""
            for it in items {
                out += String(repeating: "  ", count: depth) + "- \(it.title)（第 \(it.pageIndex + 1) 页）\n"
                out += render(it.children, depth: depth + 1)
            }
            return out
        }
        let md = "# 目录\n\n" + render(toc, depth: 0)
        if let outPath = flags["out"] {
            try md.write(toFile: outPath, atomically: true, encoding: .utf8)
            print("目录已导出 -> \(outPath)")
        } else {
            print(md)
        }
        if let bmPath = flags["write-bookmarks"] {
            func toItems(_ items: [TOCOutline]) -> [BookmarkItem] {
                items.map { BookmarkItem(title: $0.title, pageIndex: $0.pageIndex, children: toItems($0.children)) }
            }
            try DocumentEnhancement.writeBookmarks(toItems(toc), to: URL(fileURLWithPath: inPath),
                                                   outputURL: URL(fileURLWithPath: bmPath), password: password)
            print("书签已写入 -> \(bmPath)")
        }
    } catch { fail(error.localizedDescription) }

case "ask":
    guard let inPath = pos.first, let question = flags["question"] else { fail("用法: gerbeepdf ask <pdf> --question \"问题\" [--top 4]") }
    do {
        let url = URL(fileURLWithPath: inPath)
        let doc = try LayoutAnalyzer.analyze(url: url, options: LayoutOptions(useOCR: true), password: password)
        let chunks = DocumentIndexer.chunk(layout: doc)
        let engineOpt = flags["engine"]?.lowercased()
        if let modelPath = flags["model"], let installed = LLMModelRegistry.inspect(gguf: URL(fileURLWithPath: modelPath)) {
            await MainActor.run {
                LLMModelRegistry.shared.register(installed)
                LLMModelRegistry.shared.selectedModelID = installed.id
            }
        }
        let hasLocalModel = await MainActor.run { LLMModelRegistry.shared.selectedModel != nil }
        var answer: AIAnswer
        let pref: AIEnginePreference?
        switch engineOpt {
        case "local": pref = .local
        case "api": pref = .api
        case "none", "extractive": pref = nil
        default: pref = (flags["model"] != nil || hasLocalModel) ? .local : nil
        }
        if let pref {
            let extracted = try AIDocumentTextExtractor.extract(url: url, password: password)
            answer = await AIAssistantService.answerDocumentAsync(
                question: question, text: extracted.fullText,
                title: doc.titles.first?.text ?? url.deletingPathExtension().lastPathComponent,
                preference: pref,
                onError: { msg in FileHandle.standardError.write(Data(("提示：" + msg + "\n").utf8)) })
        } else {
            answer = AIAssistantService.answer(question: question, chunks: chunks, topK: max(1, Int(flags["top"] ?? "4") ?? 4))
        }
        if switches.contains("json") {
            let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try enc.encode(answer)
            print(String(data: data, encoding: .utf8) ?? "{}")
        } else {
            print("问题：\(answer.question)")
            print("回答：\(answer.answer)")
            if !answer.citations.isEmpty {
                print("出处：")
                for c in answer.citations { print("  第 \(c.pageIndex + 1) 页：\(c.snippet)") }
            }
            print("（引擎：\(answer.engine.displayName)）")
        }
    } catch { fail(error.localizedDescription) }

case "md":
    guard let inPath = pos.first, let outPath = flags["out"] else { fail("用法: gerbeepdf md <pdf> --out out.md [--pages 1-3] [--ocr] [--table md|html|plain]") }
    do {
        let tableMode: LayoutOptions.TableExportMode
        switch (flags["table"] ?? "md").lowercased() {
        case "html": tableMode = .html
        case "plain", "text": tableMode = .plain
        default: tableMode = .markdown
        }
        let layoutOpts = LayoutOptions(useOCR: switches.contains("ocr"), tableMode: tableMode)
        let mdOpts = MarkdownWriter.Options(tableMode: tableMode,
                                            includePageComments: !switches.contains("no-page-comments"),
                                            exportImagePlaceholders: switches.contains("images"))
        let pages = flags["pages"].map(parsePageList)
        let doc = try LayoutAnalyzer.analyze(url: URL(fileURLWithPath: inPath), options: layoutOpts,
                                             password: password, pageIndices: pages)
        let md = MarkdownWriter.render(doc, options: mdOpts)
        try md.write(toFile: outPath, atomically: true, encoding: .utf8)
        let titleCount = doc.allElements.filter { $0.kind == .title }.count
        let paraCount = doc.allElements.filter { $0.kind == .paragraph }.count
        let listCount = doc.allElements.filter { $0.kind == .listItem }.count
        print("Markdown 已导出：标题 \(titleCount) / 段落 \(paraCount) / 列表 \(listCount) / 表格 \(doc.tables.count)\(doc.usedOCR ? "（含 OCR）" : "") -> \(outPath)")
    } catch { fail(error.localizedDescription) }

case "table":
    guard let inPath = pos.first, let outPath = flags["out"] else { fail("用法: gerbeepdf table <pdf> --out out.csv [--format csv|xls|json]") }
    do {
        let fmt: TabularExport.ExportFormat
        switch (flags["format"] ?? "csv").lowercased() {
        case "xls", "excel": fmt = .xls
        case "json": fmt = .json
        default: fmt = .csv
        }
        let options = TabularExport.Options(format: fmt, mergeAcrossPages: !switches.contains("no-merge-pages"),
                                            sheetPerTable: switches.contains("sheet-per-table"),
                                            pageIndices: flags["pages"].map(parsePageList),
                                            useOCR: switches.contains("ocr"))
        let outs = try TabularExport.exportTables(url: URL(fileURLWithPath: inPath),
                                                  outputURL: URL(fileURLWithPath: outPath),
                                                  options: options, password: password)
        for o in outs { print("OK \(o.path)") }
        print("表格导出完成：\(outs.count) 个文件")
    } catch { fail(error.localizedDescription) }

case "kv":
    guard let inPath = pos.first, let outPath = flags["out"] else { fail("用法: gerbeepdf kv <pdf> --out out.json [--rule invoice]") }
    do {
        let ruleSet = flags["rule"].flatMap { FieldRuleSet.byID($0) }
        let kvs = try TabularExport.extractKeyValues(url: URL(fileURLWithPath: inPath), ruleSet: ruleSet,
                                                     pageIndices: flags["pages"].map(parsePageList), password: password)
        let fmt: TabularExport.ExportFormat
        switch (flags["format"] ?? (outPath.lowercased().hasSuffix(".csv") ? "csv" : (outPath.lowercased().hasSuffix(".xls") ? "xls" : "json"))).lowercased() {
        case "csv": fmt = .csv
        case "xls": fmt = .xls
        default: fmt = .json
        }
        try TabularExport.exportKeyValues(kvs, to: URL(fileURLWithPath: outPath), format: fmt)
        for kv in kvs { print("\(kv.key) = \(kv.value)（第 \(kv.pageIndex + 1) 页，置信度 \(String(format: "%.2f", kv.confidence))）") }
        print("键值对导出完成：\(kvs.count) 项 -> \(outPath)")
    } catch { fail(error.localizedDescription) }

case "search":
    guard pos.count >= 2 else { fail("用法: gerbeepdf search <pdf> <关键词>") }
    let url = URL(fileURLWithPath: pos[0])
    do {
        let doc = try PDFDocumentService.open(url: url, password: password)
        let hits = PDFDocumentService.search(in: doc, query: pos[1])
        print("命中 \(hits.count) 处")
        for h in hits { print("第 \(h.pageIndex + 1) 页: \(h.snippet)") }
    } catch { fail(error.localizedDescription) }

case "merge":
    guard pos.count >= 2 else { fail("用法: gerbeepdf merge <输出pdf> <输入1> [输入2...]") }
    let out = URL(fileURLWithPath: pos[0])
    let inputs = pos.dropFirst().map { URL(fileURLWithPath: $0) }
    do {
        try PDFDocumentService.merge(inputs: inputs, outputURL: out, password: password) { p in
            FileHandle.standardError.write(Data("进度 \(Int(p * 100))%\r".utf8))
        }
        print("已合并 \(inputs.count) 个文件 -> \(out.path)")
    } catch { fail(error.localizedDescription) }

case "split":
    guard pos.count >= 1, let outDir = flags["out"] else { fail("用法: gerbeepdf split <pdf> --mode each|n|ranges --out <目录>") }
    let url = URL(fileURLWithPath: pos[0])
    let modeStr = flags["mode"] ?? "each"
    let mode: PDFDocumentService.SplitOptions.Mode
    switch modeStr {
    case "each": mode = .eachPage
    case "n": mode = .everyN(max(1, Int(flags["n"] ?? "2") ?? 2))
    case "ranges":
        do {
            let ranges = try PDFDocumentService.parsePageRanges(flags["ranges"] ?? "")
            mode = .ranges(ranges)
        } catch { fail(error.localizedDescription) }
    default: fail("未知 mode: \(modeStr)")
    }
    do {
        let outs = try PDFDocumentService.split(url: url, options: .init(mode: mode, outputDirectory: URL(fileURLWithPath: outDir),
                                                                         fileNamePrefix: url.deletingPathExtension().lastPathComponent + "-split"),
                                                password: password)
        print("已拆分 \(outs.count) 个文件到 \(outDir)")
    } catch { fail(error.localizedDescription) }

case "delete", "rotate", "extract", "reorder":
    guard let inPath = pos.first, let outPath = flags["out"] else { fail("需要 <pdf> --out <pdf>") }
    let url = URL(fileURLWithPath: inPath), out = URL(fileURLWithPath: outPath)
    do {
        switch cmd {
        case "delete":
            try PDFDocumentService.deletePages(url: url, pageIndices: parsePageList(flags["pages"] ?? ""), outputURL: out, password: password)
        case "rotate":
            let deg = Int(flags["degrees"] ?? "90") ?? 90
            try PDFDocumentService.rotatePages(url: url, pageIndices: parsePageList(flags["pages"] ?? ""), rotation: deg, outputURL: out, password: password)
        case "extract":
            try PDFDocumentService.extractPages(url: url, pageIndices: parsePageList(flags["pages"] ?? ""), outputURL: out, password: password)
        default:
            let order = (flags["order"] ?? "").split(separator: ",").compactMap { Int($0.trimmingCharacters(in: .whitespaces)).map { $0 - 1 } }
            try PDFDocumentService.reorder(url: url, newOrder: order, outputURL: out, password: password)
        }
        print("完成 -> \(out.path)")
    } catch { fail(error.localizedDescription) }

case "interleave":
    do {
        let policy: InterleaveService.UnevenPolicy
        switch (flags["uneven"] ?? "pad").lowercased() {
        case "truncate", "trim": policy = .truncate
        case "error", "fail": policy = .error
        default: policy = .pad
        }
        let options = InterleaveService.Options(flipBack: switches.contains("flip-back"), uneven: policy)
        if switches.contains("split") {
            guard let inPath = pos.first, let outPath = flags["out"] else { fail("用法: gerbeepdf interleave <one.pdf> --split --out <pdf>") }
            let odds = flags["odd-pages"].map(parsePageList)
            let evens = flags["even-pages"].map(parsePageList)
            let r = try InterleaveService.interleaveSingle(source: URL(fileURLWithPath: inPath),
                                                           outputURL: URL(fileURLWithPath: outPath),
                                                           oddPages: odds, evenPages: evens,
                                                           options: options, password: password)
            print("单文件奇偶交错完成：\(r.pageCount) 页（奇 \(r.oddCount) / 偶 \(r.evenCount)，补白 \(r.paddedBlankCount)）-> \(outPath)")
            for w in r.sizeWarnings { print("警告：\(w)") }
        } else {
            guard pos.count >= 2, let outPath = flags["out"] else { fail("用法: gerbeepdf interleave <odd.pdf> <even.pdf> --out <pdf> [--flip-back] [--uneven pad|truncate|error]") }
            let r = try InterleaveService.interleave(odd: URL(fileURLWithPath: pos[0]),
                                                     even: URL(fileURLWithPath: pos[1]),
                                                     outputURL: URL(fileURLWithPath: outPath),
                                                     options: options, password: password,
                                                     evenPassword: flags["even-password"])
            print("奇偶交错合并完成：\(r.pageCount) 页（奇 \(r.oddCount) / 偶 \(r.evenCount)，补白 \(r.paddedBlankCount)）-> \(outPath)")
            for w in r.sizeWarnings { print("警告：\(w)") }
        }
    } catch { fail(error.localizedDescription) }

case "images":
    guard pos.count >= 1, let outDir = flags["out"] else { fail("用法: gerbeepdf images <pdf> --out <目录>") }
    let url = URL(fileURLWithPath: pos[0])
    let fmt: ExportImageFormat = (flags["format"]?.lowercased() == "jpg" || flags["format"]?.lowercased() == "jpeg") ? .jpeg : .png
    let dpi = CGFloat(Double(flags["dpi"] ?? "150") ?? 150)
    let pages = flags["pages"].map(parsePageList)
    let transparent = switches.contains("transparent")
    let grayscale = switches.contains("grayscale")
    do {
        let results = try PDFDocumentService.exportImages(url: url,
            options: .init(outputDirectory: URL(fileURLWithPath: outDir), dpi: dpi, format: fmt,
                           pageIndices: pages, fileNamePrefix: url.deletingPathExtension().lastPathComponent,
                           transparentBackground: transparent && fmt == .png, grayscale: grayscale),
            password: password)
        for r in results { print("\(r.url.lastPathComponent)  \(r.pixelWidth)x\(r.pixelHeight)  \(PDFCompressor.formatBytes(r.byteSize))") }
        print("共导出 \(results.count) 张")
    } catch { fail(error.localizedDescription) }

case "compress":
    guard let inPath = pos.first, let outPath = flags["out"] else { fail("用法: gerbeepdf compress <pdf> --out <pdf>") }
    let preset = CompressionPreset(rawValue: flags["preset"] ?? "balanced") ?? .balanced
    func parseSize(_ t: String) -> Int64? {
        let s = t.uppercased().replacingOccurrences(of: " ", with: "")
        if s.hasSuffix("MB"), let v = Double(s.dropLast(2)) { return Int64(v * 1024 * 1024) }
        if s.hasSuffix("KB"), let v = Double(s.dropLast(2)) { return Int64(v * 1024) }
        if let v = Int64(s) { return v }
        return nil
    }
    var target: Int64?
    if let t = flags["target"] { target = parseSize(t) }
    do {
        if let exactRaw = flags["exact"] {
            // 精确目标体积求解（±tolerance%，默认 ±2%）
            guard let exactBytes = parseSize(exactRaw) else { fail("--exact 目标体积格式无效：\(exactRaw)") }
            let tolRaw = (flags["tolerance"] ?? "2%").replacingOccurrences(of: "%", with: "")
            let tolerance = Double(tolRaw) ?? 2.0
            let preferQuality = (flags["priority"] ?? "quality").lowercased() != "size"
            let opts = SizeTargetSolver.Options(
                targetBytes: exactBytes, tolerancePercent: tolerance,
                strictBelow: switches.contains("strict-below"),
                preferQuality: preferQuality,
                keepTextLayer: switches.contains("keep-text"),
                password: password)
            let r = try SizeTargetSolver.solve(inputURL: URL(fileURLWithPath: inPath),
                                               outputURL: URL(fileURLWithPath: outPath),
                                               options: opts) { p in
                FileHandle.standardError.write(Data("进度 \(Int(p * 100))%\r".utf8))
            }
            print("\(PDFCompressor.formatBytes(r.originalBytes)) -> \(PDFCompressor.formatBytes(r.finalBytes))（目标 \(PDFCompressor.formatBytes(r.targetBytes))，误差 \(String(format: "%+.1f", r.errorPercent))%，DPI \(Int(r.usedDPI))，质量 \(String(format: "%.2f", r.usedQuality))，耗时 \(String(format: "%.2f", r.elapsed))s，迭代 \(r.iterations) 次）")
            print(r.reached ? "结果：已达成目标" : "结果：未达成目标")
            if !r.note.isEmpty { print(r.note) }
        } else {
            let r = try PDFCompressor.compress(.init(inputURL: URL(fileURLWithPath: inPath), outputURL: URL(fileURLWithPath: outPath), preset: preset, targetBytes: target, password: password))
            print("\(PDFCompressor.formatBytes(r.originalBytes)) -> \(PDFCompressor.formatBytes(r.compressedBytes))（节省 \(String(format: "%.1f", r.savedPercent))%，档位 \(r.usedPreset.rawValue)）")
            if !r.note.isEmpty { print(r.note) }
        }
    } catch { fail(error.localizedDescription) }

case "print":
    guard let inPath = pos.first, let outPath = flags["out"] else { fail("用法: gerbeepdf print <pdf> --out <pdf> [--pages 1-3] ...") }
    let url = URL(fileURLWithPath: inPath)
    do {
        let orientation: String? = switches.contains("landscape") ? "landscape" : (switches.contains("portrait") ? "portrait" : nil)
        let parsed = try PrintCLIArguments.parse(pageRange: flags["pages"], fit: flags["fit"], scale: flags["scale"],
                                                 paper: flags["paper"], margins: flags["margins"], copies: flags["copies"],
                                                 orientation: orientation, autoRotate: !switches.contains("no-rotate"),
                                                 silent: switches.contains("silent"), printerName: flags["printer"])
        let r = try PrintPreparation.preparePDF(url: url, config: parsed.config, outputURL: URL(fileURLWithPath: outPath), password: password)
        print("已生成打印版 PDF（\(r.pageCount) 页，源自 \(r.sourcePageCount) 页）-> \(outPath)")
        // CLI 静默打印默认关闭：不直接向打印机发送任务，只生成打印版文件并提示
        if parsed.silent {
            print("提示：已指定 --silent，但 CLI 静默打印默认关闭；请使用系统打印队列或打开 \(outPath) 后打印。")
        }
    } catch { fail(error.localizedDescription) }

case "watermark":
    guard let inPath = pos.first, let outPath = flags["out"] else { fail("需要 <pdf> --out <pdf>") }
    let text = flags["text"] ?? "机密 CONFIDENTIAL"
    do {
        try DocumentEnhancement.addWatermark(url: URL(fileURLWithPath: inPath), options: .init(text: text), outputURL: URL(fileURLWithPath: outPath), password: password)
        print("水印已添加 -> \(outPath)")
    } catch { fail(error.localizedDescription) }

case "headerfooter":
    guard let inPath = pos.first, let outPath = flags["out"] else { fail("需要 <pdf> --out <pdf>") }
    // 保留空段（如 "|居中标题|"），不再吞掉前导空串导致居中/居右内容跑到最左侧
    let h = (flags["header"] ?? "").split(separator: "|", omittingEmptySubsequences: false).map(String.init)
    let f = (flags["footer"] ?? "").split(separator: "|", omittingEmptySubsequences: false).map(String.init)
    func at(_ a: [String], _ i: Int) -> String { i < a.count ? a[i] : "" }
    do {
        try DocumentEnhancement.addHeaderFooter(url: URL(fileURLWithPath: inPath),
            options: .init(headerLeft: at(h, 0), headerCenter: at(h, 1), headerRight: at(h, 2),
                           footerLeft: at(f, 0), footerCenter: at(f, 1), footerRight: at(f, 2)),
            outputURL: URL(fileURLWithPath: outPath), password: password)
        print("页眉页脚已添加 -> \(outPath)")
    } catch { fail(error.localizedDescription) }

case "encrypt":
    guard let inPath = pos.first, let outPath = flags["out"], let pw = flags["password"] else { fail("需要 <pdf> --password <pw> --out <pdf>") }
    do {
        try DocumentEnhancement.encrypt(url: URL(fileURLWithPath: inPath), userPassword: pw, ownerPassword: flags["owner"], outputURL: URL(fileURLWithPath: outPath))
        print("加密完成 -> \(outPath)")
    } catch { fail(error.localizedDescription) }

case "decrypt":
    guard let inPath = pos.first, let outPath = flags["out"], let pw = flags["password"] else { fail("需要 <pdf> --password <pw> --out <pdf>") }
    do {
        try DocumentEnhancement.decrypt(url: URL(fileURLWithPath: inPath), password: pw, outputURL: URL(fileURLWithPath: outPath))
        print("解密完成 -> \(outPath)")
    } catch { fail(error.localizedDescription) }

case "clean-meta":
    guard let inPath = pos.first, let outPath = flags["out"] else { fail("需要 <pdf> --out <pdf>") }
    do {
        try DocumentEnhancement.clearMetadata(url: URL(fileURLWithPath: inPath), outputURL: URL(fileURLWithPath: outPath), password: password)
        print("元数据已清理 -> \(outPath)")
    } catch { fail(error.localizedDescription) }

case "redact":
    guard let inPath = pos.first, let outPath = flags["out"] else { fail("需要 <pdf> --page 1 --rect x,y,w,h --out <pdf>") }
    let page = max(0, (Int(flags["page"] ?? "1") ?? 1) - 1)
    let rect = parseRect(flags["rect"] ?? "40,700,200,40")
    do {
        try DocumentEnhancement.redact(url: URL(fileURLWithPath: inPath), rectsByPage: [page: [rect]], outputURL: URL(fileURLWithPath: outPath), password: password)
        print("已涂黑第 \(page + 1) 页 -> \(outPath)")
    } catch { fail(error.localizedDescription) }

case "analyze":
    guard let inPath = pos.first else { fail("需要 <pdf>") }
    let items = DocumentEnhancement.analyzeElements(url: URL(fileURLWithPath: inPath))
    for item in items { print("\(item.kind)  \(PDFCompressor.formatBytes(item.bytes))  \(item.name)") }

case "ocr":
    guard let inPath = pos.first else { fail("需要 <pdf>") }
    let url = URL(fileURLWithPath: inPath)
    let langs = (flags["langs"] ?? "zh-Hans,en-US").split(separator: ",").map { String($0).trimmingCharacters(in: .whitespaces) }
    let pages = flags["pages"].map(parsePageList)
    let options = OCRService.Options(languages: langs, removeBackground: switches.contains("remove-bg"))
    do {
        if let outPath = flags["out"] {
            try OCRService.makeSearchablePDF(url: url, outputURL: URL(fileURLWithPath: outPath), pageIndices: pages, options: options, password: password)
            print("可搜索 PDF 已生成 -> \(outPath)")
        } else {
            for r in try OCRService.recognize(url: url, pageIndices: pages, options: options, password: password) {
                print("--- 第 \(r.pageIndex + 1) 页 ---")
                print(r.text)
            }
        }
    } catch { fail(error.localizedDescription) }

case "bookmarks":
    guard let inPath = pos.first else { fail("用法: gerbeepdf bookmarks <pdf> --out out.pdf [--from-toc] [--from-headings] [--import toc.txt] [--export toc.txt]") }
    let url = URL(fileURLWithPath: inPath)
    do {
        var bookmarks: [BookmarkItem] = []
        if switches.contains("from-toc") {
            let parsed = try BookmarkService.parseTOC(url: url, password: password, offset: BookmarkService.parseOffset(flags["offset"]))
            bookmarks = parsed.entries.map { BookmarkItem(title: $0.title, pageIndex: $0.resolvedPageIndex ?? max(0, $0.printedPage - 1)) }
            print("目录页解析：\(parsed.entries.count) 条（偏移 \(parsed.estimatedOffset)）")
        } else if switches.contains("from-headings") {
            let layout = try LayoutAnalyzer.analyze(url: url, options: LayoutOptions(useOCR: switches.contains("ocr")), password: password)
            bookmarks = BookmarkService.bookmarksFromHeadings(layout: layout)
            print("标题层级生成：\(BookmarkService.countBookmarks(bookmarks)) 条")
        } else if let importPath = flags["import"] {
            let text = try String(contentsOfFile: importPath, encoding: .utf8)
            bookmarks = importPath.lowercased().hasSuffix(".csv") ? BookmarkService.importCSV(text) : BookmarkService.importTXT(text)
            print("导入：\(BookmarkService.countBookmarks(bookmarks)) 条")
        } else {
            let doc = try PDFDocumentService.open(url: url, password: password)
            bookmarks = DocumentEnhancement.readBookmarks(from: doc)
            print("读取现有书签：\(BookmarkService.countBookmarks(bookmarks)) 条")
        }
        if let exportPath = flags["export"] {
            let content = exportPath.lowercased().hasSuffix(".csv") ? BookmarkService.exportCSV(bookmarks) : BookmarkService.exportTXT(bookmarks)
            try content.write(toFile: exportPath, atomically: true, encoding: .utf8)
            print("书签已导出 -> \(exportPath)")
        }
        if let outPath = flags["out"] {
            if switches.contains("lossless") {
                let r = try BookmarkService.writeLossless(bookmarks, to: url, outputURL: URL(fileURLWithPath: outPath), password: password)
                print("无损写入书签 \(r.bookmarkCount) 条（保留批注 \(r.preservedAnnotationCount)、表单 \(r.preservedFormCount)）-> \(outPath)")
                for w in r.warnings { print("提示：\(w)") }
            } else {
                try DocumentEnhancement.writeBookmarks(bookmarks, to: url, outputURL: URL(fileURLWithPath: outPath), password: password)
                print("书签已写入 \(BookmarkService.countBookmarks(bookmarks)) 条 -> \(outPath)")
            }
        }
    } catch { fail(error.localizedDescription) }

case "word":
    guard let inPath = pos.first, let outPath = flags["out"] else { fail("需要 <pdf> --out <rtf>") }
    let strategy: WordExportStrategy = (flags["strategy"] == "layout") ? .layoutPreserving : .editable
    do {
        try WordExporter.export(url: URL(fileURLWithPath: inPath), to: URL(fileURLWithPath: outPath), strategy: strategy, password: password)
        print("已导出 -> \(outPath)")
    } catch { fail(error.localizedDescription) }

// MARK: - 扩展工具

case "extract-images":
    guard let inPath = pos.first, let outDir = flags["out"] else { fail("用法: gerbeepdf extract-images <pdf> --out <目录>") }
    let url = URL(fileURLWithPath: inPath)
    let fmtRaw = (flags["format"] ?? "png").lowercased()
    let fmt: ExportImageFormat = (fmtRaw == "jpg" || fmtRaw == "jpeg") ? .jpeg : (fmtRaw == "tiff" ? .tiff : .png)
    let keepOriginal = (fmtRaw == "original") || switches.contains("original")
    let options = PDFImageExtractor.Options(format: fmt, minPixelSize: max(1, Int(flags["min"] ?? "16") ?? 16),
                                            pageIndices: flags["pages"].map(parsePageList),
                                            deduplicate: !switches.contains("no-dedup"),
                                            keepOriginalFormat: keepOriginal,
                                            preserveAlpha: !switches.contains("no-alpha"),
                                            skipUnreferenced: switches.contains("skip-unused"))
    do {
        let results = try PDFImageExtractor.extractImages(from: url, outputDirectory: URL(fileURLWithPath: outDir), options: options, password: password)
        let ok = results.filter { $0.fileURL != nil }
        for r in ok {
            let pages = r.pages.map { String($0 + 1) }.joined(separator: ",")
            print("\(r.fileURL!.lastPathComponent)  \(r.pixelWidth)x\(r.pixelHeight)  \(r.originalFormat.displayName) \(r.bitsPerComponent)bit \(r.colorSpaceName)  \(PDFCompressor.formatBytes(r.byteSize))  页:\(pages)\(r.referenced ? "" : " [未引用]")\(r.note.isEmpty ? "" : "  \(r.note)")")
        }
        let skipped = results.count - ok.count
        print("共提取 \(ok.count) 张图片到 \(outDir)\(skipped > 0 ? "（跳过 \(skipped) 张）" : "")")
        if switches.contains("list") {
            print("--- 全部图片清单 ---")
            for r in results {
                print("p\(r.pageIndex + 1) \(r.resourceName) \(r.pixelWidth)x\(r.pixelHeight) \(r.originalFormat.displayName) \(r.colorSpaceName) \(r.bitsPerComponent)bit \(r.fileURL?.lastPathComponent ?? "-") \(r.note)")
            }
        }
    } catch { fail(error.localizedDescription) }

case "crop":
    guard pos.count >= 1 else { fail("用法: gerbeepdf crop <pdf> --out <pdf> [--rect x,y,w,h | --insets 10mm] [--mode box|hard] [--pages 1-3]") }
    let inputURL = URL(fileURLWithPath: pos[0])
    let pages = flags["pages"].map(parsePageList)
    do {
        let options = try PageLayoutService.parseCropCLI(rect: flags["rect"], insets: flags["insets"],
                                                        mode: flags["mode"], pageIndices: pages)
        if let outDir = flags["out-dir"] {
            let inputs = pos.map { URL(fileURLWithPath: $0) }
            let outs = try PageLayoutService.cropBatch(urls: inputs, options: options, outputDirectory: URL(fileURLWithPath: outDir), password: password)
            for o in outs { print("-> \(o.path)") }
            print("批量裁剪完成 \(outs.count) 个文件")
        } else {
            guard let outPath = flags["out"] else { fail("需要 --out <pdf> 或 --out-dir <目录>") }
            let out = URL(fileURLWithPath: outPath)
            try PageLayoutService.crop(url: inputURL, options: options, outputURL: out, password: password)
            print("裁剪完成 -> \(outPath)")
        }
    } catch { fail(error.localizedDescription) }

case "pagesize":
    guard pos.count >= 1, let sizeStr = flags["size"]?.lowercased() else { fail("需要 <pdf> --size a4|a3|a5|letter|legal|WxH --out <pdf>") }
    let preset: PageLayoutService.PageSizePreset
    var custom: CGSize?
    switch sizeStr {
    case "a4": preset = .a4
    case "a3": preset = .a3
    case "a5": preset = .a5
    case "letter": preset = .letter
    case "legal": preset = .legal
    case "original": preset = .original
    default:
        let p = sizeStr.replacingOccurrences(of: "mm", with: "").split(whereSeparator: { $0 == "x" || $0 == "*" || $0 == "×" }).compactMap { Double($0) }
        guard p.count == 2 else { fail("未知尺寸: \(sizeStr)（示例: a4 或 595x842）") }
        preset = .custom
        custom = CGSize(width: p[0], height: p[1])
    }
    do {
        let explicitOrientation: String? = switches.contains("landscape") ? "landscape" : (switches.contains("portrait") ? "portrait" : nil)
        let options = try PageLayoutService.parseResizeCLI(preset: preset, customSize: custom,
                                                           fit: flags["fit"], align: flags["align"],
                                                           orientation: explicitOrientation,
                                                           margin: flags["margin"], rotate: flags["rotate"],
                                                           keepOrientation: !switches.contains("no-keep-orientation"))
        if let outDir = flags["out-dir"] {
            let inputs = pos.map { URL(fileURLWithPath: $0) }
            let outs = try PageLayoutService.changePageSizeBatch(urls: inputs, options: options, outputDirectory: URL(fileURLWithPath: outDir), password: password)
            for o in outs { print("-> \(o.path)") }
            print("批量改尺寸完成 \(outs.count) 个文件")
        } else {
            guard let outPath = flags["out"] else { fail("需要 --out <pdf> 或 --out-dir <目录>") }
            try PageLayoutService.changePageSize(url: URL(fileURLWithPath: pos[0]), options: options, outputURL: URL(fileURLWithPath: outPath), password: password)
            print("页面尺寸已调整 -> \(outPath)")
        }
    } catch { fail(error.localizedDescription) }

case "nup":
    guard let inPath = pos.first, let outPath = flags["out"] else { fail("需要 <pdf> --out <pdf>") }
    let paper = flags["paper"].flatMap { PageLayoutService.parsePaperSize($0) } ?? CGSize(width: 595.28, height: 841.89)
    let options = PageLayoutService.NUpOptions(columns: Int(flags["cols"] ?? "2") ?? 2, rows: Int(flags["rows"] ?? "2") ?? 2,
                                               paperSize: paper,
                                               landscape: switches.contains("landscape"),
                                               gap: LengthUnit.parsePoints(flags["gap"] ?? "8", defaultUnit: .pt) ?? 8,
                                               margin: LengthUnit.parsePoints(flags["margin"] ?? "24", defaultUnit: .pt) ?? 24,
                                               drawBorder: !switches.contains("no-border"),
                                               showPageNumbers: switches.contains("page-numbers"),
                                               drawCropMarks: switches.contains("marks"),
                                               drawRegistration: switches.contains("marks"),
                                               autoRotate: (flags["rotate"] ?? "none").lowercased() == "auto",
                                               pageIndices: flags["pages"].map(parsePageList))
    do {
        try PageLayoutService.nUp(url: URL(fileURLWithPath: inPath), options: options, outputURL: URL(fileURLWithPath: outPath), password: password)
        print("N 合 1 完成 -> \(outPath)")
    } catch { fail(error.localizedDescription) }

case "booklet":
    guard let inPath = pos.first, let outPath = flags["out"] else { fail("需要 <pdf> --out <pdf>") }
    let perSheet = max(2, Int(flags["per-sheet"] ?? "2") ?? 2)
    let paper = flags["paper"].flatMap { PageLayoutService.parsePaperSize($0) } ?? CGSize(width: 595.28, height: 841.89)
    let options = PageLayoutService.BookletOptions(paperSize: paper,
                                                  landscape: switches.contains("landscape") || !switches.contains("portrait"),
                                                  gap: LengthUnit.parsePoints(flags["gap"] ?? "0", defaultUnit: .pt) ?? 0,
                                                  margin: LengthUnit.parsePoints(flags["margin"] ?? "0", defaultUnit: .pt) ?? 0,
                                                  drawBorder: switches.contains("border"),
                                                  pagesPerSheet: perSheet,
                                                  pageIndices: flags["pages"].map(parsePageList),
                                                  drawFoldLine: switches.contains("fold"),
                                                  drawCropMarks: switches.contains("marks"),
                                                  drawRegistration: switches.contains("marks"),
                                                  autoRotate: (flags["rotate"] ?? "none").lowercased() == "auto")
    do {
        let padded = try PageLayoutService.makeBooklet(url: URL(fileURLWithPath: inPath), options: options, outputURL: URL(fileURLWithPath: outPath), password: password)
        print("小册子已生成（\(padded) 页，每张 \(perSheet) 页 -> \(padded / (perSheet == 4 ? 8 : 4)) 张纸）-> \(outPath)")
    } catch { fail(error.localizedDescription) }

case "poster":
    guard let inPath = pos.first, let outPath = flags["out"] else { fail("需要 <pdf> --out <pdf>") }
    let options = PageLayoutService.PosterOptions(scale: CGFloat(Double(flags["scale"] ?? "2") ?? 2),
                                                  columns: flags["cols"].flatMap { Int($0) },
                                                  rows: flags["rows"].flatMap { Int($0) },
                                                  overlap: CGFloat(Double(flags["overlap"] ?? "0") ?? 0),
                                                  drawBorder: !switches.contains("no-border"))
    do {
        let pages = flags["pages"].map(parsePageList)
        let r = try PageLayoutService.makePoster(url: URL(fileURLWithPath: inPath), options: options, outputURL: URL(fileURLWithPath: outPath), pageIndices: pages, password: password)
        print("海报分块完成：\(r.columns)×\(r.rows) = \(r.pageCount) 块 -> \(outPath)")
    } catch { fail(error.localizedDescription) }

case "halve":
    guard let inPath = pos.first, let outPath = flags["out"] else { fail("需要 <pdf> --out <pdf>") }
    do {
        try PageLayoutService.halvePages(url: URL(fileURLWithPath: inPath), vertical: switches.contains("vertical"), outputURL: URL(fileURLWithPath: outPath), password: password)
        print("拆半完成 -> \(outPath)")
    } catch { fail(error.localizedDescription) }

case "repair":
    guard let inPath = pos.first else { fail("需要 <pdf> --out <pdf> [--diagnose-only]") }
    let url = URL(fileURLWithPath: inPath)
    let diagnoseOnly = switches.contains("diagnose-only") || flags["out"] == nil
    let strength: RepairReport.Strength
    switch (flags["strength"] ?? "standard").lowercased() {
    case "light": strength = .light
    case "salvage": strength = .salvage
    default: strength = .standard
    }
    do {
        if diagnoseOnly && flags["out"] == nil {
            let report = PDFDiagnostics.diagnose(url: url, password: password)
            print(report.textReport)
            if let rp = flags["report"] { try report.jsonText().write(toFile: rp, atomically: true, encoding: .utf8); print("诊断报告 -> \(rp)") }
            break
        }
        guard let outPath = flags["out"] else { fail("需要 --out <pdf> 或 --diagnose-only") }
        let options = RepairOptions(strength: strength, diagnoseOnly: diagnoseOnly,
                                    allowPermissionBypass: switches.contains("allow-permission-bypass"),
                                    deskewScans: switches.contains("deskew"),
                                    password: password)
        let r = try PDFRepairService.repair(url: url, outputURL: URL(fileURLWithPath: outPath), options: options)
        print(r.report.textReport)
        if let rp = flags["report"] {
            try r.report.jsonText().write(toFile: rp, atomically: true, encoding: .utf8)
            print("修复报告 -> \(rp)")
        }
        if diagnoseOnly {
            print("仅诊断模式，未写出修复文件")
        } else {
            print("修复完成（\(r.method)，\(r.pageCount) 页）-> \(outPath)")
            if !r.note.isEmpty { print(r.note) }
        }
    } catch { fail(error.localizedDescription) }

case "flatten":
    guard let inPath = pos.first, let outPath = flags["out"] else { fail("需要 <pdf> --out <pdf>") }
    let options = FlattenOptions(keepTextLayer: switches.contains("keep-text"),
                                 bakeFormValues: switches.contains("bake-forms"),
                                 keepLinks: switches.contains("keep-links"),
                                 keepBookmarks: switches.contains("keep-bookmarks"),
                                 keepMetadata: switches.contains("keep-metadata"))
    do {
        try FlattenService.flatten(url: URL(fileURLWithPath: inPath), outputURL: URL(fileURLWithPath: outPath),
                                   options: options, pageIndices: flags["pages"].map(parsePageList), password: password)
        print("已拍平 -> \(outPath)")
    } catch { fail(error.localizedDescription) }

case "color":
    guard let inPath = pos.first, let outPath = flags["out"] else { fail("需要 <pdf> --mode grayscale|invert|adjust|cmyk --out <pdf>") }
    let modeStr = flags["mode"] ?? "grayscale"
    guard let mode = ColorService.Mode(rawValue: modeStr) else { fail("未知模式: \(modeStr)") }
    let bin: UInt8? = flags["binarize"].flatMap { UInt8($0) }
    let options = ColorService.Options(mode: mode,
                                       brightness: CGFloat(Double(flags["brightness"] ?? "0") ?? 0),
                                       contrast: CGFloat(Double(flags["contrast"] ?? "1") ?? 1),
                                       saturation: CGFloat(Double(flags["saturation"] ?? "1") ?? 1),
                                       dpi: CGFloat(Double(flags["dpi"] ?? "150") ?? 150),
                                       keepVector: switches.contains("keep-vector"),
                                       binarizeThreshold: bin,
                                       backgroundOnly: switches.contains("background-only"))
    do {
        try ColorService.convert(url: URL(fileURLWithPath: inPath), options: options, outputURL: URL(fileURLWithPath: outPath), password: password)
        print("\(mode.displayName)完成 -> \(outPath)")
    } catch { fail(error.localizedDescription) }

case "invoice-pack":
    guard pos.count >= 1, let outPath = flags["out"] else { fail("用法: gerbeepdf invoice-pack <pdf...> --out packed.pdf [--per-sheet 4] [--paper a4] [--sort order|amount|date]") }
    do {
        let paper = flags["paper"].flatMap { PageLayoutService.parsePaperSize($0) } ?? CGSize(width: 595.28, height: 841.89)
        let sort: InvoiceService.SortOrder = (flags["sort"]?.lowercased() == "amount") ? .amount : ((flags["sort"]?.lowercased() == "date") ? .date : .order)
        let opts = InvoiceService.PackOptions(perSheet: max(1, Int(flags["per-sheet"] ?? "4") ?? 4),
                                              paperSize: paper, landscape: switches.contains("landscape"),
                                              sort: sort,
                                              trimWhitespace: !switches.contains("no-trim"),
                                              showSummary: !switches.contains("no-summary"),
                                              showInvoiceLabel: !switches.contains("no-label"),
                                              allowOCR: !switches.contains("no-ocr"))
        let inputs = pos.map { URL(fileURLWithPath: $0) }
        let r = try InvoiceService.pack(urls: inputs, outputURL: URL(fileURLWithPath: outPath), options: opts, password: password)
        print("发票拼版完成：\(r.invoiceCount) 张 -> \(r.sheetCount) 张纸，总金额 \(String(format: "%.2f", r.totalAmount)) -> \(outPath)")
        for inv in r.invoices {
            print("  [\(inv.kind.displayName)] \(inv.invoiceNumber.isEmpty ? "-" : inv.invoiceNumber) \(inv.date) \(inv.amount.map { String(format: "%.2f", $0) } ?? "-") (置信度 \(String(format: "%.2f", inv.confidence)))")
        }
        if let jsonPath = flags["json"] {
            let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .sortedKeys]
            try enc.encode(r.invoices).write(to: URL(fileURLWithPath: jsonPath))
            print("识别结果 JSON -> \(jsonPath)")
        }
    } catch { fail(error.localizedDescription) }

case "stamp":
    guard pos.count >= 1, let sealPath = flags["seal"], let outArg = flags["out"] else {
        fail("用法: gerbeepdf stamp <pdf...> --seal seal.png --out <目录或pdf> [--pos bottom-right] [--margin 15mm] [--page last] [--size 40mm]")
    }
    do {
        let (placement, selector) = try BatchStampService.parseCLIPlacement(
            seal: URL(fileURLWithPath: sealPath), pos: flags["pos"], margin: flags["margin"],
            page: flags["page"], size: flags["size"], keyword: flags["keyword"],
            keywordSide: flags["keyword-side"], keywordGap: flags["keyword-gap"], absRect: flags["rect"])
        let outURL = URL(fileURLWithPath: outArg)
        var isDir: ObjCBool = false
        let outIsDir = FileManager.default.fileExists(atPath: outURL.path, isDirectory: &isDir) ? isDir.boolValue
            : pos.count > 1 || !outArg.lowercased().hasSuffix(".pdf")
        let inputs = pos.map { URL(fileURLWithPath: $0) }
        if inputs.count == 1 && !outIsDir {
            // 单文件输出到指定 PDF 路径
            let count = try BatchStampService.stamp(url: inputs[0], outputURL: outURL, placements: [placement],
                                                    password: password, allowOCRForKey: switches.contains("ocr"))
            print("盖章完成：\(count) 页 -> \(outArg)")
        } else {
            let options = BatchStampService.Options(placements: [placement], outputDirectory: outURL,
                                                    suffix: "-盖章", overwrite: switches.contains("overwrite"),
                                                    allowOCRForKey: switches.contains("ocr"), password: password)
            let results = BatchStampService.stampBatch(urls: inputs, options: options)
            for r in results {
                if r.success { print("OK  \(URL(fileURLWithPath: r.inputPath).lastPathComponent) -> \(URL(fileURLWithPath: r.outputPath).lastPathComponent)（\(r.stampedPageCount) 页）") }
                else { print("FAIL \(URL(fileURLWithPath: r.inputPath).lastPathComponent)：\(r.error ?? "未知错误")") }
            }
            let ok = results.filter { $0.success }.count
            print("批量盖章完成：成功 \(ok) 个，失败 \(results.count - ok) 个")
            if ok == 0 { exit(1) }
        }
        _ = selector
    } catch { fail(error.localizedDescription) }

case "straddle-seal":
    guard let inPath = pos.first, let outPath = flags["out"], let sealPath = flags["seal"] else {
        fail("用法: gerbeepdf straddle-seal <pdf> --seal seal.png --out out.pdf [--edge left|right|top] [--width 40mm] [--height 40mm] [--offset 5mm] [--pages all|odd|even|1-10]")
    }
    do {
        let edge: StraddleEdge = StraddleEdge(rawValue: (flags["edge"] ?? "left").lowercased()) ?? .left
        let url = URL(fileURLWithPath: inPath)
        let doc = try PDFDocumentService.open(url: url, password: password)
        let pages = try StraddleSealService.PageSelectorCLI.parse(flags["pages"], total: doc.pageCount)
        let width = LengthUnit.parsePoints(flags["width"] ?? "40mm", defaultUnit: .mm) ?? LengthUnit.mm.toPoints(40)
        let height = LengthUnit.parsePoints(flags["height"] ?? "40mm", defaultUnit: .mm) ?? LengthUnit.mm.toPoints(40)
        let offset = LengthUnit.parsePoints(flags["offset"] ?? "5mm", defaultUnit: .mm) ?? LengthUnit.mm.toPoints(5)
        let options = StraddleSealService.Options(imageURL: URL(fileURLWithPath: sealPath), edge: edge,
                                                  totalWidth: width, height: height, offsetFromEdge: offset,
                                                  pageIndices: pages)
        let r = try StraddleSealService.apply(url: url, outputURL: URL(fileURLWithPath: outPath), options: options, password: password)
        print("骑缝章完成：\(r.sealedPages.count) 页参与（\(edge.displayName)）-> \(outPath)")
        for w in r.warnings { print("警告：\(w)") }
    } catch { fail(error.localizedDescription) }

case "outline":
    guard let inPath = pos.first, let outPath = flags["out"] else { fail("用法: gerbeepdf outline <pdf> --out outlined.pdf [--missing-font abort|approx|box]") }
    do {
        let opts = OutlineService.Options(pageIndices: flags["pages"].map(parsePageList),
                                          missingFontPolicy: OutlineService.MissingFontPolicy.parse(flags["missing-font"]),
                                          verifyPixels: !switches.contains("no-verify"),
                                          keepInvisibleTextLayer: switches.contains("keep-text"))
        let r = try OutlineService.outline(url: URL(fileURLWithPath: inPath), outputURL: URL(fileURLWithPath: outPath),
                                           options: opts, password: password)
        print("转曲完成：\(r.pageCount) 页，字体 \(r.fonts.count) 种\(r.missingFonts.isEmpty ? "" : "（缺失 \(r.missingFonts.count) 种：\(r.missingFonts.joined(separator: "、"))）")，最大像素差 \(String(format: "%.2f%%", r.maxPixelDiff * 100)) -> \(outPath)")
        if !r.unconvertiblePages.isEmpty { print("无法转曲页：\(r.unconvertiblePages.map { String($0 + 1) }.joined(separator: ","))") }
        for w in r.warnings { print("警告：\(w)") }
    } catch { fail(error.localizedDescription) }

case "bleed":
    guard let inPath = pos.first, let outPath = flags["out"] else { fail("需要 <pdf> --out <pdf> [--bleed 3mm]") }
    do {
        let opts = try BleedService.parseCLI(bleed: flags["bleed"], mode: flags["mode"], fill: flags["fill"],
                                             marks: flags["marks"], foldAt: flags["fold-at"])
        let r = try BleedService.apply(url: URL(fileURLWithPath: inPath), outputURL: URL(fileURLWithPath: outPath),
                                       options: opts, password: password)
        print(String(format: "出血完成：%d 页，成品框 %.1f×%.1f pt，出血框 %.1f×%.1f pt，MediaBox %.1f×%.1f pt -> %@",
                     r.pageCount, r.trimBox.width, r.trimBox.height, r.bleedBox.width, r.bleedBox.height,
                     r.mediaBox.width, r.mediaBox.height, outPath))
    } catch { fail(error.localizedDescription) }

case "metadata":
    let url: URL
    let outPath: String
    if let inPath = pos.first, let o = flags["out"] {
        url = URL(fileURLWithPath: inPath); outPath = o
    } else if let first = pos.first, let outDir = flags["out-dir"] {
        // 批量模式：gerbeepdf metadata --out-dir ./out a.pdf b.pdf ...
        url = URL(fileURLWithPath: first); outPath = outDir
    } else { fail("需要 <pdf> --out <pdf> 或 --out-dir <目录> <pdf...>") }
    do {
        if let outDir = flags["out-dir"], !(flags["out"] != nil) {
            let inputs = pos.map { URL(fileURLWithPath: $0) }
            let firstMeta = try MetadataService.read(from: inputs[0], password: password)
            let meta = patchedMetadata(from: flags, base: firstMeta)
            let outs = try MetadataService.writeBatch(meta, urls: inputs, outputDirectory: URL(fileURLWithPath: outDir), password: password)
            for o in outs { print("-> \(o.path)") }
            print("批量更新文档属性完成 \(outs.count) 个文件")
        } else {
            let m = patchedMetadata(from: flags, base: try MetadataService.read(from: url, password: password))
            let warnings = try MetadataService.write(m, to: url, outputURL: URL(fileURLWithPath: outPath), password: password)
            for w in warnings { print("提示：\(w.message)") }
            print("文档属性已更新 -> \(outPath)")
        }
    } catch { fail(error.localizedDescription) }

case "prepress":
    guard let inPath = pos.first, let outPath = flags["out"] else { fail("需要 <pdf> --out <pdf> [--flatten] [--grayscale|--invert] [--title T]") }
    do {
        let fmt = DateFormatter(); fmt.dateFormat = "yyyy-MM-dd"
        var meta: MetadataService.DocumentMetadata?
        if flags["title"] != nil || flags["author"] != nil || flags["subject"] != nil || flags["keywords"] != nil {
            var m = try MetadataService.read(from: URL(fileURLWithPath: inPath), password: password)
            if let v = flags["title"] { m.title = v }
            if let v = flags["author"] { m.author = v }
            if let v = flags["subject"] { m.subject = v }
            if let v = flags["keywords"] { m.keywords = v.split(whereSeparator: { ",;，；".contains($0) }).map { $0.trimmingCharacters(in: .whitespaces) } }
            meta = m
        }
        let flat: FlattenOptions? = switches.contains("flatten") ? FlattenOptions(keepTextLayer: switches.contains("keep-text"),
                                                                                  bakeFormValues: switches.contains("bake-forms"),
                                                                                  keepLinks: switches.contains("keep-links"),
                                                                                  keepBookmarks: switches.contains("keep-bookmarks"),
                                                                                  keepMetadata: switches.contains("keep-metadata")) : nil
        let mode: ColorService.Mode? = switches.contains("invert") ? .invert : (switches.contains("grayscale") ? .grayscale : nil)
        let color: ColorService.Options? = mode.map { ColorService.Options(mode: $0, dpi: CGFloat(Double(flags["dpi"] ?? "150") ?? 150),
                                                                            keepVector: switches.contains("keep-vector"),
                                                                            binarizeThreshold: flags["binarize"].flatMap { UInt8($0) },
                                                                            backgroundOnly: switches.contains("background-only")) }
        try PrepressChainService.run(url: URL(fileURLWithPath: inPath), outputURL: URL(fileURLWithPath: outPath),
                                     options: .init(flatten: flat, color: color, metadata: meta), password: password)
        _ = fmt
        print("印前处理链完成 -> \(outPath)")
    } catch { fail(error.localizedDescription) }

case "compare":
    guard pos.count >= 2 else { fail("用法: gerbeepdf compare <left.pdf> <right.pdf> [--threshold 0.01] [--mode both|text|visual] [--out report.md] [--json report.json]") }
    do {
        let leftURL = URL(fileURLWithPath: pos[0]), rightURL = URL(fileURLWithPath: pos[1])
        let mode: CompareOptions.Mode = (flags["mode"]?.lowercased() == "text") ? .text : (flags["mode"]?.lowercased() == "visual" ? .visual : .both)
        let options = CompareOptions(mode: mode,
                                     dpi: CGFloat(Double(flags["dpi"] ?? "72") ?? 72),
                                     threshold: Double(flags["threshold"] ?? "0.01") ?? 0.01,
                                     pairByIndex: (flags["pair"] ?? "index") == "index",
                                     denoise: !switches.contains("no-denoise"),
                                     ignoreShift: Int(flags["shift"] ?? "0") ?? 0,
                                     ocrScans: switches.contains("ocr"),
                                     detailedTextDiff: true)
        let r = try PDFCompareService.compare(left: leftURL, right: rightURL, options: options,
                                              password: password, rightPassword: flags["right-password"])
        let skipInfo = r.skippedByFingerprintCount > 0 ? "（指纹跳过 \(r.skippedByFingerprintCount) 页）" : ""
        print("共 \(r.totalPages) 页：一致 \(r.identicalPages) 页，差异 \(r.changedPages) 页\(r.usedSmartPairing ? "（智能配对）" : "")\(skipInfo)")
        for d in r.differences {
            print("第 \(d.pageIndex + 1) 页: \(d.status) \(d.percentText)  \(d.textSummary)")
            for td in d.textDiffs {
                switch td.kind {
                case .added: print("  + \(td.newText ?? "")")
                case .removed: print("  - \(td.oldText ?? "")")
                case .changed: print("  ~ \(td.oldText ?? "") -> \(td.newText ?? "")")
                }
            }
        }
        if let mdPath = flags["out"] {
            let md = DiffReportWriter.markdown(result: r, leftName: leftURL.lastPathComponent, rightName: rightURL.lastPathComponent)
            try md.write(to: URL(fileURLWithPath: mdPath), atomically: true, encoding: .utf8)
            print("Markdown 报告 -> \(mdPath)")
        }
        if let jsonPath = flags["json"] {
            let data = try DiffReportWriter.jsonData(result: r, leftName: leftURL.lastPathComponent, rightName: rightURL.lastPathComponent)
            try data.write(to: URL(fileURLWithPath: jsonPath))
            print("JSON 报告 -> \(jsonPath)")
        }
        if let pdfPath = flags["pdf-highlight"] {
            try DiffReportWriter.highlightPDF(rightURL: rightURL, result: r, outputURL: URL(fileURLWithPath: pdfPath), password: flags["right-password"] ?? password)
            print("高亮 PDF 报告 -> \(pdfPath)")
        }
    } catch { fail(error.localizedDescription) }

case "import":
    guard pos.count >= 1 else { fail("需要 <文档> --out <pdf> 或 --out-dir <目录>") }
    do {
        // 选项解析：纸张 / mm 边距 / 缩放 / HTML 引擎 / LibreOffice / 图片适配
        let pageSize = flags["paper"].flatMap { PageLayoutService.parsePaperSize($0) } ?? CGSize(width: 595.28, height: 841.89)
        let marginPt = flags["margin"].flatMap { LengthUnit.parsePoints($0, defaultUnit: .pt) } ?? 56
        let engine: PDFImportService.Options.HTMLEngine = (flags["html-engine"]?.lowercased() == "text") ? .text : .webkit
        let fit: PDFImportService.Options.ImageFit
        switch (flags["fit"] ?? "contain").lowercased() {
        case "original": fit = .original
        case "cover": fit = .cover
        default: fit = .contain
        }
        let options = PDFImportService.Options(pageSize: pageSize,
                                               landscape: switches.contains("landscape"),
                                               margin: marginPt,
                                               fontSize: CGFloat(Double(flags["font"] ?? "14") ?? 14),
                                               scale: CGFloat(Double(flags["scale"] ?? "1.0") ?? 1.0),
                                               htmlEngine: engine,
                                               useLibreOffice: switches.contains("libreoffice"),
                                               imageFit: fit)
        if let outDir = flags["out-dir"] {
            // 批量：按扩展名分派，逐个转换；失败继续（--retry 时失败项重试一次）
            let dir = URL(fileURLWithPath: outDir)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let inputs = pos.map { URL(fileURLWithPath: $0) }
            var ok = 0, failed = 0
            for input in inputs {
                let base = input.deletingPathExtension().lastPathComponent
                let out = PDFDocumentService.uniqueFileURL(directory: dir, baseName: base, ext: "pdf")
                var converted = false
                var lastError: Error?
                for attempt in 0..<(switches.contains("retry") ? 2 : 1) {
                    do {
                        let pages = try PDFImportService.importToPDF(inputURL: input, outputURL: out, options: options)
                        print("OK  \(input.lastPathComponent) -> \(out.lastPathComponent)（\(pages) 页）\(attempt > 0 ? " [重试成功]" : "")")
                        converted = true; ok += 1
                        break
                    } catch { lastError = error; if FileManager.default.fileExists(atPath: out.path) { try? FileManager.default.removeItem(at: out) } }
                }
                if !converted {
                    failed += 1
                    print("FAIL \(input.lastPathComponent)：\(lastError?.localizedDescription ?? "未知错误")")
                }
            }
            print("批量转换完成：成功 \(ok) 个，失败 \(failed) 个 -> \(outDir)")
            if ok == 0 && failed > 0 { exit(1) }
        } else {
            guard let outPath = flags["out"] else { fail("需要 --out <pdf> 或 --out-dir <目录>") }
            let pages = try PDFImportService.importToPDF(inputURL: URL(fileURLWithPath: pos[0]),
                                                        outputURL: URL(fileURLWithPath: outPath), options: options)
            print("已转换 \(pages) 页 -> \(outPath)")
        }
    } catch { fail(error.localizedDescription) }

case "workflow":
    guard let inPath = pos.first, let outPath = flags["out"], let stepsStr = flags["steps"] else { fail("需要 <pdf> --out <pdf> --steps \"compress:balanced;grayscale;flatten\"") }
    var steps: [PDFWorkflowRunner.Step] = []
    for raw in stepsStr.split(separator: ";") {
        let t = raw.trimmingCharacters(in: .whitespaces)
        let parts = t.split(separator: ":", maxSplits: 1).map(String.init)
        let name = parts.first?.lowercased() ?? ""
        let arg = parts.count > 1 ? parts[1] : ""
        switch name {
        case "compress":
            steps.append(.compress(preset: CompressionPreset(rawValue: arg) ?? .balanced, targetBytes: nil))
        case "watermark":
            steps.append(.watermark(text: arg.isEmpty ? "机密" : arg, opacity: 0.25, layout: .tiled))
        case "headerfooter":
            // headerfooter:<header>|<footer>，缺省 "|{title}|" 与 "|{page}/{pages}|"
            if arg.isEmpty {
                steps.append(.headerFooter(header: "|{title}|", footer: "|{page}/{pages}|"))
            } else {
                let segs = arg.split(separator: "|", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
                // 若只提供一个字段：前 3 段为 header，剩余为 footer
                if segs.count >= 4 {
                    steps.append(.headerFooter(header: segs[0...2].joined(separator: "|"), footer: segs[3...].joined(separator: "|")))
                } else if segs.count == 2 {
                    steps.append(.headerFooter(header: segs[0], footer: segs[1]))
                } else {
                    steps.append(.headerFooter(header: arg, footer: ""))
                }
            }
        case "metadata":
            steps.append(.setMetadata(title: arg, author: "", subject: "", keywords: ""))
        case "grayscale": steps.append(.grayscale)
        case "invert": steps.append(.invert)
        case "flatten": steps.append(.flatten)
        case "ocr": steps.append(.ocr)
        case "images": steps.append(.exportImages(format: .png, dpi: 150))
        case "word": steps.append(.exportWordEditable)
        case "rename":
            // rename:<rule>:<template>[:<conflict>]，模板本身可能含 `:`（如 {开票日期:yyyyMMdd}），
            // 因此先把末尾的 suffix/skip 拆出，再拆首段 rule，剩余整体作为模板。
            var segs = arg.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
            var conflict = "suffix"
            if segs.count > 2, let last = segs.last, last == "suffix" || last == "skip" {
                conflict = last
                segs.removeLast()
            }
            let rule = segs.first?.isEmpty == false ? segs[0] : "invoice"
            let template: String
            if segs.count > 1 {
                template = segs.dropFirst().joined(separator: ":")
            } else {
                template = "{发票号码}_{开票日期:yyyyMMdd}"
            }
            steps.append(.rename(ruleID: rule, template: template.isEmpty ? "{发票号码}_{开票日期:yyyyMMdd}" : template, conflict: conflict))
        case "extractfields", "extract-fields":
            let segs = arg.split(separator: ":", maxSplits: 1).map(String.init)
            steps.append(.extractFields(ruleID: segs.first?.isEmpty == false ? segs[0] : "invoice",
                                        format: segs.count > 1 ? segs[1] : "json"))
        case "stamp":
            // stamp:<sealPath>:<position>:<marginMM>:<page>:<sizeMM>（缺省 bottom-right:15:last:40）
            let segs = arg.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
            guard let seal = segs.first, !seal.isEmpty else { fail("stamp 步骤需要章图路径，如 stamp:/path/seal.png:bottom-right:15:last:40") }
            let pos = segs.count > 1 && !segs[1].isEmpty ? segs[1] : "bottom-right"
            let margin = segs.count > 2 ? Double(segs[2]) ?? 15 : 15
            let page = segs.count > 3 && !segs[3].isEmpty ? segs[3] : "last"
            let size = segs.count > 4 ? Double(segs[4]) ?? 40 : 40
            steps.append(.stamp(sealPath: seal, position: pos, marginMM: margin, page: page, sizeMM: size))
        case "repair":
            steps.append(.repair(strength: arg.isEmpty ? "standard" : arg))
        case "outline":
            steps.append(.outline(missingFont: arg.isEmpty ? "approx" : arg))
        case "encrypt":
            steps.append(.encrypt(password: arg))
        case "decrypt":
            steps.append(.decrypt(password: arg))
        case "redact":
            let segs = arg.split(separator: ":", maxSplits: 1).map(String.init)
            let page = segs.first.flatMap { Int($0) } ?? 1
            let rect = segs.count > 1 && !segs[1].isEmpty ? segs[1] : "40,700,200,40"
            steps.append(.redact(page: page, rect: rect))
        case "merge":
            let inputs = arg.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            steps.append(.merge(inputs: inputs))
        case "split":
            let segs = arg.split(separator: ":", maxSplits: 1).map(String.init)
            let mode = segs.first?.isEmpty == false ? segs[0] : "each"
            let n = segs.count > 1 ? (Int(segs[1]) ?? 1) : 1
            steps.append(.split(mode: mode, n: n))
        case "move":
            steps.append(.move(destination: arg))
        case "copy":
            steps.append(.copy(destination: arg))
        default: fail("未知工作流步骤: \(t)")
        }
    }
    do {
        let r = try PDFWorkflowRunner.run(inputURL: URL(fileURLWithPath: inPath), outputURL: URL(fileURLWithPath: outPath), steps: steps, password: password)
        for line in r.log { print(line) }
        print("工作流完成 -> \(r.finalURL.path)")
    } catch { fail(error.localizedDescription) }

case "rename-from":
    do {
        if switches.contains("undo") {
            let r = RenameEngine.undoLast()
            print("已撤销重命名：恢复 \(r.restored) 个文件" + (r.failed.isEmpty ? "" : "，失败：\(r.failed.joined(separator: "；"))"))
            break
        }
        guard pos.count >= 2 else { fail("用法: gerbeepdf rename-from <list.csv> <目录/文件...> [--match order|key|field] [--template \"{序号:3}_{客户}\"] [--dry-run] [--apply]") }
        let table = try RenameFromListService.loadList(from: URL(fileURLWithPath: pos[0]))
        var files: [URL] = []
        for p in pos.dropFirst() {
            let u = URL(fileURLWithPath: p)
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: u.path, isDirectory: &isDir), isDir.boolValue {
                let c = (try? FileManager.default.contentsOfDirectory(at: u, includingPropertiesForKeys: nil)) ?? []
                files.append(contentsOf: c.filter { $0.pathExtension.lowercased() == "pdf" })
            } else { files.append(u) }
        }
        guard !files.isEmpty else { fail("未找到 PDF 文件") }
        let mode: RenameFromListService.MatchMode = RenameFromListService.MatchMode(rawValue: (flags["match"] ?? "order").lowercased()) ?? .order
        let ruleSet = FieldRuleSet.byID(flags["rule"] ?? "invoice") ?? .invoice
        let policy: RenameConflictPolicy = (flags["conflict"] ?? "suffix") == "skip" ? .skip : .appendSuffix
        let opts = RenameFromListService.Options(matchMode: mode, keyColumn: flags["key-col"], ruleSet: ruleSet,
                                                 fieldColumn: flags["field-col"], fieldName: flags["field-name"] ?? "发票号码",
                                                 template: flags["template"] ?? "{序号:3}_{客户}",
                                                 conflictPolicy: policy, allowOCR: !switches.contains("no-ocr"))
        let items = try RenameFromListService.plan(files: files, table: table, options: opts, password: password)
        print("清单匹配（\(mode.displayName)）：清单 \(table.rows.count) 行 / 文件 \(files.count) 个")
        for it in items {
            let status = it.missingFields.isEmpty ? (it.conflict ? "冲突" : "就绪") : "待确认"
            print("[\(status)] \(it.originalName) -> \(it.newName)  \(it.fieldSummary)\(it.reason.isEmpty ? "" : "  （\(it.reason)）")")
        }
        if let csvPath = flags["csv"] {
            try RenameFromListService.exportMappingCSV(items: items).write(toFile: csvPath, atomically: true, encoding: .utf8)
            print("对照表 -> \(csvPath)")
        }
        if switches.contains("apply") && !switches.contains("dry-run") {
            let r = RenameEngine.apply(items: items)
            let ok = r.results.filter { $0.success }.count
            print("已执行重命名：成功 \(ok) 个，失败 \(r.results.count - ok) 个（rename --undo 可撤销）")
        } else {
            print("试运行：未修改任何文件（加 --apply 执行）")
        }
    } catch { fail(error.localizedDescription) }

case "rename":
    do {
        if switches.contains("undo") {
            let r = RenameEngine.undoLast()
            print("已撤销重命名：恢复 \(r.restored) 个文件" + (r.failed.isEmpty ? "" : "，失败 \(r.failed.count) 个：\(r.failed.joined(separator: "；"))"))
            break
        }
        guard !pos.isEmpty else { fail("用法: gerbeepdf rename <文件或目录...> --rule invoice --template \"{发票号码}_{日期}\" [--dry-run] [--apply]") }
        // 收集文件（PDF）
        var urls: [URL] = []
        for path in pos {
            let u = URL(fileURLWithPath: path)
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: u.path, isDirectory: &isDir), isDir.boolValue {
                let items = (try? FileManager.default.contentsOfDirectory(at: u, includingPropertiesForKeys: nil)) ?? []
                urls.append(contentsOf: items.filter { $0.pathExtension.lowercased() == "pdf" }
                    .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending })
            } else {
                urls.append(u)
            }
        }
        guard !urls.isEmpty else { fail("未找到可处理的 PDF 文件") }
        let ruleSet = FieldRuleSet.byID(flags["rule"] ?? "invoice") ?? .invoice
        var custom: [FieldRule] = []
        if let regexSpec = flags["regex"] {
            // 格式 "字段名=正则"
            let parts = regexSpec.split(separator: "=", maxSplits: 1).map(String.init)
            if parts.count == 2 {
                custom.append(FieldRule(name: parts[0], pattern: parts[1], position: .regex))
            } else { fail("--regex 格式应为 字段名=正则") }
        }
        let policy: RenameConflictPolicy = (flags["conflict"] ?? "suffix") == "skip" ? .skip : .appendSuffix
        let template = flags["template"] ?? "{发票号码}_{开票日期:yyyyMMdd}"
        let options = RenameEngine.PreviewOptions(ruleSet: ruleSet, template: template,
                                                 conflictPolicy: policy, customRules: custom,
                                                 allowOCRFallback: !switches.contains("no-ocr"))
        let items = try RenameEngine.plan(urls: urls, options: options, password: password)
        print("重命名预览（规则：\(ruleSet.displayName)，模板：\(template)）")
        for it in items {
            let status: String
            if it.isReady { status = "就绪" }
            else if !it.missingFields.isEmpty { status = "待确认" }
            else if it.conflict { status = "冲突" }
            else { status = "跳过" }
            print("[\(status)] \(it.originalName) -> \(it.newName)  \(it.fieldSummary)\(it.reason.isEmpty ? "" : "  （\(it.reason)）")")
        }
        if let csvPath = flags["csv"] {
            try RenameEngine.exportMappingCSV(items: items).write(toFile: csvPath, atomically: true, encoding: .utf8)
            print("对照表 -> \(csvPath)")
        }
        let ready = items.filter { $0.isReady }
        print("可安全改名 \(ready.count) 个 / 共 \(items.count) 个")
        if switches.contains("apply") && !switches.contains("dry-run") {
            let r = RenameEngine.apply(items: items)
            let ok = r.results.filter { $0.success }.count
            let fail = r.results.filter { !$0.success }
            print("已执行重命名：成功 \(ok) 个，失败 \(fail.count) 个（可用 rename --undo 撤销）")
            for f in fail { print("失败：\(URL(fileURLWithPath: f.originalPath).lastPathComponent)：\(f.error ?? "")") }
        } else {
            print("试运行：未修改任何文件（加 --apply 执行）")
        }
    } catch { fail(error.localizedDescription) }

case "run":
    do {
        // 读取工作流 JSON 或内置模板，收集输入，批量运行（支持 dry-run / 并发 / 失败策略 / 重试 / 报告）
        let inputs: [URL]
        let workflow: WorkflowDefinition
        if let tmpl = flags["template"] {
            let defs = WorkflowDefinition.builtInTemplates
            guard let def = defs.first(where: { $0.name.localizedCaseInsensitiveContains(tmpl) }) ?? defs.first(where: { defName in defName.name.lowercased().hasPrefix(tmpl.lowercased()) }) else {
                fail("未知模板：\(tmpl)（可用：\(defs.map { $0.name }.joined(separator: " / "))）")
            }
            workflow = def
            guard let outDir = flags["out"] else { fail("需要 --out <输出目录>") }
            inputs = WorkflowBatchRunner.collectInputs(paths: pos.map { URL(fileURLWithPath: $0) }, recursive: switches.contains("recursive"))
            _ = outDir
        } else {
            guard pos.count >= 1 else { fail("用法: gerbeepdf run <workflow.json> <输入文件或目录...> --out <输出目录> [--dry-run] [--jobs 4]") }
            let jsonURL = URL(fileURLWithPath: pos[0])
            let data = try Data(contentsOf: jsonURL)
            workflow = try WorkflowStore.importJSON(data)
            inputs = WorkflowBatchRunner.collectInputs(paths: pos.dropFirst().map { URL(fileURLWithPath: $0) }, recursive: switches.contains("recursive"))
        }
        guard let outDir = flags["out"] else { fail("需要 --out <输出目录>") }
        guard !inputs.isEmpty else { fail("未找到输入 PDF 文件") }
        let naming = flags["naming"].flatMap { WorkflowDefinition.OutputNamingPolicy(rawValue: $0) } ?? workflow.outputNaming
        let options = WorkflowBatchRunner.RunOptions(outputDirectory: URL(fileURLWithPath: outDir), naming: naming,
                                                     continueOnError: !switches.contains("stop-on-error") && (switches.contains("continue-on-error") || workflow.continueOnError),
                                                     retryFailedOnce: switches.contains("retry"),
                                                     maxConcurrency: max(1, Int(flags["jobs"] ?? "1") ?? 1),
                                                     dryRun: switches.contains("dry-run"), password: password)
        if options.dryRun {
            for line in WorkflowBatchRunner.dryRunPlan(inputs: inputs, workflow: workflow, options: options) { print(line) }
            break
        }
        let summary = WorkflowBatchRunner.run(inputs: inputs, workflow: workflow, options: options, onEvent: { event in
            if case .fileFinished(_, let r) = event.kind {
                let name = URL(fileURLWithPath: r.inputPath).lastPathComponent
                print((r.success ? "OK  " : "FAIL ") + name + (r.error.map { "：\($0)" } ?? " -> \(r.outputPath.map { URL(fileURLWithPath: $0).lastPathComponent } ?? "-")") + String(format: "（%.2fs）", r.duration))
            }
        })
        print("批量工作流完成：成功 \(summary.succeeded) / \(summary.total)，失败 \(summary.failed)，耗时 \(String(format: "%.2f", summary.duration))s" + (summary.cancelled ? "（已取消）" : ""))
        if let rp = flags["report"] {
            if rp.lowercased().hasSuffix(".json") {
                try summary.jsonReport().write(toFile: rp, atomically: true, encoding: .utf8)
            } else {
                try summary.csvReport().write(toFile: rp, atomically: true, encoding: .utf8)
            }
            print("报告 -> \(rp)")
        }
        if summary.failed > 0 && summary.succeeded == 0 { exit(1) }
    } catch { fail(error.localizedDescription) }

default:
    fail("未知命令：\(cmd)\n运行 gerbeepdf help 查看用法")
}
