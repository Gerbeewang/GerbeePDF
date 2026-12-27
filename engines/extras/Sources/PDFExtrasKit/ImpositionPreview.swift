// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
import Foundation
import CoreGraphics

/// 拼版预览模型（纯函数）：每张纸的纸张尺寸 + 每格矩形 + 每格源页号（0-based，nil 补白） + 折线/裁切线标记位置。
/// 实际输出与预览共用 `SheetGeometry` / `PageLayoutService.bookletSheetSlots`，确保预览与输出一致。
public struct ImpositionPreview: Sendable, Equatable {
    public struct Cell: Sendable, Equatable {
        public var rect: CGRect
        public var pageIndex: Int?
        public init(rect: CGRect, pageIndex: Int?) {
            self.rect = rect
            self.pageIndex = pageIndex
        }
    }
    public struct Sheet: Sendable, Equatable {
        public var sheetIndex: Int
        public var size: CGSize
        public var cells: [Cell]
        /// 折线（虚线）位置：垂直 x 列表、水平 y 列表
        public var foldLinesVerticalX: [CGFloat]
        public var foldLinesHorizontalY: [CGFloat]
        public var hasCropMarks: Bool
        public var hasRegistration: Bool
    }
    public var sheets: [Sheet]
    public var paperSize: CGSize
    public var pagesPerSheet: Int
    public var totalSourcePages: Int

    /// 页序表文本（如 `8, 1, 2, 7 | 6, 3, 4, 5`），用于 UI 页序预览与测试。
    public var pageOrderText: String {
        sheets.map { sheet in
            sheet.cells.map { $0.pageIndex.map { "\($0 + 1)" } ?? "—" }.joined(separator: ", ")
        }.joined(separator: " | ")
    }

    /// 纯函数：根据拼版配置生成预览（不读取 PDF 文件，仅依据总页数与选项）。
    public static func nUp(totalPages: Int, options: PageLayoutService.NUpOptions) -> ImpositionPreview {
        let pageW = options.landscape ? options.paperSize.height : options.paperSize.width
        let pageH = options.landscape ? options.paperSize.width : options.paperSize.height
        let sheetSize = CGSize(width: pageW, height: pageH)
        let geom = SheetGeometry(paperSize: sheetSize, columns: options.columns, rows: options.rows,
                                 margin: options.margin, gap: options.gap)
        let ordered: [Int]
        if let indices = options.pageIndices {
            ordered = indices.filter { $0 >= 0 && $0 < totalPages }
        } else {
            ordered = Array(0..<totalPages)
        }
        let perSheet = max(1, options.columns * options.rows)
        var sheets: [Sheet] = []
        var cursor = 0
        var si = 0
        while cursor < ordered.count {
            var cells: [Cell] = []
            for slot in 0..<perSheet {
                let idx = cursor + slot
                let page = idx < ordered.count ? ordered[idx] : nil
                cells.append(Cell(rect: geom.cellRect(slot: slot), pageIndex: page))
            }
            sheets.append(Sheet(sheetIndex: si, size: sheetSize, cells: cells,
                                foldLinesVerticalX: [], foldLinesHorizontalY: [],
                                hasCropMarks: options.drawCropMarks, hasRegistration: options.drawRegistration))
            cursor += perSheet; si += 1
        }
        return ImpositionPreview(sheets: sheets, paperSize: sheetSize, pagesPerSheet: perSheet,
                                 totalSourcePages: totalPages)
    }

    /// 纯函数：小册子预览（2 页/张或 4 页/张）。
    public static func booklet(totalPages: Int, options: PageLayoutService.BookletOptions) -> ImpositionPreview {
        let pageW = options.landscape ? options.paperSize.height : options.paperSize.width
        let pageH = options.landscape ? options.paperSize.width : options.paperSize.height
        let sheetSize = CGSize(width: pageW, height: pageH)
        let perSheet = options.pagesPerSheet == 4 ? 4 : 2
        let cols = 2, rows = perSheet == 4 ? 2 : 1
        let geom = SheetGeometry(paperSize: sheetSize, columns: cols, rows: rows, margin: options.margin, gap: options.gap)
        let ordered: [Int]
        if let indices = options.pageIndices {
            ordered = indices.filter { $0 >= 0 && $0 < totalPages }
        } else {
            ordered = Array(0..<totalPages)
        }
        let raw = PageLayoutService.bookletSheetSlots(sourcePageCount: ordered.count, pagesPerSheet: perSheet)
        var sheets: [Sheet] = []
        for (si, slots) in raw.enumerated() {
            var cells: [Cell] = []
            for (slotIdx, logical) in slots.enumerated() where slotIdx < perSheet {
                let page: Int? = logical.flatMap { $0 >= 0 && $0 < ordered.count ? ordered[$0] : nil }
                cells.append(Cell(rect: geom.cellRect(slot: slotIdx), pageIndex: page))
            }
            sheets.append(Sheet(sheetIndex: si, size: sheetSize, cells: cells,
                                foldLinesVerticalX: options.drawFoldLine ? [sheetSize.width / 2] : [],
                                foldLinesHorizontalY: (options.drawFoldLine && perSheet == 4) ? [sheetSize.height / 2] : [],
                                hasCropMarks: options.drawCropMarks, hasRegistration: options.drawRegistration))
        }
        return ImpositionPreview(sheets: sheets, paperSize: sheetSize, pagesPerSheet: perSheet,
                                 totalSourcePages: totalPages)
    }
}
