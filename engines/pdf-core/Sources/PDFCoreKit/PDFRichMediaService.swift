// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
import Foundation
import PDFKit
import CoreGraphics
import AVFoundation
import CoreMedia
import AppKit
import CryptoKit

/// PDF 富媒体核心服务：
/// - 纯增量更新（Incremental Update）写回，原页内容、书签（Outlines）、批注、元数据 100% 保留；
/// - 视频：纯 ISO 32000-1 `/Screen` 批注（`/A` Rendition 动作 `/OP 0` + `/Type /Rendition` `/S /MR` + `/Type /MediaClip` `/S /MCD` + `/MediaPermissions /TF (TEMPALWAYS)` + `/MediaPlayParams` `/BE` + `/MediaScreenParams` `/BE` + FileSpec `/EF` EmbeddedFile），
///   绝不在 `/Screen` 批注上混写仅属于 `/Subtype /RichMedia` 的 `/RichMediaContent`/`/RichMediaSettings`；读取时仍完整兼容第三方 `/RichMedia` 与旧版文档；
/// - 声音：同样使用纯 ISO 32000-1 `/Screen` + Rendition（`audio/*`）；
///   读取时同时兼容老式 `/Sound`（PCM 原始样本流，自动封装 WAV）与第三方 `/RichMedia` 音频；
/// - 3D：`/Subtype /3D` 批注 + `/3DD`（`/Type /3D`、`/Subtype /U3D` 或 `/PRC`）流 + `/3DA` 激活字典；
/// - 按钮：`/Widget` + `/FT /Btn` + `/Ff 65536` pushbutton，矢量字形外观流（中文不依赖外部字体），支持播放/暂停/停止富媒体、打开链接、跳页、打开附件动作；
/// - 所有对象都带 `/AP /N` Form XObject 外观流，PDFKit、PDFium、Poppler、打印和导出图片都能一致显示。
public enum PDFRichMediaService {

    /// 已移除 512MB 单文件硬上限；仅保留常量供兼容引用（Int64.max 表示不设人为体积上限）。
    public static let maxEmbeddedFileBytes: Int64 = Int64.max

    private static let safePlaybackExtensions: Set<String> = [
        "mp4", "m4v", "mov", "qt", "avi", "mkv", "webm", "mpg", "mpeg", "ogv",
        "mp3", "wav", "m4a", "aac", "aiff", "aif", "caf", "ogg", "flac", "wma",
        "u3d", "prc"
    ]

    // MARK: - 支持类型与 MIME

    public static func isSupportedVideoFile(_ url: URL) -> Bool {
        ["mp4", "m4v", "mov", "qt", "avi", "mkv", "webm", "mpg", "mpeg", "ogv"].contains(url.pathExtension.lowercased())
    }

    public static func isSupportedAudioFile(_ url: URL) -> Bool {
        ["mp3", "wav", "m4a", "aac", "aiff", "aif", "caf", "ogg", "flac", "wma"].contains(url.pathExtension.lowercased())
    }

    public static func isSupported3DFile(_ url: URL) -> Bool {
        ["u3d", "prc"].contains(url.pathExtension.lowercased())
    }

    public static func mimeType(for url: URL, kind: RichMediaKind) -> String {
        let ext = url.pathExtension.lowercased()
        switch kind {
        case .video:
            switch ext {
            case "mp4", "m4v": return "video/mp4"
            case "mov", "qt": return "video/quicktime"
            case "webm": return "video/webm"
            case "ogv": return "video/ogg"
            case "mpg", "mpeg": return "video/mpeg"
            case "avi": return "video/x-msvideo"
            default: return "video/mp4"
            }
        case .sound:
            switch ext {
            case "mp3": return "audio/mpeg"
            case "wav": return "audio/wav"
            case "m4a", "aac": return "audio/mp4"
            case "ogg": return "audio/ogg"
            case "flac": return "audio/flac"
            case "aiff", "aif": return "audio/aiff"
            default: return "audio/wav"
            }
        case .threeD:
            return ext == "prc" ? "model/prc" : "model/u3d"
        case .button, .fileAttachment:
            return "application/octet-stream"
        }
    }

    // MARK: - 坐标转换（CropBox ∩ MediaBox + /Rotate 一致）

    private static func effectiveDisplayBox(for page: PDFPage) -> PDFDisplayBox {
        let media = page.bounds(for: .mediaBox)
        let crop = page.bounds(for: .cropBox)
        let inter = crop.intersection(media)
        return (!inter.isNull && !inter.isEmpty && inter.width > 0.5 && inter.height > 0.5) ? .cropBox : .mediaBox
    }

    private static func effectiveDisplaySize(for page: PDFPage) -> CGSize {
        let box = effectiveDisplayBox(for: page)
        let b = page.bounds(for: box)
        let r = b.applying(page.transform(for: box))
        return CGSize(width: max(1, abs(r.width)), height: max(1, abs(r.height)))
    }

    /// PDF 未旋转用户空间坐标 -> 页面显示坐标（左下角原点，已应用 /Rotate 与 CropBox ∩ MediaBox 归一化）
    public static func displayRect(fromPDFRect rect: CGRect, page: PDFPage) -> CGRect {
        let box = effectiveDisplayBox(for: page)
        let t = page.transform(for: box)
        let pts = [
            CGPoint(x: rect.minX, y: rect.minY), CGPoint(x: rect.maxX, y: rect.minY),
            CGPoint(x: rect.minX, y: rect.maxY), CGPoint(x: rect.maxX, y: rect.maxY)
        ].map { $0.applying(t) }
        let xs = pts.map(\.x), ys = pts.map(\.y)
        return CGRect(x: xs.min() ?? 0, y: ys.min() ?? 0, width: (xs.max() ?? 0) - (xs.min() ?? 0), height: (ys.max() ?? 0) - (ys.min() ?? 0)).standardized
    }

    /// 页面显示坐标（左下角原点）-> PDF 未旋转用户空间坐标
    public static func pdfRect(fromDisplayRect rect: CGRect, page: PDFPage) -> CGRect {
        let box = effectiveDisplayBox(for: page)
        let inv = page.transform(for: box).inverted()
        let pts = [
            CGPoint(x: rect.minX, y: rect.minY), CGPoint(x: rect.maxX, y: rect.minY),
            CGPoint(x: rect.minX, y: rect.maxY), CGPoint(x: rect.maxX, y: rect.maxY)
        ].map { $0.applying(inv) }
        let xs = pts.map(\.x), ys = pts.map(\.y)
        return CGRect(x: xs.min() ?? 0, y: ys.min() ?? 0, width: (xs.max() ?? 0) - (xs.min() ?? 0), height: (ys.max() ?? 0) - (ys.min() ?? 0)).standardized
    }

    // MARK: - 懒解析辅助（不再构建 20 万对象全量 refMap）

    private static func resolveValue(_ val: PDFValue?, updater: PDFIncrementalUpdater?) -> PDFValue? {
        guard var cur = val else { return nil }
        guard let updater else { return cur }
        for _ in 0..<16 {
            if case .ref(let r) = cur, let next = updater.object(r.number) {
                cur = next
            } else {
                break
            }
        }
        return cur
    }

    private static func resolveDict(_ val: PDFValue?, updater: PDFIncrementalUpdater?) -> [String: PDFValue]? {
        resolveValue(val, updater: updater)?.asDictionary
    }

    private static func resolveArray(_ val: PDFValue?, updater: PDFIncrementalUpdater?) -> [PDFValue]? {
        resolveValue(val, updater: updater)?.asArray
    }

    private static func extractRef(_ v: PDFValue?) -> PDFIndirectRef? {
        if case .ref(let r) = v { return r }
        return nil
    }

    private static func annotationKey(dict: [String: PDFValue], objNum: Int) -> String {
        if let nm = dict["NM"]?.asString, !nm.isEmpty { return nm }
        return "annot-\(objNum)"
    }

    private static func rectFromPDFValue(_ val: PDFValue?, updater: PDFIncrementalUpdater) -> CGRect? {
        guard let arr = resolveArray(val, updater: updater), arr.count == 4 else { return nil }
        let ns = arr.compactMap { doubleValue($0).map { CGFloat($0) } }
        guard ns.count == 4 else { return nil }
        let x0 = min(ns[0], ns[2]), y0 = min(ns[1], ns[3])
        let x1 = max(ns[0], ns[2]), y1 = max(ns[1], ns[3])
        return CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
    }

    /// 打开可读的 PDFIncrementalUpdater（若是加密 PDF，先用 password ?? "" 解锁并输出临时解密副本供读取/提取，调用方负责 defer 清理）。
    private static func openUpdaterForReading(fileURL: URL, password: String?) throws -> (updater: PDFIncrementalUpdater, cleanupURL: URL?) {
        if let cg = CGPDFDocument(fileURL as CFURL), cg.isEncrypted {
            let pw = password ?? ""
            guard cg.unlockWithPassword(pw) else {
                throw PDFEngineError.wrongPassword
            }
            let doc = try PDFDocumentService.open(url: fileURL, password: password)
            let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("gerbee-rm-read-\(UUID().uuidString).pdf")
            guard doc.write(to: tmp, withOptions: [.userPasswordOption: ""]) else {
                throw PDFEngineError.writeFailed("解密临时副本失败")
            }
            do {
                let up = try PDFIncrementalUpdater(url: tmp)
                return (up, tmp)
            } catch {
                try? FileManager.default.removeItem(at: tmp)
                throw error
            }
        }
        let up = try PDFIncrementalUpdater(url: fileURL)
        return (up, nil)
    }

    // MARK: - 读取文档富媒体对象

    public static func listObjects(in fileURL: URL, password: String? = nil) throws -> [RichMediaObject] {
        let doc = try PDFDocumentService.open(url: fileURL, password: password)
        return try listObjects(doc: doc, fileURL: fileURL, password: password)
    }

    public static func listObjects(doc: PDFDocument, fileURL: URL, password: String? = nil) throws -> [RichMediaObject] {
        var out: [RichMediaObject] = []
        let pageCount = doc.pageCount
        let opened = try? openUpdaterForReading(fileURL: fileURL, password: password)
        defer { if let u = opened?.cleanupURL { try? FileManager.default.removeItem(at: u) } }
        let rawUpdater = opened?.updater
        let pageRefs = rawUpdater?.pageReferences() ?? []

        if let up = rawUpdater, !pageRefs.isEmpty {
            // 直接以原始页面 /Annots 字典驱动解析（避免 PDFKit ann.userName 把 /T 与 /NM 混淆或漏掉批注）
            let supportedSubtypes: Set<String> = ["Screen", "RichMedia", "3D", "Sound", "Movie", "Widget", "FileAttachment"]
            for pIdx in 0..<min(pageCount, pageRefs.count) {
                guard let page = doc.page(at: pIdx) else { continue }
                let pageRefDicts = collectRawAnnotDicts(updater: up, pageRef: pageRefs[pIdx])
                for entry in pageRefDicts {
                    let rawDict = entry.dict
                    let subtype = rawDict["Subtype"]?.asName ?? ""
                    guard supportedSubtypes.contains(subtype) else { continue }
                    guard let pdfR = rectFromPDFValue(rawDict["Rect"], updater: up) else { continue }
                    let dispRect = displayRect(fromPDFRect: pdfR, page: page)
                    if let parsed = parseRichObject(
                        rawDict,
                        annotObjNum: entry.num > 0 ? entry.num : nil,
                        pageIndex: pIdx,
                        dispRect: dispRect,
                        updater: up,
                        pageRefs: pageRefs,
                        ann: nil,
                        fallbackSubtype: subtype
                    ) {
                        out.append(parsed)
                    }
                }
            }
        } else {
            // 无原始解析器时的兜底路径（仅依赖 PDFKit 内存批注）
            for pIdx in 0..<pageCount {
                guard let page = doc.page(at: pIdx) else { continue }
                for ann in page.annotations {
                    let subtype = ann.type ?? ""
                    guard subtype == "Widget", ann.widgetFieldType == .button, isLikelyGerbeePushButton(ann: ann) else { continue }
                    let dispRect = displayRect(fromPDFRect: ann.bounds, page: page)
                    out.append(RichMediaObject(
                        id: ann.userName ?? UUID().uuidString, kind: .button, pageIndex: pIdx, rect: dispRect,
                        title: ann.caption ?? ann.fieldName ?? "按钮",
                        annotationObjectNumber: nil, buttonAction: .none,
                        fillColorHex: colorToHex(ann.backgroundColor) ?? "#2563EB"
                    ))
                }
            }
        }

        // 为视频对象从 /AP /N 外观流的 XObject Im0（DCTDecode JPEG）填充封面海报
        if let up = rawUpdater {
            for idx in out.indices where out[idx].kind == .video && out[idx].posterJPEGData == nil {
                if let aNum = out[idx].annotationObjectNumber, let jpeg = extractPosterJPEG(annotNum: aNum, updater: up) {
                    out[idx].posterJPEGData = jpeg
                }
            }
        }
        return out.sorted { lhs, rhs in
            if lhs.pageIndex != rhs.pageIndex { return lhs.pageIndex < rhs.pageIndex }
            if lhs.rect.minY != rhs.rect.minY { return lhs.rect.minY < rhs.rect.minY }
            return lhs.rect.minX < rhs.rect.minX
        }
    }

    private static func isLikelyGerbeePushButton(ann: PDFAnnotation) -> Bool {
        guard ann.type == "Widget" else { return false }
        return ann.fieldName?.hasPrefix("gerbee_btn_") == true || ann.userName != nil
    }

    private static func colorToHex(_ color: NSColor?) -> String? {
        guard let c = color?.usingColorSpace(.deviceRGB) else { return nil }
        let r = Int(round(c.redComponent * 255)), g = Int(round(c.greenComponent * 255)), b = Int(round(c.blueComponent * 255))
        return String(format: "#%02X%02X%02X", r, g, b)
    }

    private static func collectRawAnnotDicts(updater: PDFIncrementalUpdater, pageRef: PDFIndirectRef) -> [(num: Int, dict: [String: PDFValue])] {
        guard let pageDict = updater.resolvedObject(pageRef.number)?.asDictionary else { return [] }
        let annots = resolveArray(pageDict["Annots"], updater: updater) ?? []
        var result: [(Int, [String: PDFValue])] = []
        for item in annots {
            if case .ref(let r) = item, let d = updater.resolvedObject(r.number)?.asDictionary {
                result.append((r.number, d))
            } else if let d = resolveDict(item, updater: updater) {
                result.append((-1, d))
            }
        }
        return result
    }

    private static func streamLength(_ streamNum: Int?, updater: PDFIncrementalUpdater?) -> Int64 {
        guard let n = streamNum, let dict = updater?.resolvedObject(n)?.asDictionary else { return 0 }
        if let p = resolveDict(dict["Params"], updater: updater), let sz = resolveValue(p["Size"], updater: updater)?.asInt {
            return Int64(sz)
        }
        if let len = resolveValue(dict["Length"], updater: updater)?.asInt {
            return Int64(len)
        }
        return 0
    }

    private static func normalizedMimeName(_ raw: String?) -> String? {
        guard let raw, !raw.isEmpty else { return nil }
        return raw.replacingOccurrences(of: "#2F", with: "/").replacingOccurrences(of: "#2f", with: "/")
    }

    private static func embeddedStreamDetails(dict: [String: PDFValue], updater: PDFIncrementalUpdater?, ct: String? = nil) -> (streamObj: Int?, name: String, mime: String, size: Int64)? {
        let name = dict["UF"]?.asString ?? dict["F"]?.asString ?? "media.bin"
        if let ef = resolveDict(dict["EF"], updater: updater) {
            let efVal = ef["F"] ?? ef["UF"]
            if case .ref(let r) = efVal {
                let sd = updater?.resolvedObject(r.number)?.asDictionary
                let subMime = normalizedMimeName(sd?["Subtype"]?.asName)
                let mime = ct ?? subMime ?? mimeType(for: URL(fileURLWithPath: name), kind: .video)
                return (r.number, name, mime, streamLength(r.number, updater: updater))
            }
            if let sd = resolveDict(efVal, updater: updater), sd["Type"]?.asName == "EmbeddedFile" {
                let subMime = normalizedMimeName(sd["Subtype"]?.asName)
                let mime = ct ?? subMime ?? "application/octet-stream"
                let size = Int64(resolveValue(sd["Length"], updater: updater)?.asInt ?? 0)
                return (nil, name, mime, size)
            }
        }
        if dict["Type"]?.asName == "EmbeddedFile" {
            let mime = ct ?? normalizedMimeName(dict["Subtype"]?.asName) ?? "application/octet-stream"
            return (nil, name, mime, 0)
        }
        return nil
    }

    private static func extractMediaInfo(dict: [String: PDFValue], updater: PDFIncrementalUpdater?) -> (streamObj: Int?, name: String, mime: String, size: Int64)? {
        // 1) Rendition 链：/A -> /R -> /C -> /D
        var actions: [PDFValue] = []
        if let a = dict["A"] { actions.append(a) }
        if let aa = resolveDict(dict["AA"], updater: updater) { actions.append(contentsOf: aa.values) }
        for aVal in actions {
            guard let act = resolveDict(aVal, updater: updater), act["S"]?.asName == "Rendition", let rVal = act["R"] else { continue }
            if let found = findRenditionAsset(rVal, updater: updater, depth: 0) { return found }
        }
        // 2) RichMediaContent 链
        if let content = resolveDict(dict["RichMediaContent"], updater: updater),
           let cfgs = resolveArray(content["Configurations"], updater: updater) {
            for cfgVal in cfgs {
                guard let cfg = resolveDict(cfgVal, updater: updater),
                      let insts = resolveArray(cfg["Instances"], updater: updater) else { continue }
                let cfgSub = cfg["Subtype"]?.asName
                for instVal in insts {
                    guard let inst = resolveDict(instVal, updater: updater),
                          let assetVal = resolveDict(inst["Asset"], updater: updater) else { continue }
                    if let ef = resolveDict(assetVal["EF"], updater: updater), case .ref(let r) = ef["F"] ?? ef["UF"] {
                        let sd = updater?.resolvedObject(r.number)?.asDictionary
                        let subMime = normalizedMimeName(sd?["Subtype"]?.asName)
                        let name = assetVal["UF"]?.asString ?? assetVal["F"]?.asString ?? "media.bin"
                        let fallback: String
                        switch cfgSub {
                        case "Video": fallback = "video/mp4"
                        case "Sound": fallback = "audio/mpeg"
                        case "3D": fallback = "model/u3d"
                        default: fallback = "application/octet-stream"
                        }
                        let mime = subMime ?? fallback
                        return (r.number, name, mime, streamLength(r.number, updater: updater))
                    }
                }
            }
        }
        return nil
    }

    private static func findRenditionAsset(_ rVal: PDFValue, updater: PDFIncrementalUpdater?, depth: Int) -> (streamObj: Int?, name: String, mime: String, size: Int64)? {
        guard depth < 6, let r = resolveDict(rVal, updater: updater) else { return nil }
        if r["S"]?.asName == "SR", let arr = resolveArray(r["R"], updater: updater) {
            for sub in arr {
                if let f = findRenditionAsset(sub, updater: updater, depth: depth + 1) { return f }
            }
            return nil
        }
        guard let clip = resolveDict(r["C"], updater: updater), clip["S"]?.asName == "MCD", let dVal = clip["D"] else { return nil }
        let ct = clip["CT"]?.asString
        if let dDict = resolveDict(dVal, updater: updater) {
            if dDict["Type"]?.asName == "EmbeddedFile" {
                let nm = clip["N"]?.asString ?? "media.bin"
                let subMime = normalizedMimeName(dDict["Subtype"]?.asName)
                let size = Int64(resolveValue(dDict["Length"], updater: updater)?.asInt ?? 0)
                return (extractRef(dVal)?.number, nm, ct ?? subMime ?? "video/mp4", size)
            }
            if var info = embeddedStreamDetails(dict: dDict, updater: updater, ct: ct) {
                if info.name == "media.bin", let clipName = clip["N"]?.asString { info.name = clipName }
                return info
            }
        }
        return nil
    }

    private static func parseRichObject(_ dict: [String: PDFValue], annotObjNum: Int?, pageIndex: Int, dispRect: CGRect,
                                        updater: PDFIncrementalUpdater?, pageRefs: [PDFIndirectRef],
                                        ann: PDFAnnotation?, fallbackSubtype: String) -> RichMediaObject? {
        let nm: String = {
            if let s = dict["NM"]?.asString, !s.isEmpty { return s }
            if let u = ann?.userName, !u.isEmpty { return u }
            if let num = annotObjNum, num > 0 { return "annot-\(num)" }
            return UUID().uuidString
        }()
        let rawT = dict["T"]?.asString ?? ann?.contents ?? ann?.fieldName ?? ""
        let mkDict = resolveDict(dict["MK"], updater: updater)
        let mkCaption = mkDict?["CA"]?.asString ?? ann?.caption
        let tuCaption = dict["TU"]?.asString

        if let customKind = dict["GerbeeKind"]?.asString {
            let kind: RichMediaKind
            switch customKind {
            case "video": kind = .video
            case "sound": kind = .sound
            case "3d": kind = .threeD
            case "button": kind = .button
            default: kind = .button
            }
            if kind == .button {
                let actionInfo = parseButtonAction(dict: dict, updater: updater, pageRefs: pageRefs)
                let caption = mkCaption ?? tuCaption ?? (rawT.isEmpty ? "按钮" : rawT)
                return RichMediaObject(
                    id: nm, kind: .button, pageIndex: pageIndex, rect: dispRect,
                    title: caption.isEmpty ? "按钮" : caption,
                    annotationObjectNumber: annotObjNum,
                    buttonAction: actionInfo.action,
                    targetMediaID: dict["GerbeeTargetMedia"]?.asString ?? actionInfo.targetNM,
                    targetURL: actionInfo.url ?? "", targetPageIndex: actionInfo.pageIndex ?? 0,
                    fillColorHex: dict["GerbeeFillColor"]?.asString ?? actionInfo.bgHex ?? "#2563EB"
                )
            }
            if kind == .threeD {
                let streamNum = extractRef(dict["3DD"])?.number
                let sd = streamNum.flatMap { updater?.resolvedObject($0)?.asDictionary }
                let sub = sd?["Subtype"]?.asName == "PRC" ? "prc" : "u3d"
                let auto = resolveDict(dict["3DA"], updater: updater)?["A"]?.asName == "PO"
                return RichMediaObject(
                    id: nm, kind: .threeD, pageIndex: pageIndex, rect: dispRect,
                    title: rawT.isEmpty ? "3D 模型" : rawT,
                    fileName: dict["GerbeeFileName"]?.asString ?? "model.\(sub)",
                    mimeType: dict["GerbeeMIME"]?.asString ?? (sub == "prc" ? "model/prc" : "model/u3d"),
                    fileSize: streamLength(streamNum, updater: updater),
                    annotationObjectNumber: annotObjNum, mediaStreamObjectNumber: streamNum,
                    autoActivate: dict["GerbeeAutoActivate"]?.asBool ?? auto, modelFormat: sub
                )
            }
            if let info = extractMediaInfo(dict: dict, updater: updater) {
                return RichMediaObject(
                    id: nm, kind: kind, pageIndex: pageIndex, rect: dispRect,
                    title: rawT.isEmpty ? info.name : rawT,
                    fileName: dict["GerbeeFileName"]?.asString ?? info.name,
                    mimeType: info.mime, fileSize: info.size,
                    annotationObjectNumber: annotObjNum, mediaStreamObjectNumber: info.streamObj,
                    autoActivate: dict["GerbeeAutoActivate"]?.asBool ?? false
                )
            }
        }

        // 标准第三方 PDF 富媒体结构
        switch fallbackSubtype {
        case "3D":
            let streamNum = extractRef(dict["3DD"])?.number
            let sd = streamNum.flatMap { updater?.resolvedObject($0)?.asDictionary }
            let sub = sd?["Subtype"]?.asName == "PRC" ? "prc" : "u3d"
            let auto = resolveDict(dict["3DA"], updater: updater)?["A"]?.asName == "PO"
            return RichMediaObject(id: nm, kind: .threeD, pageIndex: pageIndex, rect: dispRect, title: rawT.isEmpty ? "3D 模型" : rawT,
                                   fileName: "model.\(sub)", mimeType: sub == "prc" ? "model/prc" : "model/u3d",
                                   fileSize: streamLength(streamNum, updater: updater), annotationObjectNumber: annotObjNum,
                                   mediaStreamObjectNumber: streamNum, autoActivate: auto, modelFormat: sub)
        case "Screen", "Movie":
            if let info = extractMediaInfo(dict: dict, updater: updater) {
                let isAudio = info.mime.lowercased().hasPrefix("audio/")
                let ext = (info.name as NSString).pathExtension.lowercased()
                let fallbackName = isAudio ? "audio.\(ext.isEmpty ? "mp3" : ext)" : "video.\(ext.isEmpty ? "mp4" : ext)"
                return RichMediaObject(id: nm, kind: isAudio ? .sound : .video, pageIndex: pageIndex, rect: dispRect,
                                       title: rawT.isEmpty ? info.name : rawT,
                                       fileName: info.name.isEmpty || info.name == "media.bin" ? fallbackName : info.name,
                                       mimeType: info.mime, fileSize: info.size, annotationObjectNumber: annotObjNum,
                                       mediaStreamObjectNumber: info.streamObj)
            }
            return nil
        case "RichMedia":
            if let info = extractMediaInfo(dict: dict, updater: updater) {
                let lowMime = info.mime.lowercased()
                let isAudio = lowMime.hasPrefix("audio/")
                let is3D = lowMime.hasPrefix("model/") || info.name.lowercased().hasSuffix(".u3d") || info.name.lowercased().hasSuffix(".prc")
                let kind: RichMediaKind = isAudio ? .sound : (is3D ? .threeD : .video)
                return RichMediaObject(id: nm, kind: kind, pageIndex: pageIndex, rect: dispRect,
                                       title: rawT.isEmpty ? info.name : rawT,
                                       fileName: info.name, mimeType: info.mime, fileSize: info.size,
                                       annotationObjectNumber: annotObjNum, mediaStreamObjectNumber: info.streamObj,
                                       modelFormat: is3D ? (info.name.lowercased().hasSuffix(".prc") ? "prc" : "u3d") : nil)
            }
            return nil
        case "Sound":
            let streamNum = extractRef(dict["Sound"])?.number
            let sd = streamNum.flatMap { updater?.resolvedObject($0)?.asDictionary } ?? [:]
            // ISO 32000-1 Table 295: /C 默认 1，/B 默认 8
            let sr = sd["R"]?.asInt ?? 44100
            let ch = sd["C"]?.asInt ?? 1
            let bits = sd["B"]?.asInt ?? 8
            return RichMediaObject(id: nm, kind: .sound, pageIndex: pageIndex, rect: dispRect,
                                   title: rawT.isEmpty ? "声音" : rawT, fileName: "sound.wav",
                                   mimeType: "audio/wav", fileSize: streamLength(streamNum, updater: updater),
                                   annotationObjectNumber: annotObjNum, mediaStreamObjectNumber: streamNum,
                                   soundSampleRate: sr, soundChannels: ch, soundBitsPerSample: bits)
        case "Widget":
            let ff = dict["Ff"]?.asInt ?? 0
            guard ff & 65536 != 0 else { return nil } // 只管理 pushbutton，不干扰复选/单选框
            let actionInfo = parseButtonAction(dict: dict, updater: updater, pageRefs: pageRefs)
            // 有 GerbeeButton 标记或有非空动作的 pushbutton 视为富媒体按钮
            guard dict["GerbeeButton"]?.asBool == true || actionInfo.action != .none || (dict["T"] != nil && dict["V"] == nil) else {
                return nil
            }
            let caption = mkCaption ?? tuCaption ?? (rawT.isEmpty ? "按钮" : rawT)
            let bgHex = dict["GerbeeFillColor"]?.asString ?? actionInfo.bgHex ?? "#2563EB"
            return RichMediaObject(id: nm, kind: .button, pageIndex: pageIndex, rect: dispRect,
                                   title: caption.isEmpty ? "按钮" : caption, annotationObjectNumber: annotObjNum,
                                   buttonAction: actionInfo.action, targetMediaID: dict["GerbeeTargetMedia"]?.asString ?? actionInfo.targetNM,
                                   targetURL: actionInfo.url ?? "", targetPageIndex: actionInfo.pageIndex ?? 0, fillColorHex: bgHex)
        case "FileAttachment":
            if let fs = resolveDict(dict["FS"], updater: updater),
               let info = embeddedStreamDetails(dict: fs, updater: updater) {
                return RichMediaObject(id: nm, kind: .fileAttachment, pageIndex: pageIndex, rect: dispRect,
                                       title: info.name, fileName: info.name, mimeType: info.mime, fileSize: info.size,
                                       annotationObjectNumber: annotObjNum, mediaStreamObjectNumber: info.streamObj)
            }
            return nil
        default:
            return nil
        }
    }

    private struct ButtonActionInfo {
        var action: RichMediaButtonAction = .none
        var targetNM: String?
        var url: String?
        var pageIndex: Int?
        var bgHex: String?
    }

    private static func parseButtonAction(dict: [String: PDFValue], updater: PDFIncrementalUpdater?, pageRefs: [PDFIndirectRef]) -> ButtonActionInfo {
        let bgHex: String? = {
            guard let arr = resolveArray(resolveDict(dict["MK"], updater: updater)?["BG"], updater: updater) else { return nil }
            let nums = arr.compactMap { doubleValue($0) }
            guard nums.count == 3 else { return nil }
            return String(format: "#%02X%02X%02X", Int(round(max(0, min(1, nums[0])) * 255)), Int(round(max(0, min(1, nums[1])) * 255)), Int(round(max(0, min(1, nums[2])) * 255)))
        }()
        if let tag = dict["GerbeeButtonAction"]?.asString, let act = RichMediaButtonAction(rawValue: tag) {
            return ButtonActionInfo(action: act, targetNM: dict["GerbeeTargetMedia"]?.asString, url: dict["GerbeeTargetURL"]?.asString, pageIndex: dict["GerbeeTargetPage"]?.asInt, bgHex: dict["GerbeeFillColor"]?.asString ?? bgHex)
        }
        guard let a = resolveDict(dict["A"], updater: updater) else {
            return ButtonActionInfo(action: .none, targetNM: nil, url: nil, pageIndex: nil, bgHex: bgHex)
        }
        switch a["S"]?.asName ?? "" {
        case "URI":
            return ButtonActionInfo(action: .openURL, targetNM: nil, url: a["URI"]?.asString, pageIndex: nil, bgHex: bgHex)
        case "GoTo":
            var pageIdx = 0
            if let destArr = resolveArray(a["D"], updater: updater),
               let first = destArr.first,
               case .ref(let pRef) = first,
               let found = pageRefs.firstIndex(where: { $0.number == pRef.number }) {
                pageIdx = found
            }
            return ButtonActionInfo(action: .goToPage, targetNM: nil, url: nil, pageIndex: pageIdx, bgHex: bgHex)
        case "Rendition":
            let op = a["OP"]?.asInt ?? 0
            let act: RichMediaButtonAction = op == 1 ? .stopMedia : (op == 2 ? .pauseMedia : .playMedia)
            let targetNM: String? = {
                if let anRef = extractRef(a["AN"]), let anDict = updater?.resolvedObject(anRef.number)?.asDictionary {
                    return annotationKey(dict: anDict, objNum: anRef.number)
                }
                return resolveDict(a["AN"], updater: updater)?["NM"]?.asString
            }()
            return ButtonActionInfo(action: act, targetNM: targetNM, url: nil, pageIndex: nil, bgHex: bgHex)
        case "RichMediaExecute":
            let targetNM: String? = {
                if let anRef = extractRef(a["AN"]), let anDict = updater?.resolvedObject(anRef.number)?.asDictionary {
                    return annotationKey(dict: anDict, objNum: anRef.number)
                }
                return resolveDict(a["AN"], updater: updater)?["NM"]?.asString
            }()
            return ButtonActionInfo(action: .playMedia, targetNM: targetNM, url: nil, pageIndex: nil, bgHex: bgHex)
        case "Launch":
            return ButtonActionInfo(action: .openFile, targetNM: nil, url: nil, pageIndex: nil, bgHex: bgHex)
        default:
            return ButtonActionInfo(action: .none, targetNM: nil, url: nil, pageIndex: nil, bgHex: bgHex)
        }
    }

    private static func doubleValue(_ v: PDFValue) -> Double? {
        switch v {
        case .integer(let i): return Double(i)
        case .real(let d): return d
        default: return nil
        }
    }

    // MARK: - 增量应用草稿

    /// 将指定页的新增/修改/删除结果一次性增量写回 PDF，输出到 outputURL。
    @discardableResult
    public static func applyDraft(_ draft: RichMediaPageDraft,
                                  to inputURL: URL,
                                  outputURL: URL,
                                  password: String? = nil) throws -> [RichMediaObject] {
        var workingInputURL = inputURL
        var tempFiles: [URL] = []
        defer { for u in tempFiles { try? FileManager.default.removeItem(at: u) } }

        if let cg = CGPDFDocument(inputURL as CFURL), cg.isEncrypted {
            let pw = password ?? ""
            guard cg.unlockWithPassword(pw) else {
                throw PDFEngineError.wrongPassword
            }
            let doc = try PDFDocumentService.open(url: inputURL, password: password)
            let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("gerbee-rm-dec-\(UUID().uuidString).pdf")
            // 写入空密码清除加密标记，保留页面/批注/书签对象，以便增量更新不破坏对象流加密一致性
            guard doc.write(to: tmp, withOptions: [.userPasswordOption: ""]) else {
                throw PDFEngineError.writeFailed("解密临时副本失败")
            }
            tempFiles.append(tmp)
            workingInputURL = tmp
        }

        // 若原始文件 xref 结构损坏导致增量解析失败，回退一次 PDFKit 规范化再增量
        var updater: PDFIncrementalUpdater
        do {
            updater = try PDFIncrementalUpdater(url: workingInputURL)
        } catch {
            let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("gerbee-rm-norm-\(UUID().uuidString).pdf")
            let doc = try PDFDocumentService.open(url: workingInputURL, password: password)
            guard doc.write(to: tmp) else { throw error }
            tempFiles.append(tmp)
            workingInputURL = tmp
            updater = try PDFIncrementalUpdater(url: workingInputURL)
        }

        let pageRefs = updater.pageReferences()
        let kitDoc = try PDFDocumentService.open(url: workingInputURL, password: password)
        let pageCount = min(pageRefs.count, kitDoc.pageCount)
        guard pageCount > 0 else { throw PDFEngineError.emptyDocument }

        // 全局 ID -> 批注间接引用映射（先收集现有对象；新创建的对象边创建边登记）
        var idToRef: [String: PDFIndirectRef] = [:]
        // 保存新增批注的 Rendition 动作引用，以便写入后回填 AN（指向目标 Screen 批注）
        var pendingSelfActions: [(annotNum: Int, actionNum: Int)] = []
        // 按钮稍后回填（因为目标可能是本次新建的对象）
        var pendingButtons: [(annotNum: Int, obj: RichMediaObject)] = []
        // 记录被删除的富媒体文件名，稍后从 /Names /EmbeddedFiles 中清理不再被引用的条目
        var removedFileNames = Set<String>()
        var keptFileNames = Set<String>()

        let targetPages = draft.modifiedPageIndices.sorted().filter { $0 >= 0 && $0 < pageCount }
        for pIdx in targetPages {
            let targetObjs = draft.objectsByPage[pIdx] ?? []
            let targetIDs = Set(targetObjs.map(\.id))
            let targetObjNums = Set(targetObjs.compactMap(\.annotationObjectNumber))
            let pageRef = pageRefs[pIdx]
            let kitPage = kitDoc.page(at: pIdx)

            // 原页批注（raw）
            let rawAnnots = collectRawAnnotDicts(updater: updater, pageRef: pageRef)
            var removeRefs = Set<PDFIndirectRef>()
            var removedWidgetObjNums: [PDFIndirectRef] = []
            var keptExistingIDs = Set<String>()

            for entry in rawAnnots where entry.num > 0 {
                let dict = entry.dict
                let key = annotationKey(dict: dict, objNum: entry.num)
                let managed = isRichManagedAnnotation(dict)
                let matchedObj = targetObjs.first(where: { $0.id == key || $0.annotationObjectNumber == entry.num })

                if !managed {
                    // 外部非 Gerbee 的 /FileAttachment 或外部非 Gerbee pushbutton：
                    // 若出现在 draft 中，标记为已保留避免重复创建副本；若未改变则原样保留，若用户移动/编辑则原地更新。
                    if let existingTarget = matchedObj {
                        keptExistingIDs.insert(existingTarget.id)
                        idToRef[existingTarget.id] = PDFIndirectRef(entry.num, 0)
                        if let kp = kitPage, shouldRewriteUnmanagedAnnotation(dict: dict, target: existingTarget, updater: updater, kitPage: kp, pageRefs: pageRefs) {
                            let (annDict, actionNum) = try buildAnnotationDict(
                                for: existingTarget, updater: updater, pageRef: pageRef, kitPage: kp,
                                existingDict: dict, annotRef: PDFIndirectRef(entry.num, 0)
                            )
                            updater.setObject(entry.num, .dictionary(annDict))
                            if let aNum = actionNum { pendingSelfActions.append((entry.num, aNum)) }
                            if existingTarget.kind == .button {
                                pendingButtons.append((entry.num, existingTarget))
                            }
                        }
                    }
                    continue
                }

                if !targetIDs.contains(key) && !targetObjNums.contains(entry.num) {
                    removeRefs.insert(PDFIndirectRef(entry.num, 0))
                    if dict["Subtype"]?.asName == "Widget" {
                        removedWidgetObjNums.append(PDFIndirectRef(entry.num, 0))
                    }
                    if let gf = dict["GerbeeFileName"]?.asString, !gf.isEmpty { removedFileNames.insert(gf) }
                    if let info = extractMediaInfo(dict: dict, updater: updater) {
                        if !info.name.isEmpty { removedFileNames.insert(info.name) }
                        if let sNum = info.streamObj { removedFileNames.insert("media-\(sNum)") }
                    }
                    updater.setObject(entry.num, .null)
                } else if let newObj = matchedObj {
                    keptExistingIDs.insert(newObj.id)
                    if !newObj.fileName.isEmpty { keptFileNames.insert(newObj.fileName) }
                    if let kp = kitPage {
                        // 重建批注字典并更新（保持对象号不变，/Annots 不需要重排）
                        let (annDict, actionNum) = try buildAnnotationDict(
                            for: newObj, updater: updater, pageRef: pageRef, kitPage: kp,
                            existingDict: dict, annotRef: PDFIndirectRef(entry.num, 0)
                        )
                        updater.setObject(entry.num, .dictionary(annDict))
                        if let aNum = actionNum { pendingSelfActions.append((entry.num, aNum)) }
                        idToRef[newObj.id] = PDFIndirectRef(entry.num, 0)
                        if newObj.kind == .button {
                            pendingButtons.append((entry.num, newObj))
                        }
                    }
                }
            }

            // 新增对象（目标中存在但原文档该页没有对应对象的）
            var appendRefs: [PDFValue] = []
            for obj in targetObjs where !keptExistingIDs.contains(obj.id) {
                guard let kp = kitPage else { continue }
                if !obj.fileName.isEmpty { keptFileNames.insert(obj.fileName) }
                // 若已有 annotObjNumber 指向其它页已有对象（例如跨页复制），按新对象创建避免共享同一对象号导致移动冲突
                let newRef = updater.addObject(.null)
                let (annDict, actionNum) = try buildAnnotationDict(
                    for: obj, updater: updater, pageRef: pageRef, kitPage: kp,
                    existingDict: nil, annotRef: newRef
                )
                updater.setObject(newRef.number, .dictionary(annDict))
                if let aNum = actionNum { pendingSelfActions.append((newRef.number, aNum)) }
                idToRef[obj.id] = newRef
                if obj.kind == .button {
                    pendingButtons.append((newRef.number, obj))
                    registerInAcroFormFields(updater: updater, widgetRef: newRef)
                }
                appendRefs.append(.ref(newRef))
            }

            if !appendRefs.isEmpty || !removeRefs.isEmpty {
                updater.setPageAnnotations(pageRef: pageRef, remove: removeRefs, append: appendRefs)
            }
            if !removedWidgetObjNums.isEmpty {
                for wRef in removedWidgetObjNums {
                    removeFromAcroFormFields(updater: updater, widgetRef: wRef)
                }
            }
        }

        // 从原始 PDF 未修改页收集其它按钮可能引用的目标 ID 以及仍在使用的内嵌文件名
        for (pIdx, pref) in pageRefs.enumerated() where pIdx >= pageCount || !targetPages.contains(pIdx) {
            for entry in collectRawAnnotDicts(updater: updater, pageRef: pref) where entry.num > 0 {
                let key = annotationKey(dict: entry.dict, objNum: entry.num)
                if idToRef[key] == nil {
                    idToRef[key] = PDFIndirectRef(entry.num, 0)
                }
                if let gf = entry.dict["GerbeeFileName"]?.asString, !gf.isEmpty { keptFileNames.insert(gf) }
                if let info = extractMediaInfo(dict: entry.dict, updater: updater), !info.name.isEmpty {
                    keptFileNames.insert(info.name)
                }
            }
        }

        // 清理已删除且不再被引用的内嵌文件名
        let pruneSet = removedFileNames.subtracting(keptFileNames)
        if !pruneSet.isEmpty {
            pruneEmbeddedFilesFromCatalogNames(updater: updater, removeNames: pruneSet)
        }

        // 回填媒体自身点击播放动作里的 AN（指向 Screen 批注自身）
        for (annNum, actionNum) in pendingSelfActions {
            var actDict = updater.resolvedObject(actionNum)?.asDictionary ?? [:]
            actDict["AN"] = .ref(PDFIndirectRef(annNum, 0))
            updater.setObject(actionNum, .dictionary(actDict))
        }

        // 回填按钮动作（解析目标媒体批注）
        for (btnNum, obj) in pendingButtons {
            var d = updater.resolvedObject(btnNum)?.asDictionary ?? [:]
            applyButtonAction(to: &d, for: obj, idToRef: idToRef, updater: updater, pageRefs: pageRefs)
            updater.setObject(btnNum, .dictionary(d))
        }

        // 写临时文件再校验可打开后原子替换到 outputURL
        let fm = FileManager.default
        try fm.createDirectory(at: outputURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let tmpOut = outputURL.deletingLastPathComponent().appendingPathComponent(".gerbee-rm-out-\(UUID().uuidString).pdf")
        defer { try? fm.removeItem(at: tmpOut) }
        _ = try updater.writeIncremental(outputURL: tmpOut, newVersion: "1.7")
        guard PDFDocument(url: tmpOut) != nil else {
            throw PDFEngineError.writeFailed("富媒体写入后校验失败")
        }
        if fm.fileExists(atPath: outputURL.path) {
            _ = try fm.replaceItemAt(outputURL, withItemAt: tmpOut)
        } else {
            try fm.moveItem(at: tmpOut, to: outputURL)
        }

        return try listObjects(in: outputURL, password: nil)
    }

    private static func isRichManagedAnnotation(_ dict: [String: PDFValue]) -> Bool {
        if dict["GerbeeKind"] != nil || dict["GerbeeButton"]?.asBool == true { return true }
        let st = dict["Subtype"]?.asName ?? ""
        if ["Screen", "RichMedia", "3D", "Movie", "Sound"].contains(st) { return true }
        return false
    }

    private static func shouldRewriteUnmanagedAnnotation(dict: [String: PDFValue], target: RichMediaObject,
                                                         updater: PDFIncrementalUpdater, kitPage: PDFPage,
                                                         pageRefs: [PDFIndirectRef]) -> Bool {
        guard let existingPDFRect = rectFromPDFValue(dict["Rect"], updater: updater) else { return false }
        let existingDisp = displayRect(fromPDFRect: existingPDFRect, page: kitPage)
        let rectChanged = abs(existingDisp.minX - target.rect.minX) > 0.5 ||
            abs(existingDisp.minY - target.rect.minY) > 0.5 ||
            abs(existingDisp.width - target.rect.width) > 0.5 ||
            abs(existingDisp.height - target.rect.height) > 0.5
        if rectChanged || target.sourceFileURL != nil { return true }
        if target.kind == .button {
            let parsed = parseButtonAction(dict: dict, updater: updater, pageRefs: pageRefs)
            if parsed.action != target.buttonAction { return true }
            if (parsed.url ?? "") != target.targetURL { return true }
            if let existingCap = resolveDict(dict["MK"], updater: updater)?["CA"]?.asString, existingCap != target.title {
                return true
            }
        }
        return false
    }

    private static func removeFromAcroFormFields(updater: PDFIncrementalUpdater, widgetRef: PDFIndirectRef) {
        var cat = updater.resolvedObject(updater.rootRef.number)?.asDictionary ?? [:]
        let acroRef = extractRef(cat["AcroForm"])
        guard var af = resolveDict(cat["AcroForm"], updater: updater) else { return }
        let fieldsRef = extractRef(af["Fields"])
        guard let fields = resolveArray(af["Fields"], updater: updater) else { return }
        let filtered = fields.filter {
            if case .ref(let r) = $0 { return r.number != widgetRef.number }
            return true
        }
        if let fRef = fieldsRef {
            updater.setObject(fRef.number, .array(filtered))
        } else {
            af["Fields"] = .array(filtered)
            if let aRef = acroRef {
                updater.setObject(aRef.number, .dictionary(af))
            } else {
                cat["AcroForm"] = .dictionary(af)
                updater.setObject(updater.rootRef.number, .dictionary(cat))
            }
        }
    }

    private static func registerInAcroFormFields(updater: PDFIncrementalUpdater, widgetRef: PDFIndirectRef) {
        var cat = updater.resolvedObject(updater.rootRef.number)?.asDictionary ?? [:]
        let acroRef = extractRef(cat["AcroForm"])
        var af = resolveDict(cat["AcroForm"], updater: updater) ?? ["Fields": .array([])]
        let fieldsRef = extractRef(af["Fields"])
        var fields = resolveArray(af["Fields"], updater: updater) ?? []
        if !fields.contains(where: { if case .ref(let r) = $0 { return r.number == widgetRef.number }; return false }) {
            fields.append(.ref(widgetRef))
        }
        if let fRef = fieldsRef {
            updater.setObject(fRef.number, .array(fields))
            return
        }
        af["Fields"] = .array(fields)
        if let aRef = acroRef {
            updater.setObject(aRef.number, .dictionary(af))
            return
        }
        // 确保 Helvetica 基础字体 DR 存在（Acrobat 按钮标准资源）
        if af["DR"] == nil {
            af["DR"] = .dictionary(["Font": .dictionary(["Helv": .dictionary(["Type": .name("Font"), "Subtype": .name("Type1"), "BaseFont": .name("Helvetica")])])])
        }
        if af["DA"] == nil { af["DA"] = .pdfString("0 g") }
        cat["AcroForm"] = .dictionary(af)
        updater.setObject(updater.rootRef.number, .dictionary(cat))
    }

    // MARK: - 构建批注字典

    private static func buildAnnotationDict(for obj: RichMediaObject, updater: PDFIncrementalUpdater,
                                            pageRef: PDFIndirectRef, kitPage: PDFPage,
                                            existingDict: [String: PDFValue]?,
                                            annotRef: PDFIndirectRef) throws -> (dict: [String: PDFValue], selfActionNum: Int?) {
        let dispSize = effectiveDisplaySize(for: kitPage)
        let w = min(max(12, obj.rect.width), max(12, dispSize.width))
        let h = min(max(12, obj.rect.height), max(12, dispSize.height))
        let x = min(max(0, obj.rect.minX), max(0, dispSize.width - w))
        let y = min(max(0, obj.rect.minY), max(0, dispSize.height - h))
        let dispRect = CGRect(x: x, y: y, width: w, height: h)
        let pdfR = pdfRect(fromDisplayRect: dispRect, page: kitPage)
        let rectArr: [PDFValue] = [.real(Double(pdfR.minX)), .real(Double(pdfR.minY)), .real(Double(pdfR.maxX)), .real(Double(pdfR.maxY))]
        let rotation = ((kitPage.rotation % 360) + 360) % 360

        let apRef = try buildAppearanceStreamRef(for: obj, displayWidth: dispRect.width, displayHeight: dispRect.height, rotation: rotation, updater: updater)

        // 保留老式 /Sound 批注的原始 PCM /Sound 流（避免移动/缩放时把原始 PCM 无头写入 /Screen）
        if obj.kind == .sound, obj.sourceFileURL == nil,
           let existing = existingDict, existing["Subtype"]?.asName == "Sound", existing["Sound"] != nil {
            var preserved = existing
            preserved["Rect"] = .array(rectArr)
            preserved["NM"] = .pdfString(obj.id)
            preserved["P"] = .ref(pageRef)
            preserved["AP"] = .dictionary(["N": .ref(apRef)])
            if !obj.title.isEmpty { preserved["T"] = .pdfString(obj.title) }
            return (preserved, nil)
        }

        var d: [String: PDFValue] = [
            "Type": .name("Annot"),
            "Rect": .array(rectArr),
            "F": .integer(4), // Print
            "Border": .array([.integer(0), .integer(0), .integer(0)]),
            "NM": .pdfString(obj.id),
            "P": .ref(pageRef),
            "AP": .dictionary(["N": .ref(apRef)])
        ]
        var selfActionNum: Int? = nil

        switch obj.kind {
        case .video, .sound:
            let subKind: RichMediaKind = obj.kind
            let (fsRef, _, _) = try ensureEmbeddedMediaFileSpec(for: obj, updater: updater)
            let fname = obj.fileName.isEmpty ? (obj.title.isEmpty ? (subKind == .sound ? "audio.mp3" : "video.mp4") : obj.title) : obj.fileName
            let mime = obj.mimeType.isEmpty ? mimeType(for: URL(fileURLWithPath: fname), kind: subKind) : obj.mimeType
            let title = obj.title.isEmpty ? (fname as NSString).lastPathComponent : obj.title

            let clipRef = updater.addObject(.dictionary([
                "Type": .name("MediaClip"),
                "S": .name("MCD"),
                "N": .pdfString(title),
                "CT": .pdfString(mime),
                "D": .ref(fsRef),
                // ISO 32000-1 Table 274/276：未声明 /P 时 /TF 默认为 (TEMPNEVER)，会阻止 Acrobat/WPS 提取临时文件播放
                "P": .dictionary([
                    "Type": .name("MediaPermissions"),
                    "TF": .pdfString("TEMPALWAYS")
                ]),
                "Alt": .array([.pdfString(""), .pdfString(title)])
            ]))
            // 使用 /BE（Best Effort）而非 /MH（Must Honour），避免严格阅读器因单一参数不支持而直接中断并弹窗报错
            let playParamsRef = updater.addObject(.dictionary([
                "Type": .name("MediaPlayParams"),
                "BE": .dictionary([
                    "V": .integer(100),
                    "C": .bool(true),
                    "A": .bool(true)
                ])
            ]))
            // ISO 32000-1 Table 280：/W 3 = 批注矩形内播放，/B = RGB 颜色数组（严禁布尔值），/O = 不透明度 1
            let bgColor: [PDFValue] = subKind == .sound
                ? [.integer(1), .integer(1), .integer(1)]
                : [.integer(0), .integer(0), .integer(0)]
            let screenParamsRef = updater.addObject(.dictionary([
                "Type": .name("MediaScreenParams"),
                "BE": .dictionary([
                    "W": .integer(3),
                    "B": .array(bgColor),
                    "O": .integer(1)
                ])
            ]))
            let renditionRef = updater.addObject(.dictionary([
                "Type": .name("Rendition"),
                "S": .name("MR"),
                "N": .pdfString(title),
                "C": .ref(clipRef),
                "P": .ref(playParamsRef),
                "SP": .ref(screenParamsRef)
            ]))
            let actRef = updater.addObject(.dictionary([
                "Type": .name("Action"), "S": .name("Rendition"), "OP": .integer(0), "R": .ref(renditionRef)
            ]))
            selfActionNum = actRef.number

            d["Subtype"] = .name("Screen")
            d["T"] = .pdfString(title)
            d["Contents"] = .pdfString(title)
            d["A"] = .ref(actRef)
            // 进入页面时自动播放（若 autoActivate），/PV 与 /PI 必须包含 /AN 指向自身批注；OP=1（停止）按 Table 245 不携带冗余 /R
            if obj.autoActivate {
                d["AA"] = .dictionary([
                    "PV": .dictionary(["Type": .name("Action"), "S": .name("Rendition"), "OP": .integer(0), "R": .ref(renditionRef), "AN": .ref(annotRef)]),
                    "PI": .dictionary(["Type": .name("Action"), "S": .name("Rendition"), "OP": .integer(1), "AN": .ref(annotRef)])
                ])
            }

            d["GerbeeKind"] = .pdfString(subKind == .sound ? "sound" : "video")
            d["GerbeeFileName"] = .pdfString(fname)
            d["GerbeeMIME"] = .pdfString(mime)
            d["GerbeeAutoActivate"] = .bool(obj.autoActivate)

        case .threeD:
            let streamRef = try ensureThreeDStream(for: obj, updater: updater)
            let threeDARef = updater.addObject(.dictionary([
                "A": .name(obj.autoActivate ? "PO" : "XA"),
                "AIS": .name("I"),
                "D": .name("PI"),
                "DIS": .name("L"),
                "TB": .bool(true),
                "NP": .bool(false)
            ]))
            d["Subtype"] = .name("3D")
            d["3DD"] = .ref(streamRef)
            d["3DA"] = .ref(threeDARef)
            d["3DV"] = .name("D")
            d["T"] = .pdfString(obj.title.isEmpty ? obj.fileName : obj.title)
            d["Contents"] = .pdfString(obj.fileName.isEmpty ? obj.title : obj.fileName)
            let subFmt = (obj.modelFormat ?? (obj.mimeType.contains("prc") ? "prc" : "u3d")).lowercased()
            d["GerbeeKind"] = .pdfString("3d")
            d["GerbeeFileName"] = .pdfString(obj.fileName.isEmpty ? "model.\(subFmt)" : obj.fileName)
            d["GerbeeMIME"] = .pdfString(subFmt == "prc" ? "model/prc" : "model/u3d")
            d["GerbeeModelFormat"] = .pdfString(subFmt)
            d["GerbeeAutoActivate"] = .bool(obj.autoActivate)

        case .button:
            let safeFieldID = obj.id.replacingOccurrences(of: ".", with: "_")
            d["Subtype"] = .name("Widget")
            d["FT"] = .name("Btn")
            d["Ff"] = .integer(65536) // Pushbutton
            d["T"] = .pdfString("gerbee_btn_\(safeFieldID)")
            d["TU"] = .pdfString(obj.title)
            var mk: [String: PDFValue] = ["CA": .pdfString(obj.title), "BG": .array(pdfColorArray(obj.fillColorHex))]
            if rotation != 0 { mk["R"] = .integer(rotation) }
            d["MK"] = .dictionary(mk)
            d["DA"] = .pdfString("0 0 0 rg")
            d["GerbeeButton"] = .bool(true)
            d["GerbeeKind"] = .pdfString("button")
            d["GerbeeButtonAction"] = .pdfString(obj.buttonAction.rawValue)
            d["GerbeeFillColor"] = .pdfString(obj.fillColorHex)
            if let tid = obj.targetMediaID { d["GerbeeTargetMedia"] = .pdfString(tid) }
            if !obj.targetURL.isEmpty { d["GerbeeTargetURL"] = .pdfString(obj.targetURL) }
            d["GerbeeTargetPage"] = .integer(obj.targetPageIndex)
            // 确保按钮也在 AcroForm 中（已存在则幂等）
            registerInAcroFormFields(updater: updater, widgetRef: annotRef)

        case .fileAttachment:
            let (fsRef, _, _) = try ensureEmbeddedMediaFileSpec(for: obj, updater: updater)
            d["Subtype"] = .name("FileAttachment")
            d["FS"] = .ref(fsRef)
            d["Contents"] = .pdfString(obj.fileName)
            d["Name"] = .name("PushPin")
        }
        return (d, selfActionNum)
    }

    private static func buildAppearanceStreamRef(for obj: RichMediaObject, displayWidth: CGFloat, displayHeight: CGFloat, rotation: Int, updater: PDFIncrementalUpdater) throws -> PDFIndirectRef {
        let dispW = max(1, displayWidth)
        let dispH = max(1, displayHeight)
        var resources: [String: PDFValue] = ["ProcSet": .array([.name("PDF")])]
        var content = Data()
        switch obj.kind {
        case .video:
            let poster = obj.posterJPEGData ?? findExistingPosterJPEG(for: obj, updater: updater)
            let (form, extras) = RichMediaAppearanceBuilder.buildVideoAppearance(
                posterJPEG: poster, width: dispW, height: dispH,
                label: obj.title.isEmpty ? (obj.fileName as NSString).lastPathComponent : obj.title
            )
            content = form.streamData
            var xo: [String: PDFValue] = [:]
            for (name, val) in extras { xo[name] = .ref(updater.addObject(val)) }
            if !xo.isEmpty {
                resources["XObject"] = .dictionary(xo)
                resources["ProcSet"] = .array([.name("PDF"), .name("ImageC")])
            }
        case .sound:
            let ap = RichMediaAppearanceBuilder.soundAppearance(width: dispW, height: dispH, label: obj.title.isEmpty ? "音频" : obj.title)
            content = ap.streamData; resources = ap.resourcesDict
        case .threeD:
            let ap = RichMediaAppearanceBuilder.threeDAppearance(width: dispW, height: dispH, label: obj.title.isEmpty ? (obj.fileName as NSString).lastPathComponent : obj.title)
            content = ap.streamData; resources = ap.resourcesDict
        case .button:
            let ap = RichMediaAppearanceBuilder.button(caption: obj.title, width: dispW, height: dispH, fillHex: obj.fillColorHex)
            content = ap.streamData; resources = ap.resourcesDict
        case .fileAttachment:
            let ap = RichMediaAppearanceBuilder.soundAppearance(width: dispW, height: dispH, label: "附件")
            content = ap.streamData; resources = ap.resourcesDict
        }

        // 在旋转页面上，外观流按正立显示尺寸 (dispW, dispH) 绘制，再通过 /Matrix 反向旋转，使阅读器应用页面 /Rotate 后保持正立
        let matrix: [PDFValue]
        switch rotation {
        case 90:
            matrix = [.integer(0), .integer(1), .integer(-1), .integer(0), .real(Double(dispH)), .integer(0)]
        case 180:
            matrix = [.integer(-1), .integer(0), .integer(0), .integer(-1), .real(Double(dispW)), .real(Double(dispH))]
        case 270:
            matrix = [.integer(0), .integer(-1), .integer(1), .integer(0), .integer(0), .real(Double(dispW))]
        default:
            matrix = [.integer(1), .integer(0), .integer(0), .integer(1), .integer(0), .integer(0)]
        }

        let dict: [String: PDFValue] = [
            "Type": .name("XObject"), "Subtype": .name("Form"),
            "BBox": .array([.integer(0), .integer(0), .real(Double(dispW)), .real(Double(dispH))]),
            "Matrix": .array(matrix),
            "Resources": .dictionary(resources)
        ]
        return updater.addObject(.stream(dict: dict, data: content, compressed: true))
    }

    /// 视频移动/缩放时若已有封面海报流则复用，避免退化为默认图标
    private static func extractPosterJPEG(annotNum: Int, updater: PDFIncrementalUpdater) -> Data? {
        findExistingPosterJPEG(for: RichMediaObject(kind: .video, pageIndex: 0, rect: .zero, annotationObjectNumber: annotNum), updater: updater)
    }

    private static func findExistingPosterJPEG(for obj: RichMediaObject, updater: PDFIncrementalUpdater) -> Data? {
        guard let aNum = obj.annotationObjectNumber, let ann = updater.resolvedObject(aNum)?.asDictionary else { return nil }
        guard let apOuter = resolveDict(ann["AP"], updater: updater),
              let nVal = apOuter["N"],
              let nStreamVal = resolveValue(nVal, updater: updater),
              case .stream(let formDict, _, _) = nStreamVal else { return nil }
        guard let res = resolveDict(formDict["Resources"], updater: updater),
              let xo = resolveDict(res["XObject"], updater: updater),
              let imRef = extractRef(xo["Im0"]),
              case .stream(let imDict, let bytes, _) = updater.resolvedObject(imRef.number),
              resolveValue(imDict["Filter"], updater: updater)?.asName == "DCTDecode" else { return nil }
        return bytes
    }

    /// ISO 32000-1 Table 44：Filespec `/F` 必须是 PDFDocEncoding/ASCII 兼容文件名，Unicode 文件名写入 `/UF`。
    private static func asciiSafeFilespecName(_ name: String, streamNumber: Int, mime: String, kind: RichMediaKind) -> String {
        let forbidden: Set<Character> = ["/", "\\", ":", "*", "?", "\"", "<", ">", "|"]
        let isSafeASCII = !name.isEmpty && name.unicodeScalars.allSatisfy { s in
            s.value >= 0x20 && s.value <= 0x7E
        } && !name.contains(where: { forbidden.contains($0) })
        if isSafeASCII { return name }
        let rawExt = (name as NSString).pathExtension.lowercased()
        let isSafeExt = !rawExt.isEmpty && rawExt.unicodeScalars.allSatisfy { s in
            (s.value >= 0x30 && s.value <= 0x39) || (s.value >= 0x61 && s.value <= 0x7A)
        }
        let ext = isSafeExt ? rawExt : defaultExtension(forMime: mime, kind: kind)
        return "media_\(streamNumber).\(ext)"
    }

    private static func ensureEmbeddedMediaFileSpec(for obj: RichMediaObject, updater: PDFIncrementalUpdater) throws -> (filespecRef: PDFIndirectRef, data: Data, streamRef: PDFIndirectRef) {
        // 先检查是否可以直接复用已有内嵌流（不提前解压大视频字节，支持 stream/streamSlice/fileStream）
        let isLegacyRawSound = (obj.kind == .sound && obj.soundSampleRate != nil && obj.sourceFileURL == nil)
        if !isLegacyRawSound, obj.sourceFileURL == nil, let prev = obj.mediaStreamObjectNumber,
           let prevObj = updater.resolvedObject(prev),
           prevObj.isStream {
            let sd = prevObj.asDictionary
            let fname = obj.fileName.isEmpty ? (sd?["F"]?.asString ?? "media.bin") : obj.fileName
            let mime = obj.mimeType.isEmpty ? mimeType(for: URL(fileURLWithPath: fname), kind: obj.kind) : obj.mimeType
            let asciiName = asciiSafeFilespecName(fname, streamNumber: prev, mime: mime, kind: obj.kind)
            let fsRef = updater.addObject(.dictionary([
                "Type": .name("Filespec"),
                "F": .pdfString(asciiName), "UF": .pdfString(fname),
                "Desc": .pdfString("Embedded media via GerbeePDF"),
                "EF": .dictionary(["F": .ref(PDFIndirectRef(prev)), "UF": .ref(PDFIndirectRef(prev))])
            ]))
            registerEmbeddedFileInCatalogNames(updater: updater, name: fname, filespecRef: fsRef)
            return (fsRef, Data(), PDFIndirectRef(prev))
        }

        // 新增本地大文件直接走 fileStream 流式写盘（零内存峰值，不设体积上限）
        if let src = obj.sourceFileURL {
            let attrs = try FileManager.default.attributesOfItem(atPath: src.path)
            let sz = (attrs[.size] as? NSNumber)?.int64Value ?? 0
            let fname = obj.fileName.isEmpty ? src.lastPathComponent : obj.fileName
            let mime = obj.mimeType.isEmpty ? mimeType(for: URL(fileURLWithPath: fname), kind: obj.kind) : obj.mimeType
            let isCompressible = !["mp4", "mp3", "m4a", "aac", "mov", "m4v", "webm", "ogg", "flac", "avi", "mkv", "mpg", "mpeg", "ogv", "jpg", "jpeg"].contains((fname as NSString).pathExtension.lowercased())
            let streamDict: [String: PDFValue] = [
                "Type": .name("EmbeddedFile"),
                "Subtype": .name(mime),
                "Params": .dictionary(["Size": .integer(Int(sz))])
            ]
            let streamRef = updater.addObject(.fileStream(dict: streamDict, fileURL: src, compressed: isCompressible))
            let asciiName = asciiSafeFilespecName(fname, streamNumber: streamRef.number, mime: mime, kind: obj.kind)
            let fsRef = updater.addObject(.dictionary([
                "Type": .name("Filespec"),
                "F": .pdfString(asciiName), "UF": .pdfString(fname),
                "Desc": .pdfString("Embedded media via GerbeePDF"),
                "EF": .dictionary(["F": .ref(streamRef), "UF": .ref(streamRef)])
            ]))
            registerEmbeddedFileInCatalogNames(updater: updater, name: fname, filespecRef: fsRef)
            return (fsRef, Data(), streamRef)
        }

        let rawData: Data
        if let prev = obj.mediaStreamObjectNumber {
            guard let bytes = updater.decodedStreamBytes(prev) else {
                throw RichMediaError.missingPayload(obj.fileName)
            }
            if isLegacyRawSound {
                let sd = updater.resolvedObject(prev)?.asDictionary ?? [:]
                let sr = sd["R"]?.asInt ?? obj.soundSampleRate ?? 44100
                let ch = sd["C"]?.asInt ?? obj.soundChannels ?? 1
                let bits = sd["B"]?.asInt ?? obj.soundBitsPerSample ?? 8
                let enc = sd["E"]?.asName ?? "Raw"
                rawData = wrapPCMInWAV(bytes, sampleRate: sr, channels: ch, bits: bits, encoding: enc)
            } else {
                rawData = bytes
            }
        } else {
            throw RichMediaError.missingPayload(obj.fileName)
        }

        let fname = obj.fileName.isEmpty ? "media.bin" : obj.fileName
        let mime = obj.mimeType.isEmpty ? mimeType(for: URL(fileURLWithPath: fname), kind: obj.kind) : obj.mimeType
        let isCompressible = !["mp4", "mp3", "m4a", "aac", "mov", "m4v", "webm", "ogg", "flac", "avi", "mkv", "mpg", "mpeg", "ogv", "jpg", "jpeg"].contains((fname as NSString).pathExtension.lowercased())

        // 直接传原始 mime 给 .name(mime)，由 PDFValueSerializer.encodeName 单次转义为 /video#2Fmp4
        let streamDict: [String: PDFValue] = [
            "Type": .name("EmbeddedFile"),
            "Subtype": .name(mime),
            "Params": .dictionary(["Size": .integer(rawData.count)])
        ]
        let streamRef = updater.addObject(.stream(dict: streamDict, data: rawData, compressed: isCompressible))
        let asciiName = asciiSafeFilespecName(fname, streamNumber: streamRef.number, mime: mime, kind: obj.kind)
        let fsRef = updater.addObject(.dictionary([
            "Type": .name("Filespec"),
            "F": .pdfString(asciiName), "UF": .pdfString(fname),
            "Desc": .pdfString("Embedded media via GerbeePDF"),
            "EF": .dictionary(["F": .ref(streamRef), "UF": .ref(streamRef)])
        ]))
        registerEmbeddedFileInCatalogNames(updater: updater, name: fname, filespecRef: fsRef)
        return (fsRef, rawData, streamRef)
    }

    private static func ensureThreeDStream(for obj: RichMediaObject, updater: PDFIncrementalUpdater) throws -> PDFIndirectRef {
        if obj.sourceFileURL == nil, let prev = obj.mediaStreamObjectNumber, updater.resolvedObject(prev) != nil {
            return PDFIndirectRef(prev, 0)
        }
        let isPRC = (obj.modelFormat ?? (obj.mimeType.contains("prc") ? "prc" : "u3d")).lowercased() == "prc"
        let dict: [String: PDFValue] = ["Type": .name("3D"), "Subtype": .name(isPRC ? "PRC" : "U3D")]
        if let src = obj.sourceFileURL {
            return updater.addObject(.fileStream(dict: dict, fileURL: src, compressed: true))
        }
        if let prev = obj.mediaStreamObjectNumber {
            let rawData = updater.decodedStreamBytes(prev) ?? Data()
            return updater.addObject(.stream(dict: dict, data: rawData, compressed: true))
        }
        throw RichMediaError.missingPayload(obj.fileName)
    }

    // MARK: - Catalog /Names /EmbeddedFiles 名称树（兼容间接对象与递归 /Kids）

    private static func collectNameTreeEntries(_ nodeVal: PDFValue?, updater: PDFIncrementalUpdater, depth: Int = 0, visited: inout Set<Int>) -> [(String, PDFValue)] {
        guard depth < 32, let nodeVal else { return [] }
        if case .ref(let r) = nodeVal {
            guard visited.insert(r.number).inserted else { return [] }
        }
        guard let dict = resolveDict(nodeVal, updater: updater) else { return [] }
        var out: [(String, PDFValue)] = []
        if let namesArr = resolveArray(dict["Names"], updater: updater) {
            var i = 0
            while i + 1 < namesArr.count {
                if let k = namesArr[i].asString {
                    out.append((k, namesArr[i + 1]))
                }
                i += 2
            }
        }
        if let kidsArr = resolveArray(dict["Kids"], updater: updater) {
            for kid in kidsArr {
                out.append(contentsOf: collectNameTreeEntries(kid, updater: updater, depth: depth + 1, visited: &visited))
            }
        }
        return out
    }

    private static func updateEmbeddedFilesTree(updater: PDFIncrementalUpdater, transform: (inout [(String, PDFValue)]) -> Void) {
        var cat = updater.resolvedObject(updater.rootRef.number)?.asDictionary ?? [:]
        let namesRef = extractRef(cat["Names"])
        var names = resolveDict(cat["Names"], updater: updater) ?? [:]
        let efRef = extractRef(names["EmbeddedFiles"])
        var efTree = resolveDict(names["EmbeddedFiles"], updater: updater) ?? [:]

        var visited = Set<Int>()
        var pairs = collectNameTreeEntries(names["EmbeddedFiles"], updater: updater, visited: &visited)
        transform(&pairs)

        // 去重（保留最后一个）并按 key 排序以符合 ISO 32000-1 名称树要求
        var dedup: [String: PDFValue] = [:]
        for (k, v) in pairs { dedup[k] = v }
        let sortedPairs = dedup.sorted { $0.key < $1.key }
        var outArr: [PDFValue] = []
        outArr.reserveCapacity(sortedPairs.count * 2)
        for (k, v) in sortedPairs {
            outArr.append(.pdfString(k))
            outArr.append(v)
        }

        efTree["Names"] = .array(outArr)
        efTree.removeValue(forKey: "Kids")
        efTree.removeValue(forKey: "Limits")

        if let eRef = efRef {
            updater.setObject(eRef.number, .dictionary(efTree))
        } else {
            names["EmbeddedFiles"] = .dictionary(efTree)
            if let nRef = namesRef {
                updater.setObject(nRef.number, .dictionary(names))
            } else {
                cat["Names"] = .dictionary(names)
                updater.setObject(updater.rootRef.number, .dictionary(cat))
            }
        }
    }

    private static func registerEmbeddedFileInCatalogNames(updater: PDFIncrementalUpdater, name: String, filespecRef: PDFIndirectRef) {
        updateEmbeddedFilesTree(updater: updater) { pairs in
            pairs.removeAll { $0.0 == name }
            pairs.append((name, .ref(filespecRef)))
        }
    }

    private static func pruneEmbeddedFilesFromCatalogNames(updater: PDFIncrementalUpdater, removeNames: Set<String>) {
        guard !removeNames.isEmpty else { return }
        let cat = updater.resolvedObject(updater.rootRef.number)?.asDictionary ?? [:]
        guard let names = resolveDict(cat["Names"], updater: updater), names["EmbeddedFiles"] != nil else { return }
        updateEmbeddedFilesTree(updater: updater) { pairs in
            pairs.removeAll { removeNames.contains($0.0) }
        }
    }

    private static func pdfColorArray(_ hex: String) -> [PDFValue] {
        let (r, g, b) = RichMediaAppearanceBuilder.hexToRGB(hex)
        return [.real(Double(r)), .real(Double(g)), .real(Double(b))]
    }

    private static func sanitizeActionURL(_ rawInput: String) -> String? {
        let raw = rawInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return nil }
        let hasScheme = raw.range(of: #"^[A-Za-z][A-Za-z0-9+.-]*:"#, options: .regularExpression) != nil
        let candidate = hasScheme ? raw : "https://\(raw)"
        // 对非 ASCII 与空白做百分号编码以符合 PDF /URI 7-bit ASCII 规范
        var allowed = CharacterSet.urlQueryAllowed
        allowed.insert(charactersIn: ":/?#[]@!$&'()*+,;=-._~%")
        let encoded = candidate.addingPercentEncoding(withAllowedCharacters: allowed) ?? candidate
        guard let url = URL(string: encoded),
              let scheme = url.scheme?.lowercased(),
              ["http", "https", "mailto"].contains(scheme) else {
            return nil
        }
        return url.absoluteString
    }

    private static func applyButtonAction(to d: inout [String: PDFValue], for obj: RichMediaObject, idToRef: [String: PDFIndirectRef], updater: PDFIncrementalUpdater, pageRefs: [PDFIndirectRef]) {
        switch obj.buttonAction {
        case .none:
            d.removeValue(forKey: "A")
        case .openURL:
            if let safeURI = sanitizeActionURL(obj.targetURL) {
                d["A"] = .ref(updater.addObject(.dictionary([
                    "Type": .name("Action"), "S": .name("URI"), "URI": .pdfString(safeURI)
                ])))
            } else {
                d.removeValue(forKey: "A")
            }
        case .goToPage:
            guard !pageRefs.isEmpty else { return }
            let idx = max(0, min(obj.targetPageIndex, pageRefs.count - 1))
            d["A"] = .ref(updater.addObject(.dictionary([
                "Type": .name("Action"), "S": .name("GoTo"),
                "D": .array([.ref(pageRefs[idx]), .name("XYZ"), .null, .null, .null])
            ])))
        case .playMedia, .pauseMedia, .stopMedia:
            guard let targetRef = resolveTargetRef(for: obj, idToRef: idToRef, updater: updater) else { return }
            let tDict = updater.resolvedObject(targetRef.number)?.asDictionary ?? [:]
            if obj.buttonAction == .playMedia, tDict["RichMediaContent"] != nil, tDict["Subtype"]?.asName == "RichMedia" {
                d["A"] = .ref(updater.addObject(.dictionary([
                    "Type": .name("Action"), "S": .name("RichMediaExecute"),
                    "RMC": tDict["RichMediaContent"]!, "AN": .ref(targetRef)
                ])))
                return
            }
            if let rVal = extractRenditionFromTarget(tDict, updater: updater) {
                let op: Int = obj.buttonAction == .stopMedia ? 1 : (obj.buttonAction == .pauseMedia ? 2 : 4)
                var actDict: [String: PDFValue] = [
                    "Type": .name("Action"), "S": .name("Rendition"), "OP": .integer(op), "AN": .ref(targetRef)
                ]
                if op == 4 { actDict["R"] = rVal }
                d["A"] = .ref(updater.addObject(.dictionary(actDict)))
            }
        case .openFile:
            guard let targetRef = resolveTargetRef(for: obj, idToRef: idToRef, updater: updater) else { return }
            let tDict = updater.resolvedObject(targetRef.number)?.asDictionary ?? [:]
            if let fs = tDict["FS"] {
                d["A"] = .ref(updater.addObject(.dictionary(["Type": .name("Action"), "S": .name("Launch"), "F": fs, "NewWindow": .bool(true)])))
            } else if let fsVal = extractFilespecFromTarget(tDict, updater: updater) {
                d["A"] = .ref(updater.addObject(.dictionary(["Type": .name("Action"), "S": .name("Launch"), "F": fsVal, "NewWindow": .bool(true)])))
            } else if let info = extractMediaInfo(dict: tDict, updater: updater),
                      let streamNum = info.streamObj,
                      let fsRef = findFilespecForStream(streamObjNum: streamNum, updater: updater) {
                d["A"] = .ref(updater.addObject(.dictionary(["Type": .name("Action"), "S": .name("Launch"), "F": .ref(fsRef), "NewWindow": .bool(true)])))
            }
        }
    }

    private static func resolveTargetRef(for obj: RichMediaObject, idToRef: [String: PDFIndirectRef], updater: PDFIncrementalUpdater) -> PDFIndirectRef? {
        if let tid = obj.targetMediaID, let r = idToRef[tid] { return r }
        if obj.buttonAction == .playMedia || obj.buttonAction == .pauseMedia || obj.buttonAction == .stopMedia || obj.buttonAction == .openFile {
            let upper = max(1, min(updater.nextObjectNumber, 200_000))
            for n in 1..<upper {
                guard let d = updater.object(n)?.asDictionary, d["Type"]?.asName == "Annot" else { continue }
                let sub = d["Subtype"]?.asName ?? ""
                if ["Screen", "RichMedia", "FileAttachment"].contains(sub) {
                    return PDFIndirectRef(n, 0)
                }
            }
        }
        return nil
    }

    private static func extractRenditionFromTarget(_ tDict: [String: PDFValue], updater: PDFIncrementalUpdater) -> PDFValue? {
        if let ad = resolveDict(tDict["A"], updater: updater), let r = ad["R"] { return r }
        return nil
    }

    private static func extractFilespecFromTarget(_ tDict: [String: PDFValue], updater: PDFIncrementalUpdater) -> PDFValue? {
        if let act = resolveDict(tDict["A"], updater: updater),
           let r = resolveDict(act["R"], updater: updater),
           let clip = resolveDict(r["C"], updater: updater),
           let dVal = clip["D"],
           let dDict = resolveDict(dVal, updater: updater),
           dDict["EF"] != nil || dDict["Type"]?.asName == "Filespec" {
            return dVal
        }
        if let content = resolveDict(tDict["RichMediaContent"], updater: updater),
           let cfgs = resolveArray(content["Configurations"], updater: updater) {
            for cfgVal in cfgs {
                guard let cfg = resolveDict(cfgVal, updater: updater),
                      let insts = resolveArray(cfg["Instances"], updater: updater) else { continue }
                for instVal in insts {
                    if let inst = resolveDict(instVal, updater: updater), let asset = inst["Asset"] {
                        return asset
                    }
                }
            }
        }
        return nil
    }

    private static func findFilespecForStream(streamObjNum: Int, updater: PDFIncrementalUpdater) -> PDFIndirectRef? {
        let upper = max(1, min(updater.nextObjectNumber, 200_000))
        for n in 1..<upper {
            guard let d = updater.object(n)?.asDictionary, d["Type"]?.asName == "Filespec",
                  let ef = resolveDict(d["EF"], updater: updater) else { continue }
            if let fRef = extractRef(ef["F"]), fRef.number == streamObjNum { return PDFIndirectRef(n, 0) }
            if let ufRef = extractRef(ef["UF"]), ufRef.number == streamObjNum { return PDFIndirectRef(n, 0) }
        }
        return nil
    }

    // MARK: - 提取内嵌媒体用于播放 / 导出

    private static var playbackTempDirectory: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("GerbeeRichMediaPlay", isDirectory: true)
    }

    /// 清理富媒体临时播放目录中过期的提取文件（olderThan <= 0 时清理全部）。
    public static func cleanupPlaybackTempFiles(olderThan maxAge: TimeInterval = 0) {
        let fm = FileManager.default
        let dir = playbackTempDirectory
        guard let urls = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey], options: [.skipsHiddenFiles]) else {
            return
        }
        let now = Date()
        for url in urls {
            if maxAge <= 0 {
                try? fm.removeItem(at: url)
            } else if let mtime = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate,
                      now.timeIntervalSince(mtime) > maxAge {
                try? fm.removeItem(at: url)
            }
        }
    }

    private static func prunePlaybackCacheIfNeeded() {
        cleanupPlaybackTempFiles(olderThan: 24 * 3600)
        let fm = FileManager.default
        let dir = playbackTempDirectory
        guard let urls = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey], options: [.skipsHiddenFiles]),
              urls.count > 64 else { return }
        let sorted = urls.sorted { a, b in
            let da = (try? a.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
            let db = (try? b.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
            return da < db
        }
        for old in sorted.prefix(urls.count - 48) {
            try? fm.removeItem(at: old)
        }
    }

    public static func materializePlayableFile(for obj: RichMediaObject, in inputURL: URL, password: String? = nil) throws -> URL {
        if let local = obj.sourceFileURL, FileManager.default.fileExists(atPath: local.path) {
            return local
        }
        let (up, cleanupURL) = try openUpdaterForReading(fileURL: inputURL, password: password)
        defer { if let u = cleanupURL { try? FileManager.default.removeItem(at: u) } }

        let tmpDir = playbackTempDirectory
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        prunePlaybackCacheIfNeeded()

        // 若加密 PDF 经解密副本重新编号，或调用方未带 stream 对象号，则按对象 ID 在文档中回查最新流号
        var resolvedStreamNum = obj.mediaStreamObjectNumber
        if cleanupURL != nil || resolvedStreamNum == nil || up.resolvedObject(resolvedStreamNum ?? -1)?.isStream != true {
            if let doc = try? PDFDocumentService.open(url: inputURL, password: password) {
                let pageRefs = up.pageReferences()
                outer: for pIdx in 0..<min(doc.pageCount, pageRefs.count) {
                    guard let page = doc.page(at: pIdx) else { continue }
                    for entry in collectRawAnnotDicts(updater: up, pageRef: pageRefs[pIdx]) {
                        let key = annotationKey(dict: entry.dict, objNum: entry.num)
                        guard key == obj.id else { continue }
                        let sub = entry.dict["Subtype"]?.asName ?? ""
                        if let parsed = parseRichObject(entry.dict, annotObjNum: entry.num > 0 ? entry.num : nil, pageIndex: pIdx,
                                                        dispRect: .zero, updater: up, pageRefs: pageRefs, ann: nil, fallbackSubtype: sub),
                           let sNum = parsed.mediaStreamObjectNumber {
                            resolvedStreamNum = sNum
                            break outer
                        }
                        _ = page
                    }
                }
            }
        }

        // 老式 Sound PCM 流 -> WAV
        if obj.kind == .sound, obj.soundSampleRate != nil, let sNum = resolvedStreamNum, let pcm = up.decodedStreamBytes(sNum) {
            let sd = up.resolvedObject(sNum)?.asDictionary ?? [:]
            let sr = sd["R"]?.asInt ?? obj.soundSampleRate ?? 44100
            let ch = sd["C"]?.asInt ?? obj.soundChannels ?? 1
            let bits = sd["B"]?.asInt ?? obj.soundBitsPerSample ?? 8
            let enc = sd["E"]?.asName ?? "Raw"
            let wav = wrapPCMInWAV(pcm, sampleRate: sr, channels: ch, bits: bits, encoding: enc)
            let tag = shortContentHash(wav)
            let outURL = tmpDir.appendingPathComponent("\(tag)_sound.wav")
            if !FileManager.default.fileExists(atPath: outURL.path) {
                try wav.write(to: outURL, options: .atomic)
            }
            return outURL
        }

        if let sNum = resolvedStreamNum, up.resolvedObject(sNum)?.isStream == true {
            let clean = sanitizeFileName(obj.fileName.isEmpty ? "media" : obj.fileName)
            let rawExt = (clean as NSString).pathExtension.lowercased()
            let ext = safePlaybackExtensions.contains(rawExt) ? rawExt : defaultExtension(forMime: obj.mimeType, kind: obj.kind)
            let baseRaw = (clean as NSString).deletingPathExtension
            let streamSize = up.streamByteLength(sNum) ?? obj.fileSize
            let fileAttrs = try? FileManager.default.attributesOfItem(atPath: inputURL.path)
            let docMtime = (fileAttrs?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
            let docSize = (fileAttrs?[.size] as? NSNumber)?.int64Value ?? 0
            let tagInput = "\(inputURL.lastPathComponent)|\(docSize)|\(Int64(docMtime))|\(sNum)|\(streamSize)|\(obj.id)"
            let tag = shortContentHash(Data(tagInput.utf8))
            let prefix = "\(tag)_"
            let suffix = ".\(ext)"
            let maxBaseBytes = max(8, 120 - prefix.utf8.count - suffix.utf8.count)
            let base = truncateUTF8(baseRaw.isEmpty ? "media" : baseRaw, maxBytes: maxBaseBytes)
            let outURL = tmpDir.appendingPathComponent("\(prefix)\(base)\(suffix)")
            if !FileManager.default.fileExists(atPath: outURL.path) {
                if try !up.copyDecodedStream(sNum, to: outURL) {
                    throw RichMediaError.missingPayload(obj.fileName.isEmpty ? obj.title : obj.fileName)
                }
            }
            return outURL
        }
        throw RichMediaError.missingPayload(obj.fileName.isEmpty ? obj.title : obj.fileName)
    }

    private static func shortContentHash(_ data: Data) -> String {
        let digest = SHA256.hash(data: data)
        return digest.prefix(6).map { String(format: "%02x", $0) }.joined()
    }

    private static func truncateUTF8(_ s: String, maxBytes: Int) -> String {
        guard s.utf8.count > maxBytes else { return s }
        var out = ""
        var count = 0
        for ch in s {
            let len = String(ch).utf8.count
            if count + len > maxBytes { break }
            out.append(ch)
            count += len
        }
        return out.isEmpty ? "media" : out
    }

    private static func wrapPCMInWAV(_ pcm: Data, sampleRate: Int, channels: Int, bits: Int, encoding: String = "Raw") -> Data {
        let safeChannels = max(1, min(channels, 8))
        let safeSampleRate = max(1000, min(sampleRate, 384_000))
        let formatTag: UInt16
        let safeBits: Int
        switch encoding {
        case "muLaw":
            formatTag = 7 // WAVE_FORMAT_MULAW
            safeBits = 8
        case "ALaw":
            formatTag = 6 // WAVE_FORMAT_ALAW
            safeBits = 8
        default:
            formatTag = 1 // WAVE_FORMAT_PCM
            safeBits = (bits == 8 || bits == 16 || bits == 24 || bits == 32) ? bits : 8
        }

        let maxPayload = Int(UInt32.max) - 44
        let payloadSlice = pcm.count > maxPayload ? pcm.prefix(maxPayload) : pcm
        let payloadBytes: Data
        if formatTag == 1 {
            switch safeBits {
            case 8:
                if encoding == "Signed" {
                    // WAV 8-bit PCM 固定为无符号，Signed 转 Unsigned
                    payloadBytes = Data(payloadSlice.map { $0 ^ 0x80 })
                } else {
                    payloadBytes = Data(payloadSlice)
                }
            case 16:
                var bytes = [UInt8](payloadSlice)
                var i = 0
                if encoding == "Raw" {
                    // PDF 16-bit Raw 为无符号大端 -> WAV 16-bit 有符号小端
                    while i + 1 < bytes.count {
                        let u = (UInt16(bytes[i]) << 8) | UInt16(bytes[i + 1])
                        let signed = Int16(bitPattern: u ^ 0x8000)
                        let le = signed.littleEndian
                        bytes[i] = UInt8(truncatingIfNeeded: le)
                        bytes[i + 1] = UInt8(truncatingIfNeeded: Int(le) >> 8)
                        i += 2
                    }
                } else {
                    // PDF 16-bit Signed 为有符号大端 -> WAV 16-bit 有符号小端
                    while i + 1 < bytes.count {
                        bytes.swapAt(i, i + 1)
                        i += 2
                    }
                }
                payloadBytes = Data(bytes)
            case 24:
                var bytes = [UInt8](payloadSlice)
                var i = 0
                while i + 2 < bytes.count {
                    bytes.swapAt(i, i + 2)
                    i += 3
                }
                payloadBytes = Data(bytes)
            case 32:
                var bytes = [UInt8](payloadSlice)
                var i = 0
                while i + 3 < bytes.count {
                    bytes.swapAt(i, i + 3)
                    bytes.swapAt(i + 1, i + 2)
                    i += 4
                }
                payloadBytes = Data(bytes)
            default:
                payloadBytes = Data(payloadSlice)
            }
        } else {
            payloadBytes = Data(payloadSlice)
        }

        let blockAlign = UInt16(clamping: max(1, safeChannels * safeBits / 8))
        let byteRate = UInt32(clamping: UInt64(safeSampleRate) * UInt64(blockAlign))
        let dataSize = UInt32(clamping: payloadBytes.count)
        let riffSize = UInt32(clamping: 36 + UInt64(dataSize))

        var out = Data(capacity: 44 + payloadBytes.count)
        func appendStr(_ s: String) { out.append(contentsOf: Array(s.utf8)) }
        func appendU32(_ v: UInt32) { var x = v.littleEndian; out.append(Data(bytes: &x, count: 4)) }
        func appendU16(_ v: UInt16) { var x = v.littleEndian; out.append(Data(bytes: &x, count: 2)) }
        appendStr("RIFF"); appendU32(riffSize); appendStr("WAVE")
        appendStr("fmt "); appendU32(16); appendU16(formatTag); appendU16(UInt16(clamping: safeChannels))
        appendU32(UInt32(clamping: safeSampleRate)); appendU32(byteRate); appendU16(blockAlign); appendU16(UInt16(clamping: safeBits))
        appendStr("data"); appendU32(dataSize)
        out.append(payloadBytes)
        return out
    }

    private static func sanitizeFileName(_ s: String) -> String {
        let bad = CharacterSet(charactersIn: "/\\:?%*|\"<>\0").union(.controlCharacters)
        let cleaned = s.components(separatedBy: bad).joined(separator: "_")
        return cleaned.trimmingCharacters(in: CharacterSet(charactersIn: ". "))
    }

    private static func defaultExtension(forMime mime: String, kind: RichMediaKind) -> String {
        switch mime.lowercased() {
        case "video/mp4": return "mp4"
        case "video/quicktime": return "mov"
        case "video/webm": return "webm"
        case "audio/mpeg": return "mp3"
        case "audio/wav", "audio/x-wav": return "wav"
        case "audio/mp4", "audio/aac": return "m4a"
        case "audio/ogg": return "ogg"
        case "audio/flac": return "flac"
        case "model/u3d": return "u3d"
        case "model/prc": return "prc"
        default: return kind == .threeD ? "u3d" : (kind == .sound ? "mp3" : "mp4")
        }
    }

    /// 获取视频时长（秒）与考虑旋转后的自然分辨率。
    public static func videoMetadata(url: URL) -> (duration: Double, naturalSize: CGSize) {
        let asset = AVAsset(url: url)
        let dur = asset.duration.seconds
        let safeDuration = (dur.isFinite && dur > 0) ? dur : 0
        var naturalSize = CGSize(width: 320, height: 200)
        if let track = asset.tracks(withMediaType: .video).first {
            let t = track.naturalSize.applying(track.preferredTransform)
            let w = abs(t.width), h = abs(t.height)
            if w > 0 && h > 0 { naturalSize = CGSize(width: w, height: h) }
        }
        return (safeDuration, naturalSize)
    }

    /// 精确抓取指定时间点的视频静帧并编码为 RGB JPEG。
    public static func extractVideoFrameJPEG(url: URL, seconds: Double, maxDimension: CGFloat = 960) -> Data? {
        let asset = AVAsset(url: url)
        let dur = asset.duration.seconds
        let clampedSec: Double
        if dur.isFinite && dur > 0 {
            clampedSec = min(max(0, seconds), max(0, dur - 0.05))
        } else {
            clampedSec = max(0, seconds)
        }
        let gen = AVAssetImageGenerator(asset: asset)
        gen.appliesPreferredTrackTransform = true
        gen.maximumSize = CGSize(width: maxDimension, height: maxDimension)
        gen.requestedTimeToleranceBefore = .zero
        gen.requestedTimeToleranceAfter = .zero
        let time = CMTime(seconds: clampedSec, preferredTimescale: 600)
        var cg = try? gen.copyCGImage(at: time, actualTime: nil)
        if cg == nil {
            gen.requestedTimeToleranceBefore = CMTime(seconds: 0.5, preferredTimescale: 600)
            gen.requestedTimeToleranceAfter = CMTime(seconds: 0.5, preferredTimescale: 600)
            cg = try? gen.copyCGImage(at: time, actualTime: nil)
        }
        guard let image = cg else { return nil }
        let rep = NSBitmapImageRep(cgImage: image)
        return rep.representation(using: .jpeg, properties: [.compressionFactor: 0.86])
    }

    /// 将用户选择的封面图片统一转换为标准 RGB JPEG（兼容 PNG/HEIC/WebP/BMP/TIFF 等）。
    public static func encodePosterImageToJPEG(url: URL, maxDimension: CGFloat = 1280) -> Data? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let cg = CGImageSourceCreateImageAtIndex(src, 0, nil) else { return nil }
        let iw = CGFloat(cg.width), ih = CGFloat(cg.height)
        guard iw > 0, ih > 0 else { return nil }
        let scale = min(1.0, maxDimension / max(iw, ih))
        let outW = max(1, Int((iw * scale).rounded()))
        let outH = max(1, Int((ih * scale).rounded()))
        guard let ctx = CGContext(data: nil, width: outW, height: outH, bitsPerComponent: 8, bytesPerRow: outW * 4,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        ctx.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: outW, height: outH))
        ctx.interpolationQuality = .high
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: outW, height: outH))
        guard let rgb = ctx.makeImage() else { return nil }
        let rep = NSBitmapImageRep(cgImage: rgb)
        return rep.representation(using: .jpeg, properties: [.compressionFactor: 0.86])
    }

    /// 计算缩略图帧的有效信息评分（避开纯黑/纯白淡入帧）。
    private static func frameInformativeness(_ cg: CGImage) -> (meanLuma: Double, variance: Double) {
        let sw = 32, sh = 32
        var px = [UInt8](repeating: 0, count: sw * sh * 4)
        guard let ctx = CGContext(data: &px, width: sw, height: sh, bitsPerComponent: 8, bytesPerRow: sw * 4,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else {
            return (128, 100)
        }
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: sw, height: sh))
        var sum = 0.0
        var sumSq = 0.0
        let count = Double(sw * sh)
        for i in stride(from: 0, to: px.count, by: 4) {
            let luma = 0.299 * Double(px[i]) + 0.587 * Double(px[i + 1]) + 0.114 * Double(px[i + 2])
            sum += luma
            sumSq += luma * luma
        }
        let mean = sum / count
        let variance = max(0, sumSq / count - mean * mean)
        return (mean, variance)
    }

    /// 视频智能封面帧（优先避开纯黑/纯白淡入帧）与推荐尺寸。
    public static func videoPosterAndSuggestedSize(url: URL) -> (jpeg: Data?, suggestedWidth: CGFloat, suggestedHeight: CGFloat) {
        let asset = AVAsset(url: url)
        let duration = asset.duration.seconds
        let gen = AVAssetImageGenerator(asset: asset)
        gen.appliesPreferredTrackTransform = true
        gen.maximumSize = CGSize(width: 960, height: 960)
        gen.requestedTimeToleranceBefore = CMTime(seconds: 0.1, preferredTimescale: 600)
        gen.requestedTimeToleranceAfter = CMTime(seconds: 0.1, preferredTimescale: 600)

        var candidates: [Double] = [0.05, 0.5, 1.0, 2.0]
        if duration.isFinite && duration > 0 {
            candidates = [
                min(0.1, duration * 0.02),
                min(0.5, duration * 0.08),
                min(1.5, duration * 0.15),
                duration * 0.25,
                duration * 0.5
            ]
        }
        var seen = Set<Int>()
        let uniqueCandidates = candidates.compactMap { sec -> Double? in
            let safe = duration.isFinite && duration > 0 ? min(max(0, sec), max(0, duration - 0.05)) : max(0, sec)
            let bucket = Int((safe * 20).rounded())
            guard seen.insert(bucket).inserted else { return nil }
            return safe
        }

        var chosenCG: CGImage?
        var fallbackCG: CGImage?
        for sec in uniqueCandidates {
            let t = CMTime(seconds: sec, preferredTimescale: 600)
            guard let cg = try? gen.copyCGImage(at: t, actualTime: nil) else { continue }
            if fallbackCG == nil { fallbackCG = cg }
            let stats = frameInformativeness(cg)
            // 非纯黑（luma > 18）且非纯白（luma < 245）且具备一定画面细节（方差 > 25）
            if stats.meanLuma > 18 && stats.meanLuma < 245 && stats.variance > 25 {
                chosenCG = cg
                break
            }
        }
        let bestCG = chosenCG ?? fallbackCG
        var jpegData: Data?
        var sz = CGSize(width: 320, height: 200)
        if let cg = bestCG {
            sz = CGSize(width: cg.width, height: cg.height)
            let rep = NSBitmapImageRep(cgImage: cg)
            jpegData = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.86])
        } else if let track = asset.tracks(withMediaType: .video).first {
            let natural = track.naturalSize.applying(track.preferredTransform)
            let w = abs(natural.width), h = abs(natural.height)
            if w > 0 && h > 0 { sz = CGSize(width: w, height: h) }
        }
        let maxW: CGFloat = 320, maxH: CGFloat = 240
        let scale = min(maxW / max(1, sz.width), maxH / max(1, sz.height), 1.5)
        return (jpegData, max(120, sz.width * scale), max(90, sz.height * scale))
    }
}

extension PDFValue {
    static let placeholder = PDFValue.null
}
