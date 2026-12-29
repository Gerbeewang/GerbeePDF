// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
import Foundation
import PDFCoreKit
import PDFKit
import NaturalLanguage
import CoreGraphics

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

// AIEngineKind 定义在 AIEngineRouter.swift（localLLM / externalAPI；extractive 仅作内部兜底）。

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
    /// 是否为调用失败返回的错误消息（非正常模型回答）。
    public var isError: Bool

    public struct Citation: Codable, Sendable, Equatable {
        public var pageIndex: Int
        public var snippet: String
        public init(pageIndex: Int, snippet: String) { self.pageIndex = pageIndex; self.snippet = snippet }
    }

    public init(question: String, answer: String, citations: [Citation],
                engine: AIEngineKind, grounded: Bool, isError: Bool = false) {
        self.question = question
        self.answer = answer
        self.citations = citations
        self.engine = engine
        self.grounded = grounded
        self.isError = isError
    }

    enum CodingKeys: String, CodingKey { case question, answer, citations, engine, grounded, isError }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        question = try c.decode(String.self, forKey: .question)
        answer = try c.decode(String.self, forKey: .answer)
        citations = try c.decode([Citation].self, forKey: .citations)
        engine = try c.decode(AIEngineKind.self, forKey: .engine)
        grounded = try c.decode(Bool.self, forKey: .grounded)
        isError = try c.decodeIfPresent(Bool.self, forKey: .isError) ?? false
    }
}

/// 文档摘要结果。
public struct AISummary: Codable, Sendable, Equatable {
    public var title: String
    public var abstract: String
    public var sections: [SectionSummary]
    public var engine: AIEngineKind
    /// 要点列表（大模型总结时生成；抽取式兜底时为空，UI 可回退到章节要点）
    public var keyPoints: [String] = []
    /// 总结调用失败时的明确错误原因（非空时表示本次调用失败，绝不用抽取式冒充）。
    public var errorMessage: String? = nil
    public struct SectionSummary: Codable, Sendable, Equatable {
        public var heading: String
        public var pageIndex: Int
        public var summary: String
        public var keyPoints: [String]
        /// 模型是否显式标注了页码（区分「真实第 1 页」与「未标注页码」）
        public var hasExplicitPage: Bool

        public init(heading: String, pageIndex: Int, summary: String, keyPoints: [String] = [], hasExplicitPage: Bool? = nil) {
            self.heading = heading
            self.pageIndex = pageIndex
            self.summary = summary
            self.keyPoints = keyPoints
            self.hasExplicitPage = hasExplicitPage ?? (pageIndex > 0)
        }
    }

    public init(title: String, abstract: String, sections: [SectionSummary],
                engine: AIEngineKind, keyPoints: [String] = [], errorMessage: String? = nil) {
        self.title = title
        self.abstract = abstract
        self.sections = sections
        self.engine = engine
        self.keyPoints = keyPoints
        self.errorMessage = errorMessage
    }

    enum CodingKeys: String, CodingKey { case title, abstract, sections, engine, keyPoints, errorMessage }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        title = try c.decode(String.self, forKey: .title)
        abstract = try c.decode(String.self, forKey: .abstract)
        sections = try c.decode([SectionSummary].self, forKey: .sections)
        engine = try c.decode(AIEngineKind.self, forKey: .engine)
        keyPoints = try c.decodeIfPresent([String].self, forKey: .keyPoints) ?? []
        errorMessage = try c.decodeIfPresent(String.self, forKey: .errorMessage)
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

/// AI 助手服务：
/// - 两种用户可见引擎：本地 GGUF 大模型（离线）与在线 API（OpenAI 兼容，需用户确认上传）；
/// - 两者都不可用或调用失败时，内部自动降级为本地抽取式兜底（不作为用户可选引擎）。
public enum AIAssistantService {

    /// 当前引擎可用性（兼容旧接口）：AI 助手仅使用「本地 GGUF 模型」与「在线 API」两种引擎；
    /// 只有两者都不可用时才由内部抽取式兜底，不再使用 Apple 设备端模型。
    public static func availability() -> AIAvailability {
        return AIAvailability(available: false,
                              reason: "请在 AI 助手中安装本地模型或切换到在线 API",
                              engine: .extractive)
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
        if !summary.keyPoints.isEmpty {
            out += "## 核心要点\n\n"
            for p in summary.keyPoints { out += "- \(p)\n" }
            out += "\n"
        }
        if !summary.sections.isEmpty {
            out += "## 分章概述\n\n"
        }
        for s in summary.sections {
            // 仅当模型显式标注了页码（或 pageIndex > 0）时输出页码，避免未标注时谎报「第 1 页」，
            // 同时不漏掉模型真实标注的「（第 1 页）」。
            let pageNote = (s.hasExplicitPage || s.pageIndex > 0) ? "（第 \(s.pageIndex + 1) 页）" : ""
            out += "### \(s.heading)\(pageNote)\n\n\(s.summary)\n\n"
            for p in s.keyPoints { out += "- \(p)\n" }
            if !s.keyPoints.isEmpty { out += "\n" }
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

// MARK: - 异步生成（本地 GGUF / Apple 设备端 → 在线 API → 抽取式兜底）

public extension AIAssistantService {

    /// 生成引擎选择与状态描述（兼容旧接口）。
    static func resolvedEngine(config: ExternalAIConfig = ExternalAIConfigStore.load()) -> (engine: AIEngineKind, reason: String) {
        if ExternalAIUploadGate.isReady(config: config, hasAPIKey: ExternalAIConfigStore.hasAPIKey()) {
            return (.externalAPI, "使用已确认的在线 API")
        }
        return (.extractive, "尚未安装本地模型或配置在线 API")
    }

    /// 异步回答：
    /// - 新路径（`owner`/`preference` 非空）：按用户在 AI 助手中的引擎选择（本地 GGUF / 在线 API / Apple 设备端）调用真实大模型；
    /// - 旧路径（兼容测试与旧调用）：优先 FoundationModels，其次已确认的外部 API，最后抽取式兜底；
    /// - 任何生成失败都会通过 `onError` 上报并自动降级到抽取式（不崩溃、不静默联网）。
    static func answerAsync(question: String, chunks: [DocumentChunk], topK: Int = 4,
                            config: ExternalAIConfig = ExternalAIConfigStore.load(),
                            externalAPIKey: String? = nil,
                            allowExternal: Bool = true,
                            preference: AIEnginePreference? = nil,
                            providerID: UUID? = nil,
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

        // 新路径：遵循用户明确选择的引擎（含本地 GGUF 大模型），失败报错后再尝试其他真实引擎，最终抽取式兜底
        if let preference {
            do {
                let result = try await AIEngineRouter.generate(
                    AIGenerateRequest(system: AIAssistantPrompts.qaInstructions,
                                      user: prompt, temperature: 0.2, maxTokens: 1024,
                                      providerID: providerID),
                    preference: preference, providerID: providerID, onError: onError)
                return AIAnswer(question: q, answer: result.text, citations: fallback.citations,
                                engine: result.engine, grounded: true)
            } catch {
                onError?(error.localizedDescription)
                return fallback
            }
        }

        // 兼容旧路径（无 preference 时）：已确认上传的外部 API → 抽取式兜底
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

    /// 旧版分章节摘要（按 chunks 的 heading 分组）：仅在线 API 增强或抽取式基线（兼容旧调用）。
    static func summarizeAsync(chunks: [DocumentChunk], maxSections: Int = 12,
                               config: ExternalAIConfig = ExternalAIConfigStore.load(),
                               externalAPIKey: String? = nil,
                               allowExternal: Bool = true,
                               onError: (@Sendable (String) -> Void)? = nil) async -> AISummary {
        let baseline = summarize(chunks: chunks, maxSections: maxSections)
        let key = externalAPIKey ?? ExternalAIConfigStore.apiKey()
        let useExternal = allowExternal && ExternalAIUploadGate.isReady(config: config, hasAPIKey: key != nil)
        guard useExternal, let key else { return baseline }

        var sections: [AISummary.SectionSummary] = []
        var generatedBy: AIEngineKind?
        for sec in baseline.sections {
            let text = chunks.filter { $0.heading == sec.heading && $0.text != $0.heading }
                .map { $0.text }.joined(separator: "\n")
            let promptText = AIAssistantPrompts.truncate(text.isEmpty ? sec.summary : text, maxChars: 2400)
            do {
                let summaryText = try await ExternalAIClient.chat(
                    config: config, apiKey: key, system: AIAssistantPrompts.summaryInstructions,
                    user: AIAssistantPrompts.sectionPrompt(heading: sec.heading, text: promptText),
                    temperature: 0.2, maxTokens: 256)
                var updated = sec
                if !summaryText.isEmpty { updated.summary = summaryText; generatedBy = .externalAPI }
                sections.append(updated)
            } catch {
                onError?("外部 API 章节摘要失败：\(error.localizedDescription)")
                sections.append(sec)
            }
        }
        var abstract = baseline.abstract
        let joined = sections.map { "\($0.heading)：\($0.summary)" }.joined(separator: "\n")
        let promptText = AIAssistantPrompts.truncate(joined.isEmpty ? chunks.map { $0.text }.joined(separator: " ") : joined, maxChars: 2400)
        do {
            let abstractText = try await ExternalAIClient.chat(
                config: config, apiKey: key, system: AIAssistantPrompts.summaryInstructions,
                user: AIAssistantPrompts.summaryPrompt(text: promptText, maxChars: 240),
                temperature: 0.2, maxTokens: 256)
            if !abstractText.isEmpty { abstract = abstractText; if generatedBy == nil { generatedBy = .externalAPI } }
        } catch {
            onError?("外部 API 全文摘要失败：\(error.localizedDescription)")
        }
        return AISummary(title: baseline.title, abstract: abstract, sections: sections,
                         engine: generatedBy ?? .extractive, keyPoints: baseline.keyPoints)
    }

    // MARK: - 新：把整份 PDF 文本喂给大模型（本地 GGUF / 在线 API / Apple 设备端）

    /// 把任意长文本按长度切成不超过 `maxChars` 的块（优先在换行处切，避免截断句子）。
    static func splitIntoChunks(_ text: String, maxChars: Int) -> [String] {
        guard maxChars > 200, text.count > maxChars else { return [text] }
        var chunks: [String] = []
        var current = ""
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let lineStr = String(line)
            if current.count + lineStr.count + 1 > maxChars, !current.isEmpty {
                chunks.append(current)
                current = ""
            }
            if lineStr.count > maxChars {
                // 超长单行：按字符切
                var rest = lineStr
                while rest.count > maxChars {
                    let end = rest.index(rest.startIndex, offsetBy: maxChars)
                    chunks.append(String(rest[..<end]))
                    rest = String(rest[end...])
                }
                current += rest
            } else {
                current += (current.isEmpty ? "" : "\n") + lineStr
            }
        }
        if !current.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { chunks.append(current) }
        return chunks.isEmpty ? [text] : chunks
    }

    /// 把已生成的分段摘要按 `maxChars` 分组（每组不超过预算），供超长文档做多轮汇总。
    /// 分段本身若已超预算，会被单独成组并由调用方截断，避免整份汇总超出模型上下文。
    static func groupPartials(_ partials: [String], maxChars: Int) -> [[String]] {
        guard maxChars > 0 else { return [partials] }
        var groups: [[String]] = []
        var current: [String] = []
        var currentChars = 0
        for partial in partials {
            let size = partial.count + 2
            if !current.isEmpty, currentChars + size > maxChars {
                groups.append(current)
                current = []
                currentChars = 0
            }
            current.append(partial)
            currentChars += size
        }
        if !current.isEmpty { groups.append(current) }
        return groups
    }

    /// 多轮汇总分段摘要：若一次性汇总仍超出模型上下文预算，则先按组压缩再合并，
    /// 保证任意长度文档的最终汇总都不会超过上下文（否则 LLMHelper 会直接拒绝请求）。
    /// - Returns: 压缩后的分段摘要列表（长度已保证可一次性汇总）。
    static func reducePartials(_ partials: [String], maxChars: Int, maxTokensPerRound: Int,
                              providerID: UUID?,
                              generate: (AIGenerateRequest) async throws -> AIGenerateResult,
                              onProgress: (@Sendable (String) -> Void)?) async throws -> [String] {
        var current = partials
        var round = 0
        // 最多 4 轮压缩；每轮至少把段数减半，防止极端输入下无限循环。
        while current.count > 1, joinedPartialsCount(current) > maxChars, round < 4 {
            round += 1
            let groups = groupPartials(current, maxChars: maxChars)
            guard groups.count > 1 else { break }
            onProgress?("文档较长，正在压缩中间摘要（第 \(round) 轮）…")
            var reduced: [String] = []
            for (gi, group) in groups.enumerated() {
                try Task.checkCancellation()
                if group.count == 1 {
                    // 单段已超预算：截断保留开头，避免整段被模型拒绝。
                    let text = group[0]
                    reduced.append(text.count > maxChars ? String(text.prefix(maxChars)) : text)
                    continue
                }
                let r = try await generate(AIGenerateRequest(
                    system: LLMPrompts.system,
                    user: LLMPrompts.chunkSummaryPrompt(heading: "分段摘要（第 \(round) 轮 · 第 \(gi + 1) 组）",
                                                       text: group.joined(separator: "\n\n")),
                    temperature: 0.2, maxTokens: maxTokensPerRound, providerID: providerID))
                reduced.append("【第 \(gi + 1) 组】\n" + r.text)
            }
            current = reduced
        }
        // 兜底：若仍超预算（单段超大等极端情况），逐段截断到预算内。
        if joinedPartialsCount(current) > maxChars {
            current = current.map { $0.count > maxChars ? String($0.prefix(maxChars)) : $0 }
            if joinedPartialsCount(current) > maxChars {
                // 多段仍然超限：只保留前若干段，保证请求一定能发出。
                var kept: [String] = []
                var total = 0
                for part in current {
                    if total + part.count + 2 > maxChars { break }
                    kept.append(part)
                    total += part.count + 2
                }
                current = kept.isEmpty ? [String(current[0].prefix(maxChars))] : kept
            }
        }
        return current
    }

    /// 汇总后分段摘要的字符总量（含分隔符）。
    private static func joinedPartialsCount(_ partials: [String]) -> Int {
        partials.reduce(0) { $0 + $1.count + 2 }
    }

    /// 面向大模型的总结提示词（要求真正的理解型摘要、分章节、要点）。
    enum LLMPrompts {
        public static let system = """
        你是一名严谨的中文文档分析师。请完全基于用户提供的文档内容作答，不编造原文没有的信息。
        输出使用 Markdown，语言与原文保持一致（中文文档用中文）。
        """

        public static func chunkSummaryPrompt(heading: String, text: String) -> String {
            """
            以下是文档《\(heading)》的一部分内容，请提炼其核心信息，保留关键数字、结论与事实（不要泛泛而谈）：
            
            \(text)
            """
        }

        public static func finalSummaryPrompt(title: String, pageCount: Int, partialSummaries: [String],
                                             totalChars: Int, incompleteParts: [Int] = []) -> String {
            let joined = partialSummaries.joined(separator: "\n\n")
            // 有失败分块时必须如实告知模型，避免它按「完整文档」编出看似完整的假总结。
            let coverageNote = incompleteParts.isEmpty
                ? ""
                : "\n\n⚠️ 注意：文档第 \(incompleteParts.map(String.init).joined(separator: "、")) 部分未能成功总结，以下内容不覆盖全文。请在「一句话总结」末尾明确注明「本总结未覆盖全文」。"
            return """
            文档标题：\(title)（共 \(pageCount) 页，约 \(totalChars) 字）

            以下是按顺序整理的文档各部分摘要：

            \(joined)\(coverageNote)

            请据此生成一份完整的中文总结，严格按以下 Markdown 结构输出：
            
            ## 一句话总结
            （一句话概括整份文档）
            
            ## 核心要点
            - （3~6 条要点，每条一句话，保留关键数据）
            
            ## 分章概述
            ### 章节标题（第N页）
            （该章节 1~2 句话概述；按文档原有逻辑分 3~6 个章节；标题末尾必须用（第N页）标注该章起始页码，页码取自原文的【第 N 页】标记）
            
            ## 结论 / 建议
            （若有明确的结论、风险或建议则列出；没有则写「文档未提供明确结论」）
            """
        }

        public static func summaryPrompt(fullText: String, maxChars: Int = 4000) -> String {
            """
            以下是整份文档的文本内容，请生成完整总结，严格按以下 Markdown 结构输出：
            
            ## 一句话总结
            （一句话概括整份文档）
            
            ## 核心要点
            - （3~6 条要点，保留关键数据）
            
            ## 分章概述
            ### 章节标题（第N页）
            （1~2 句话概述；标题末尾必须用（第N页）标注该章起始页码，页码取自原文的【第 N 页】标记）
            
            ## 结论 / 建议
            （没有则写「文档未提供明确结论」）
            
            文档内容：
            \(fullText)
            """
        }

        public static func qaSystemPrompt() -> String {
            """
            你是专业的 PDF 文档助手。请完全基于用户提供的文档内容（包括正文、表格、图表和图片），严格按照用户的提示词和要求作答（支持问答、总结、翻译、改写、提取信息、对比分析等任意指令）。
            要求：
            1. 忠实于文档内容，不编造原文没有的事实或数据；
            2. 引用具体文档依据时尽量标注页码（格式如 [第2页]）；
            3. 若用户询问的内容在文档中确实不存在，直接说明「文档中未找到相关内容」；
            4. 使用与用户提示词一致的语言清晰作答。
            """
        }

        public static func pdfDirectQASystemPrompt() -> String {
            """
            你是专业的 PDF 文档助手。用户已将 PDF 原件直接随消息附带给你，请直接阅读这份 PDF 中的全部内容（包括正文、表格、图表与扫描图片），严格按照用户的提示词和要求作答。
            要求：
            1. 忠实于 PDF 文档内容，不编造原文没有的事实或数据；
            2. 引用具体文档依据时尽量标注页码（格式如 [第2页]）；
            3. 若文档中没有相关信息，直接说明；
            4. 使用与用户提示词一致的语言清晰作答。
            """
        }

        public static func pdfDirectSummaryPrompt(title: String, pageCount: Int) -> String {
            """
            请直接阅读随消息附带的 PDF 文档《\(title)》（共 \(pageCount) 页），生成完整准确的总结，严格按以下 Markdown 结构输出：

            ## 一句话总结
            （一句话概括整份文档）

            ## 核心要点
            - （3~6 条要点，保留关键数据与结论）

            ## 分章概述
            ### 章节标题（第N页）
            （1~2 句话概述；标题末尾尽量用（第N页）标注该章起始页码）

            ## 结论 / 建议
            （没有则写「文档未提供明确结论」）
            """
        }

        public static func qaPrompt(question: String, context: String) -> String {
            """
            文档内容（按页标注）：
            \(context)
            
            用户要求 / 问题：\(question)
            """
        }
    }

    /// 新的全文总结：把 PDF 原件（在线 API 优先）或文档全文喂给真实大模型（本地 GGUF / 在线 API）；
    /// 调用失败时明确返回错误（`errorMessage`），不再静默降级为本地抽取式兜底。
    static func summarizeDocumentAsync(text: String, title: String, pageCount: Int,
                                       preference: AIEnginePreference,
                                       providerID: UUID? = nil,
                                       pdfAttachment: AIPDFAttachment? = nil,
                                       scanImages: [(pageIndex: Int, jpeg: Data)] = [],
                                       onError: (@Sendable (String) -> Void)? = nil,
                                       onProgress: (@Sendable (String) -> Void)? = nil,
                                       onFileUploadUnsupported: (@Sendable () -> Void)? = nil,
                                       onVisionUnsupported: (@Sendable () -> Void)? = nil) async -> AISummary {
        let targetEngine: AIEngineKind = preference == .api ? .externalAPI : .localLLM
        let normalized = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let usePDFDirect = preference == .api && pdfAttachment != nil
        let useImages = preference == .api && !scanImages.isEmpty
        guard usePDFDirect || !normalized.isEmpty || useImages else {
            let msg = "文档没有可用的文字内容"
            onError?(msg)
            return AISummary(title: title, abstract: "", sections: [], engine: targetEngine, keyPoints: [], errorMessage: msg)
        }
        let emptyFallback = AISummary(title: title, abstract: "", sections: [], engine: targetEngine, keyPoints: [])

        // 1) 在线 API 优先直接上传 PDF 原件让服务商模型直接阅读
        if usePDFDirect, let pdf = pdfAttachment {
            do {
                onProgress?("正在上传 PDF 原件给在线 API 生成总结…")
                let r = try await AIEngineRouter.generate(
                    AIGenerateRequest(system: LLMPrompts.system,
                                      user: LLMPrompts.pdfDirectSummaryPrompt(title: title, pageCount: pageCount),
                                      pdfAttachment: pdf,
                                      temperature: 0.2, maxTokens: 4096, providerID: providerID),
                    preference: .api, providerID: providerID, onError: onError)
                return parseModelSummary(r.text, title: title, pageCount: pageCount, engine: r.engine, fallback: emptyFallback)
            } catch let e as AIEngineError {
                if case .apiFileUploadUnsupported = e {
                    onFileUploadUnsupported?()
                    // 若调用方已提供提取文本/扫描图，直接继续走下面的文本/图片 API 路径；否则返回让上层补提文字后重试
                    if normalized.isEmpty && !useImages {
                        return AISummary(title: title, abstract: "", sections: [], engine: .externalAPI, keyPoints: [], errorMessage: e.localizedDescription)
                    }
                    onProgress?("该 API 不支持直接上传 PDF 原件，已自动改为发送完整文档内容…")
                } else {
                    onError?(e.localizedDescription)
                    return AISummary(title: title, abstract: "", sections: [], engine: .externalAPI, keyPoints: [], errorMessage: e.localizedDescription)
                }
            } catch {
                if error is CancellationError {
                    return AISummary(title: title, abstract: "", sections: [], engine: .externalAPI, keyPoints: [], errorMessage: "已取消")
                }
                onError?(error.localizedDescription)
                return AISummary(title: title, abstract: "", sections: [], engine: .externalAPI, keyPoints: [], errorMessage: error.localizedDescription)
            }
        }

        // 2) 纯扫描 / 含扫描页 + 在线 API 直传图片（免本地 OCR）
        if useImages {
            do {
                let batchSize = 6
                let sortedImgs = scanImages.sorted { $0.pageIndex < $1.pageIndex }
                var partials: [String] = []
                var usedEngine: AIEngineKind = .externalAPI
                if !normalized.isEmpty && sortedImgs.count <= batchSize {
                    onProgress?("正在把文字与 \(sortedImgs.count) 页扫描图直传 API 生成总结…")
                    let imgLabels = sortedImgs.map { "第 \($0.pageIndex + 1) 页" }.joined(separator: "、")
                    let userPrompt = LLMPrompts.summaryPrompt(fullText: normalized + "\n\n（另附以下扫描页图片，请直接阅读图片内容并合并入总结：\(imgLabels)）")
                    let r = try await AIEngineRouter.generate(
                        AIGenerateRequest(system: LLMPrompts.system, user: userPrompt,
                                          images: sortedImgs.map(\.jpeg),
                                          temperature: 0.2, maxTokens: 4096, providerID: providerID),
                        preference: .api, providerID: providerID, onError: onError)
                    return parseModelSummary(r.text, title: title, pageCount: pageCount, engine: r.engine, fallback: emptyFallback)
                }
                if !normalized.isEmpty {
                    let textChunks = splitIntoChunks(normalized, maxChars: 24000)
                    for (i, ch) in textChunks.enumerated() {
                        try Task.checkCancellation()
                        onProgress?("正在总结文本部分 \(i + 1)/\(textChunks.count)…")
                        let r = try await AIEngineRouter.generate(
                            AIGenerateRequest(system: LLMPrompts.system,
                                              user: LLMPrompts.chunkSummaryPrompt(heading: "\(title)（文本第 \(i + 1) 部分）", text: ch),
                                              temperature: 0.2, maxTokens: 1200, providerID: providerID),
                            preference: .api, providerID: providerID)
                        partials.append("【文本第 \(i + 1) 部分】\n" + r.text)
                        usedEngine = r.engine
                    }
                }
                let batches = stride(from: 0, to: sortedImgs.count, by: batchSize).map {
                    Array(sortedImgs[$0..<min($0 + batchSize, sortedImgs.count)])
                }
                for (bi, batch) in batches.enumerated() {
                    try Task.checkCancellation()
                    let pageLabel = batch.map { "第 \($0.pageIndex + 1) 页" }.joined(separator: "、")
                    onProgress?("正在直传图片给 API 总结 \(bi + 1)/\(batches.count)（\(pageLabel)）…")
                    let prompt = "以下是文档《\(title)》的扫描页图片（按顺序对应：\(pageLabel)）。请直接阅读图片中的全部文字与表格，提炼核心信息并保留关键数字、结论与页码标记【第 N 页】："
                    let r = try await AIEngineRouter.generate(
                        AIGenerateRequest(system: LLMPrompts.system, user: prompt,
                                          images: batch.map(\.jpeg),
                                          temperature: 0.2, maxTokens: 1600, providerID: providerID),
                        preference: .api, providerID: providerID)
                    partials.append("【扫描页 \(pageLabel)】\n" + r.text)
                    usedEngine = r.engine
                }
                guard !partials.isEmpty else { throw AIEngineError.emptyResponse }
                let reduced = try await reducePartials(
                    partials, maxChars: 24000, maxTokensPerRound: 1200, providerID: providerID,
                    generate: { req in
                        try await AIEngineRouter.generate(req, preference: .api, providerID: providerID)
                    }, onProgress: onProgress)
                onProgress?("正在汇总全文…")
                let final = try await AIEngineRouter.generate(
                    AIGenerateRequest(system: LLMPrompts.system,
                                      user: LLMPrompts.finalSummaryPrompt(title: title, pageCount: pageCount,
                                                                          partialSummaries: reduced,
                                                                          totalChars: max(normalized.count, sortedImgs.count * 800)),
                                      temperature: 0.2, maxTokens: 4096, providerID: providerID),
                    preference: .api, providerID: providerID, onError: onError)
                usedEngine = final.engine
                return parseModelSummary(final.text, title: title, pageCount: pageCount, engine: usedEngine, fallback: emptyFallback)
            } catch let e as AIEngineError {
                if case .apiVisionUnsupported = e {
                    onVisionUnsupported?()
                    onError?(e.localizedDescription)
                    return AISummary(title: title, abstract: "", sections: [], engine: .externalAPI, keyPoints: [], errorMessage: e.localizedDescription)
                }
                onError?(e.localizedDescription)
                return AISummary(title: title, abstract: "", sections: [], engine: .externalAPI, keyPoints: [], errorMessage: e.localizedDescription)
            } catch {
                if error is CancellationError {
                    return AISummary(title: title, abstract: "", sections: [], engine: .externalAPI, keyPoints: [], errorMessage: "已取消")
                }
                onError?(error.localizedDescription)
                return AISummary(title: title, abstract: "", sections: [], engine: .externalAPI, keyPoints: [], errorMessage: error.localizedDescription)
            }
        }

        // 模型上下文预算：本地模型按设置上下文，在线 API 给更大的单次文本窗口（减少不必要分块）
        var singleShotBudget = 60000
        var chunkBudget = 30000
        // 最终汇总输入预算（分段摘要拼接后的上限）。必须小于单次预算，否则长文档汇总会被模型拒绝。
        var finalAggregateBudget = 30000
        if preference == .local {
            let ctx = await MainActor.run { LocalLLMService.shared.contextLength }
            // 留出输出 token 与提示词开销（中文约 1.5~2 字符/token，保守按 2 字节估计）
            singleShotBudget = max(2000, min(12000, ctx * 2 - 3000))
            chunkBudget = max(1500, min(4500, singleShotBudget / 3))
            // 汇总轮还要给 2000 输出 token 留位置，预算取单次预算的一半。
            finalAggregateBudget = max(1000, singleShotBudget / 2)
        } else {
            finalAggregateBudget = max(8000, singleShotBudget / 2)
        }

        let chunks = splitIntoChunks(normalized, maxChars: chunkBudget)
        var usedEngine: AIEngineKind?
        do {
            var partials: [String] = []
            var lastError: Error?
            if normalized.count <= singleShotBudget || chunks.count == 1 {
                onProgress?("正在生成总结…")
                let result = try await AIEngineRouter.generate(
                    AIGenerateRequest(system: LLMPrompts.system,
                                      user: LLMPrompts.summaryPrompt(fullText: normalized),
                                      temperature: 0.2, maxTokens: preference == .api ? 4096 : 1800, providerID: providerID),
                    preference: preference, providerID: providerID, onError: onError)
                usedEngine = result.engine
                return parseModelSummary(result.text, title: title, pageCount: pageCount, engine: result.engine, fallback: emptyFallback)
            }
            // 长文档：先分块提炼，再汇总
            var failedChunks: [Int] = []
            for (i, chunk) in chunks.enumerated() {
                try Task.checkCancellation()
                onProgress?("正在分块总结 \(i + 1)/\(chunks.count)…")
                do {
                    let r = try await AIEngineRouter.generate(
                        AIGenerateRequest(system: LLMPrompts.system,
                                          user: LLMPrompts.chunkSummaryPrompt(heading: "\(title)（第 \(i + 1) 部分）", text: chunk),
                                          temperature: 0.2, maxTokens: preference == .api ? 1200 : 900, providerID: providerID),
                        preference: preference, providerID: providerID)
                    partials.append("【第 \(i + 1) 部分】\n" + r.text)
                    usedEngine = r.engine
                } catch {
                    lastError = error
                    if error is CancellationError { throw error }
                    onError?(error.localizedDescription)
                    // 记录失败块后继续：单块失败不应让整篇总结只覆盖开头几段。
                    failedChunks.append(i + 1)
                }
            }
            guard !partials.isEmpty else { throw lastError ?? AIEngineError.emptyResponse }
            // 失败块过半时放弃：宁可不输出，也不把残缺内容伪装成「全文总结」。
            guard failedChunks.count * 2 <= chunks.count else {
                let errMsg = "分块总结失败 \(failedChunks.count)/\(chunks.count) 块（第 \(failedChunks.map(String.init).joined(separator: "、")) 部分），已放弃生成全文总结"
                throw preference == .api ? AIEngineError.apiFailed(errMsg) : AIEngineError.localModelFailed(errMsg)
            }
            if !failedChunks.isEmpty {
                onError?("注意：第 \(failedChunks.map(String.init).joined(separator: "、")) 部分总结失败，以下总结未覆盖全文")
            }
            // 分段摘要总量可能远超上下文（长文档），先多轮压缩到预算内再汇总。
            let reduced = try await reducePartials(
                partials, maxChars: finalAggregateBudget, maxTokensPerRound: 900, providerID: providerID,
                generate: { req in
                    try await AIEngineRouter.generate(req, preference: preference, providerID: providerID)
                }, onProgress: onProgress)
            onProgress?("正在汇总全文…")
            // 有失败块时不得按完整页数/字数告知模型，否则会生成看似完整的假总结。
            let final = try await AIEngineRouter.generate(
                AIGenerateRequest(system: LLMPrompts.system,
                                  user: LLMPrompts.finalSummaryPrompt(title: title, pageCount: pageCount,
                                                                      partialSummaries: reduced, totalChars: normalized.count,
                                                                      incompleteParts: failedChunks),
                                  temperature: 0.2, maxTokens: preference == .api ? 4096 : 2000, providerID: providerID),
                preference: preference, providerID: providerID, onError: onError)
            usedEngine = final.engine
            return parseModelSummary(final.text, title: title, pageCount: pageCount, engine: final.engine, fallback: emptyFallback)
        } catch {
            if error is CancellationError {
                return AISummary(title: title, abstract: "", sections: [], engine: targetEngine, keyPoints: [], errorMessage: "已取消")
            }
            if usedEngine == nil { onError?(error.localizedDescription) }
            return AISummary(title: title, abstract: "", sections: [], engine: targetEngine, keyPoints: [], errorMessage: error.localizedDescription)
        }
    }

    /// 把大模型输出的 Markdown 总结解析为 AISummary（一句话总结 / 核心要点 / 分章概述）。
    static func parseModelSummary(_ raw: String, title: String, pageCount: Int,
                                  engine: AIEngineKind, fallback: AISummary) -> AISummary {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return fallback }
        var abstract = ""
        var keyPoints: [String] = []
        var sections: [AISummary.SectionSummary] = []
        var mode = 0 // 0 前言 1 一句话总结 2 核心要点 3 分章概述 4 结论
        var currentHeading = ""
        var currentBody = ""
        var currentPage = 0
        var currentHasPage = false
        var conclusion = ""

        /// 从「### 标题（第N页）」「### 标题 [pN]」「### 标题 第 N 页」里抽出页码，
        /// 并把页码从标题中剥离。解析不到时返回 nil（调用方保持 0 且 hasExplicitPage = false）。
        func parseHeadingPage(_ raw: String) -> (heading: String, page: Int?) {
            let pattern = try? NSRegularExpression(
                pattern: #"[（(]\s*(?:第\s*(\d+)\s*页|p(\d+))\s*[）)]|\[\s*(?:第\s*(\d+)\s*页|p(\d+))\s*\]|第\s*(\d+)\s*页"#)
            let ns = raw as NSString
            guard let m = pattern?.firstMatch(in: raw, range: NSRange(location: 0, length: ns.length)) else {
                return (raw, nil)
            }
            var page: Int?
            for g in 1...5 {
                let r = m.range(at: g)
                if r.location != NSNotFound, let n = Int(ns.substring(with: r)), n > 0 {
                    page = n
                    break
                }
            }
            let cleaned = raw.replacingOccurrences(of: ns.substring(with: m.range), with: "")
                .trimmingCharacters(in: .whitespaces)
            return (cleaned.isEmpty ? raw : cleaned, page)
        }

        func flushSection() {
            let body = currentBody.trimmingCharacters(in: .whitespacesAndNewlines)
            if !currentHeading.isEmpty || !body.isEmpty {
                sections.append(.init(heading: currentHeading.isEmpty ? "概述" : currentHeading,
                                      pageIndex: currentPage, summary: body, keyPoints: [],
                                      hasExplicitPage: currentHasPage))
            }
            currentHeading = ""
            currentBody = ""
            currentPage = 0
            currentHasPage = false
        }

        for rawLine in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = String(rawLine).trimmingCharacters(in: .whitespaces)
            if line.isEmpty { continue }
            let lower = line.lowercased()
            if line.hasPrefix("## ") {
                flushSection()
                let h = String(line.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                if h.contains("一句话") || lower.contains("summary") { mode = 1 }
                else if h.contains("要点") || h.contains("核心") || lower.contains("key point") || lower.contains("highlights") { mode = 2 }
                else if h.contains("分章") || h.contains("章节") || h.contains("概述") || lower.contains("section") || lower.contains("outline") { mode = 3 }
                else if h.contains("结论") || h.contains("建议") || lower.contains("conclusion") || lower.contains("recommend") {
                    mode = 4; conclusion = ""
                } else {
                    mode = 3
                    let parsed = parseHeadingPage(h)
                    currentHeading = parsed.heading
                    currentHasPage = parsed.page != nil
                    currentPage = max(0, (parsed.page ?? 1) - 1)
                }
                continue
            }
            if line.hasPrefix("### ") {
                if mode == 3 { flushSection() }
                let parsed = parseHeadingPage(String(line.dropFirst(4)).trimmingCharacters(in: .whitespaces))
                currentHeading = parsed.heading
                currentHasPage = parsed.page != nil
                currentPage = max(0, (parsed.page ?? 1) - 1)
                currentBody = ""
                mode = 3
                continue
            }
            switch mode {
            case 1:
                abstract += (abstract.isEmpty ? "" : " ") + line
            case 2:
                let cleaned = line.hasPrefix("- ") ? String(line.dropFirst(2)) : (line.hasPrefix("* ") ? String(line.dropFirst(2)) : line)
                if !cleaned.isEmpty { keyPoints.append(cleaned) }
            case 3:
                currentBody += (currentBody.isEmpty ? "" : "\n") + line
            case 4:
                conclusion += line + "\n"
            default:
                if abstract.isEmpty { abstract = line } else { keyPoints.append(line) }
            }
        }
        flushSection()
        if !conclusion.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            sections.append(.init(heading: "结论 / 建议", pageIndex: 0,
                                  summary: conclusion.trimmingCharacters(in: .whitespacesAndNewlines), keyPoints: []))
        }
        // 如果模型没有按结构输出：把全文作为 abstract，抽取式章节作为 sections 兜底
        if abstract.isEmpty && keyPoints.isEmpty && sections.isEmpty {
            return AISummary(title: title, abstract: text, sections: fallback.sections, engine: engine, keyPoints: [])
        }
        if abstract.isEmpty { abstract = text.replacingOccurrences(of: "\n", with: " ").prefix(240).description }
        return AISummary(title: title, abstract: abstract, sections: sections, engine: engine, keyPoints: keyPoints)
    }

    /// 面向大模型的全文问答：在线 API 优先直接上传 PDF 原件，若服务商不支持则发送完整文档文本或扫描页图片；
    /// 调用失败时直接返回明确错误（`isError = true`），绝不静默退回本地抽取式兜底。
    static func answerDocumentAsync(question: String, text: String, title: String,
                                    preference: AIEnginePreference,
                                    providerID: UUID? = nil,
                                    pageCount: Int = 1,
                                    pdfAttachment: AIPDFAttachment? = nil,
                                    history: [ExternalAIClient.ChatMessage] = [],
                                    scanImages: [(pageIndex: Int, jpeg: Data)] = [],
                                    onError: (@Sendable (String) -> Void)? = nil,
                                    onFileUploadUnsupported: (@Sendable () -> Void)? = nil,
                                    onVisionUnsupported: (@Sendable () -> Void)? = nil) async -> AIAnswer {
        let targetEngine: AIEngineKind = preference == .api ? .externalAPI : .localLLM
        let q = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else {
            return AIAnswer(question: question, answer: "请输入问题或提示词。", citations: [], engine: targetEngine, grounded: false, isError: true)
        }
        let normalized = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let usePDFDirect = preference == .api && pdfAttachment != nil
        let useImages = preference == .api && !scanImages.isEmpty
        guard usePDFDirect || !normalized.isEmpty || useImages else {
            let msg = "文档中没有可用的文字内容。"
            onError?(msg)
            return AIAnswer(question: q, answer: msg, citations: [], engine: targetEngine, grounded: false, isError: true)
        }

        // 1) 在线 API 优先直接上传 PDF 原件让服务商模型直接查看整份 PDF 并按用户提示词回答
        if usePDFDirect, let pdf = pdfAttachment {
            do {
                let result = try await AIEngineRouter.generate(
                    AIGenerateRequest(system: LLMPrompts.pdfDirectQASystemPrompt(),
                                      user: q,
                                      pdfAttachment: pdf,
                                      history: history,
                                      temperature: 0.2, maxTokens: 4096, providerID: providerID),
                    preference: .api, providerID: providerID, onError: onError)
                let citations = extractPageCitations(from: result.text, text: normalized, totalPageCount: max(1, pageCount))
                return AIAnswer(question: q, answer: result.text, citations: citations,
                                engine: result.engine, grounded: true, isError: false)
            } catch let e as AIEngineError {
                if case .apiFileUploadUnsupported = e {
                    onFileUploadUnsupported?()
                    // 若未提取文本/扫描图，交给上层提取后再发给同一在线 API；若已有文本/图则直接走下方文本路径
                    if normalized.isEmpty && !useImages {
                        return AIAnswer(question: q, answer: e.localizedDescription, citations: [],
                                        engine: .externalAPI, grounded: false, isError: true)
                    }
                } else {
                    onError?(e.localizedDescription)
                    return AIAnswer(question: q, answer: e.localizedDescription, citations: [],
                                    engine: .externalAPI, grounded: false, isError: true)
                }
            } catch {
                if error is CancellationError {
                    return AIAnswer(question: q, answer: "已取消", citations: [], engine: .externalAPI, grounded: false, isError: true)
                }
                onError?(error.localizedDescription)
                return AIAnswer(question: q, answer: error.localizedDescription, citations: [],
                                engine: .externalAPI, grounded: false, isError: true)
            }
        }

        // 2) 构建完整文档上下文：本地模型按上下文长度截断；在线 API 提供充足大窗口（80,000 字）避免把文档截碎
        var budget = 80000
        if preference == .local {
            let ctx = await MainActor.run { LocalLLMService.shared.contextLength }
            budget = max(2000, min(10000, ctx * 2 - 3500))
        }
        let context: String
        if normalized.isEmpty {
            let labels = scanImages.prefix(8).map { "第 \($0.pageIndex + 1) 页" }.joined(separator: "、")
            context = "（本文档为扫描件，已直接附上以下页面图片，请直接查看图片内容作答并标注 [第N页]：\(labels)）"
        } else if normalized.count <= budget {
            context = normalized
        } else {
            // 超长文档：优先保留检索命中的完整相关页，再按预算补充前部概览
            let chunks = DocumentIndexer.chunk(layout: AIDocumentTextToLayoutAdapter.layout(text: normalized, title: title, pageCount: max(1, pageCount)))
            let hits = DocumentIndexer.semanticSearch(query: q, in: chunks, topK: 20)
            let pageBlocks = parsePageBlocks(normalized)
            var pickedPages: [Int] = []
            var seen = Set<Int>()
            for h in hits where seen.insert(h.chunk.pageIndex).inserted {
                pickedPages.append(h.chunk.pageIndex)
            }
            for idx in 0..<pageBlocks.count where seen.insert(idx).inserted {
                pickedPages.append(idx)
            }
            var joined = ""
            for idx in pickedPages {
                guard idx >= 0 && idx < pageBlocks.count else { continue }
                let body = pageBlocks[idx]
                if body.isEmpty { continue }
                let piece = "【第 \(idx + 1) 页】\n\(body)\n\n"
                if joined.count + piece.count > budget { break }
                joined += piece
            }
            context = joined.isEmpty ? String(normalized.prefix(budget)) : joined
        }
        let imagesToSend = useImages ? Array(scanImages.sorted { $0.pageIndex < $1.pageIndex }.prefix(8)) : []
        var finalContext = context
        if !imagesToSend.isEmpty && !normalized.isEmpty {
            let labels = imagesToSend.map { "第 \($0.pageIndex + 1) 页" }.joined(separator: "、")
            finalContext += "\n\n（另附以下扫描页图片，请直接阅读图片内容并标注 [第N页]：\(labels)）"
        }
        do {
            let result = try await AIEngineRouter.generate(
                AIGenerateRequest(system: LLMPrompts.qaSystemPrompt(),
                                  user: LLMPrompts.qaPrompt(question: q, context: finalContext),
                                  images: imagesToSend.map(\.jpeg),
                                  history: history,
                                  temperature: 0.2, maxTokens: preference == .api ? 4096 : 1200, providerID: providerID),
                preference: preference, providerID: providerID, onError: onError)
            // 从回答里提取页码引用（[第N页] / [pN] / 第 N 页）
            let citations = extractPageCitations(from: result.text, text: normalized, totalPageCount: max(pageCount, (imagesToSend.map(\.pageIndex).max() ?? 0) + 1))
            return AIAnswer(question: q, answer: result.text, citations: citations,
                            engine: result.engine, grounded: true, isError: false)
        } catch let e as AIEngineError {
            if case .apiVisionUnsupported = e {
                onVisionUnsupported?()
                onError?(e.localizedDescription)
                return AIAnswer(question: q, answer: e.localizedDescription, citations: [], engine: .externalAPI, grounded: false, isError: true)
            }
            onError?(e.localizedDescription)
            return AIAnswer(question: q, answer: e.localizedDescription, citations: [], engine: targetEngine, grounded: false, isError: true)
        } catch {
            if error is CancellationError {
                return AIAnswer(question: q, answer: "已取消", citations: [], engine: targetEngine, grounded: false, isError: true)
            }
            onError?(error.localizedDescription)
            return AIAnswer(question: q, answer: error.localizedDescription, citations: [], engine: targetEngine, grounded: false, isError: true)
        }
    }

    /// 从大模型回答中提取页码引用：解析 [第N页]、[pN]、第 N 页 等格式并附上对应页的片段。
    static func extractPageCitations(from answer: String, text: String, totalPageCount: Int = 0) -> [AIAnswer.Citation] {
        let pattern = try? NSRegularExpression(pattern: #"\[第\s*(\d+)\s*页\]|\[p(\d+)\]|第\s*(\d+)\s*页"#)
        let ns = answer as NSString
        var pageNumbers: [Int] = []
        var seen = Set<Int>()
        pattern?.enumerateMatches(in: answer, range: NSRange(location: 0, length: ns.length)) { match, _, _ in
            guard let match else { return }
            for g in 1...3 {
                let r = match.range(at: g)
                if r.location != NSNotFound, let n = Int(ns.substring(with: r)), n > 0, seen.insert(n).inserted {
                    pageNumbers.append(n)
                }
            }
        }
        var citations: [AIAnswer.Citation] = []
        let pageBlocks = parsePageBlocks(text)
        let upper = max(pageBlocks.count, totalPageCount)
        // 模型可能幻觉出超出文档范围的页码；越界引用直接丢弃，
        // 否则 pageIndex 会被写成非法值（缩略图高亮丢失、页码 HUD 显示不存在的页）。
        for n in pageNumbers.prefix(5) where n >= 1 && n <= upper {
            let block = n <= pageBlocks.count ? pageBlocks[n - 1] : ""
            let snippet = String(block.prefix(160))
            citations.append(.init(pageIndex: n - 1, snippet: snippet.isEmpty ? "第 \(n) 页" : snippet))
        }
        return citations
    }

    /// 把「【第 N 页】\n...」格式的文本拆成按页数组。
    static func parsePageBlocks(_ text: String) -> [String] {
        guard text.contains("【第 ") else { return [text] }
        let pattern = try? NSRegularExpression(pattern: #"【第\s*(\d+)\s*页】"#)
        let ns = text as NSString
        let matches = pattern?.matches(in: text, range: NSRange(location: 0, length: ns.length)) ?? []
        guard !matches.isEmpty else { return [text] }
        var result: [String] = Array(repeating: "", count: max(matches.compactMap { m -> Int? in
            let r = m.range(at: 1)
            return r.location != NSNotFound ? Int(ns.substring(with: r)) : nil
        }.max() ?? 1, 1))
        for (i, m) in matches.enumerated() {
            guard let pageNum = Int(ns.substring(with: m.range(at: 1))), pageNum >= 1, pageNum <= result.count else { continue }
            let start = m.range.location + m.range.length
            let end = i + 1 < matches.count ? matches[i + 1].range.location : ns.length
            let body = ns.substring(with: NSRange(location: start, length: max(0, end - start)))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            result[pageNum - 1] = body
        }
        return result
    }
}

/// 把纯文本（按页标注）转成 LayoutDocument，以便复用 DocumentIndexer 的检索与抽取式兜底。
enum AIDocumentTextToLayoutAdapter {
    static func layout(text: String, title: String, pageCount: Int) -> LayoutDocument {
        let blocks = AIAssistantService.parsePageBlocks(text)
        var pages: [LayoutPage] = []
        for (idx, body) in blocks.enumerated() where !body.isEmpty {
            let cleaned = body.replacingOccurrences(of: "\n", with: " ")
            let el = LayoutElement(kind: .paragraph, text: cleaned, pageIndex: idx,
                                   bounds: .zero, fontSize: 12)
            pages.append(LayoutPage(pageIndex: idx, width: 595, height: 842, elements: [el], tables: []))
        }
        if pages.isEmpty {
            let el = LayoutElement(kind: .paragraph, text: text, pageIndex: 0, bounds: .zero, fontSize: 12)
            pages.append(LayoutPage(pageIndex: 0, width: 595, height: 842, elements: [el], tables: []))
        }
        return LayoutDocument(pageCount: max(pageCount, pages.count), pages: pages, tables: [], usedOCR: false)
    }
}
