// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
import Foundation
import PDFKit
import CoreGraphics
import AVFoundation
import CoreMedia
import AppKit

/// PDF 富媒体核心服务：
/// - 纯增量更新（Incremental Update）写回，原页内容、书签（Outlines）、批注、元数据 100% 保留；
/// - 视频：`/Screen` 批注（`/A` Rendition 动作 `/OP 0` PLAY_OR_RESUME + `/R /MR` MediaRendition + `/C /MCD` MediaClipData + `/D` FileSpec `/EF` EmbeddedFile），
///   并附带标准 `/RichMediaContent`（`/Video`）提升在 Acrobat 与 PDF.js 中的兼容覆盖；
/// - 声音：同样使用 `/Screen` + Rendition（`audio/*`）与 `/RichMediaContent`（`/Sound`），PDF.js / 现代阅读器原生 `<audio>` 播放；
///   读取时同时兼容老式 `/Sound`（PCM 原始样本流，自动封装 WAV）与第三方 `/RichMedia` 音频；
/// - 3D：`/Subtype /3D` 批注 + `/3DD`（`/Type /3D`、`/Subtype /U3D` 或 `/PRC`）流 + `/3DA` 激活字典；
/// - 按钮：`/Widget` + `/FT /Btn` + `/Ff 65536` pushbutton，矢量字形外观流（中文不依赖外部字体），支持播放/暂停/停止富媒体、打开链接、跳页、打开附件动作；
/// - 所有对象都带 `/AP /N` Form XObject 外观流，PDFKit、PDFium、Poppler、打印和导出图片都能一致显示。
public enum PDFRichMediaService {

    public static let maxEmbeddedFileBytes: Int64 = 512 * 1024 * 1024 // 512 MB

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

    // MARK: - 坐标转换

    /// PDF 未旋转用户空间坐标 -> 页面显示坐标（左下角原点，已应用 /Rotate 与 MediaBox 归一化）
    public static func displayRect(fromPDFRect rect: CGRect, page: PDFPage) -> CGRect {
        let t = page.transform(for: .mediaBox)
        let pts = [
            CGPoint(x: rect.minX, y: rect.minY), CGPoint(x: rect.maxX, y: rect.minY),
            CGPoint(x: rect.minX, y: rect.maxY), CGPoint(x: rect.maxX, y: rect.maxY)
        ].map { $0.applying(t) }
        let xs = pts.map(\.x), ys = pts.map(\.y)
        return CGRect(x: xs.min() ?? 0, y: ys.min() ?? 0, width: (xs.max() ?? 0) - (xs.min() ?? 0), height: (ys.max() ?? 0) - (ys.min() ?? 0)).standardized
    }

    /// 页面显示坐标（左下角原点）-> PDF 未旋转用户空间坐标
    public static func pdfRect(fromDisplayRect rect: CGRect, page: PDFPage) -> CGRect {
        let inv = page.transform(for: .mediaBox).inverted()
        let pts = [
            CGPoint(x: rect.minX, y: rect.minY), CGPoint(x: rect.maxX, y: rect.minY),
            CGPoint(x: rect.minX, y: rect.maxY), CGPoint(x: rect.maxX, y: rect.maxY)
        ].map { $0.applying(inv) }
        let xs = pts.map(\.x), ys = pts.map(\.y)
        return CGRect(x: xs.min() ?? 0, y: ys.min() ?? 0, width: (xs.max() ?? 0) - (xs.min() ?? 0), height: (ys.max() ?? 0) - (ys.min() ?? 0)).standardized
    }

    // MARK: - 读取文档富媒体对象

    public static func listObjects(in fileURL: URL, password: String? = nil) throws -> [RichMediaObject] {
        let doc = try PDFDocumentService.open(url: fileURL, password: password)
        return try listObjects(doc: doc, fileURL: fileURL, password: password)
    }

    public static func listObjects(doc: PDFDocument, fileURL: URL, password: String? = nil) throws -> [RichMediaObject] {
        var out: [RichMediaObject] = []
        let pageCount = doc.pageCount
        let rawUpdater = try? PDFIncrementalUpdater(data: Data(contentsOf: fileURL))
        let pageRefs = rawUpdater?.pageReferences() ?? []
        let refMap = buildRefMap(updater: rawUpdater)

        for pIdx in 0..<pageCount {
            guard let page = doc.page(at: pIdx) else { continue }
            let pageRefDicts: [(num: Int, dict: [String: PDFValue])] = {
                guard let up = rawUpdater, pIdx < pageRefs.count else { return [] }
                return collectRawAnnotDicts(updater: up, pageRef: pageRefs[pIdx], refMap: refMap)
            }()

            var rawByNM: [String: (num: Int, dict: [String: PDFValue])] = [:]
            for c in pageRefDicts {
                if let nm = c.dict["NM"]?.asString, !nm.isEmpty, rawByNM[nm] == nil {
                    rawByNM[nm] = c
                }
            }
            var matchedObjNums = Set<Int>()
            // PDFKit 直接加载了原始字典的批注（含 Screen/RichMedia/3D/Widget/Sound/FileAttachment，实测带 /AP 时全部保留）
            for ann in page.annotations {
                let subtype = ann.type ?? ""
                guard ["Screen", "RichMedia", "3D", "Sound", "Movie", "Widget", "FileAttachment"].contains(subtype) else { continue }
                let dispRect = displayRect(fromPDFRect: ann.bounds, page: page)
                var matched: (num: Int, dict: [String: PDFValue])? = nil
                if let u = ann.userName, let found = rawByNM[u], !matchedObjNums.contains(found.num) {
                    matched = found
                    matchedObjNums.insert(found.num)
                } else {
                    // 兼容无 /NM 的外部 PDF 批注：按 Subtype + Rect 近似匹配
                    for c in pageRefDicts where !matchedObjNums.contains(c.num) {
                        if c.dict["Subtype"]?.asName == subtype, rectMatches(ann.bounds, c.dict["Rect"]?.asArray) {
                            matched = c
                            matchedObjNums.insert(c.num)
                            break
                        }
                    }
                }

                if let (num, rawDict) = matched {
                    if let parsed = parseRichObject(rawDict, annotObjNum: num > 0 ? num : nil, pageIndex: pIdx, dispRect: dispRect,
                                                    refMap: refMap, updater: rawUpdater, ann: ann, fallbackSubtype: subtype) {
                        out.append(parsed)
                    }
                } else {
                    // 无原始字典匹配时，至少处理 PDFKit 内存中的 Widget 按钮或 3D 等
                    if subtype == "Widget", ann.widgetFieldType == .button, isLikelyGerbeePushButton(ann: ann) {
                        out.append(RichMediaObject(
                            id: ann.userName ?? UUID().uuidString, kind: .button, pageIndex: pIdx, rect: dispRect,
                            title: ann.caption ?? ann.fieldName ?? "按钮",
                            annotationObjectNumber: nil, buttonAction: .none,
                            fillColorHex: colorToHex(ann.backgroundColor) ?? "#2563EB"
                        ))
                    }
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

    private static func rectMatches(_ r: CGRect, _ arr: [PDFValue]?) -> Bool {
        guard let a = arr, a.count == 4 else { return false }
        let ns = a.map { CGFloat(doubleValue($0) ?? 0) }
        let cx = min(ns[0], ns[2]), cy = min(ns[1], ns[3])
        let w = abs(ns[2] - ns[0]), h = abs(ns[3] - ns[1])
        return abs(r.minX - cx) < 1.5 && abs(r.minY - cy) < 1.5 && abs(r.width - w) < 2.0 && abs(r.height - h) < 2.0
    }

    private static func colorToHex(_ color: NSColor?) -> String? {
        guard let c = color?.usingColorSpace(.deviceRGB) else { return nil }
        let r = Int(round(c.redComponent * 255)), g = Int(round(c.greenComponent * 255)), b = Int(round(c.blueComponent * 255))
        return String(format: "#%02X%02X%02X", r, g, b)
    }

    private static func collectRawAnnotDicts(updater: PDFIncrementalUpdater, pageRef: PDFIndirectRef, refMap: [PDFIndirectRef: PDFValue]) -> [(num: Int, dict: [String: PDFValue])] {
        guard let pageDict = updater.object(pageRef.number)?.asDictionary else { return [] }
        let annots: [PDFValue]
        if let arr = pageDict["Annots"]?.asArray { annots = arr }
        else if case .ref(let r) = pageDict["Annots"], let arr = updater.object(r.number)?.asArray { annots = arr }
        else { annots = [] }
        var result: [(Int, [String: PDFValue])] = []
        for item in annots {
            if case .ref(let r) = item, let d = (updater.object(r.number)?.asDictionary) {
                result.append((r.number, d))
            } else if let d = item.resolvedDict(in: refMap) {
                result.append((-1, d))
            }
        }
        return result
    }

    private static func buildRefMap(updater: PDFIncrementalUpdater?) -> [PDFIndirectRef: PDFValue] {
        guard let up = updater else { return [:] }
        var m: [PDFIndirectRef: PDFValue] = [:]
        let maxN = min(max(up.size + 64, 64), 200000)
        for n in 1...maxN {
            if let obj = up.object(n) { m[PDFIndirectRef(n)] = obj }
        }
        return m
    }

    private static func streamLength(_ streamNum: Int?, updater: PDFIncrementalUpdater?) -> Int64 {
        guard let n = streamNum, let dict = updater?.object(n)?.asDictionary else { return 0 }
        if let p = dict["Params"]?.asDictionary, let sz = p["Size"]?.asInt { return Int64(sz) }
        if let len = dict["Length"]?.asInt { return Int64(len) }
        if case .integer(let l) = dict["Length"] { return Int64(l) }
        return 0
    }

    private static func normalizedMimeName(_ raw: String?) -> String? {
        guard let raw, !raw.isEmpty else { return nil }
        return raw.replacingOccurrences(of: "#2F", with: "/").replacingOccurrences(of: "#2f", with: "/")
    }

    private static func embeddedStreamDetails(dict: [String: PDFValue], map: [PDFIndirectRef: PDFValue], updater: PDFIncrementalUpdater?, ct: String? = nil) -> (streamObj: Int?, name: String, mime: String, size: Int64)? {
        let name = dict["UF"]?.asString ?? dict["F"]?.asString ?? "media.bin"
        if let ef = dict["EF"]?.resolvedDict(in: map) {
            let efVal = ef["F"] ?? ef["UF"]
            if case .ref(let r) = efVal {
                let sd = updater?.object(r.number)?.asDictionary
                let subMime = normalizedMimeName(sd?["Subtype"]?.asName)
                let mime = ct ?? subMime ?? mimeType(for: URL(fileURLWithPath: name), kind: .video)
                return (r.number, name, mime, streamLength(r.number, updater: updater))
            }
            if let sd = efVal?.resolvedDict(in: map), sd["Type"]?.asName == "EmbeddedFile" {
                let subMime = normalizedMimeName(sd["Subtype"]?.asName)
                let mime = ct ?? subMime ?? "application/octet-stream"
                let size = Int64(sd["Length"]?.asInt ?? 0)
                return (nil, name, mime, size)
            }
        }
        // 直接嵌入流
        if dict["Type"]?.asName == "EmbeddedFile" {
            let mime = ct ?? normalizedMimeName(dict["Subtype"]?.asName) ?? "application/octet-stream"
            return (nil, name, mime, streamLength(nil, updater: updater))
        }
        return nil
    }

    private static func extractMediaInfo(dict: [String: PDFValue], refMap: [PDFIndirectRef: PDFValue], updater: PDFIncrementalUpdater?) -> (streamObj: Int?, name: String, mime: String, size: Int64)? {
        // 1) Rendition 链：/A -> /R -> /C -> /D
        var actions: [PDFValue] = []
        if let a = dict["A"] { actions.append(a) }
        if let aa = dict["AA"]?.resolvedDict(in: refMap) { actions.append(contentsOf: aa.values) }
        for aVal in actions {
            guard let act = aVal.resolvedDict(in: refMap), act["S"]?.asName == "Rendition", let rVal = act["R"] else { continue }
            if let found = findRenditionAsset(rVal, refMap: refMap, updater: updater, depth: 0) { return found }
        }
        // 2) RichMediaContent 链
        if let content = dict["RichMediaContent"]?.resolvedDict(in: refMap),
           let cfgs = content["Configurations"]?.resolvedArray(in: refMap) {
            for cfgVal in cfgs {
                guard let cfg = cfgVal.resolvedDict(in: refMap), let insts = cfg["Instances"]?.resolvedArray(in: refMap) else { continue }
                let cfgSub = cfg["Subtype"]?.asName
                for instVal in insts {
                    guard let inst = instVal.resolvedDict(in: refMap), let assetVal = inst["Asset"]?.resolvedDict(in: refMap) else { continue }
                    if let ef = assetVal["EF"]?.resolvedDict(in: refMap), case .ref(let r) = ef["F"] ?? ef["UF"] {
                        let sd = updater?.object(r.number)?.asDictionary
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

    private static func findRenditionAsset(_ rVal: PDFValue, refMap: [PDFIndirectRef: PDFValue], updater: PDFIncrementalUpdater?, depth: Int) -> (streamObj: Int?, name: String, mime: String, size: Int64)? {
        guard depth < 6, let r = rVal.resolvedDict(in: refMap) else { return nil }
        if r["S"]?.asName == "SR", let arr = r["R"]?.resolvedArray(in: refMap) {
            for sub in arr {
                if let f = findRenditionAsset(sub, refMap: refMap, updater: updater, depth: depth + 1) { return f }
            }
            return nil
        }
        guard let clip = r["C"]?.resolvedDict(in: refMap), clip["S"]?.asName == "MCD", let dVal = clip["D"] else { return nil }
        let ct = clip["CT"]?.asString
        if let dDict = dVal.resolvedDict(in: refMap) {
            if dDict["Type"]?.asName == "EmbeddedFile" {
                let nm = clip["N"]?.asString ?? "media.bin"
                let subMime = normalizedMimeName(dDict["Subtype"]?.asName)
                let size = Int64(dDict["Length"]?.asInt ?? 0)
                return (extractRef(dVal)?.number, nm, ct ?? subMime ?? "video/mp4", size)
            }
            if var info = embeddedStreamDetails(dict: dDict, map: refMap, updater: updater, ct: ct) {
                if info.name == "media.bin", let clipName = clip["N"]?.asString { info.name = clipName }
                return info
            }
        }
        return nil
    }

    private static func extractRef(_ v: PDFValue) -> PDFIndirectRef? {
        if case .ref(let r) = v { return r }
        return nil
    }

    private static func resolveAnnotDict(_ val: PDFValue?, refMap: [PDFIndirectRef: PDFValue], updater: PDFIncrementalUpdater?) -> [String: PDFValue]? {
        guard let val else { return nil }
        if let d = val.asDictionary { return d }
        if case .ref(let r) = val { return updater?.object(r.number)?.asDictionary ?? val.resolvedDict(in: refMap) }
        return nil
    }

    private static func parseRichObject(_ dict: [String: PDFValue], annotObjNum: Int?, pageIndex: Int, dispRect: CGRect,
                                        refMap: [PDFIndirectRef: PDFValue], updater: PDFIncrementalUpdater?,
                                        ann: PDFAnnotation?, fallbackSubtype: String) -> RichMediaObject? {
        let nm = dict["NM"]?.asString ?? ann?.userName ?? UUID().uuidString
        let rawT = dict["T"]?.asString ?? ann?.contents ?? ann?.fieldName ?? ""
        let mkDict = dict["MK"]?.resolvedDict(in: refMap)
        let mkCaption = mkDict?["CA"]?.asString ?? ann?.caption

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
                let actionInfo = parseButtonAction(dict: dict, refMap: refMap, updater: updater)
                let caption = mkCaption ?? (rawT.isEmpty ? "按钮" : rawT)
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
                let streamNum = extractRef(dict["3DD"] ?? .null)?.number
                let sd = streamNum.flatMap { updater?.object($0)?.asDictionary }
                let sub = sd?["Subtype"]?.asName == "PRC" ? "prc" : "u3d"
                let auto = resolveAnnotDict(dict["3DA"], refMap: refMap, updater: updater)?["A"]?.asName == "PO"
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
            if let info = extractMediaInfo(dict: dict, refMap: refMap, updater: updater) {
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
            let streamNum = extractRef(dict["3DD"] ?? .null)?.number
            let sd = streamNum.flatMap { updater?.object($0)?.asDictionary }
            let sub = sd?["Subtype"]?.asName == "PRC" ? "prc" : "u3d"
            let auto = resolveAnnotDict(dict["3DA"], refMap: refMap, updater: updater)?["A"]?.asName == "PO"
            return RichMediaObject(id: nm, kind: .threeD, pageIndex: pageIndex, rect: dispRect, title: rawT.isEmpty ? "3D 模型" : rawT,
                                   fileName: "model.\(sub)", mimeType: sub == "prc" ? "model/prc" : "model/u3d",
                                   fileSize: streamLength(streamNum, updater: updater), annotationObjectNumber: annotObjNum,
                                   mediaStreamObjectNumber: streamNum, autoActivate: auto, modelFormat: sub)
        case "Screen", "Movie":
            if let info = extractMediaInfo(dict: dict, refMap: refMap, updater: updater) {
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
            if let info = extractMediaInfo(dict: dict, refMap: refMap, updater: updater) {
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
            let streamNum = extractRef(dict["Sound"] ?? .null)?.number
            let sd = streamNum.flatMap { updater?.object($0)?.asDictionary } ?? [:]
            let sr = sd["R"]?.asInt ?? 44100, ch = sd["C"]?.asInt ?? 1, bits = sd["B"]?.asInt ?? 16
            return RichMediaObject(id: nm, kind: .sound, pageIndex: pageIndex, rect: dispRect,
                                   title: rawT.isEmpty ? "声音" : rawT, fileName: "sound.wav",
                                   mimeType: "audio/wav", fileSize: streamLength(streamNum, updater: updater),
                                   annotationObjectNumber: annotObjNum, mediaStreamObjectNumber: streamNum,
                                   soundSampleRate: sr, soundChannels: ch, soundBitsPerSample: bits)
        case "Widget":
            let ff = dict["Ff"]?.asInt ?? 0
            guard ff & 65536 != 0 else { return nil } // 只管理 pushbutton，不干扰复选/单选框
            let actionInfo = parseButtonAction(dict: dict, refMap: refMap, updater: updater)
            // 有 GerbeeButton 标记或有非空动作的 pushbutton 视为富媒体按钮
            guard dict["GerbeeButton"]?.asBool == true || actionInfo.action != .none || (dict["T"] != nil && dict["V"] == nil) else {
                return nil
            }
            let caption = mkCaption ?? (rawT.isEmpty ? "按钮" : rawT)
            let bgHex = dict["GerbeeFillColor"]?.asString ?? actionInfo.bgHex ?? "#2563EB"
            return RichMediaObject(id: nm, kind: .button, pageIndex: pageIndex, rect: dispRect,
                                   title: caption.isEmpty ? "按钮" : caption, annotationObjectNumber: annotObjNum,
                                   buttonAction: actionInfo.action, targetMediaID: dict["GerbeeTargetMedia"]?.asString ?? actionInfo.targetNM,
                                   targetURL: actionInfo.url ?? "", targetPageIndex: actionInfo.pageIndex ?? 0, fillColorHex: bgHex)
        case "FileAttachment":
            if let fs = resolveAnnotDict(dict["FS"], refMap: refMap, updater: updater),
               let info = embeddedStreamDetails(dict: fs, map: refMap, updater: updater) {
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

    private static func parseButtonAction(dict: [String: PDFValue], refMap: [PDFIndirectRef: PDFValue], updater: PDFIncrementalUpdater?) -> ButtonActionInfo {
        if let bg = dict["MK"]?.resolvedDict(in: refMap)?["BG"]?.asArray {
            let nums = bg.compactMap { doubleValue($0) }
            if nums.count == 3 {
                let hex = String(format: "#%02X%02X%02X", Int(round(nums[0] * 255)), Int(round(nums[1] * 255)), Int(round(nums[2] * 255)))
                _ = hex
            }
        }
        let bgHex: String? = {
            guard let arr = dict["MK"]?.resolvedDict(in: refMap)?["BG"]?.asArray else { return nil }
            let nums = arr.compactMap { doubleValue($0) }
            guard nums.count == 3 else { return nil }
            return String(format: "#%02X%02X%02X", Int(round(max(0, min(1, nums[0])) * 255)), Int(round(max(0, min(1, nums[1])) * 255)), Int(round(max(0, min(1, nums[2])) * 255)))
        }()
        if let tag = dict["GerbeeButtonAction"]?.asString, let act = RichMediaButtonAction(rawValue: tag) {
            return ButtonActionInfo(action: act, targetNM: dict["GerbeeTargetMedia"]?.asString, url: dict["GerbeeTargetURL"]?.asString, pageIndex: dict["GerbeeTargetPage"]?.asInt, bgHex: dict["GerbeeFillColor"]?.asString ?? bgHex)
        }
        guard let a = resolveAnnotDict(dict["A"], refMap: refMap, updater: updater) else {
            return ButtonActionInfo(action: .none, targetNM: nil, url: nil, pageIndex: nil, bgHex: bgHex)
        }
        switch a["S"]?.asName ?? "" {
        case "URI":
            return ButtonActionInfo(action: .openURL, targetNM: nil, url: a["URI"]?.asString, pageIndex: nil, bgHex: bgHex)
        case "GoTo":
            return ButtonActionInfo(action: .goToPage, targetNM: nil, url: nil, pageIndex: 0, bgHex: bgHex)
        case "Rendition":
            let op = a["OP"]?.asInt ?? 0
            let act: RichMediaButtonAction = op == 1 ? .stopMedia : (op == 2 ? .pauseMedia : .playMedia)
            let targetNM = resolveAnnotDict(a["AN"], refMap: refMap, updater: updater)?["NM"]?.asString
            return ButtonActionInfo(action: act, targetNM: targetNM, url: nil, pageIndex: nil, bgHex: bgHex)
        case "RichMediaExecute":
            return ButtonActionInfo(action: .playMedia, targetNM: resolveAnnotDict(a["AN"], refMap: refMap, updater: updater)?["NM"]?.asString, url: nil, pageIndex: nil, bgHex: bgHex)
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
            guard let pw = password, !pw.isEmpty, cg.unlockWithPassword(pw) else {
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
            updater = try PDFIncrementalUpdater(data: Data(contentsOf: workingInputURL))
        } catch {
            let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("gerbee-rm-norm-\(UUID().uuidString).pdf")
            let doc = try PDFDocumentService.open(url: workingInputURL, password: password)
            guard doc.write(to: tmp) else { throw error }
            tempFiles.append(tmp)
            workingInputURL = tmp
            updater = try PDFIncrementalUpdater(data: Data(contentsOf: workingInputURL))
        }

        let pageRefs = updater.pageReferences()
        let pageCount = min(pageRefs.count, kitPageCount(inputURL: inputURL, fallback: pageRefs.count, password: password))
        guard pageCount > 0 else { throw PDFEngineError.emptyDocument }
        let kitDoc = try PDFDocumentService.open(url: inputURL, password: password)
        let refMap = buildRefMap(updater: updater)

        // 收集目标列表中仍然引用的已有内嵌流对象号，防止误删共享流
        var referencedExistingStreams = Set<Int>()
        for (_, list) in draft.objectsByPage {
            for o in list { if let s = o.mediaStreamObjectNumber { referencedExistingStreams.insert(s) } }
        }

        // 全局 ID -> 批注间接引用映射（先收集现有对象；新创建的对象边创建边登记）
        var idToRef: [String: PDFIndirectRef] = [:]
        // 保存新增批注的 Rendition 动作引用，以便写入后回填 AN（指向目标 Screen 批注）
        var pendingSelfActions: [(annotNum: Int, actionNum: Int)] = []
        // 按钮稍后回填（因为目标可能是本次新建的对象）
        var pendingButtons: [(annotNum: Int, obj: RichMediaObject)] = []

        let targetPages = draft.modifiedPageIndices.sorted().filter { $0 >= 0 && $0 < pageCount }
        for pIdx in targetPages {
            let targetObjs = draft.objectsByPage[pIdx] ?? []
            let targetIDs = Set(targetObjs.map(\.id))
            let pageRef = pageRefs[pIdx]
            let kitPage = kitDoc.page(at: pIdx)

            // 原页批注（raw）
            let rawAnnots = collectRawAnnotDicts(updater: updater, pageRef: pageRef, refMap: refMap)
            var removeRefs = Set<PDFIndirectRef>()
            var removedWidgetObjNums: [PDFIndirectRef] = []
            var keptExistingIDs = Set<String>()

            for entry in rawAnnots where entry.num > 0 {
                let dict = entry.dict
                guard isRichManagedAnnotation(dict) else { continue }
                let nm = dict["NM"]?.asString ?? ""
                if !targetIDs.contains(nm) {
                    removeRefs.insert(PDFIndirectRef(entry.num, 0))
                    if dict["Subtype"]?.asName == "Widget" {
                        removedWidgetObjNums.append(PDFIndirectRef(entry.num, 0))
                    }
                    updater.setObject(entry.num, .null)
                    // 内嵌流若未被目标对象引用则一并清理

                } else {
                    keptExistingIDs.insert(nm)
                    if let newObj = targetObjs.first(where: { $0.id == nm }), let kp = kitPage {
                        // 重建批注字典并更新（保持对象号不变，/Annots 不需要重排）
                        let (annDict, actionNum) = try buildAnnotationDict(
                            for: newObj, updater: updater, pageRef: pageRef, kitPage: kp,
                            existingDict: dict, annotRef: PDFIndirectRef(entry.num, 0)
                        )
                        updater.setObject(entry.num, .dictionary(annDict))
                        if let aNum = actionNum { pendingSelfActions.append((entry.num, aNum)) }
                        idToRef[nm] = PDFIndirectRef(entry.num, 0)
                        if newObj.kind == .button {
                            pendingButtons.append((entry.num, newObj))
                        }
                    }
                }
            }

            // 新增对象（目标中存在但原文档该页没有对应 NM 的）
            var appendRefs: [PDFValue] = []
            for obj in targetObjs where !keptExistingIDs.contains(obj.id) {
                guard let kp = kitPage else { continue }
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

        // 从原始 PDF 未修改页收集其它按钮可能引用的目标 NM
        for (pIdx, pref) in pageRefs.enumerated() where pIdx >= pageCount || !targetPages.contains(pIdx) {
            for entry in collectRawAnnotDicts(updater: updater, pageRef: pref, refMap: refMap) where entry.num > 0 {
                if let nm = entry.dict["NM"]?.asString, idToRef[nm] == nil {
                    idToRef[nm] = PDFIndirectRef(entry.num, 0)
                }
            }
        }

        // 回填媒体自身点击播放动作里的 AN（指向 Screen 批注自身）
        for (annNum, actionNum) in pendingSelfActions {
            var actDict = updater.object(actionNum)?.asDictionary ?? [:]
            actDict["AN"] = .ref(PDFIndirectRef(annNum, 0))
            updater.setObject(actionNum, .dictionary(actDict))
        }

        // 回填按钮动作（解析目标媒体批注）
        for (btnNum, obj) in pendingButtons {
            var d = updater.object(btnNum)?.asDictionary ?? [:]
            applyButtonAction(to: &d, for: obj, idToRef: idToRef, updater: updater, pageRefs: pageRefs)
            updater.setObject(btnNum, .dictionary(d))
        }

        // 写临时文件再校验可打开后原子替换到 outputURL
        let tmpOut = outputURL.deletingLastPathComponent().appendingPathComponent(".gerbee-rm-out-\(UUID().uuidString).pdf")
        _ = try updater.writeIncremental(outputURL: tmpOut, newVersion: "1.7")
        guard PDFDocument(url: tmpOut) != nil else {
            try? FileManager.default.removeItem(at: tmpOut)
            throw PDFEngineError.writeFailed("富媒体写入后校验失败")
        }
        if FileManager.default.fileExists(atPath: outputURL.path) {
            try FileManager.default.removeItem(at: outputURL)
        }
        try FileManager.default.moveItem(at: tmpOut, to: outputURL)

        return try listObjects(in: outputURL, password: nil)
    }

    private static func kitPageCount(inputURL: URL, fallback: Int, password: String?) -> Int {
        (try? PDFDocumentService.open(url: inputURL, password: password).pageCount) ?? fallback
    }

    private static func isRichManagedAnnotation(_ dict: [String: PDFValue]) -> Bool {
        if dict["GerbeeKind"] != nil || dict["GerbeeButton"]?.asBool == true { return true }
        let st = dict["Subtype"]?.asName ?? ""
        if ["Screen", "RichMedia", "3D", "Movie", "Sound"].contains(st) { return true }
        // 非 Gerbee 的普通 /FileAttachment 不在富媒体列表里默认管理（保留用户的普通附件），仅管理带标记的
        return false
    }

    private static func removeFromAcroFormFields(updater: PDFIncrementalUpdater, widgetRef: PDFIndirectRef) {
        var cat = updater.object(updater.rootRef.number)?.asDictionary ?? [:]
        let acroRef: PDFIndirectRef? = {
            if case .ref(let r) = cat["AcroForm"] { return r }
            return nil
        }()
        if let aref = acroRef, var af = updater.object(aref.number)?.asDictionary {
            if let fields = af["Fields"]?.asArray {
                let filtered = fields.filter { if case .ref(let r) = $0 { return r != widgetRef }; return true }
                af["Fields"] = .array(filtered)
                updater.setObject(aref.number, .dictionary(af))
            }
        } else if var af = cat["AcroForm"]?.asDictionary, let fields = af["Fields"]?.asArray {
            let filtered = fields.filter { if case .ref(let r) = $0 { return r != widgetRef }; return true }
            af["Fields"] = .array(filtered)
            cat["AcroForm"] = .dictionary(af)
            updater.setObject(updater.rootRef.number, .dictionary(cat))
        }
    }

    private static func registerInAcroFormFields(updater: PDFIncrementalUpdater, widgetRef: PDFIndirectRef) {
        var cat = updater.object(updater.rootRef.number)?.asDictionary ?? [:]
        if case .ref(let aref) = cat["AcroForm"], var af = updater.object(aref.number)?.asDictionary {
            var fields = af["Fields"]?.asArray ?? []
            if !fields.contains(where: { if case .ref(let r) = $0 { return r == widgetRef }; return false }) { fields.append(.ref(widgetRef)) }
            af["Fields"] = .array(fields)
            updater.setObject(aref.number, .dictionary(af))
            return
        }
        var af = cat["AcroForm"]?.asDictionary ?? ["Fields": .array([])]
        var fields = af["Fields"]?.asArray ?? []
        if !fields.contains(where: { if case .ref(let r) = $0 { return r == widgetRef }; return false }) { fields.append(.ref(widgetRef)) }
        af["Fields"] = .array(fields)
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
        let dispSize = kitPage.gerbeeDisplaySize
        let w = min(max(12, obj.rect.width), max(12, dispSize.width))
        let h = min(max(12, obj.rect.height), max(12, dispSize.height))
        let x = min(max(0, obj.rect.minX), max(0, dispSize.width - w))
        let y = min(max(0, obj.rect.minY), max(0, dispSize.height - h))
        let dispRect = CGRect(x: x, y: y, width: w, height: h)
        let pdfR = pdfRect(fromDisplayRect: dispRect, page: kitPage)
        let rectArr: [PDFValue] = [.real(Double(pdfR.minX)), .real(Double(pdfR.minY)), .real(Double(pdfR.maxX)), .real(Double(pdfR.maxY))]

        let apRef = try buildAppearanceStreamRef(for: obj, width: pdfR.width, height: pdfR.height, updater: updater)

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
                "S": .name("MCD"),
                "N": .pdfString(title),
                "CT": .pdfString(mime),
                "D": .ref(fsRef)
            ]))
            let playParamsRef = updater.addObject(.dictionary(["V": .integer(100)]))
            let renditionRef = updater.addObject(.dictionary([
                "S": .name("MR"),
                "N": .pdfString(title),
                "C": .ref(clipRef),
                "P": .dictionary(["MH": .ref(playParamsRef)]),
                "SP": .dictionary(["MH": .dictionary(["W": .integer(1), "B": .bool(true), "O": .integer(0)])])
            ]))
            let actRef = updater.addObject(.dictionary([
                "Type": .name("Action"), "S": .name("Rendition"), "OP": .integer(0), "R": .ref(renditionRef)
            ]))
            selfActionNum = actRef.number

            d["Subtype"] = .name("Screen")
            d["T"] = .pdfString(title)
            d["A"] = .ref(actRef)
            // 进入页面时自动播放（若 autoActivate）
            if obj.autoActivate {
                d["AA"] = .dictionary([
                    "PV": .dictionary(["Type": .name("Action"), "S": .name("Rendition"), "OP": .integer(0), "R": .ref(renditionRef)]),
                    "PI": .dictionary(["Type": .name("Action"), "S": .name("Rendition"), "OP": .integer(1), "R": .ref(renditionRef)])
                ])
            }
            // 同时提供标准 RichMediaContent（让只支持 RichMedia 或富媒体面板的阅读器也能识别）
            let rmcRef = try buildRichMediaContent(filespecRef: fsRef, instanceSubtype: subKind == .sound ? "Sound" : "Video",
                                                   configSubtype: subKind == .sound ? "Sound" : "Video",
                                                   condition: obj.autoActivate ? "PV" : "XA", updater: updater)
            d["RichMediaContent"] = .ref(rmcRef)
            d["RichMediaSettings"] = .dictionary([
                "Activation": .dictionary(["Condition": .name(obj.autoActivate ? "PV" : "XA")]),
                "Deactivation": .dictionary(["Condition": .name("PI")])
            ])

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
            d["Subtype"] = .name("Widget")
            d["FT"] = .name("Btn")
            d["Ff"] = .integer(65536) // Pushbutton
            d["T"] = .pdfString(obj.title)
            d["TU"] = .pdfString(obj.title)
            d["MK"] = .dictionary(["CA": .pdfString(obj.title), "BG": .array(pdfColorArray(obj.fillColorHex))])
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
        _ = existingDict
        return (d, selfActionNum)
    }

    private static func buildAppearanceStreamRef(for obj: RichMediaObject, width: CGFloat, height: CGFloat, updater: PDFIncrementalUpdater) throws -> PDFIndirectRef {
        var resources: [String: PDFValue] = ["ProcSet": .array([.name("PDF")])]
        var content = Data()
        switch obj.kind {
        case .video:
            let poster = obj.posterJPEGData ?? findExistingPosterJPEG(for: obj, updater: updater)
            let (form, extras) = RichMediaAppearanceBuilder.buildVideoAppearance(
                posterJPEG: poster, width: width, height: height,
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
            let ap = RichMediaAppearanceBuilder.soundAppearance(width: width, height: height, label: obj.title.isEmpty ? "音频" : obj.title)
            content = ap.streamData; resources = ap.resourcesDict
        case .threeD:
            let ap = RichMediaAppearanceBuilder.threeDAppearance(width: width, height: height, label: obj.title.isEmpty ? (obj.fileName as NSString).lastPathComponent : obj.title)
            content = ap.streamData; resources = ap.resourcesDict
        case .button:
            let ap = RichMediaAppearanceBuilder.button(caption: obj.title, width: width, height: height, fillHex: obj.fillColorHex)
            content = ap.streamData; resources = ap.resourcesDict
        case .fileAttachment:
            let ap = RichMediaAppearanceBuilder.soundAppearance(width: width, height: height, label: "附件")
            content = ap.streamData; resources = ap.resourcesDict
        }
        let dict: [String: PDFValue] = [
            "Type": .name("XObject"), "Subtype": .name("Form"),
            "BBox": .array([.integer(0), .integer(0), .real(Double(max(1, width))), .real(Double(max(1, height)))]),
            "Matrix": .array([.integer(1), .integer(0), .integer(0), .integer(1), .integer(0), .integer(0)]),
            "Resources": .dictionary(resources)
        ]
        return updater.addObject(.stream(dict: dict, data: content, compressed: true))
    }

    /// 视频移动/缩放时若已有封面海报流则复用，避免退化为默认图标
    private static func extractPosterJPEG(annotNum: Int, updater: PDFIncrementalUpdater) -> Data? {
        findExistingPosterJPEG(for: RichMediaObject(kind: .video, pageIndex: 0, rect: .zero, annotationObjectNumber: annotNum), updater: updater)
    }

    private static func findExistingPosterJPEG(for obj: RichMediaObject, updater: PDFIncrementalUpdater) -> Data? {
        guard let aNum = obj.annotationObjectNumber, let ann = updater.object(aNum)?.asDictionary else { return nil }
        let apOuter = ann["AP"]?.asDictionary ?? extractRef(ann["AP"] ?? .null).flatMap { updater.object($0.number)?.asDictionary } ?? [:]
        guard let nVal = apOuter["N"] else { return nil }
        let nStreamVal = nVal.asDictionary != nil ? nVal : (extractRef(nVal).flatMap { updater.object($0.number) } ?? .null)
        guard case .stream(let formDict, _, _) = nStreamVal else { return nil }
        let res = formDict["Resources"]?.asDictionary ?? extractRef(formDict["Resources"] ?? .null).flatMap { updater.object($0.number)?.asDictionary } ?? [:]
        let xo = res["XObject"]?.asDictionary ?? extractRef(res["XObject"] ?? .null).flatMap { updater.object($0.number)?.asDictionary } ?? [:]
        guard let imRef = xo["Im0"].flatMap({ extractRef($0) }),
              case .stream(let imDict, let bytes, _) = updater.object(imRef.number),
              imDict["Filter"]?.asName == "DCTDecode" else { return nil }
        return bytes
    }

    private static func resolveStreamValue(_ v: PDFValue?, updater: PDFIncrementalUpdater) -> PDFValue? {
        guard let v else { return nil }
        if case .ref(let r) = v { return updater.object(r.number) }
        return v
    }

    private static func buildRichMediaContent(filespecRef: PDFIndirectRef, instanceSubtype: String, configSubtype: String, condition: String, updater: PDFIncrementalUpdater) throws -> PDFIndirectRef {
        let instRef = updater.addObject(.dictionary([
            "Type": .name("RichMediaInstance"),
            "Subtype": .name(instanceSubtype),
            "Asset": .ref(filespecRef)
        ]))
        let configRef = updater.addObject(.dictionary([
            "Type": .name("RichMediaConfiguration"),
            "Subtype": .name(configSubtype),
            "Name": .pdfString("Default"),
            "Instances": .array([.ref(instRef)])
        ]))
        let assetKey = "gerbee-asset-\(filespecRef.number)"
        let rmcRef = updater.addObject(.dictionary([
            "Type": .name("RichMediaContent"),
            "Configurations": .array([.ref(configRef)]),
            "Assets": .dictionary(["Names": .array([.pdfString(assetKey), .ref(filespecRef)])])
        ]))
        // 注意：RichMediaSettings 在 /RichMedia 批注上使用；Screen 上的 RichMediaSettings 放在外层字典
        _ = condition
        return rmcRef
    }

    private static func ensureEmbeddedMediaFileSpec(for obj: RichMediaObject, updater: PDFIncrementalUpdater) throws -> (filespecRef: PDFIndirectRef, data: Data, streamRef: PDFIndirectRef) {
        let rawData: Data
        if let src = obj.sourceFileURL {
            let attrs = try? FileManager.default.attributesOfItem(atPath: src.path)
            let sz = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
            if sz > maxEmbeddedFileBytes { throw RichMediaError.fileTooLarge(sz) }
            rawData = try Data(contentsOf: src, options: .mappedIfSafe)
        } else if let prev = obj.mediaStreamObjectNumber {
            guard let bytes = updater.decodedStreamBytes(prev) else {
                throw RichMediaError.missingPayload(obj.fileName)
            }
            rawData = bytes
        } else {
            throw RichMediaError.missingPayload(obj.fileName)
        }

        // 若已有嵌入流且文件大小一致且没有更换 sourceFileURL，直接复用原流（避免每次移动都重复嵌入大视频！）
        if obj.sourceFileURL == nil, let prev = obj.mediaStreamObjectNumber, let prevObj = updater.object(prev) {
            _ = prevObj
            // 重新构建新的流以去除 PDFKit 解压后的格式差异不必要，直接复用原流引用最干净
            if let sd = prevObj.asDictionary, sd["Type"]?.asName == "EmbeddedFile" {
                let fname = obj.fileName.isEmpty ? (sd["F"]?.asString ?? "media.bin") : obj.fileName
                let fsRef = updater.addObject(.dictionary([
                    "Type": .name("Filespec"),
                    "F": .pdfString(fname), "UF": .pdfString(fname),
                    "EF": .dictionary(["F": .ref(PDFIndirectRef(prev)), "UF": .ref(PDFIndirectRef(prev))])
                ]))
                registerEmbeddedFileInCatalogNames(updater: updater, name: "media-\(prev)", filespecRef: fsRef)
                return (fsRef, rawData, PDFIndirectRef(prev))
            }
        }

        let fname = obj.fileName.isEmpty ? (obj.sourceFileURL?.lastPathComponent ?? "media.bin") : obj.fileName
        let mime = obj.mimeType.isEmpty ? mimeType(for: URL(fileURLWithPath: fname), kind: obj.kind) : obj.mimeType
        let mimeName = mime.replacingOccurrences(of: "/", with: "#2F")
        let isCompressible = !["mp4", "mp3", "m4a", "aac", "mov", "m4v", "webm", "ogg", "flac", "jpg", "jpeg"].contains((fname as NSString).pathExtension.lowercased())

        let streamDict: [String: PDFValue] = [
            "Type": .name("EmbeddedFile"),
            "Subtype": .name(mimeName),
            "Params": .dictionary(["Size": .integer(rawData.count)])
        ]
        let streamRef = updater.addObject(.stream(dict: streamDict, data: rawData, compressed: isCompressible))
        let fsRef = updater.addObject(.dictionary([
            "Type": .name("Filespec"),
            "F": .pdfString(fname), "UF": .pdfString(fname),
            "Desc": .pdfString("Embedded media via GerbeePDF"),
            "EF": .dictionary(["F": .ref(streamRef), "UF": .ref(streamRef)])
        ]))
        registerEmbeddedFileInCatalogNames(updater: updater, name: fname, filespecRef: fsRef)
        return (fsRef, rawData, streamRef)
    }

    private static func ensureThreeDStream(for obj: RichMediaObject, updater: PDFIncrementalUpdater) throws -> PDFIndirectRef {
        if obj.sourceFileURL == nil, let prev = obj.mediaStreamObjectNumber, updater.object(prev) != nil {
            return PDFIndirectRef(prev, 0)
        }
        let rawData: Data
        if let src = obj.sourceFileURL { rawData = try Data(contentsOf: src, options: .mappedIfSafe) }
        else if let prev = obj.mediaStreamObjectNumber { rawData = updater.decodedStreamBytes(prev) ?? Data() }
        else { throw RichMediaError.missingPayload(obj.fileName) }
        let isPRC = (obj.modelFormat ?? (obj.mimeType.contains("prc") ? "prc" : "u3d")).lowercased() == "prc"
        let dict: [String: PDFValue] = ["Type": .name("3D"), "Subtype": .name(isPRC ? "PRC" : "U3D")]
        return updater.addObject(.stream(dict: dict, data: rawData, compressed: true))
    }

    private static func registerEmbeddedFileInCatalogNames(updater: PDFIncrementalUpdater, name: String, filespecRef: PDFIndirectRef) {
        var cat = updater.object(updater.rootRef.number)?.asDictionary ?? [:]
        var names = cat["Names"]?.asDictionary ?? [:]
        var efTree = names["EmbeddedFiles"]?.asDictionary ?? [:]
        var pairs: [PDFValue] = efTree["Names"]?.asArray ?? []
        // 去重同名条目
        var idx = 0
        var filtered: [PDFValue] = []
        while idx + 1 < pairs.count {
            if pairs[idx].asString != name { filtered.append(pairs[idx]); filtered.append(pairs[idx + 1]) }
            idx += 2
        }
        filtered.append(.pdfString(name))
        filtered.append(.ref(filespecRef))
        // 按 key 排序以符合名称树要求
        var sortedPairs: [(String, PDFValue)] = []
        var j = 0
        while j + 1 < filtered.count {
            if let k = filtered[j].asString { sortedPairs.append((k, filtered[j + 1])) }
            j += 2
        }
        sortedPairs.sort { $0.0 < $1.0 }
        var outArr: [PDFValue] = []
        for (k, v) in sortedPairs { outArr.append(.pdfString(k)); outArr.append(v) }
        efTree["Names"] = .array(outArr)
        efTree.removeValue(forKey: "Kids")
        names["EmbeddedFiles"] = .dictionary(efTree)
        cat["Names"] = .dictionary(names)
        updater.setObject(updater.rootRef.number, .dictionary(cat))
    }

    private static func pdfColorArray(_ hex: String) -> [PDFValue] {
        let (r, g, b) = RichMediaAppearanceBuilder.hexToRGB(hex)
        return [.real(Double(r)), .real(Double(g)), .real(Double(b))]
    }

    private static func applyButtonAction(to d: inout [String: PDFValue], for obj: RichMediaObject, idToRef: [String: PDFIndirectRef], updater: PDFIncrementalUpdater, pageRefs: [PDFIndirectRef]) {
        switch obj.buttonAction {
        case .none:
            d.removeValue(forKey: "A")
        case .openURL:
            guard !obj.targetURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            let raw = obj.targetURL.trimmingCharacters(in: .whitespacesAndNewlines)
            let full = raw.contains("://") ? raw : "https://\(raw)"
            if let url = URL(string: full) {
                d["A"] = .ref(updater.addObject(.dictionary(["Type": .name("Action"), "S": .name("URI"), "URI": .pdfString(url.absoluteString)])))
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
            let tDict = updater.object(targetRef.number)?.asDictionary ?? [:]
            // 如果目标有 RichMediaContent 且是播放动作，附加标准 RichMediaExecute；同时 Rendition 动作更通用
            if obj.buttonAction == .playMedia, tDict["RichMediaContent"] != nil, tDict["Subtype"]?.asName == "RichMedia" {
                d["A"] = .ref(updater.addObject(.dictionary([
                    "Type": .name("Action"), "S": .name("RichMediaExecute"),
                    "RMC": tDict["RichMediaContent"]!, "AN": .ref(targetRef)
                ])))
                return
            }
            // 取目标自身的 Rendition /R（优先从目标 /A /R 或 RichMediaContent 构造）
            if let rVal = extractRenditionFromTarget(tDict, obj: RichMediaObject(id: "tmp", kind: obj.kind, pageIndex: obj.pageIndex, rect: .zero, mimeType: obj.mimeType), updater: updater) {
                let op: Int = obj.buttonAction == .stopMedia ? 1 : (obj.buttonAction == .pauseMedia ? 2 : 4)
                d["A"] = .ref(updater.addObject(.dictionary([
                    "Type": .name("Action"), "S": .name("Rendition"), "OP": .integer(op), "R": rVal, "AN": .ref(targetRef)
                ])))
            }
        case .openFile:
            guard let targetRef = resolveTargetRef(for: obj, idToRef: idToRef, updater: updater) else { return }
            let tDict = updater.object(targetRef.number)?.asDictionary ?? [:]
            if let fs = tDict["FS"] {
                d["A"] = .ref(updater.addObject(.dictionary(["Type": .name("Action"), "S": .name("Launch"), "F": fs, "NewWindow": .bool(true)])))
            } else if let info = extractMediaInfo(dict: tDict, refMap: [:], updater: updater) {
                _ = info
                // 从目标的 EmbeddedFile 找到 Filespec
                if let fsRef = findFilespecForStream(obj: targetRef, updater: updater) {
                    d["A"] = .ref(updater.addObject(.dictionary(["Type": .name("Action"), "S": .name("Launch"), "F": .ref(fsRef)])))
                }
            }
        }
    }

    private static func resolveTargetRef(for obj: RichMediaObject, idToRef: [String: PDFIndirectRef], updater: PDFIncrementalUpdater) -> PDFIndirectRef? {
        if let tid = obj.targetMediaID, let r = idToRef[tid] { return r }
        if obj.buttonAction == .playMedia || obj.buttonAction == .pauseMedia || obj.buttonAction == .stopMedia || obj.buttonAction == .openFile {
            // 自动选同文档第一个富媒体目标
            for n in 1...max(1, min(updater.size + 10, 100000)) {
                guard let d = updater.object(n)?.asDictionary, d["Type"]?.asName == "Annot" else { continue }
                let sub = d["Subtype"]?.asName ?? ""
                if ["Screen", "RichMedia", "FileAttachment"].contains(sub) {
                    return PDFIndirectRef(n, 0)
                }
            }
        }
        return nil
    }

    private static func extractRenditionFromTarget(_ tDict: [String: PDFValue], obj: RichMediaObject, updater: PDFIncrementalUpdater) -> PDFValue? {
        if let a = tDict["A"], case .dictionary(let ad) = a, let r = ad["R"] { return r }
        if let a = tDict["A"], case .ref(let ar) = a, let ad = updater.object(ar.number)?.asDictionary, let r = ad["R"] { return r }
        return nil
    }

    private static func findFilespecForStream(obj: PDFIndirectRef, updater: PDFIncrementalUpdater) -> PDFIndirectRef? {
        for n in 1...max(1, min(updater.size + 10, 100000)) {
            guard let d = updater.object(n)?.asDictionary, d["Type"]?.asName == "Filespec",
                  let ef = d["EF"]?.asDictionary else { continue }
            if case .ref(let r) = ef["F"], r == obj { return PDFIndirectRef(n, 0) }
        }
        return nil
    }

    // MARK: - 提取内嵌媒体用于播放 / 导出

    public static func materializePlayableFile(for obj: RichMediaObject, in inputURL: URL, password: String? = nil) throws -> URL {
        if let local = obj.sourceFileURL, FileManager.default.fileExists(atPath: local.path) {
            return local
        }
        let up = try PDFIncrementalUpdater(data: try Data(contentsOf: inputURL))
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("GerbeeRichMediaPlay", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)

        // 老式 Sound PCM 流 -> WAV
        if obj.kind == .sound, obj.soundSampleRate != nil, let sNum = obj.mediaStreamObjectNumber, let pcm = up.decodedStreamBytes(sNum) {
            let outURL = tmpDir.appendingPathComponent("\(UUID().uuidString.prefix(8))_sound.wav")
            try wrapPCMInWAV(pcm, sampleRate: obj.soundSampleRate ?? 44100, channels: obj.soundChannels ?? 1, bits: obj.soundBitsPerSample ?? 16).write(to: outURL)
            return outURL
        }

        if let sNum = obj.mediaStreamObjectNumber, let data = up.decodedStreamBytes(sNum) {
            let clean = sanitizeFileName(obj.fileName.isEmpty ? "media" : obj.fileName)
            let ext = (clean as NSString).pathExtension.isEmpty ? defaultExtension(forMime: obj.mimeType, kind: obj.kind) : (clean as NSString).pathExtension
            let base = (clean as NSString).deletingPathExtension
            let outURL = tmpDir.appendingPathComponent("\(UUID().uuidString.prefix(8))_\(base.isEmpty ? "media" : base).\(ext)")
            try data.write(to: outURL)
            return outURL
        }
        throw RichMediaError.missingPayload(obj.fileName.isEmpty ? obj.title : obj.fileName)
    }

    private static func wrapPCMInWAV(_ pcm: Data, sampleRate: Int, channels: Int, bits: Int) -> Data {
        var out = Data()
        let blockAlign = UInt16(max(1, channels * bits / 8))
        let byteRate = UInt32(sampleRate) * UInt32(blockAlign)
        let dataSize = UInt32(pcm.count)
        func appendStr(_ s: String) { out.append(contentsOf: Array(s.utf8)) }
        func appendU32(_ v: UInt32) { var x = v.littleEndian; out.append(Data(bytes: &x, count: 4)) }
        func appendU16(_ v: UInt16) { var x = v.littleEndian; out.append(Data(bytes: &x, count: 2)) }
        appendStr("RIFF"); appendU32(36 + dataSize); appendStr("WAVE")
        appendStr("fmt "); appendU32(16); appendU16(1); appendU16(UInt16(channels))
        appendU32(UInt32(sampleRate)); appendU32(byteRate); appendU16(blockAlign); appendU16(UInt16(bits))
        appendStr("data"); appendU32(dataSize)
        if bits == 16 {
            var bytes = [UInt8](pcm)
            var i = 0
            while i + 1 < bytes.count { bytes.swapAt(i, i + 1); i += 2 }
            out.append(contentsOf: bytes)
        } else {
            out.append(pcm)
        }
        return out
    }

    private static func sanitizeFileName(_ s: String) -> String {
        let bad = CharacterSet(charactersIn: "/\\:?%*|\"<>")
        return s.components(separatedBy: bad).joined(separator: "_")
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

    /// 视频首帧海报与推荐尺寸
    public static func videoPosterAndSuggestedSize(url: URL) -> (jpeg: Data?, suggestedWidth: CGFloat, suggestedHeight: CGFloat) {
        let asset = AVAsset(url: url)
        let duration = asset.duration.seconds
        let gen = AVAssetImageGenerator(asset: asset)
        gen.appliesPreferredTrackTransform = true
        gen.maximumSize = CGSize(width: 960, height: 720)
        var time = CMTime(seconds: 0.5, preferredTimescale: 600)
        if duration.isFinite && duration > 0 { time = CMTime(seconds: min(1.0, duration * 0.25), preferredTimescale: 600) }
        var jpegData: Data?
        var sz = CGSize(width: 320, height: 200)
        if let cg = try? gen.copyCGImage(at: time, actualTime: nil) {
            sz = CGSize(width: cg.width, height: cg.height)
            let rep = NSBitmapImageRep(cgImage: cg)
            jpegData = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.85])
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
