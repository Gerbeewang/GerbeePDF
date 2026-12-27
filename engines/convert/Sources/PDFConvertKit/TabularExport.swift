// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
import Foundation
import PDFCoreKit
import CoreGraphics
import PDFKit
import Vision

/// #12 表格与键值结构化导出：复用 #11 LayoutAnalyzer 与 #2 ContentFieldExtractor 规则库，
/// 支持 CSV（UTF-8 BOM）/ SpreadsheetML(.xls) / JSON，跨页表格合并，键值对提取。
public enum TabularExport {

    public enum ExportFormat: String, CaseIterable, Sendable, Codable {
        case csv
        case xls          // SpreadsheetML 2003 XML（Excel/WPS 可打开，无第三方依赖）
        case json
        public var displayName: String {
            switch self {
            case .csv: return "CSV（UTF-8 BOM，Excel 兼容）"
            case .xls: return "Excel 2003 XML（.xls，SpreadsheetML）"
            case .json: return "JSON"
            }
        }
        public var fileExtension: String {
            switch self { case .csv: return "csv"; case .xls: return "xls"; case .json: return "json" }
        }
    }

    /// 键值对（发票 / 订单等）。
    public struct KeyValue: Codable, Sendable, Equatable, Identifiable {
        /// 稳定唯一 ID（同页重名键也不冲突，避免 SwiftUI Table 身份碰撞）
        public var id: String
        public var key: String
        public var value: String
        public var pageIndex: Int
        public var confidence: Double
        public init(id: String = UUID().uuidString, key: String, value: String, pageIndex: Int = 0, confidence: Double = 0.9) {
            self.id = id; self.key = key; self.value = value; self.pageIndex = pageIndex; self.confidence = confidence
        }
        enum CodingKeys: String, CodingKey { case id, key, value, pageIndex, confidence }
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = try c.decodeIfPresent(String.self, forKey: .id) ?? UUID().uuidString
            key = try c.decode(String.self, forKey: .key)
            value = try c.decode(String.self, forKey: .value)
            pageIndex = try c.decodeIfPresent(Int.self, forKey: .pageIndex) ?? 0
            confidence = try c.decodeIfPresent(Double.self, forKey: .confidence) ?? 0.9
        }
    }

    /// 导出选项。
    public struct Options: Sendable {
        public var format: ExportFormat
        /// 合并相邻页中表头一致的表格（跨页表格）
        public var mergeAcrossPages: Bool
        /// 每张表输出独立文件（批量）或合并到一个工作簿
        public var sheetPerTable: Bool
        /// 页面范围
        public var pageIndices: [Int]?
        public var useOCR: Bool
        /// 文本列名覆盖（可选，按索引）
        public var columnRenames: [Int: String]
        public init(format: ExportFormat = .csv, mergeAcrossPages: Bool = true, sheetPerTable: Bool = false,
                    pageIndices: [Int]? = nil, useOCR: Bool = false, columnRenames: [Int: String] = [:]) {
            self.format = format
            self.mergeAcrossPages = mergeAcrossPages
            self.sheetPerTable = sheetPerTable
            self.pageIndices = pageIndices
            self.useOCR = useOCR
            self.columnRenames = columnRenames
        }
    }

    // MARK: - 表格提取

    /// 从文档提取表格（自动跨页合并：若相邻页表格列数与首行表头一致则续接）。
    public static func extractTables(url: URL, options: Options = Options(), password: String? = nil,
                                     progress: ProgressHandler? = nil) throws -> [LayoutTable] {
        let layoutOpts = LayoutOptions(useOCR: options.useOCR)
        let doc = try LayoutAnalyzer.analyze(url: url, options: layoutOpts, password: password,
                                             pageIndices: options.pageIndices, progress: progress)
        guard options.mergeAcrossPages else {
            return doc.tables.map { applyRenames($0, options.columnRenames) }
        }
        // 按页序合并：若前一表与当前表列数相同且首行（表头）相同 → 合并行
        var merged: [LayoutTable] = []
        for table in doc.tables {
            if var last = merged.last,
               last.rows.first == table.rows.first,
               let firstRowCols = last.rows.first?.count, firstRowCols == table.rows.first?.count,
               last.pageIndex + 1 == table.pageIndex {
                last.rows.append(contentsOf: table.rows.dropFirst()) // 去掉重复表头
                last.mergedCells.append(contentsOf: table.mergedCells.map {
                    .init(row: $0.row + last.rows.count - table.rows.count, col: $0.col, rowspan: $0.rowspan, colspan: $0.colspan)
                })
                last.confidence = min(last.confidence, table.confidence)
                merged[merged.count - 1] = last
            } else {
                merged.append(table)
            }
        }
        return merged.map { applyRenames($0, options.columnRenames) }
    }

    private static func applyRenames(_ table: LayoutTable, _ renames: [Int: String]) -> LayoutTable {
        guard !renames.isEmpty, !table.rows.isEmpty else { return table }
        var t = table
        var header = t.rows[0]
        for (idx, name) in renames where idx < header.count && !name.isEmpty {
            header[idx] = name
        }
        t.rows[0] = header
        return t
    }

    // MARK: - CSV（UTF-8 BOM + 转义）

    public static func csvString(rows: [[String]]) -> String {
        let body = rows.map { row in row.map(csvEscape).joined(separator: ",") }.joined(separator: "\r\n")
        return "\u{FEFF}" + body
    }

    static func csvEscape(_ s: String) -> String {
        if s.contains(",") || s.contains("\"") || s.contains("\n") || s.contains("\r") {
            return "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        }
        return s
    }

    // MARK: - SpreadsheetML (.xls, XML 2003)

    /// 生成 SpreadsheetML 2003 XML（多表 → 多 Worksheet）。
    public static func spreadsheetML(tables: [LayoutTable]) -> String {
        var xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <?mso-application progid="Excel.Sheet"?>
        <Workbook xmlns="urn:schemas-microsoft-com:office:spreadsheet"
         xmlns:o="urn:schemas-microsoft-com:office:office"
         xmlns:x="urn:schemas-microsoft-com:office:excel"
         xmlns:ss="urn:schemas-microsoft-com:office:spreadsheet">
         <Styles>
          <Style ss:ID="Default" ss:Name="Normal"><Alignment ss:Vertical="Bottom"/></Style>
          <Style ss:ID="Header"><Font ss:Bold="1"/><Interior ss:Color="#DDEEFF" ss:Pattern="Solid"/></Style>
         </Styles>
        """
        for (ti, table) in tables.enumerated() {
            xml += "\n <Worksheet ss:Name=\"表格\(ti + 1)\">\n  <Table>\n"
            // 列宽
            let cols = table.rows.map { $0.count }.max() ?? 0
            for _ in 0..<cols { xml += "   <Column ss:AutoFitWidth=\"1\" ss:Width=\"80\"/>\n" }
            for (ri, row) in table.rows.enumerated() {
                xml += "   <Row>\n"
                let style = ri < max(1, table.headerRowCount) ? " ss:StyleID=\"Header\"" : ""
                for cell in row {
                    let escaped = escapeXML(cell)
                    xml += "    <Cell\(style)><Data ss:Type=\"String\">\(escaped)</Data></Cell>\n"
                }
                xml += "   </Row>\n"
            }
            xml += "  </Table>\n </Worksheet>"
        }
        xml += "\n</Workbook>\n"
        return xml
    }

    private static func escapeXML(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }

    // MARK: - JSON

    public static func jsonData(tables: [LayoutTable]) throws -> Data {
        struct TableDTO: Codable {
            let page: Int
            let confidence: Double
            let rows: [[String]]
            let mergedCells: [LayoutTable.MergedCell]
            let columnCount: Int
        }
        struct DocDTO: Codable {
            let tableCount: Int
            let tables: [TableDTO]
        }
        let dtos = tables.map { t in
            TableDTO(page: t.pageIndex + 1, confidence: t.confidence, rows: t.rows,
                     mergedCells: t.mergedCells, columnCount: t.rows.map { $0.count }.max() ?? 0)
        }
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try enc.encode(DocDTO(tableCount: dtos.count, tables: dtos))
    }

    // MARK: - 写出

    /// 按选项写出表格文件，返回输出文件列表。
    @discardableResult
    public static func exportTables(url: URL, outputURL: URL, options: Options = Options(),
                                    password: String? = nil, progress: ProgressHandler? = nil) throws -> [URL] {
        let tables = try extractTables(url: url, options: options, password: password, progress: progress)
        guard !tables.isEmpty else {
            throw PDFEngineError.invalidSelection("未识别到表格（可尝试开启 OCR 或检查页面是否为表格版式）")
        }
        let fm = FileManager.default
        if options.format == .csv && options.sheetPerTable {
            let dir = outputURL.deletingPathExtension()
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            var outs: [URL] = []
            for (i, t) in tables.enumerated() {
                let u = dir.appendingPathComponent("table-\(i + 1).csv")
                try csvString(rows: t.rows).write(to: u, atomically: true, encoding: .utf8)
                outs.append(u)
            }
            return outs
        }
        switch options.format {
        case .csv:
            let allRows = tables.count == 1 ? tables[0].rows : tables.flatMap { $0.rows }
            try csvString(rows: allRows).write(to: outputURL, atomically: true, encoding: .utf8)
        case .xls:
            try spreadsheetML(tables: tables).write(to: outputURL, atomically: true, encoding: .utf8)
        case .json:
            try jsonData(tables: tables).write(to: outputURL, options: .atomic)
        }
        return [outputURL]
    }

    // MARK: - 键值提取

    /// 提取键值对（复用 #2 规则库或自动键值扫描）。
    /// - ruleSet: 规则集（invoice/contract/waybill/title），nil 时使用标签-值自动扫描（冒号/右侧取值）。
    public static func extractKeyValues(url: URL, ruleSet: FieldRuleSet? = nil,
                                        pageIndices: [Int]? = nil, password: String? = nil,
                                        allowOCR: Bool = true) throws -> [KeyValue] {
        if let ruleSet {
            let result = try ContentFieldExtractor.extract(url: url, rules: ruleSet.rules, password: password,
                                                           allowOCRFallback: allowOCR)
            return result.fields.values.sorted { $0.name < $1.name }.map {
                KeyValue(key: $0.name, value: $0.value, pageIndex: $0.pageIndex, confidence: $0.confidence)
            }
        }
        // 自动扫描：逐行匹配 "标签：值" / "标签 值"
        let doc = try PDFDocumentService.open(url: url, password: password)
        let indices = (pageIndices ?? Array(0..<doc.pageCount)).filter { $0 >= 0 && $0 < doc.pageCount }
        var out: [KeyValue] = []
        let regex = try? NSRegularExpression(pattern: #"^\s*([^：:\n]{1,20})\s*[：:]\s*(.+)$"#)
        for idx in indices {
            guard let page = doc.page(at: idx) else { continue }
            var text = page.string ?? ""
            if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && allowOCR {
                if let ocr = try? OCRBridge.recognize(page: page) { text = ocr }
            }
            for line in text.components(separatedBy: .newlines) {
                let ns = line as NSString
                if let m = regex?.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)) {
                    let key = ns.substring(with: m.range(at: 1)).trimmingCharacters(in: .whitespaces)
                    let value = ns.substring(with: m.range(at: 2)).trimmingCharacters(in: .whitespaces)
                    if !key.isEmpty && !value.isEmpty {
                        out.append(KeyValue(key: key, value: value, pageIndex: idx, confidence: 0.8))
                    }
                }
            }
        }
        return out
    }

    /// 键值导出为 CSV / JSON / 两列表格。
    public static func exportKeyValues(_ kvs: [KeyValue], to outputURL: URL, format: ExportFormat) throws {
        switch format {
        case .csv:
            let rows = [["键", "值", "页码", "置信度"]] + kvs.map { [$0.key, $0.value, "\($0.pageIndex + 1)", String(format: "%.2f", $0.confidence)] }
            try csvString(rows: rows).write(to: outputURL, atomically: true, encoding: .utf8)
        case .json:
            struct KVDTO: Codable { let key: String; let value: String; let page: Int; let confidence: Double }
            let enc = JSONEncoder()
            enc.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try enc.encode(kvs.map { KVDTO(key: $0.key, value: $0.value, page: $0.pageIndex + 1, confidence: $0.confidence) })
            try data.write(to: outputURL, options: .atomic)
        case .xls:
            let table = LayoutTable(rows: [["键", "值", "页码", "置信度"]] + kvs.map { [$0.key, $0.value, "\($0.pageIndex + 1)", String(format: "%.2f", $0.confidence)] })
            try spreadsheetML(tables: [table]).write(to: outputURL, atomically: true, encoding: .utf8)
        }
    }
}

private enum OCRBridge {
    static func recognize(page: PDFPage) throws -> String? {
        guard let cg = Rasterizer.render(page: page, dpi: 200) else { return nil }
        let req = VNRecognizeTextRequest()
        req.recognitionLevel = .accurate
        req.recognitionLanguages = ["zh-Hans", "en-US"]
        let h = VNImageRequestHandler(cgImage: cg, options: [:])
        guard (try? h.perform([req])) != nil else { return nil }
        return (req.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
    }
}
