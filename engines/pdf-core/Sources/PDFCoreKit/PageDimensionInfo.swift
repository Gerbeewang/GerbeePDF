// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
import Foundation
import CoreGraphics
import PDFKit

/// 当前 PDF 页面的显示尺寸信息（考虑 CropBox 与页面旋转角），供阅读区左下角尺寸浮层与标题栏复用。
public struct PageDimensionInfo: Equatable, Sendable {
    public let widthPt: CGFloat
    public let heightPt: CGFloat
    public let widthMm: Double
    public let heightMm: Double
    public let widthInches: Double
    public let heightInches: Double
    public let paperLabel: String?
    public let orientationLabel: String

    public init(widthPt: CGFloat, heightPt: CGFloat) {
        let w = max(0, widthPt)
        let h = max(0, heightPt)
        self.widthPt = w
        self.heightPt = h
        self.widthInches = Double(w) / 72.0
        self.heightInches = Double(h) / 72.0
        self.widthMm = Double(w) * 25.4 / 72.0
        self.heightMm = Double(h) * 25.4 / 72.0
        if abs(w - h) < 1.0 {
            self.orientationLabel = "方形"
        } else {
            self.orientationLabel = w > h ? "横向" : "纵向"
        }
        self.paperLabel = Self.detectStandardPaper(widthMm: self.widthMm, heightMm: self.heightMm)
    }

    /// 从 PDFPage 读取用户可见的显示尺寸（优先 CropBox，并根据 90°/270° 旋转角交换宽高）。
    public static func from(page: PDFPage) -> PageDimensionInfo {
        let crop = page.bounds(for: .cropBox)
        let box = (crop.width > 0.5 && crop.height > 0.5) ? crop : page.bounds(for: .mediaBox)
        let rot = ((page.rotation % 360) + 360) % 360
        let swapped = (rot == 90 || rot == 270)
        return PageDimensionInfo(
            widthPt: swapped ? box.height : box.width,
            heightPt: swapped ? box.width : box.height
        )
    }

    /// 毫米格式主显示（如 "210.0 × 297.0 mm"）。
    public var mmText: String {
        String(format: "%.1f × %.1f mm", widthMm, heightMm)
    }

    /// 英寸格式显示（如 "8.27 × 11.69 in"）。
    public var inchText: String {
        String(format: "%.2f × %.2f in", widthInches, heightInches)
    }

    /// 点格式显示（如 "595 × 842 pt"）。
    public var ptText: String {
        "\(Int(round(widthPt))) × \(Int(round(heightPt))) pt"
    }

    /// 纸型 + 方向徽标（如 "A4 纵向" 或 "横向"）。
    public var badgeText: String {
        if let paperLabel {
            return "\(paperLabel) \(orientationLabel)"
        }
        return orientationLabel
    }

    private static func detectStandardPaper(widthMm: Double, heightMm: Double) -> String? {
        let shortSide = min(widthMm, heightMm)
        let longSide = max(widthMm, heightMm)
        let standards: [(name: String, short: Double, long: Double)] = [
            ("A3", 297.0, 420.0),
            ("A4", 210.0, 297.0),
            ("A5", 148.0, 210.0),
            ("A6", 105.0, 148.0),
            ("B5", 176.0, 250.0),
            ("Letter", 215.9, 279.4),
            ("Legal", 215.9, 355.6),
            ("Tabloid", 279.4, 431.8),
        ]
        for s in standards {
            if abs(shortSide - s.short) <= 2.5 && abs(longSide - s.long) <= 2.5 {
                return s.name
            }
        }
        return nil
    }
}
