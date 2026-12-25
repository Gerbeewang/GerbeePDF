// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
import Foundation
import PDFCoreKit
import PDFCompressKit
import PDFConvertKit
import PDFOCRKit
import PDFKit
import AppKit

// GerbeePDF 命令行伴侣工具（本地离线）。
// 用法：gerbeepdf <命令> [参数...]，详见 gerbeepdf help

func printUsage() {
    print("""
    GerbeePDF \(GerbeePDFInfo.version) 本地离线 PDF 工具

    用法: gerbeepdf <命令> [选项]

    只读:
      info <pdf>                         输出页数/尺寸/元数据
      text <pdf> [--pages 1-3]           提取文本
      search <pdf> <关键词>              全文搜索

    页面组织:
      merge <输出pdf> <输入1> [输入2...]  合并 PDF/图片（支持混排）
      split <pdf> --mode each|n|ranges --out <目录> [--n 2] [--ranges "1-3,5"]
      delete <pdf> --pages 2,4 --out <pdf>
      rotate <pdf> --pages 1,3 --degrees 90 --out <pdf>
      extract <pdf> --pages 1,3 --out <pdf>
      reorder <pdf> --order 3,1,2 --out <pdf>

    导出/压缩:
      images <pdf> --out <目录> [--format png|jpg] [--dpi 150] [--pages 1-3]
      compress <pdf> --out <pdf> [--preset lossless|light|balanced|strong|extreme] [--target 2MB]

    P1:
      watermark <pdf> --text "机密" --out <pdf>
      headerfooter <pdf> --out <pdf> [--header "左|中|右"] [--footer "左|中|右"]
      encrypt <pdf> --password <pw> --out <pdf>
      decrypt <pdf> --password <pw> --out <pdf>
      clean-meta <pdf> --out <pdf>
      redact <pdf> --page 1 --rect 40,740,200,40 --out <pdf>
      analyze <pdf>

    P2:
      ocr <pdf> [--pages 1-3] [--langs zh-Hans,en-US] [--out <pdf>] [--remove-bg]
      word <pdf> --out <rtf> [--strategy editable|layout]
    """)
}

func parseArgs(_ args: [String]) -> (positionals: [String], flags: [String: String], switches: Set<String>) {
    var pos: [String] = []
    var flags: [String: String] = [:]
    var switches = Set<String>()
    var i = 0
    while i < args.count {
        let a = args[i]
        if a.hasPrefix("--") {
            let key = String(a.dropFirst(2))
            if i + 1 < args.count, !args[i + 1].hasPrefix("--") {
                flags[key] = args[i + 1]
                i += 2
            } else {
                switches.insert(key)
                i += 1
            }
        } else {
            pos.append(a); i += 1
        }
    }
    return (pos, flags, switches)
}

func parsePageList(_ s: String) -> [Int] {
    var out: [Int] = []
    for part in s.split(whereSeparator: { ",，;；".contains($0) }) {
        let t = part.trimmingCharacters(in: .whitespaces)
        if t.contains("-") {
            let nums = t.split(separator: "-").compactMap { Int($0) }
            if nums.count == 2, nums[0] <= nums[1] { out.append(contentsOf: Array(nums[0]...nums[1]).map { $0 - 1 }) }
        } else if let n = Int(t) { out.append(n - 1) }
    }
    return out.filter { $0 >= 0 }
}

func parseRect(_ s: String) -> CGRect {
    let p = s.split(separator: ",").compactMap { Double($0) }
    guard p.count == 4 else { return .zero }
    return CGRect(x: p[0], y: p[1], width: p[2], height: p[3])
}

func fail(_ msg: String) -> Never {
    FileHandle.standardError.write(Data(("错误：" + msg + "\n").utf8))
    exit(1)
}

let all = Array(CommandLine.arguments.dropFirst())
guard let cmd = all.first else { printUsage(); exit(0) }
if cmd == "help" || cmd == "--help" || cmd == "-h" { printUsage(); exit(0) }

let rest = Array(all.dropFirst())
let (pos, flags, switches) = parseArgs(rest)

switch cmd {
case "info":
    guard let path = pos.first else { fail("需要 PDF 路径") }
    let url = URL(fileURLWithPath: path)
    do {
        let s = try PDFDocumentService.summary(url: url)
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
        for t in try PDFDocumentService.extractText(url: url, pages: pages) {
            print("--- 第 \(t.pageIndex + 1) 页 ---")
            print(t.text)
        }
    } catch { fail(error.localizedDescription) }

case "search":
    guard pos.count >= 2 else { fail("用法: gerbeepdf search <pdf> <关键词>") }
    let url = URL(fileURLWithPath: pos[0])
    do {
        let doc = try PDFDocumentService.open(url: url)
        let hits = PDFDocumentService.search(in: doc, query: pos[1])
        print("命中 \(hits.count) 处")
        for h in hits { print("第 \(h.pageIndex + 1) 页: \(h.snippet)") }
    } catch { fail(error.localizedDescription) }

case "merge":
    guard pos.count >= 2 else { fail("用法: gerbeepdf merge <输出pdf> <输入1> [输入2...]") }
    let out = URL(fileURLWithPath: pos[0])
    let inputs = pos.dropFirst().map { URL(fileURLWithPath: $0) }
    do {
        try PDFDocumentService.merge(inputs: inputs, outputURL: out) { p in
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
        let ranges = (flags["ranges"] ?? "").split(whereSeparator: { ",，;；".contains($0) }).map { seg -> [Int] in
            let s = seg.trimmingCharacters(in: .whitespaces)
            if s.contains("-") {
                let n = s.split(separator: "-").compactMap { Int($0) }
                if n.count == 2 { return Array(n[0]...n[1]).map { $0 - 1 } }
            }
            return Int(s).map { [$0 - 1] } ?? []
        }.filter { !$0.isEmpty }
        mode = .ranges(ranges)
    default: fail("未知 mode: \(modeStr)")
    }
    do {
        let outs = try PDFDocumentService.split(url: url, options: .init(mode: mode, outputDirectory: URL(fileURLWithPath: outDir),
                                                                         fileNamePrefix: url.deletingPathExtension().lastPathComponent + "-split"))
        print("已拆分 \(outs.count) 个文件到 \(outDir)")
    } catch { fail(error.localizedDescription) }

case "delete", "rotate", "extract", "reorder":
    guard let inPath = pos.first, let outPath = flags["out"] else { fail("需要 <pdf> --out <pdf>") }
    let url = URL(fileURLWithPath: inPath), out = URL(fileURLWithPath: outPath)
    do {
        switch cmd {
        case "delete":
            try PDFDocumentService.deletePages(url: url, pageIndices: parsePageList(flags["pages"] ?? ""), outputURL: out)
        case "rotate":
            let deg = Int(flags["degrees"] ?? "90") ?? 90
            try PDFDocumentService.rotatePages(url: url, pageIndices: parsePageList(flags["pages"] ?? ""), rotation: deg, outputURL: out)
        case "extract":
            try PDFDocumentService.extractPages(url: url, pageIndices: parsePageList(flags["pages"] ?? ""), outputURL: out)
        default:
            let order = (flags["order"] ?? "").split(separator: ",").compactMap { Int($0.trimmingCharacters(in: .whitespaces)).map { $0 - 1 } }
            try PDFDocumentService.reorder(url: url, newOrder: order, outputURL: out)
        }
        print("完成 -> \(out.path)")
    } catch { fail(error.localizedDescription) }

case "images":
    guard pos.count >= 1, let outDir = flags["out"] else { fail("用法: gerbeepdf images <pdf> --out <目录>") }
    let url = URL(fileURLWithPath: pos[0])
    let fmt: ExportImageFormat = (flags["format"]?.lowercased() == "jpg" || flags["format"]?.lowercased() == "jpeg") ? .jpeg : .png
    let dpi = CGFloat(Double(flags["dpi"] ?? "150") ?? 150)
    let pages = flags["pages"].map(parsePageList)
    do {
        let results = try PDFDocumentService.exportImages(url: url, options: .init(outputDirectory: URL(fileURLWithPath: outDir), dpi: dpi, format: fmt, pageIndices: pages, fileNamePrefix: url.deletingPathExtension().lastPathComponent))
        for r in results { print("\(r.url.lastPathComponent)  \(r.pixelWidth)x\(r.pixelHeight)  \(PDFCompressor.formatBytes(r.byteSize))") }
        print("共导出 \(results.count) 张")
    } catch { fail(error.localizedDescription) }

case "compress":
    guard let inPath = pos.first, let outPath = flags["out"] else { fail("用法: gerbeepdf compress <pdf> --out <pdf>") }
    let preset = CompressionPreset(rawValue: flags["preset"] ?? "balanced") ?? .balanced
    var target: Int64?
    if let t = flags["target"] {
        let s = t.uppercased().replacingOccurrences(of: " ", with: "")
        if s.hasSuffix("MB"), let v = Double(s.dropLast(2)) { target = Int64(v * 1024 * 1024) }
        else if s.hasSuffix("KB"), let v = Double(s.dropLast(2)) { target = Int64(v * 1024) }
        else if let v = Int64(s) { target = v }
    }
    do {
        let r = try PDFCompressor.compress(.init(inputURL: URL(fileURLWithPath: inPath), outputURL: URL(fileURLWithPath: outPath), preset: preset, targetBytes: target))
        print("\(PDFCompressor.formatBytes(r.originalBytes)) -> \(PDFCompressor.formatBytes(r.compressedBytes))（节省 \(String(format: "%.1f", r.savedPercent))%，档位 \(r.usedPreset.rawValue)）")
        if !r.note.isEmpty { print(r.note) }
    } catch { fail(error.localizedDescription) }

case "watermark":
    guard let inPath = pos.first, let outPath = flags["out"] else { fail("需要 <pdf> --out <pdf>") }
    let text = flags["text"] ?? "机密 CONFIDENTIAL"
    do {
        try DocumentEnhancement.addWatermark(url: URL(fileURLWithPath: inPath), options: .init(text: text), outputURL: URL(fileURLWithPath: outPath))
        print("水印已添加 -> \(outPath)")
    } catch { fail(error.localizedDescription) }

case "headerfooter":
    guard let inPath = pos.first, let outPath = flags["out"] else { fail("需要 <pdf> --out <pdf>") }
    let h = (flags["header"] ?? "").split(separator: "|").map(String.init)
    let f = (flags["footer"] ?? "").split(separator: "|").map(String.init)
    func at(_ a: [String], _ i: Int) -> String { i < a.count ? a[i] : "" }
    do {
        try DocumentEnhancement.addHeaderFooter(url: URL(fileURLWithPath: inPath),
            options: .init(headerLeft: at(h, 0), headerCenter: at(h, 1), headerRight: at(h, 2),
                           footerLeft: at(f, 0), footerCenter: at(f, 1), footerRight: at(f, 2)),
            outputURL: URL(fileURLWithPath: outPath))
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
        try DocumentEnhancement.clearMetadata(url: URL(fileURLWithPath: inPath), outputURL: URL(fileURLWithPath: outPath))
        print("元数据已清理 -> \(outPath)")
    } catch { fail(error.localizedDescription) }

case "redact":
    guard let inPath = pos.first, let outPath = flags["out"] else { fail("需要 <pdf> --page 1 --rect x,y,w,h --out <pdf>") }
    let page = max(0, (Int(flags["page"] ?? "1") ?? 1) - 1)
    let rect = parseRect(flags["rect"] ?? "40,700,200,40")
    do {
        try DocumentEnhancement.redact(url: URL(fileURLWithPath: inPath), rectsByPage: [page: [rect]], outputURL: URL(fileURLWithPath: outPath))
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
            try OCRService.makeSearchablePDF(url: url, outputURL: URL(fileURLWithPath: outPath), pageIndices: pages, options: options)
            print("可搜索 PDF 已生成 -> \(outPath)")
        } else {
            for r in try OCRService.recognize(url: url, pageIndices: pages, options: options) {
                print("--- 第 \(r.pageIndex + 1) 页 ---")
                print(r.text)
            }
        }
    } catch { fail(error.localizedDescription) }

case "word":
    guard let inPath = pos.first, let outPath = flags["out"] else { fail("需要 <pdf> --out <rtf>") }
    let strategy: WordExportStrategy = (flags["strategy"] == "layout") ? .layoutPreserving : .editable
    do {
        try WordExporter.export(url: URL(fileURLWithPath: inPath), to: URL(fileURLWithPath: outPath), strategy: strategy)
        print("已导出 -> \(outPath)")
    } catch { fail(error.localizedDescription) }

default:
    fail("未知命令：\(cmd)\n运行 gerbeepdf help 查看用法")
}
