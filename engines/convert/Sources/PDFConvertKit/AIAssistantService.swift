// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
import Foundation
import PDFCoreKit
import PDFKit
import NaturalLanguage
import CoreGraphics
#if canImport(FoundationModels)
import FoundationModels
#endif

// MARK: - 检索与索引（本地、纯 Swift）

/// 文档片段（带页码、标题路径、文本）。
public struct DocumentChunk: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var pageIndex: Int
    public var text: String
    public var heading: String
    public var order: Int
    public init(id: String = UUID().uuidString, pageIndex: Int, text: String, heading: String = "", order: Int = 0) {
        self.id = id
        self.pageIndex = pageIndex
        self.text = text
        self.heading = heading
        self.order = order
    }
}

/// 本地检索结果。
public struct RetrievalHit: Sendable, Equatable {
    public var chunk: DocumentChunk
    public var score: Double
    public var snippet: String
}

/// 本地文档索引：按 LayoutAnalyzer 结果切分带页码片段；关键词 + 词频向量余弦检索（纯本地，无网络）。
public enum DocumentIndexer {

    /// 把 LayoutDocument 切分为带页码的片段（每片约 300~800 字，保留标题路径）。
    public static func chunk(layout: LayoutDocument, maxChars: Int = 700, minChars: Int = 120) -> [DocumentChunk] {
        var chunks: [DocumentChunk] = []
        var currentHeading = ""
        var buffer = ""
        var bufferPage = 0
        var order = 0
        func flush() {
            let text = buffer.trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty {
                chunks.append(DocumentChunk(id: "chunk-\(order)", pageIndex: bufferPage, text: text,
                                            heading: currentHeading, order: order))
                order += 1
            }
            buffer = ""
        }
        for page in layout.pages {
            for el in page.elements {
                switch el.kind {
                case .title:
                    flush()
                    currentHeading = el.text
                    chunks.append(DocumentChunk(id: "chunk-\(order)", pageIndex: el.pageIndex,
                                                text: el.text, heading: currentHeading, order: order))
                    order += 1
                case .paragraph, .listItem, .codeBlock:
                    if buffer.isEmpty { bufferPage = el.pageIndex }
                    if !buffer.isEmpty && buffer.count + el.text.count > maxChars {
                        flush()
                        bufferPage = el.pageIndex
                    }
                    if !buffer.isEmpty { buffer += "\n" }
                    buffer += el.text
                    if buffer.count >= maxChars { flush() }
                case .table:
                    break
                case .image, .headerFooter:
                    break
                }
            }
            for table in page.tables {
                let rowsText = table.rows.map { $0.joined(separator: " | ") }.joined(separator: "\n")
                flush()
                chunks.append(DocumentChunk(id: "chunk-\(order)", pageIndex: page.pageIndex, text: rowsText,
                                            heading: currentHeading + "（表格）", order: order))
                order += 1
            }
        }
        flush()
        // 合并过短片段
        var merged: [DocumentChunk] = []
        for c in chunks {
            if let last = merged.last, last.text.count < minChars, c.heading == last.heading {
                var newLast = last
                newLast.text += "\n" + c.text
                merged[merged.count - 1] = newLast
            } else {
                merged.append(c)
            }
        }
        return merged
    }

    /// 关键词检索（子串/词元匹配 + 词频重排）。
    public static func search(query: String, in chunks: [DocumentChunk], topK: Int = 5) -> [RetrievalHit] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return [] }
        let terms = tokenize(q)
        var hits: [RetrievalHit] = []
        for c in chunks {
            let lower = c.text.lowercased()
            var score = 0.0
            if lower.contains(q) { score += 5.0 }
            for t in terms where !t.isEmpty {
                let count = lower.components(separatedBy: t).count - 1
                score += Double(min(count, 5)) * (t.count >= 2 ? 1.0 : 0.2)
            }
            // 标题命中加权
            if !c.heading.isEmpty && c.heading.lowercased().contains(q) { score += 2.0 }
            if score > 0 {
                hits.append(RetrievalHit(chunk: c, score: score, snippet: snippet(c.text, query: q)))
            }
        }
        return Array(hits.sorted { $0.score > $1.score }.prefix(topK))
    }

    /// 语义向量检索（NLEmbedding.sentenceEmbedding 可用时使用，否则退回关键词检索）。
    public static func semanticSearch(query: String, in chunks: [DocumentChunk], topK: Int = 5,
                                      language: NLLanguage? = nil) -> [RetrievalHit] {
        let detectedLang: NLLanguage = language ?? detectLanguage(query: query + " " + chunks.prefix(3).map { $0.text }.joined(separator: " "))
        if let embedding = NLEmbedding.sentenceEmbedding(for: detectedLang)
            ?? NLEmbedding.sentenceEmbedding(for: .simplifiedChinese)
            ?? NLEmbedding.sentenceEmbedding(for: .english),
           let qVec = embedding.vector(for: query) {
            var scored: [(DocumentChunk, Double)] = []
            for c in chunks {
                // 长文本按句子切后再取最大相似
                let sentences = c.text.split(whereSeparator: { ".。!！?？\n".contains($0) }).map(String.init)
                var best = -1.0
                for s in sentences.prefix(8) {
                    if let v = embedding.vector(for: s) {
                        let sim = cosine(qVec, v)
                        if sim > best { best = sim }
                    }
                }
                // 关键词兜底加分
                let kw = search(query: query, in: [c], topK: 1).first?.score ?? 0
                if best > 0.25 || kw > 0 {
                    scored.append((c, best + kw * 0.05))
                }
            }
            if !scored.isEmpty {
                scored.sort { $0.1 > $1.1 }
                return scored.prefix(topK).map {
                    RetrievalHit(chunk: $0.0, score: $0.1, snippet: snippet($0.0.text, query: query))
                }
            }
        }
        return search(query: query, in: chunks, topK: topK)
    }

    /// 根据查询/文档文本动态选择词向量语言（中文 → simplifiedChinese，其余英文优先）。
    static func detectLanguage(query: String) -> NLLanguage {
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(query)
        let lang = recognizer.dominantLanguage
        switch lang {
        case .simplifiedChinese, .traditionalChinese: return .simplifiedChinese
        case .english: return .english
        default: return lang ?? .english
        }
    }

    static func tokenize(_ text: String) -> [String] {
        var tokens: [String] = []
        let tagger = NLTagger(tagSchemes: [.tokenType])
        tagger.string = text
        tagger.enumerateTags(in: text.startIndex..<text.endIndex, unit: .word, scheme: .tokenType, options: []) { _, range in
            tokens.append(String(text[range]).lowercased())
            return true
        }
        // 中文无空格：补充 bigram
        let cjk = text.filter { $0.unicodeScalars.contains { $0.value > 0x2E80 } }
        if cjk.count >= 2 {
            let arr = Array(cjk)
            for i in 0..<(arr.count - 1) {
                tokens.append(String(arr[i...i + 1]))
            }
        }
        return tokens
    }

    static func cosine(_ a: [Double], _ b: [Double]) -> Double {
        let n = min(a.count, b.count)
        guard n > 0 else { return 0 }
        var dot = 0.0, na = 0.0, nb = 0.0
        for i in 0..<n { dot += a[i] * b[i]; na += a[i] * a[i]; nb += b[i] * b[i] }
        let denom = sqrt(na) * sqrt(nb)
        return denom > 0 ? dot / denom : 0
    }

    static func snippet(_ text: String, query: String, radius: Int = 40) -> String {
        guard let r = text.lowercased().range(of: query.lowercased()) else {
            return String(text.prefix(radius * 2))
        }
        let start = text.index(r.lowerBound, offsetBy: -radius, limitedBy: text.startIndex) ?? text.startIndex
        let end = text.index(r.upperBound, offsetBy: radius, limitedBy: text.endIndex) ?? text.endIndex
        return String(text[start..<end]).replacingOccurrences(of: "\n", with: " ")
    }
}

// MARK: - AI 问答 / 总结 / 目录

/// AI 引擎类型（本地模型 / 外部 API / 抽取式兜底）。
public enum AIEngineKind: String, Codable, Sendable {
    case foundationModels
    case externalAPI
    case extractive

    public var displayName: String {
        switch self {
        case .foundationModels: return "Apple 本地模型（FoundationModels）"
        case .externalAPI: return "外部 API（用户配置）"
        case .extractive: return "本地抽取式兜底"
        }
    }
}

public struct AIAvailability: Sendable, Equatable {
    public var available: Bool
    public var reason: String
    public var engine: AIEngineKind
    public init(available: Bool, reason: String, engine: AIEngineKind) {
        self.available = available; self.reason = reason; self.engine = engine
    }
}

/// 回答引用（页码 + 原文片段）。
public struct AIAnswer: Codable, Sendable, Equatable {
    public var question: String
    public var answer: String
    public var citations: [Citation]
    public var engine: AIEngineKind
    public var grounded: Bool

    public struct Citation: Codable, Sendable, Equatable {
        public var pageIndex: Int
        public var snippet: String
        public init(pageIndex: Int, snippet: String) { self.pageIndex = pageIndex; self.snippet = snippet }
    }
}

/// 文档摘要结果。
public struct AISummary: Codable, Sendable, Equatable {
    public var title: String
    public var abstract: String
    public var sections: [SectionSummary]
    public var engine: AIEngineKind
    public struct SectionSummary: Codable, Sendable, Equatable {
        public var heading: String
        public var pageIndex: Int
        public var summary: String
        public var keyPoints: [String]
    }
}

/// 目录条目（层级 + 页码 + 标题），可转为书签树。
public struct TOCOutline: Codable, Sendable, Equatable, Identifiable {
    public var id: UUID
    public var title: String
    public var pageIndex: Int
    public var level: Int
    public var children: [TOCOutline]
    public init(id: UUID = UUID(), title: String, pageIndex: Int, level: Int = 1, children: [TOCOutline] = []) {
        self.id = id; self.title = title; self.pageIndex = pageIndex; self.level = level; self.children = children
    }
    /// 转为书签模型
    public var bookmarkItems: [BookmarkItem] {
        [BookmarkItem(title: title, pageIndex: pageIndex, children: children.map { BookmarkItem(title: $0.title, pageIndex: $0.pageIndex, children: $0.children.map { BookmarkItem(title: $0.title, pageIndex: $0.pageIndex, children: $0.children.map { BookmarkItem(title: $0.title, pageIndex: $0.pageIndex) }) }) })]
    }
}

/// 本地优先 AI 助手服务：
/// - macOS 26+ 且系统模型可用时使用 FoundationModels（用 `#if canImport(FoundationModels)` + `@available(macOS 26.0, *)` 隔离）；
/// - 否则自动降级为纯本地抽取式（NLTagger + 词频句子打分）；
/// - 外部 API 默认关闭，不自动联网。
public enum AIAssistantService {

    /// 当前可用引擎检测。
    public static func availability() -> AIAvailability {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *) {
            // 运行期再次检查系统模型可用性（设备/地区/语言）
            let check = FoundationModelsBridge.systemAvailability()
            if check.available {
                return AIAvailability(available: true, reason: "系统本地模型可用（全程离线）", engine: .foundationModels)
            } else {
                return AIAvailability(available: false, reason: check.reason + "；已降级为本地抽取式", engine: .extractive)
            }
        }
        #endif
        return AIAvailability(available: false, reason: "当前系统不满足 FoundationModels（需 macOS 26+）；使用本地抽取式兜底", engine: .extractive)
    }

    /// 本地抽取式问答：返回基于文档的抽取句 + 页码引用；与问题无关时明确拒答。
    public static func answer(question: String, chunks: [DocumentChunk], topK: Int = 4) -> AIAnswer {
        let q = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else {
            return AIAnswer(question: question, answer: "请输入问题。", citations: [], engine: .extractive, grounded: false)
        }
        // 使用语义优先检索 + 关键词兜底
        let hits = DocumentIndexer.semanticSearch(query: q, in: chunks, topK: topK)
        guard !hits.isEmpty else {
            return AIAnswer(question: question,
                            answer: "文档中未找到与「\(q)」相关的内容，无法回答该问题。",
                            citations: [], engine: .extractive, grounded: false)
        }
        // 抽取式回答：从 Top 命中片段中挑选与问题词重叠最多的句子
        let terms = Set(DocumentIndexer.tokenize(q))
        var bestSentences: [(sentence: String, score: Double, chunk: DocumentChunk)] = []
        for h in hits {
            let sentences = h.chunk.text.split(whereSeparator: { ".。!！?？\n".contains($0) }).map { String($0).trimmingCharacters(in: .whitespaces) }
            for s in sentences where s.count >= 4 {
                let sTokens = Set(DocumentIndexer.tokenize(s))
                let overlap = Double(terms.intersection(sTokens).count)
                let norm = overlap / Double(max(1, terms.count))
                if norm > 0 {
                    bestSentences.append((s, norm + h.score * 0.02, h.chunk))
                }
            }
        }
        if bestSentences.isEmpty {
            // 没有句子词重叠：仍返回最相关片段作为引用，但说明为摘录而非直接回答
            if let h = hits.first {
                let cite = AIAnswer.Citation(pageIndex: h.chunk.pageIndex, snippet: h.snippet)
                return AIAnswer(question: question,
                                answer: "文档中未找到能够直接回答该问题的句子；最相关内容（第 \(h.chunk.pageIndex + 1) 页）：\(h.snippet)",
                                citations: [cite], engine: .extractive, grounded: false)
            }
            return AIAnswer(question: question, answer: "文档中未找到相关内容，无法回答。", citations: [], engine: .extractive, grounded: false)
        }
        bestSentences.sort { $0.score > $1.score }
        let picked = Array(bestSentences.prefix(3))
        let answerText = picked.map { $0.sentence }.joined(separator: " ")
        var seenPages = Set<Int>()
        var citations: [AIAnswer.Citation] = []
        for p in picked where !seenPages.contains(p.chunk.pageIndex) {
            seenPages.insert(p.chunk.pageIndex)
            let snippet = String(p.chunk.text.prefix(160))
            citations.append(.init(pageIndex: p.chunk.pageIndex, snippet: snippet))
        }
        return AIAnswer(question: question, answer: answerText, citations: citations,
                        engine: .extractive, grounded: true)
    }

    /// 长文档总结：分章节摘要 + 全文摘要（抽取式打分；可使用本地模型增强）。
    public static func summarize(chunks: [DocumentChunk], maxSections: Int = 12) -> AISummary {
        // 按 heading 分组
        var sections: [AISummary.SectionSummary] = []
        var groups: [(heading: String, page: Int, text: String)] = []
        // 按 heading 变化分组；标题块本身（text == heading）开启新分组；无标题内容归入「正文」或上一标题
        var currentHeading = "正文"
        var currentPage = chunks.first?.pageIndex ?? 0
        var buf = ""
        func flushGroup() {
            if !buf.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                groups.append((currentHeading, currentPage, buf))
            }
            buf = ""
        }
        for c in chunks {
            let isHeadingOnly = !c.heading.isEmpty && (c.text == c.heading)
            if isHeadingOnly {
                flushGroup()
                currentHeading = c.heading
                currentPage = c.pageIndex
                continue
            }
            if !c.heading.isEmpty && c.heading != currentHeading {
                flushGroup()
                currentHeading = c.heading
                currentPage = c.pageIndex
            }
            if buf.isEmpty { currentPage = c.pageIndex }
            buf += (buf.isEmpty ? "" : "\n") + c.text
        }
        flushGroup()
        // 若没有标题分组但正文存在，保留「正文」
        if groups.isEmpty && !chunks.isEmpty {
            groups = [("正文", chunks.first?.pageIndex ?? 0, chunks.map { $0.text }.joined(separator: " "))]
        }
        if groups.isEmpty { groups = [("正文", chunks.first?.pageIndex ?? 0, chunks.map { $0.text }.joined(separator: " "))] }
        let allText = chunks.map { $0.text }.joined(separator: " ")
        let globalKeywords = keywordScores(in: allText).prefix(12).map { $0.word }
        for g in groups.prefix(maxSections) {
            let sentences = g.2.split(whereSeparator: { ".。!！?？\n".contains($0) }).map { String($0).trimmingCharacters(in: .whitespaces) }.filter { $0.count >= 6 }
            let summary = extractiveSummary(sentences: sentences, keywords: Array(globalKeywords), maxSentences: 2)
            let points = extractiveSentences(sentences: sentences, keywords: Array(globalKeywords), limit: 3)
            sections.append(.init(heading: g.0, pageIndex: g.1, summary: summary, keyPoints: points))
        }
        let allSentences = allText.split(whereSeparator: { ".。!！?？\n".contains($0) }).map { String($0).trimmingCharacters(in: .whitespaces) }.filter { $0.count >= 6 }
        let abstract = extractiveSummary(sentences: allSentences, keywords: Array(globalKeywords), maxSentences: 4)
        let title = sections.first?.heading ?? "文档摘要"
        return AISummary(title: title, abstract: abstract, sections: sections, engine: .extractive)
    }

    /// Markdown 格式摘要。
    public static func markdown(_ summary: AISummary) -> String {
        var out = "# \(summary.title) 摘要\n\n"
        out += "## 全文摘要\n\n\(summary.abstract)\n\n"
        for s in summary.sections {
            out += "## \(s.heading)（第 \(s.pageIndex + 1) 页）\n\n\(s.summary)\n\n"
            for p in s.keyPoints { out += "- \(p)\n" }
            out += "\n"
        }
        out += "\n<!-- 引擎：\(summary.engine.displayName) -->\n"
        return out
    }

    /// 智能目录生成：从 LayoutAnalyzer 标题层级构建目录树（合并相邻标题、自动补层级）。
    public static func buildTOC(layout: LayoutDocument) -> [TOCOutline] {
        var flat: [TOCOutline] = []
        for page in layout.pages {
            for el in page.elements where el.kind == .title {
                let title = el.text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !title.isEmpty, title.count <= 80 else { continue }
                let level = max(1, min(3, el.level))
                // 若与上一个同级标题相同且同页，跳过重复
                if let last = flat.last, last.title == title && last.pageIndex == el.pageIndex { continue }
                flat.append(TOCOutline(title: title, pageIndex: el.pageIndex, level: level))
            }
        }
        // 归一化层级：如果最小 level 是 2，则提升为 1
        let minLevel = flat.map { $0.level }.min() ?? 1
        for i in 0..<flat.count { flat[i].level = max(1, flat[i].level - minLevel + 1) }
        return buildTree(flat)
    }

    static func buildTree(_ flat: [TOCOutline]) -> [TOCOutline] {
        buildTreeStack(flat)
    }

    private static func buildTreeStack(_ flat: [TOCOutline]) -> [TOCOutline] {
        final class NodeBox { var value: TOCOutline; var children: [NodeBox] = []
            init(_ v: TOCOutline) { value = v }
        }
        let rootBox = NodeBox(TOCOutline(title: "__root__", pageIndex: 0, level: 0))
        var stack: [NodeBox] = [rootBox]
        for item in flat {
            var node = item
            node.children = []
            let box = NodeBox(node)
            while stack.count > 1, let last = stack.last, last.value.level >= node.level { stack.removeLast() }
            stack.last!.children.append(box)
            stack.append(box)
        }
        func materialize(_ box: NodeBox) -> TOCOutline {
            var v = box.value
            v.children = box.children.map { materialize($0) }
            return v
        }
        return rootBox.children.map { materialize($0) }
    }

    // MARK: - 抽取式摘要辅助

    static func keywordScores(in text: String) -> [(word: String, score: Double)] {
        var freq: [String: Double] = [:]
        let tagger = NLTagger(tagSchemes: [.lexicalClass])
        tagger.string = text
        tagger.enumerateTags(in: text.startIndex..<text.endIndex, unit: .word, scheme: .lexicalClass,
                             options: [.omitWhitespace, .omitPunctuation]) { tag, range in
            let word = String(text[range]).lowercased()
            guard word.count >= 2 else { return true }
            if tag == .noun || tag == .verb || tag == .other || tag == nil {
                freq[word, default: 0] += 1
            }
            return true
        }
        // 中文 bigram 词频补充
        let cjkOnly = text.filter { $0.unicodeScalars.contains { $0.value > 0x2E80 } }
        let arr = Array(cjkOnly)
        if arr.count >= 2 {
            for i in 0..<(arr.count - 1) {
                let bg = String(arr[i...i + 1])
                if !bg.contains(" ") { freq[bg, default: 0] += 0.5 }
            }
        }
        return freq.map { ($0.key, $0.value) }.sorted { $0.1 > $1.1 }
    }

    static func extractiveSentences(sentences: [String], keywords: [String], limit: Int) -> [String] {
        guard !sentences.isEmpty else { return [] }
        let kwSet = Set(keywords)
        let scored = sentences.enumerated().map { idx, s -> (Int, String, Double) in
            let tokens = Set(DocumentIndexer.tokenize(s))
            let overlap = Double(tokens.intersection(kwSet).count)
            let posBonus = idx < 3 ? 0.4 : 0.0
            let lenScore = min(Double(s.count), 80) / 80 * 0.2
            return (idx, s, overlap + posBonus + lenScore)
        }.sorted { $0.2 > $1.2 }
        // 保持原顺序输出
        let chosen = scored.prefix(limit).sorted { $0.0 < $1.0 }.map { $0.1 }
        return chosen
    }

    static func extractiveSummary(sentences: [String], keywords: [String], maxSentences: Int) -> String {
        extractiveSentences(sentences: sentences, keywords: keywords, limit: maxSentences).joined(separator: " ")
    }
}

// MARK: - 异步生成（FoundationModels → 外部 API → 抽取式兜底）

public extension AIAssistantService {

    /// 生成引擎选择与状态描述。
    static func resolvedEngine(config: ExternalAIConfig = ExternalAIConfigStore.load()) -> (engine: AIEngineKind, reason: String) {
        let av = availability()
        if av.engine == .foundationModels { return (.foundationModels, av.reason) }
        if ExternalAIUploadGate.isReady(config: config, hasAPIKey: ExternalAIConfigStore.hasAPIKey()) {
            return (.externalAPI, "Apple 本地模型不可用（\(av.reason)）；使用已确认的外部 API")
        }
        return (.extractive, av.reason)
    }

    /// 异步回答：优先 FoundationModels，其次已确认的外部 API，最后抽取式兜底；
    /// 任何生成失败都自动降级到抽取式（不崩溃、不静默联网）。
    static func answerAsync(question: String, chunks: [DocumentChunk], topK: Int = 4,
                            config: ExternalAIConfig = ExternalAIConfigStore.load(),
                            externalAPIKey: String? = nil,
                            allowExternal: Bool = true,
                            onError: (@Sendable (String) -> Void)? = nil) async -> AIAnswer {
        let q = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else {
            return AIAnswer(question: question, answer: "请输入问题。", citations: [], engine: .extractive, grounded: false)
        }
        let hits = DocumentIndexer.semanticSearch(query: q, in: chunks, topK: topK)
        guard !hits.isEmpty else {
            return AIAnswer(question: question,
                            answer: "文档中未找到与「\(q)」相关的内容，无法回答该问题。",
                            citations: [], engine: .extractive, grounded: false)
        }
        let fallback = extractedAnswer(question: q, hits: hits)
        let prompt = AIAssistantPrompts.qaPrompt(question: q, hits: hits)

        // 1) FoundationModels 本地模型
        if availability().engine == .foundationModels {
            #if canImport(FoundationModels)
            if #available(macOS 26.0, *) {
                do {
                    let text = try await FoundationModelsBridge.generate(instructions: AIAssistantPrompts.qaInstructions,
                                                                        prompt: prompt)
                    return AIAnswer(question: q, answer: text, citations: fallback.citations,
                                    engine: .foundationModels, grounded: true)
                } catch {
                    onError?("本地模型生成失败，已降级：\(error.localizedDescription)")
                }
            }
            #endif
        }
        // 2) 外部 API（必须开启 + 已确认上传 + Key 就绪）
        if allowExternal && ExternalAIUploadGate.isReady(config: config, hasAPIKey: externalAPIKey != nil || ExternalAIConfigStore.hasAPIKey()),
           let key = externalAPIKey ?? ExternalAIConfigStore.apiKey() {
            do {
                let text = try await ExternalAIClient.chat(config: config, apiKey: key,
                                                           system: AIAssistantPrompts.qaInstructions,
                                                           user: prompt, temperature: 0.2)
                return AIAnswer(question: q, answer: text, citations: fallback.citations,
                                engine: .externalAPI, grounded: true)
            } catch {
                onError?("外部 API 调用失败，已降级为本地抽取式：\(error.localizedDescription)")
            }
        }
        // 3) 抽取式兜底
        return fallback
    }

    /// 将回答中引用的页码片段抽取为 citation（抽取式兜底共用）。
    private static func extractedAnswer(question q: String, hits: [RetrievalHit]) -> AIAnswer {
        let terms = Set(DocumentIndexer.tokenize(q))
        var bestSentences: [(sentence: String, score: Double, chunk: DocumentChunk)] = []
        for h in hits {
            let sentences = h.chunk.text.split(whereSeparator: { ".。!！?？\n".contains($0) }).map { String($0).trimmingCharacters(in: .whitespaces) }
            for s in sentences where s.count >= 4 {
                let sTokens = Set(DocumentIndexer.tokenize(s))
                let overlap = Double(terms.intersection(sTokens).count)
                let norm = overlap / Double(max(1, terms.count))
                if norm > 0 { bestSentences.append((s, norm + h.score * 0.02, h.chunk)) }
            }
        }
        if bestSentences.isEmpty {
            if let h = hits.first {
                let cite = AIAnswer.Citation(pageIndex: h.chunk.pageIndex, snippet: h.snippet)
                return AIAnswer(question: q,
                                answer: "文档中未找到能够直接回答该问题的句子；最相关内容（第 \(h.chunk.pageIndex + 1) 页）：\(h.snippet)",
                                citations: [cite], engine: .extractive, grounded: false)
            }
            return AIAnswer(question: q, answer: "文档中未找到相关内容，无法回答。", citations: [], engine: .extractive, grounded: false)
        }
        bestSentences.sort { $0.score > $1.score }
        let picked = Array(bestSentences.prefix(3))
        let answerText = picked.map { $0.sentence }.joined(separator: " ")
        var seenPages = Set<Int>()
        var citations: [AIAnswer.Citation] = []
        for p in picked where !seenPages.contains(p.chunk.pageIndex) {
            seenPages.insert(p.chunk.pageIndex)
            citations.append(.init(pageIndex: p.chunk.pageIndex, snippet: String(p.chunk.text.prefix(160))))
        }
        return AIAnswer(question: q, answer: answerText, citations: citations, engine: .extractive, grounded: true)
    }

    /// 异步长文档总结：章节摘要 + 全文摘要，优先本地模型 / 已确认外部 API，失败自动降级抽取式。
    static func summarizeAsync(chunks: [DocumentChunk], maxSections: Int = 12,
                               config: ExternalAIConfig = ExternalAIConfigStore.load(),
                               externalAPIKey: String? = nil,
                               allowExternal: Bool = true,
                               onError: (@Sendable (String) -> Void)? = nil) async -> AISummary {
        let baseline = summarize(chunks: chunks, maxSections: maxSections)
        let useFM = availability().engine == .foundationModels
        let key = externalAPIKey ?? ExternalAIConfigStore.apiKey()
        let useExternal = allowExternal && ExternalAIUploadGate.isReady(config: config, hasAPIKey: key != nil)
        guard useFM || useExternal else { return baseline }

        var sections: [AISummary.SectionSummary] = []
        var generatedBy: AIEngineKind?
        for sec in baseline.sections {
            // 找到对应章节文本（按 heading 匹配 chunk）
            let text = chunks.filter { $0.heading == sec.heading && $0.text != $0.heading }
                .map { $0.text }.joined(separator: "\n")
            let promptText = AIAssistantPrompts.truncate(text.isEmpty ? sec.summary : text, maxChars: 2400)
            var summaryText: String?
            if useFM {
                #if canImport(FoundationModels)
                if #available(macOS 26.0, *) {
                    do {
                        summaryText = try await FoundationModelsBridge.generate(
                            instructions: AIAssistantPrompts.summaryInstructions,
                            prompt: AIAssistantPrompts.sectionPrompt(heading: sec.heading, text: promptText))
                        if summaryText != nil { generatedBy = .foundationModels }
                    } catch { onError?("本地模型章节摘要失败：\(error.localizedDescription)") }
                }
                #endif
            }
            if summaryText == nil, useExternal, let key {
                do {
                    summaryText = try await ExternalAIClient.chat(
                        config: config, apiKey: key, system: AIAssistantPrompts.summaryInstructions,
                        user: AIAssistantPrompts.sectionPrompt(heading: sec.heading, text: promptText),
                        temperature: 0.2, maxTokens: 256)
                    if summaryText != nil, generatedBy == nil { generatedBy = .externalAPI }
                } catch { onError?("外部 API 章节摘要失败：\(error.localizedDescription)") }
            }
            var updated = sec
            if let s = summaryText, !s.isEmpty { updated.summary = s }
            sections.append(updated)
        }
        var abstract = baseline.abstract
        let joined = sections.map { "\($0.heading)：\($0.summary)" }.joined(separator: "\n")
        let promptText = AIAssistantPrompts.truncate(joined.isEmpty ? chunks.map { $0.text }.joined(separator: " ") : joined, maxChars: 2400)
        var abstractText: String?
        if useFM {
            #if canImport(FoundationModels)
            if #available(macOS 26.0, *) {
                do {
                    abstractText = try await FoundationModelsBridge.generate(
                        instructions: AIAssistantPrompts.summaryInstructions,
                        prompt: AIAssistantPrompts.summaryPrompt(text: promptText, maxChars: 240))
                } catch { onError?("本地模型全文摘要失败：\(error.localizedDescription)") }
            }
            #endif
        }
        if abstractText == nil, useExternal, let key {
            do {
                abstractText = try await ExternalAIClient.chat(
                    config: config, apiKey: key, system: AIAssistantPrompts.summaryInstructions,
                    user: AIAssistantPrompts.summaryPrompt(text: promptText, maxChars: 240),
                    temperature: 0.2, maxTokens: 256)
                if abstractText != nil, generatedBy == nil { generatedBy = .externalAPI }
            } catch { onError?("外部 API 全文摘要失败：\(error.localizedDescription)") }
        }
        if let a = abstractText, !a.isEmpty { abstract = a }
        // 按实际成功生成内容的引擎标注；全部失败则保持 extractive
        let changed = abstract != baseline.abstract || zip(sections, baseline.sections).contains { $0.summary != $1.summary }
        let usedEngine: AIEngineKind? = changed ? generatedBy : nil
        return AISummary(title: baseline.title, abstract: abstract, sections: sections,
                         engine: usedEngine ?? .extractive)
    }
}

// MARK: - FoundationModels 可选隔离桥接

#if canImport(FoundationModels)
@available(macOS 26.0, *)
enum FoundationModelsBridge {
    static func systemAvailability() -> (available: Bool, reason: String) {
        let model = SystemLanguageModel.default
        switch model.availability {
        case .available: return (true, "可用")
        case .unavailable(let reason):
            switch reason {
            case .deviceNotEligible: return (false, "设备不支持")
            case .appleIntelligenceNotEnabled: return (false, "Apple Intelligence 未开启")
            case .modelNotReady: return (false, "模型尚未就绪")
            @unknown default: return (false, "模型不可用")
            }
        }
    }

    /// 真正调用设备端 LanguageModelSession 生成文本（零上传、全程离线）。
    /// - 每次调用新建 session，配置低温度以减少幻觉；失败（超上下文/速率限制等）抛出由上层降级。
    static func generate(instructions: String, prompt: String, temperature: Double = 0.2) async throws -> String {
        let session = LanguageModelSession(instructions: instructions)
        var options = GenerationOptions(temperature: temperature)
        options.maximumResponseTokens = 512
        let response = try await session.respond(to: prompt, options: options)
        let text = response.content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw ExternalAIError.emptyResponse }
        return text
    }
}
#endif


