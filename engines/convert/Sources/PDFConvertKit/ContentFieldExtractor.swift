// SPDX-License-Identifier: LicenseRef-MITNC-1.1
// Rights-Reserved: TDM reserved under EU 2019/790 Art. 4(3), subject to LICENSE
import Foundation
import PDFCoreKit
import PDFKit
import AppKit
import NaturalLanguage

// MARK: - 模型

/// 字段值来源与位置。
public enum FieldValueSource: String, Codable, Sendable {
    case regex          // 正则直接命中
    case labelRight     // 标签右侧取值
    case labelBelow     // 标签下方取值
    case line           // 指定行
    case naturalLanguage // NLTagger 兜底
    case ai              // AI 大模型识别（本地或在线 API）
    public var displayName: String {
        switch self {
        case .regex: return "正则"
        case .labelRight: return "标签右侧"
        case .labelBelow: return "标签下方"
        case .line: return "行定位"
        case .naturalLanguage: return "自然语言"
        case .ai: return "AI 识别"
        }
    }
}

/// 字段抽取位置策略。
public enum FieldPickPosition: String, Codable, Sendable {
    case regex
    case labelRight
    case labelBelow
    case line
    public var displayName: String {
        switch self {
        case .regex: return "正则匹配"
        case .labelRight: return "标签右侧取值"
        case .labelBelow: return "标签下方取值"
        case .line: return "第 N 行文本"
        }
    }
}

/// 字段抽取规则。
public struct FieldRule: Codable, Sendable, Equatable, Identifiable {
    public var id: UUID
    /// 字段名（用于模板占位符 `{字段名}`）
    public var name: String
    /// 正则模式；位置为 labelRight/labelBelow 时用于匹配标签，取值由 labelValuePattern 或通用数字/文本匹配完成
    public var pattern: String
    /// 位置策略
    public var position: FieldPickPosition
    /// 标签文本（labelRight/labelBelow）
    public var label: String?
    /// 自定义取值正则（正则捕获组 1 优先；为空则用 pattern）
    public var valuePattern: String?
    /// 行号（position == .line；0-based）
    public var lineIndex: Int?
    /// 清洗方式（应用于提取值）：none/trim/digitsOnly/removePrefix/suffix
    public var cleaning: FieldCleaning
    /// 优先级（同名字段多条规则按优先级升序尝试）
    public var priority: Int
    /// 置信度（规则内置基础置信度 0~1）
    public var baseConfidence: Double
    /// 是否必须（缺失时标记待确认）
    public var required: Bool

    public init(id: UUID = UUID(), name: String, pattern: String, position: FieldPickPosition = .regex,
                label: String? = nil, valuePattern: String? = nil, lineIndex: Int? = nil,
                cleaning: FieldCleaning = .trim, priority: Int = 0, baseConfidence: Double = 0.9,
                required: Bool = true) {
        self.id = id
        self.name = name
        self.pattern = pattern
        self.position = position
        self.label = label
        self.valuePattern = valuePattern
        self.lineIndex = lineIndex
        self.cleaning = cleaning
        self.priority = priority
        self.baseConfidence = baseConfidence
        self.required = required
    }

    enum CodingKeys: String, CodingKey {
        case id, name, pattern, position, label, valuePattern, lineIndex, cleaning, priority, baseConfidence, required
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decode(UUID.self, forKey: .id)) ?? UUID()
        name = try c.decode(String.self, forKey: .name)
        pattern = (try? c.decode(String.self, forKey: .pattern)) ?? ""
        position = (try? c.decode(FieldPickPosition.self, forKey: .position)) ?? .regex
        label = try? c.decodeIfPresent(String.self, forKey: .label)
        valuePattern = try? c.decodeIfPresent(String.self, forKey: .valuePattern)
        lineIndex = try? c.decodeIfPresent(Int.self, forKey: .lineIndex)
        cleaning = (try? c.decode(FieldCleaning.self, forKey: .cleaning)) ?? .trim
        priority = (try? c.decode(Int.self, forKey: .priority)) ?? 0
        baseConfidence = (try? c.decode(Double.self, forKey: .baseConfidence)) ?? 0.9
        required = (try? c.decode(Bool.self, forKey: .required)) ?? true
    }
}

/// 字段值清洗方式。
public enum FieldCleaning: String, Codable, Sendable, CaseIterable {
    case none
    case trim
    case digitsOnly
    case removeSpaces
    case removeWhitespace

    public var displayName: String {
        switch self {
        case .none: return "不清洗"
        case .trim: return "去首尾空白"
        case .digitsOnly: return "仅保留数字"
        case .removeSpaces: return "去掉空格"
        case .removeWhitespace: return "去掉所有空白"
        }
    }

    public func apply(_ raw: String) -> String {
        switch self {
        case .none: return raw
        case .trim: return raw.trimmingCharacters(in: .whitespacesAndNewlines)
        case .digitsOnly: return raw.filter { $0.isNumber }
        case .removeSpaces: return raw.replacingOccurrences(of: " ", with: "")
        case .removeWhitespace: return raw.components(separatedBy: .whitespacesAndNewlines).joined()
        }
    }
}

/// 单个字段抽取结果。
public struct ExtractedField: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var name: String
    public var value: String
    /// 来源页码（0-based）
    public var pageIndex: Int
    /// 置信度 0~1
    public var confidence: Double
    /// 命中的原文片段（人工核对）
    public var snippet: String
    public var source: FieldValueSource
    public var ruleName: String

    public init(id: String = UUID().uuidString, name: String, value: String, pageIndex: Int,
                confidence: Double, snippet: String, source: FieldValueSource, ruleName: String = "") {
        self.id = id
        self.name = name
        self.value = value
        self.pageIndex = pageIndex
        self.confidence = confidence
        self.snippet = snippet
        self.source = source
        self.ruleName = ruleName
    }
}

/// 一份文档的全部抽取结果。
public struct DocumentFieldExtraction: Codable, Sendable, Equatable {
    public var filePath: String
    public var fields: [String: ExtractedField]
    /// 未命中的必填字段名
    public var missingFields: [String]
    public var usedOCR: Bool
    public var pageCount: Int

    public var isComplete: Bool { missingFields.isEmpty }
    public var valuesByName: [String: String] { fields.mapValues { $0.value } }

    public init(filePath: String, fields: [String: ExtractedField] = [:], missingFields: [String] = [],
                usedOCR: Bool = false, pageCount: Int = 0) {
        self.filePath = filePath
        self.fields = fields
        self.missingFields = missingFields
        self.usedOCR = usedOCR
        self.pageCount = pageCount
    }
}

/// 预设规则集（发票 / 合同 / 运单 / 通用标题）。
public struct FieldRuleSet: Codable, Sendable, Equatable {
    public var id: String
    public var displayName: String
    public var rules: [FieldRule]
    /// 默认命名模板（供 UI 切换预设时自动填充）。
    public var defaultTemplate: String
    public init(id: String, displayName: String, rules: [FieldRule], defaultTemplate: String = "{标题}") {
        self.id = id
        self.displayName = displayName
        self.rules = rules
        self.defaultTemplate = defaultTemplate
    }

    /// 内置规则库（覆盖财务/法务/物流/通用/学术/银行/医疗/工程/HR 等高频场景）。
    public static let builtIn: [FieldRuleSet] = [
        .invoice,
        .contract,
        .waybill,
        .genericTitle,
        .academic,
        .bankReceipt,
        .medical,
        .engineering,
        .hrDocument,
    ]

    public static let invoice = FieldRuleSet(
        id: "invoice",
        displayName: "发票报销（普票/专票）",
        rules: [
            FieldRule(name: "发票类型", pattern: #"(专用发票|专票|普通发票|普票|电子发票|行程单)"#, position: .regex, cleaning: .trim, priority: 0, baseConfidence: 0.9, required: false),
            // 发票号码：标签右侧或正则（8 位或 20 位电子发票号）
            FieldRule(name: "发票号码", pattern: #"(?:发票号码|发票号)\s*[：:]\s*([A-Za-z0-9]{5,24})"#,
                      position: .labelRight, label: "发票号码", valuePattern: #"([A-Za-z0-9]{5,24})"#, cleaning: .trim, priority: 0, baseConfidence: 0.95),
            FieldRule(name: "发票号码", pattern: #"\b(\d{20}|\d{8})\b"#, position: .regex, cleaning: .digitsOnly, priority: 1, baseConfidence: 0.65),
            FieldRule(name: "发票代码", pattern: #"(?:发票代码)\s*[：:]\s*(\d{10,12})"#,
                      position: .labelRight, label: "发票代码", valuePattern: #"(\d{10,12})"#, cleaning: .digitsOnly, priority: 0, baseConfidence: 0.95, required: false),
            FieldRule(name: "开票日期", pattern: #"(?:开票日期|日期)\s*[：:]?\s*(\d{4}\s*[年\-/.]\s*\d{1,2}\s*[月\-/.]\s*\d{1,2}\s*日?)"#,
                      position: .labelRight, label: "开票日期", valuePattern: #"(\d{4}\s*[年\-/.]\s*\d{1,2}\s*[月\-/.]\s*\d{1,2}\s*日?)"#, cleaning: .trim, priority: 0, baseConfidence: 0.95, required: false),
            FieldRule(name: "价税合计", pattern: #"(?:价税合计|小写)\s*[（(]?小写[)）]?\s*[¥￥]?\s*([0-9,]+(?:\.\d{1,2})?)"#,
                      position: .labelRight, label: "价税合计", valuePattern: #"([0-9,]+(?:\.\d{1,2})?)"#, cleaning: .trim, priority: 0, baseConfidence: 0.9, required: false),
            FieldRule(name: "金额", pattern: #"(?:金额|合计)\s*[¥￥]?\s*([0-9,]+\.\d{2})"#,
                      position: .labelRight, label: "金额", valuePattern: #"([0-9,]+\.\d{2})"#, cleaning: .trim, priority: 1, baseConfidence: 0.8, required: false),
            FieldRule(name: "税额", pattern: #"(?:税额)\s*[¥￥]?\s*([0-9,]+\.\d{2})"#,
                      position: .labelRight, label: "税额", valuePattern: #"([0-9,]+\.\d{2})"#, cleaning: .trim, priority: 0, baseConfidence: 0.85, required: false),
            FieldRule(name: "购买方名称", pattern: #"(?:购买方名称|购买方)\s*[：:]?\s*([^\s：:]{2,40})"#,
                      position: .labelRight, label: "购买方名称", valuePattern: #"([^\s：:]{2,40})"#, cleaning: .trim, priority: 1, baseConfidence: 0.75, required: false),
            FieldRule(name: "销售方名称", pattern: #"(?:销售方名称|销方名称|销售方)\s*[：:]?\s*([^\s：:]{2,60})"#,
                      position: .labelRight, label: "销售方名称", valuePattern: #"([^\s：:]{2,60})"#, cleaning: .trim, priority: 1, baseConfidence: 0.75, required: false),
            FieldRule(name: "标题", pattern: #"(增值税[^\n]{0,12}发票|电子发票|普通发票)"#, position: .regex, cleaning: .trim, priority: 2, baseConfidence: 0.7, required: false),
        ],
        defaultTemplate: "{发票类型}-{发票号码}-{销售方名称}-{价税合计}元"
    )

    public static let contract = FieldRuleSet(
        id: "contract",
        displayName: "合同协议",
        rules: [
            FieldRule(name: "合同类型", pattern: #"([^\s\n]{2,16}(?:合同|协议书|协议))"#, position: .regex, cleaning: .trim, priority: 1, baseConfidence: 0.8, required: false),
            FieldRule(name: "合同编号", pattern: #"(?:合同编号|合同号|编号)\s*[：:]\s*([A-Za-z0-9\-_/]{3,30})"#,
                      position: .labelRight, label: "合同编号", valuePattern: #"([A-Za-z0-9\-_/]{3,30})"#, cleaning: .trim, priority: 0, baseConfidence: 0.95),
            FieldRule(name: "甲方", pattern: #"(?:甲方|委托方|买方)\s*[：:]\s*([^\r\n：:]{2,40})"#,
                      position: .labelRight, label: "甲方", valuePattern: #"([^\r\n：:]{2,40})"#, cleaning: .trim, priority: 0, baseConfidence: 0.85, required: false),
            FieldRule(name: "乙方", pattern: #"(?:乙方|受托方|卖方)\s*[：:]\s*([^\r\n：:]{2,40})"#,
                      position: .labelRight, label: "乙方", valuePattern: #"([^\r\n：:]{2,40})"#, cleaning: .trim, priority: 0, baseConfidence: 0.85, required: false),
            FieldRule(name: "日期", pattern: #"(?:签订日期|签署日期|日期)\s*[：:]?\s*(\d{4}\s*[年\-/.]\s*\d{1,2}\s*[月\-/.]\s*\d{1,2}\s*日?)"#,
                      position: .labelRight, label: "日期", valuePattern: #"(\d{4}\s*[年\-/.]\s*\d{1,2}\s*[月\-/.]\s*\d{1,2}\s*日?)"#, cleaning: .trim, priority: 0, baseConfidence: 0.85, required: false),
            FieldRule(name: "标题", pattern: #"([^\n]{2,30}(?:合同|协议|协议书))"#, position: .regex, cleaning: .trim, priority: 1, baseConfidence: 0.8, required: false),
            FieldRule(name: "金额", pattern: #"(?:合同金额|总价|合同价|金额)\s*[：:]?\s*[¥￥]?\s*([0-9,]+(?:\.\d{2})?)"#,
                      position: .labelRight, label: "金额", valuePattern: #"([0-9,]+(?:\.\d{2})?)"#, cleaning: .digitsOnly, priority: 0, baseConfidence: 0.8, required: false),
        ],
        defaultTemplate: "{合同类型}-{甲方}-{乙方}-{日期:yyyyMMdd}"
    )

    public static let waybill = FieldRuleSet(
        id: "waybill",
        displayName: "物流运单 / 快递单",
        rules: [
            FieldRule(name: "承运商", pattern: #"(顺丰|圆通|中通|申通|韵达|京东物流|极兔|德邦|EMS|邮政|DHL|FedEx)"#, position: .regex, cleaning: .trim, priority: 0, baseConfidence: 0.9, required: false),
            FieldRule(name: "运单号", pattern: #"(?:运单号|快递单号|单号|物流单号)\s*[：:]?\s*([A-Za-z0-9\-]{6,28})"#,
                      position: .labelRight, label: "运单号", valuePattern: #"([A-Za-z0-9\-]{6,28})"#, cleaning: .trim, priority: 0, baseConfidence: 0.9),
            FieldRule(name: "日期", pattern: #"(?:日期|寄件日期)\s*[：:]?\s*(\d{4}\s*[年\-/.]\s*\d{1,2}\s*[月\-/.]\s*\d{1,2}\s*日?)"#,
                      position: .labelRight, label: "日期", valuePattern: #"(\d{4}\s*[年\-/.]\s*\d{1,2}\s*[月\-/.]\s*\d{1,2}\s*日?)"#, cleaning: .trim, priority: 0, baseConfidence: 0.85, required: false),
            FieldRule(name: "收件人", pattern: #"(?:收件人|收货人)\s*[：:]?\s*([^\s：:]{2,20})"#,
                      position: .labelRight, label: "收件人", valuePattern: #"([^\s：:]{2,20})"#, cleaning: .trim, priority: 0, baseConfidence: 0.75, required: false),
        ],
        defaultTemplate: "{承运商}-{运单号}-{收件人}-{日期:yyyyMMdd}"
    )

    public static let genericTitle = FieldRuleSet(
        id: "title",
        displayName: "通用文档 / 标题日期",
        rules: [
            FieldRule(name: "文档类型", pattern: #"(通知|公告|报告|方案|纪要|说明|证明|函|清单|手册|总结)"#, position: .regex, cleaning: .trim, priority: 0, baseConfidence: 0.7, required: false),
            FieldRule(name: "标题", pattern: #"^\s*([^\n]{2,40})"#, position: .line, lineIndex: 0, cleaning: .trim, priority: 0, baseConfidence: 0.7),
            FieldRule(name: "日期", pattern: #"(\d{4}\s*[年\-/.]\s*\d{1,2}\s*[月\-/.]\s*\d{1,2}\s*日?)"#, position: .regex, cleaning: .trim, priority: 1, baseConfidence: 0.75, required: false),
            FieldRule(name: "金额", pattern: #"[¥￥]\s*([0-9,]+\.\d{2})"#, position: .regex, cleaning: .digitsOnly, priority: 2, baseConfidence: 0.65, required: false),
        ],
        defaultTemplate: "{日期:yyyyMMdd}-{标题}"
    )

    public static let academic = FieldRuleSet(
        id: "academic",
        displayName: "学术论文 / 研究报告",
        rules: [
            FieldRule(name: "年份", pattern: #"\b((?:19|20)\d{2})\b"#, position: .regex, cleaning: .digitsOnly, priority: 0, baseConfidence: 0.75, required: false),
            FieldRule(name: "第一作者", pattern: #"(?:作者|Author[s]?)\s*[：:]\s*([^\r\n,，;；]{2,24})"#, position: .labelRight, label: "作者", valuePattern: #"([^\r\n,，;；]{2,24})"#, cleaning: .trim, priority: 0, baseConfidence: 0.8, required: false),
            FieldRule(name: "论文标题", pattern: #"^\s*([^\n]{4,60})"#, position: .line, lineIndex: 0, cleaning: .trim, priority: 0, baseConfidence: 0.75),
        ],
        defaultTemplate: "{年份}-{第一作者}-{论文标题}"
    )

    public static let bankReceipt = FieldRuleSet(
        id: "bank",
        displayName: "银行回单 / 付款凭证",
        rules: [
            FieldRule(name: "交易日期", pattern: #"(?:交易日期|记账日期|日期)\s*[：:]?\s*(\d{4}\s*[年\-/.]\s*\d{1,2}\s*[月\-/.]\s*\d{1,2}\s*日?)"#, position: .labelRight, label: "交易日期", valuePattern: #"(\d{4}\s*[年\-/.]\s*\d{1,2}\s*[月\-/.]\s*\d{1,2}\s*日?)"#, cleaning: .trim, priority: 0, baseConfidence: 0.9, required: false),
            FieldRule(name: "付款方", pattern: #"(?:付款人|付款方|付方户名|户名)\s*[：:]\s*([^\r\n]{2,40})"#, position: .labelRight, label: "付款人", valuePattern: #"([^\r\n]{2,40})"#, cleaning: .trim, priority: 0, baseConfidence: 0.8, required: false),
            FieldRule(name: "收款方", pattern: #"(?:收款人|收款方|收方户名)\s*[：:]\s*([^\r\n]{2,40})"#, position: .labelRight, label: "收款人", valuePattern: #"([^\r\n]{2,40})"#, cleaning: .trim, priority: 0, baseConfidence: 0.8, required: false),
            FieldRule(name: "金额", pattern: #"(?:交易金额|金额|小写)\s*[：:]?\s*[¥￥RMB\s]*([0-9,]+\.\d{2})"#, position: .labelRight, label: "金额", valuePattern: #"([0-9,]+\.\d{2})"#, cleaning: .trim, priority: 0, baseConfidence: 0.9, required: false),
        ],
        defaultTemplate: "{交易日期:yyyyMMdd}-{付款方}-{收款方}-{金额}元"
    )

    public static let medical = FieldRuleSet(
        id: "medical",
        displayName: "医疗单据 / 检查报告",
        rules: [
            FieldRule(name: "就诊日期", pattern: #"(?:就诊日期|检查日期|报告日期|日期)\s*[：:]?\s*(\d{4}\s*[年\-/.]\s*\d{1,2}\s*[月\-/.]\s*\d{1,2}\s*日?)"#, position: .labelRight, label: "日期", valuePattern: #"(\d{4}\s*[年\-/.]\s*\d{1,2}\s*[月\-/.]\s*\d{1,2}\s*日?)"#, cleaning: .trim, priority: 0, baseConfidence: 0.85, required: false),
            FieldRule(name: "医院", pattern: #"([^\r\n]{2,20}(?:医院|卫生院|诊所|体检中心))"#, position: .regex, cleaning: .trim, priority: 0, baseConfidence: 0.85, required: false),
            FieldRule(name: "检查项目", pattern: #"(?:检查项目|项目|科室)\s*[：:]\s*([^\r\n]{2,24})"#, position: .labelRight, label: "检查项目", valuePattern: #"([^\r\n]{2,24})"#, cleaning: .trim, priority: 0, baseConfidence: 0.8, required: false),
            FieldRule(name: "姓名", pattern: #"(?:姓名|患者)\s*[：:]\s*([^\s：:]{2,10})"#, position: .labelRight, label: "姓名", valuePattern: #"([^\s：:]{2,10})"#, cleaning: .trim, priority: 0, baseConfidence: 0.85, required: false),
        ],
        defaultTemplate: "{就诊日期:yyyyMMdd}-{医院}-{检查项目}-{姓名}"
    )

    public static let engineering = FieldRuleSet(
        id: "engineering",
        displayName: "工程图纸 / 房产档案",
        rules: [
            FieldRule(name: "项目名称", pattern: #"(?:工程名称|项目名称|项目)\s*[：:]\s*([^\r\n]{2,30})"#, position: .labelRight, label: "项目名称", valuePattern: #"([^\r\n]{2,30})"#, cleaning: .trim, priority: 0, baseConfidence: 0.85, required: false),
            FieldRule(name: "图号", pattern: #"(?:图号|图纸编号|编号)\s*[：:]\s*([A-Za-z0-9\-_/]{2,24})"#, position: .labelRight, label: "图号", valuePattern: #"([A-Za-z0-9\-_/]{2,24})"#, cleaning: .trim, priority: 0, baseConfidence: 0.9, required: false),
            FieldRule(name: "图纸名称", pattern: #"(?:图名|图纸名称)\s*[：:]\s*([^\r\n]{2,30})"#, position: .labelRight, label: "图纸名称", valuePattern: #"([^\r\n]{2,30})"#, cleaning: .trim, priority: 0, baseConfidence: 0.85, required: false),
            FieldRule(name: "版本", pattern: #"(?:版本|版次|Rev\.?)\s*[：:]?\s*([A-Za-z0-9.]{1,10})"#, position: .labelRight, label: "版本", valuePattern: #"([A-Za-z0-9.]{1,10})"#, cleaning: .trim, priority: 0, baseConfidence: 0.75, required: false),
        ],
        defaultTemplate: "{项目名称}-{图号}-{图纸名称}-{版本}"
    )

    public static let hrDocument = FieldRuleSet(
        id: "hr",
        displayName: "HR 简历 / 证照档案",
        rules: [
            FieldRule(name: "姓名", pattern: #"(?:姓名|Name)\s*[：:]\s*([^\s,，:：]{2,12})"#, position: .labelRight, label: "姓名", valuePattern: #"([^\s,，:：]{2,12})"#, cleaning: .trim, priority: 0, baseConfidence: 0.85, required: false),
            FieldRule(name: "岗位或证件类型", pattern: #"(?:应聘岗位|岗位|职位|证件类型|证书名称)\s*[：:]\s*([^\r\n]{2,24})"#, position: .labelRight, label: "岗位", valuePattern: #"([^\r\n]{2,24})"#, cleaning: .trim, priority: 0, baseConfidence: 0.8, required: false),
            FieldRule(name: "日期", pattern: #"(?:日期|签发日期|出生日期)\s*[：:]?\s*(\d{4}\s*[年\-/.]\s*\d{1,2}\s*[月\-/.]\s*\d{1,2}\s*日?)"#, position: .labelRight, label: "日期", valuePattern: #"(\d{4}\s*[年\-/.]\s*\d{1,2}\s*[月\-/.]\s*\d{1,2}\s*日?)"#, cleaning: .trim, priority: 0, baseConfidence: 0.8, required: false),
        ],
        defaultTemplate: "{姓名}-{岗位或证件类型}-{日期:yyyyMMdd}"
    )

    public static func byID(_ id: String) -> FieldRuleSet? {
        builtIn.first { $0.id.lowercased() == id.lowercased() }
    }
}

// MARK: - 公共字段抽取器

/// 公共内容字段抽取器：文本型 PDF 走 PDFKit 行文本，扫描件回退 Vision OCR；
/// 支持正则 / 标签右侧 / 标签下方 / 指定行 / 自然语言兜底，返回字段值 + 来源页 + 置信度 + 命中片段。
/// #2 批量重命名、#12 键值导出、#15 批量盖章（关键词定位）、#16 发票识别、#18 按清单改名 共用。
public enum ContentFieldExtractor {

    /// 抽取字段：对单份 PDF 运行一组规则。
    public static func extract(url: URL, rules: [FieldRule], password: String? = nil,
                               allowOCRFallback: Bool = true,
                               progress: ProgressHandler? = nil) throws -> DocumentFieldExtraction {
        let doc = try PDFDocumentService.open(url: url, password: password)
        let pageCount = doc.pageCount
        guard pageCount > 0 else { throw PDFEngineError.emptyDocument }
        var usedOCR = false
        // 收集页面文字行（文本层；无文字时 OCR 回退）
        var pageLines: [[String]] = []
        for i in 0..<pageCount {
            guard let page = doc.page(at: i) else { pageLines.append([]); continue }
            let text = (page.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty {
                pageLines.append(text.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty })
            } else if allowOCRFallback {
                let ocr = OCRServiceBridge.recognizePage(page: page, pageIndex: i) ?? []
                if !ocr.isEmpty { usedOCR = true }
                pageLines.append(ocr)
            } else {
                pageLines.append([])
            }
            progress?(Double(i + 1) / Double(pageCount))
        }
        let fullText = pageLines.map { $0.joined(separator: "\n") }.joined(separator: "\n")

        var fields: [String: ExtractedField] = [:]
        var missing: [String] = []
        // 按字段名分组，按优先级尝试
        let grouped = Dictionary(grouping: rules, by: { $0.name })
        for (name, group) in grouped {
            let sorted = group.sorted { $0.priority < $1.priority }
            var best: ExtractedField?
            for rule in sorted {
                if let f = apply(rule: rule, pageLines: pageLines, fullText: fullText, ocrUsed: usedOCR) {
                    if best == nil || f.confidence > best!.confidence { best = f }
                }
            }
            if let b = best {
                fields[name] = b
            } else if sorted.contains(where: { $0.required }) {
                missing.append(name)
            }
        }
        // 自然语言兜底（日期/金额/机构名）：规则未命中时补充已有字段名的值，并补上 日期/金额/机构
        let nl = naturalLanguageFallback(text: fullText)
        for (name, value) in nl where fields[name] == nil {
            let isKnownRule = grouped[name] != nil
            if isKnownRule || name == "机构" {
                fields[name] = ExtractedField(name: name, value: value, pageIndex: 0, confidence: 0.55,
                                              snippet: value, source: .naturalLanguage, ruleName: name)
                missing.removeAll { $0 == name }
            }
        }
        return DocumentFieldExtraction(filePath: url.path, fields: fields, missingFields: missing.sorted(),
                                       usedOCR: usedOCR, pageCount: pageCount)
    }

    /// 抽取纯文本（不打开 PDF，便于测试与外部清单联动）。
    public static func extract(text: String, rules: [FieldRule], usedOCR: Bool = false) -> DocumentFieldExtraction {
        let pageLines = [text.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }]
        var fields: [String: ExtractedField] = [:]
        var missing: [String] = []
        let grouped = Dictionary(grouping: rules, by: { $0.name })
        for (name, group) in grouped {
            let sorted = group.sorted { $0.priority < $1.priority }
            var best: ExtractedField?
            for rule in sorted {
                if let f = apply(rule: rule, pageLines: pageLines, fullText: text, ocrUsed: usedOCR) {
                    if best == nil || f.confidence > best!.confidence { best = f }
                }
            }
            if let b = best { fields[name] = b }
            else if sorted.contains(where: { $0.required }) { missing.append(name) }
        }
        let nl = naturalLanguageFallback(text: text)
        for (name, value) in nl where fields[name] == nil {
            if grouped[name] != nil || name == "机构" {
                fields[name] = ExtractedField(name: name, value: value, pageIndex: 0, confidence: 0.55,
                                              snippet: value, source: .naturalLanguage, ruleName: name)
                missing.removeAll { $0 == name }
            }
        }
        return DocumentFieldExtraction(filePath: "", fields: fields, missingFields: missing.sorted(),
                                       usedOCR: usedOCR, pageCount: 1)
    }

    // MARK: - 单规则应用

    static func apply(rule: FieldRule, pageLines: [[String]], fullText: String, ocrUsed: Bool) -> ExtractedField? {
        let confidenceFactor = ocrUsed ? 0.75 : 1.0
        var value: String?
        var pageIdx = 0
        var snippet = ""
        var source: FieldValueSource = .regex
        switch rule.position {
        case .regex:
            let pattern = rule.valuePattern ?? rule.pattern
            if let m = firstMatch(pattern, in: fullText) {
                value = m.group
                snippet = m.snippet
                pageIdx = pageOf(range: m.range, fullText: fullText, pageLines: pageLines)
                source = .regex
            }
        case .line:
            let idx = rule.lineIndex ?? 0
            if let line = pageLines.first?.indices.contains(idx) == true ? pageLines[0][idx] : nil {
                // 用 pattern 提取或直接整行
                if !rule.pattern.isEmpty, let m = firstMatch(rule.pattern, in: line) {
                    value = m.group
                    snippet = line
                } else {
                    value = line
                    snippet = line
                }
                pageIdx = 0
                source = .line
            }
        case .labelRight:
            let label = rule.label ?? extractLabel(from: rule.pattern)
            if let label, !label.isEmpty {
                // 在同一行找标签，取右侧内容
                for (pi, lines) in pageLines.enumerated() {
                    for line in lines where line.contains(label) {
                        let right = afterLabel(line, label: label)
                        let vp = rule.valuePattern ?? rule.pattern
                        if let m = firstMatch(vp, in: right) ?? firstMatch(vp, in: line) {
                            value = m.group
                            snippet = line
                            pageIdx = pi
                            source = .labelRight
                            break
                        }
                        // 右侧为空或非数字：取标签后第一个非空片段
                        let trimmed = right.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !trimmed.isEmpty {
                            value = trimmed.components(separatedBy: " ").first ?? trimmed
                            snippet = line
                            pageIdx = pi
                            source = .labelRight
                            break
                        }
                    }
                    if value != nil { break }
                }
            }
        case .labelBelow:
            let label = rule.label ?? extractLabel(from: rule.pattern)
            if let label, !label.isEmpty {
                outer: for (pi, lines) in pageLines.enumerated() {
                    for (li, line) in lines.enumerated() where line.contains(label) {
                        if li + 1 < lines.count {
                            let below = lines[li + 1]
                            let vp = rule.valuePattern ?? rule.pattern
                            if let m = firstMatch(vp, in: below) {
                                value = m.group; snippet = below; pageIdx = pi; source = .labelBelow
                                break outer
                            }
                            value = below; snippet = below; pageIdx = pi; source = .labelBelow
                            break outer
                        }
                    }
                }
            }
        }
        guard var v = value else { return nil }
        v = rule.cleaning.apply(v)
        if v.isEmpty { return nil }
        return ExtractedField(name: rule.name, value: v, pageIndex: pageIdx,
                              confidence: max(0.1, min(1.0, rule.baseConfidence * confidenceFactor)),
                              snippet: snippet.trimmingCharacters(in: .whitespacesAndNewlines),
                              source: source, ruleName: rule.name)
    }

    /// 提取正则中请求的标签文字（如 `(?:发票号码|发票号)` 取第一个分支），用于 label 位置兜底。
    private static func extractLabel(from pattern: String) -> String? {
        // 简单提取括号内第一个中文词
        guard let start = pattern.firstIndex(of: "("), let end = pattern[start...].firstIndex(of: ")") else { return nil }
        let inner = String(pattern[pattern.index(after: start)..<end])
            .replacingOccurrences(of: "?:", with: "")
            .replacingOccurrences(of: "：", with: "")
            .replacingOccurrences(of: ":", with: "")
        let pieces = inner.split(separator: "|").map { String($0).replacingOccurrences(of: "\\s*", with: "").replacingOccurrences(of: "[", with: "").replacingOccurrences(of: "]", with: "") }
        return pieces.first { !$0.isEmpty }
    }

    private static func afterLabel(_ line: String, label: String) -> String {
        guard let r = line.range(of: label) else { return "" }
        var rest = String(line[r.upperBound...])
        rest = rest.trimmingCharacters(in: .whitespaces)
        while let f = rest.first, "：: 　\t".contains(f) { rest.removeFirst(); rest = rest.trimmingCharacters(in: .whitespaces) }
        return rest
    }

    struct RegexMatch {
        let group: String
        let snippet: String
        let range: NSRange
    }

    static func firstMatch(_ pattern: String, in text: String) -> RegexMatch? {
        guard !pattern.isEmpty, let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return nil }
        let ns = text as NSString
        guard let m = regex.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) else { return nil }
        let groupRange = m.numberOfRanges > 1 && m.range(at: 1).location != NSNotFound ? m.range(at: 1) : m.range(at: 0)
        let group = ns.substring(with: groupRange)
        let lineRange = ns.lineRange(for: m.range(at: 0))
        let snippet = ns.substring(with: lineRange).trimmingCharacters(in: .whitespacesAndNewlines)
        return RegexMatch(group: group, snippet: snippet, range: m.range(at: 0))
    }

    private static func pageOf(range: NSRange, fullText: String, pageLines: [[String]]) -> Int {
        // 通过累计每页字符偏移映射回页码
        let ns = fullText as NSString
        let target = min(range.location, max(0, ns.length - 1))
        var offset = 0
        for (i, lines) in pageLines.enumerated() {
            let pageLen = lines.joined(separator: "\n").utf16.count
            if target < offset + pageLen || i == pageLines.count - 1 { return i }
            offset += pageLen + 1
        }
        return 0
    }

    /// 自然语言兜底：日期 / 金额 / 机构名（NLTagger），只在规则库未命中时使用。
    public static func naturalLanguageFallback(text: String) -> [String: String] {
        var out: [String: String] = [:]
        // 日期：NLTagger
        let tagger = NLTagger(tagSchemes: [.nameType, .lexicalClass])
        tagger.string = text
        var orgs: [String] = []
        tagger.enumerateTags(in: text.startIndex..<text.endIndex, unit: .word, scheme: .nameType,
                             options: [.omitWhitespace, .omitPunctuation]) { tag, range in
            if tag == .organizationName { orgs.append(String(text[range])) }
            return true
        }
        if let org = orgs.first { out["机构"] = org }
        // 金额正则兜底
        if let m = firstMatch(#"[¥￥]\s*([0-9,]+\.\d{2})"#, in: text) { out["金额"] = m.group }
        // 日期正则兜底
        if let m = firstMatch(#"(\d{4}\s*[年\-/.]\s*\d{1,2}\s*[月\-/.]\s*\d{1,2}\s*日?)"#, in: text) { out["日期"] = m.group }
        return out
    }
}

/// OCR 桥接（PDFConvertKit 不直接依赖 PDFOCRKit，使用 Vision 本地轻封装避免循环依赖）。
enum OCRServiceBridge {
    static func recognizePage(page: PDFPage, pageIndex: Int) -> [String]? {
        guard let cg = Rasterizer.render(page: page, dpi: 200) else { return nil }
        return VisionOCR.recognizeLines(cgImage: cg)
    }
}

import Vision

enum VisionOCR {
    static func recognizeLines(cgImage: CGImage) -> [String] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.recognitionLanguages = ["zh-Hans", "en-US"]
        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        guard (try? handler.perform([request])) != nil else { return [] }
        return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
    }
}
