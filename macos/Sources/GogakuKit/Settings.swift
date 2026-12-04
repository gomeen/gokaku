import Foundation
import AppKit
import CGogakuCore

/// 可配置快捷键的规范绑定。
/// - `key` 是规范键标识（小写字母、数字、`f1`…`f19`、`return`、标点等），
///   平台层负责与 keyCode／生成字符互转，不进入共享核心 C ABI。
/// - `modifiers` 用 NSEvent.ModifierFlags rawValue，只取四修饰位。
/// - `disabled == true` 表示用户明确清除；旧格式缺省该字段时不等于清除。
public struct Shortcut: Codable, Equatable {
    public var key: String
    public var modifiers: UInt
    public var disabled: Bool

    public init(key: String, modifiers: UInt, disabled: Bool = false) {
        self.key = key
        self.modifiers = modifiers
        self.disabled = disabled
    }

    private enum CodingKeys: String, CodingKey { case key, modifiers, disabled }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        key = try c.decode(String.self, forKey: .key)
        modifiers = try c.decode(UInt.self, forKey: .modifiers)
        disabled = try c.decodeIfPresent(Bool.self, forKey: .disabled) ?? false
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(key, forKey: .key)
        try c.encode(modifiers, forKey: .modifiers)
        // 默认不写 disabled 字段：旧二进制（无该字段解码）仍可读取。
        if disabled { try c.encode(true, forKey: .disabled) }
    }

    public var isValid: Bool { !disabled && !key.isEmpty && modifiers != 0 }
}

/// 按应用默认英文列表项：旧格式是 `[String]`（bundle id，全部启用），
/// 新格式带每项启用状态；关闭后仍保留该行。
public struct EnglishAppEntry: Codable, Equatable {
    public var id: String
    public var enabled: Bool
    public init(id: String, enabled: Bool = true) {
        self.id = id
        self.enabled = enabled
    }

    private enum CodingKeys: String, CodingKey { case id, enabled }

    public init(from decoder: Decoder) throws {
        if let container = try? decoder.singleValueContainer(),
           let legacy = try? container.decode(String.self) {
            self.init(id: legacy, enabled: true)
            return
        }
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(id: try c.decode(String.self, forKey: .id),
                  enabled: try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true)
    }

    public func encode(to encoder: Encoder) throws {
        // 启用中的条目输出旧格式纯字符串；只有停用条目才写对象形式，
        // 保证随包同建的旧二进制在未使用停用功能时仍可整文件解码。
        if enabled {
            var c = encoder.singleValueContainer()
            try c.encode(id)
        } else {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(id, forKey: .id)
            try c.encode(enabled, forKey: .enabled)
        }
    }
}

public struct SpellingIssue: Equatable, Codable, Sendable {
    public let location: Int
    public let length: Int
    public let explanation: String
    public init(location: Int, length: Int, explanation: String) { self.location = location; self.length = length; self.explanation = explanation }
}
public enum Spelling {
    /// 在专用辅助进程调用，避免系统同步词典检查阻塞按键/UI。
    public static func check(_ text: String, ignored: Set<String>) -> [SpellingIssue] {
        let ns = text as NSString
        guard let regex = try? NSRegularExpression(pattern: #"\S+"#) else { return [] }
        var result: [SpellingIssue] = []
        for match in regex.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            let range = match.range, token = ns.substring(with: range)
            let end = NSMaxRange(range)
            // 尾部纯字母仍在输入，不在每个字母上重复判错。
            if end == ns.length, token.last?.isLetter == true { continue }
            if token.contains("@") || token.contains("://") || token.contains("www.") || token.contains("_") || token.contains("/") || token.contains("=") || token.contains("`") || token.contains(".") && token.dropLast().contains(".") { continue }
            let cleaned = token.trimmingCharacters(in: .punctuationCharacters)
            if ignored.contains(cleaned.lowercased()) || cleaned.count <= 1 || cleaned.contains(where: { $0.isNumber }) { continue }
            // 专名/品牌/缩写采取保守免标记。
            if cleaned.first?.isUppercase == true || cleaned != cleaned.lowercased() { continue }
            let local = NSSpellChecker.shared.checkSpelling(of: cleaned, startingAt: 0, language: "en_US", wrap: false, inSpellDocumentWithTag: 0, wordCount: nil)
            guard local.location != NSNotFound else { continue }
            let offset = (token as NSString).range(of: cleaned).location
            if offset != NSNotFound {
                result.append(SpellingIssue(location: range.location + offset + local.location, length: local.length,
                                            explanation: "疑似拼写问题；词典未识别此表达，不代表一定错误。可继续输入或加入忽略词。"))
            }
        }
        return result
    }
}
public struct AppPreference: Codable {
    public var mode: InputMode = .normal
    public var direction: Direction = .zhToEn
    public init() {}
}

/// 快捷键配置命令。固定操作不在此列，仅用于冲突检查与展示。
public enum ConfigurableCommand: String, CaseIterable, Sendable {
    case modeSwitch = "gogaku.mode"
    case directionSwitch = "gogaku.direction"

    public static var uiCases: [ConfigurableCommand] {
        #if GOGAKU_LITE
        return []
        #else
        return Array(allCases)
        #endif
    }

    /// 运行时过滤（完整版内 Lite 模式）：Lite 生效时不提供学习类命令。
    /// GOGAKU_LITE 构建恒为空，与编译期裁剪一致。
    public static func uiCases(liteModeEnabled: Bool) -> [ConfigurableCommand] {
        #if GOGAKU_LITE
        return []
        #else
        return liteModeEnabled ? [] : Array(allCases)
        #endif
    }

    /// 按设置取当前应显示的命令（设置页唯一入口）。
    public static func uiCases(for settings: Settings) -> [ConfigurableCommand] {
        uiCases(liteModeEnabled: settings.liteModeEnabled)
    }

    public var displayName: String {
        switch self {
        case .modeSwitch: return "普通／学习"
        case .directionSwitch: return "学习方向"
        }
    }

    public var detail: String {
        switch self {
        case .modeSwitch: return "切换中文输入与语言学习模式"
        case .directionSwitch: return "切换中文到英语、英语到中文"
        }
    }

    public func shortcut(in settings: Settings) -> Shortcut {
        switch self {
        case .modeSwitch: return settings.modeShortcut
        case .directionSwitch: return settings.directionShortcut
        }
    }

    public func setShortcut(_ shortcut: Shortcut, in settings: inout Settings) {
        switch self {
        case .modeSwitch: settings.modeShortcut = shortcut
        case .directionSwitch: settings.directionShortcut = shortcut
        }
    }

    public var defaultShortcut: Shortcut {
        switch self {
        case .modeSwitch: return Shortcut(key: "k", modifiers: NSEvent.ModifierFlags([.control, .shift]).rawValue)
        case .directionSwitch: return Shortcut(key: "j", modifiers: NSEvent.ModifierFlags([.control, .shift]).rawValue)
        }
    }
}
public struct CandidateThemeID: RawRepresentable, Codable, Hashable, Sendable {
    public let rawValue: String
    public init?(rawValue: String) {
        guard !rawValue.isEmpty, rawValue.utf8.count <= 256,
              !rawValue.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else { return nil }
        self.rawValue = rawValue
    }
    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        let value = try c.decode(String.self)
        guard let id = Self(rawValue: value) else {
            throw DecodingError.dataCorruptedError(in: c, debugDescription: "Invalid theme ID")
        }
        self = id
    }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(rawValue)
    }
    public static let rimeMacOSLike = Self(rawValue: "rime-macos-like")!
    public static let gogaku = Self(rawValue: "gogaku")!
    public static let claude = Self(rawValue: "claude")!
    public static let grok = Self(rawValue: "grok")!
    public static let witch = Self(rawValue: "witch")!
    public static let herdr = Self(rawValue: "herdr")!
}
/// 普通模式输入方案（共享核心 GcScheme，经 settings_contract 的 gc_scheme_from_id 唯一映射）。
/// rawValue 即 settings.json 的 inputScheme 字符串；新增方案必须同步共享核心的映射表。
public enum InputScheme: String, Codable, Sendable, CaseIterable {
    case xiaohe
    case fullPinyin
    case ziranma
    case mspy
    case abc
    case ziguang
    case pinyinjiajia
    case gb

    /// 设置页显示名（与 Windows settings.cpp 的表同文案，双端一致）。
    public var displayName: String {
        switch self {
        case .xiaohe: return "小鹤双拼"
        case .fullPinyin: return "全拼"
        case .ziranma: return "自然码"
        case .mspy: return "微软双拼"
        case .abc: return "智能ABC"
        case .ziguang: return "紫光双拼"
        case .pinyinjiajia: return "拼音加加"
        case .gb: return "国标双拼"
        }
    }

    /// 共享核心 GcScheme 数值；映射表唯一住在 settings_contract（gc_scheme_from_id），
    /// 未知 ID 由共享核心回退小鹤，平台侧不写第二份容错。
    public var coreValue: Int32 { gc_scheme_from_id(rawValue) }
    /// 模糊音对，按共享核心 GC_FUZZY_* 位标志。
    public static let fuzzyPairs: [(id: String, mask: UInt32)] = [
        ("z-zh", 1 << 0), ("c-ch", 1 << 1), ("s-sh", 1 << 2),
        ("n-l", 1 << 3), ("f-h", 1 << 4), ("l-r", 1 << 5),
        ("an-ang", 1 << 6), ("en-eng", 1 << 7), ("in-ing", 1 << 8),
    ]
}
/// 按应用默认英文的出厂列表（规格表，2026-10-31 裁决）。
public let defaultEnglishApps = [
    "com.raycast.macos", "com.microsoft.VSCode", "md.obsidian",
    "com.todesktop.230313mzl4w4u92", "dev.zed.Zed", "com.mitchellh.ghostty",
    "dev.warp.Warp-Stable", "com.cmux.cmux", "app.otter.otty",
]

/// 旧 `settings.json` 的本地模型后端字段已在共享核心的迁移里消耗，Swift 侧不再读它。

public enum CandidateArrangement: String, Codable, Sendable {
    case vertical
    case horizontal
}

public enum CandidateRenderer: String, Codable, Sendable {
    case bitmap
    case system
}

public struct Settings: Codable {
    public var recording = true
    public var excludedApplications: Set<String> = []
    public var ignoredWords: Set<String> = []
    public var applications: [String: AppPreference] = [:]
    public var modeShortcut = Shortcut(key: "k", modifiers: NSEvent.ModifierFlags([.control, .shift]).rawValue)
    public var directionShortcut = Shortcut(key: "j", modifiers: NSEvent.ModifierFlags([.control, .shift]).rawValue)
    /// A stable ID leaves the rendering layer open for user-selectable themes.
    public var candidateTheme: CandidateThemeID = .rimeMacOSLike
    public var userCandidateThemes: [CandidateTheme] = []
    /// 内置主题的覆盖补丁（键为内置 ID，值为相对出厂主题的 JSON Merge Patch）。
    /// 合并与求差只在共享核心实现；这里只负责原样存取。`null` 值表示删除该
    /// 键（例如 `"dark": null` 把双色主题改为单色）。
    public var builtinThemeOverrides: [String: JSONValue] = [:]

    /// 套用覆盖补丁后的内置主题。
    public var effectiveBuiltinThemes: [CandidateTheme] {
        BuiltinCandidateThemes.effective(overrides: builtinThemeOverrides)
    }

    /// 这个内置主题是否有覆盖（列表里显示「已修改」、启用「恢复默认」）。
    public func overrideIsActive(_ id: CandidateThemeID) -> Bool {
        builtinThemeOverrides[id.rawValue] != nil
    }

    /// 内置 ID 始终优先；已删除或无效的主题回退到旧默认外观。
    public var resolvedCandidateTheme: CandidateTheme {
        // 旧默认 ID 固定用出厂配色与历史渲染，不受覆盖影响。
        if candidateTheme == .rimeMacOSLike { return BuiltinCandidateThemes.theme(.rimeMacOSLike) }
        if let builtin = effectiveBuiltinThemes.first(where: { $0.id == candidateTheme }) { return builtin }
        return userCandidateThemes.first(where: { $0.id == candidateTheme && $0.isValid })
            ?? BuiltinCandidateThemes.theme(.rimeMacOSLike)
    }
    // 普通模式（2026-10-31 输入习惯裁决）。
    public var inputScheme: InputScheme = .xiaohe
    public var fuzzyPinyin: Set<String> = []                       // 默认全关
    public var candidateFontSize: Int = 14                         // 12–16
    public var candidateLayout: CandidateArrangement = .vertical
    public var candidateRenderer: CandidateRenderer = .bitmap
    public var horizontalPageSize: Int = 7                           // 4–9，仅横排
    public var verticalPageSize: Int = 9                            // 4–9，仅竖排
    public var glossEnabled = true                                 // 英文释义注释
    public var inputLettersEnabled = true                          // 输入区字母（marked text）
    public var fullPinyinPreedit = true                            // ni'hao / nihc
    public var frequencyEnabled = true                             // 中文调频
    public var englishCandidatesEnabled = true
    /// 按应用默认英文：新格式带启用状态；计算属性输出启用中的 bundle id。
    public var appDefaultEnglish: [EnglishAppEntry] = defaultEnglishApps.map { EnglishAppEntry(id: $0) }
    /// 学习翻译（火山 NMT，2026-11-06 双端统一计划）：默认关闭。
    /// 只有用户保存凭据并显式启用后才发送学习源文；关闭即回门禁态。
    public var learningTranslationEnabled = false
    /// 设置结构版本：2 起移除本地模型后端/beam。旧配置迁移见 init(from:)。
    public var schemaVersion = 2
    /// 全局输入模式状态（2026-11-04 用户裁决：全局一个普通／学习状态，
    /// 切换应用保持不变，优先级高于按应用默认英文；取代按应用模式记忆）。
    public var preferredMode: InputMode = .normal
    public var preferredDirection: Direction = .zhToEn
    /// 火山翻译本月免费额度用量（客户端计量：YYYY-MM ＋ 已发送字符数）。
    /// 官方无免费用量查询接口（控制台专有），故由输入法按 Unicode 标量数
    /// 自行累计（与火山计费口径 input_characters 对齐），自然月自动清零。
    public var volcengineUsageMonth = ""
    public var volcengineUsageCharacters = 0
    /// 完整版内 Lite 模式（2026-11-18）：学习入口全隐藏、释义关闭的运行时观感，
    /// 数据全部保留、随时可切回。仅完整版有意义；GOGAKU_LITE 构建没有学习代码，
    /// 不读写这两个字段的语义（仍参与解码与共享契约规范化）。
    public var liteModeEnabled = false
    /// 首次打开设置应用时的一次性「选择你的使用模式」是否已完成。
    public var modeOnboardingCompleted = false

    private enum CodingKeys: String, CodingKey {
        case recording, excludedApplications, ignoredWords, applications
        case modeShortcut, directionShortcut, candidateTheme, userCandidateThemes
        case builtinThemeOverrides
        case inputScheme, fuzzyPinyin, candidateFontSize, candidateLayout, candidateRenderer, horizontalPageSize, verticalPageSize, glossEnabled
        case inputLettersEnabled, fullPinyinPreedit, frequencyEnabled
        case englishCandidatesEnabled, appDefaultEnglish
        case learningTranslationEnabled, schemaVersion
        case preferredMode, preferredDirection
        case volcengineUsageMonth, volcengineUsageCharacters
        case liteModeEnabled, modeOnboardingCompleted
    }

    public init() {}

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        recording = try container.decodeIfPresent(Bool.self, forKey: .recording) ?? true
        excludedApplications = try container.decodeIfPresent(Set<String>.self, forKey: .excludedApplications) ?? []
        ignoredWords = try container.decodeIfPresent(Set<String>.self, forKey: .ignoredWords) ?? []
        applications = try container.decodeIfPresent([String: AppPreference].self, forKey: .applications) ?? [:]
        modeShortcut = try container.decodeIfPresent(Shortcut.self, forKey: .modeShortcut)
            ?? Shortcut(key: "k", modifiers: NSEvent.ModifierFlags([.control, .shift]).rawValue)
        directionShortcut = try container.decodeIfPresent(Shortcut.self, forKey: .directionShortcut)
            ?? Shortcut(key: "j", modifiers: NSEvent.ModifierFlags([.control, .shift]).rawValue)
        // 损坏主题单独丢弃，不能导致整份设置回退；内置 ID 不允许被用户主题覆盖。
        userCandidateThemes = (try? container.decode(LossyCandidateThemes.self, forKey: .userCandidateThemes).values) ?? []
        let raw = try? container.decode(String.self, forKey: .candidateTheme)
        let requested = raw.flatMap(CandidateThemeID.init(rawValue:)) ?? .rimeMacOSLike
        candidateTheme = (BuiltinCandidateThemes.all.contains { $0.id == requested } || userCandidateThemes.contains { $0.id == requested }) ? requested : .rimeMacOSLike
        // 补丁结构已经过共享核心规范化；这里只做解码，结构不对的条目单独丢弃。
        builtinThemeOverrides = (try? container.decodeIfPresent([String: JSONValue].self, forKey: .builtinThemeOverrides)) ?? [:]
        inputScheme = try container.decodeIfPresent(InputScheme.self, forKey: .inputScheme) ?? .xiaohe
        fuzzyPinyin = try container.decodeIfPresent(Set<String>.self, forKey: .fuzzyPinyin) ?? []
        candidateFontSize = min(16, max(12, try container.decodeIfPresent(Int.self, forKey: .candidateFontSize) ?? 14))
        candidateLayout = CandidateArrangement(rawValue: try container.decodeIfPresent(String.self, forKey: .candidateLayout) ?? "") ?? .vertical
        candidateRenderer = CandidateRenderer(rawValue: try container.decodeIfPresent(String.self, forKey: .candidateRenderer) ?? "") ?? .bitmap
        horizontalPageSize = min(9, max(4, try container.decodeIfPresent(Int.self, forKey: .horizontalPageSize) ?? 7))
        verticalPageSize = min(9, max(4, try container.decodeIfPresent(Int.self, forKey: .verticalPageSize) ?? 9))
        glossEnabled = try container.decodeIfPresent(Bool.self, forKey: .glossEnabled) ?? true
        inputLettersEnabled = try container.decodeIfPresent(Bool.self, forKey: .inputLettersEnabled) ?? true
        fullPinyinPreedit = try container.decodeIfPresent(Bool.self, forKey: .fullPinyinPreedit) ?? true
        frequencyEnabled = try container.decodeIfPresent(Bool.self, forKey: .frequencyEnabled) ?? true
        englishCandidatesEnabled = try container.decodeIfPresent(Bool.self, forKey: .englishCandidatesEnabled) ?? true
        if let legacy = try? container.decode([String].self, forKey: .appDefaultEnglish) {
            appDefaultEnglish = legacy.map { EnglishAppEntry(id: $0, enabled: true) }
        } else {
            appDefaultEnglish = try container.decodeIfPresent([EnglishAppEntry].self, forKey: .appDefaultEnglish)
                ?? defaultEnglishApps.map { EnglishAppEntry(id: $0) }
        }
        // 迁移（2026-11-06）：schema 1 的本地模型后端一律关闭学习翻译。
        // 规则已搬到共享核心（gc_settings_normalize），读盘前先规范化；这里
        // 只把规范结果解成类型，不再自己判版本。
        learningTranslationEnabled = try container.decodeIfPresent(Bool.self, forKey: .learningTranslationEnabled) ?? false
        schemaVersion = max(2, try container.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 2)
        preferredMode = InputMode(rawValue: try container.decodeIfPresent(String.self, forKey: .preferredMode) ?? "") ?? .normal
        preferredDirection = Direction(rawValue: try container.decodeIfPresent(String.self, forKey: .preferredDirection) ?? "") ?? .zhToEn
        volcengineUsageMonth = try container.decodeIfPresent(String.self, forKey: .volcengineUsageMonth) ?? ""
        volcengineUsageCharacters = try container.decodeIfPresent(Int.self, forKey: .volcengineUsageCharacters) ?? 0
        // 新字段可选解码：旧文件缺键＝关闭且未完成引导（仍会显示一次引导）。
        liteModeEnabled = try container.decodeIfPresent(Bool.self, forKey: .liteModeEnabled) ?? false
        modeOnboardingCompleted = try container.decodeIfPresent(Bool.self, forKey: .modeOnboardingCompleted) ?? false
    }

    /// 生效的英文释义开关：Lite 模式强制关闭，但**不覆写**存储的 `glossEnabled`，
    /// 切回完整模式后恢复用户此前的选择。
    public var effectiveGlossEnabled: Bool { liteModeEnabled ? false : glossEnabled }

    /// 学习功能门禁的唯一口径：学习翻译已启用且未处于 Lite 模式。
    /// 输入法、共享引擎会话与设置页的运行时过滤都只看这一处。
    public var learningEnabled: Bool {
        #if GOGAKU_LITE
        return false
        #else
        return learningTranslationEnabled && !liteModeEnabled
        #endif
    }

    /// 输入法使用的启用中的按应用默认英文 bundle id 列表。
    public var enabledDefaultEnglishApps: [String] {
        appDefaultEnglish.filter(\.enabled).map(\.id)
    }


    /// 普通模式分页大小（横排用 horizontalPageSize，竖排用 verticalPageSize；
    /// 解码与共享契约都已钳制 4–9）。
    public var effectiveNormalPageSize: Int {
        candidateLayout == .horizontal ? horizontalPageSize : verticalPageSize
    }

    /// 模糊音位标志（与共享核心 GC_FUZZY_* 一致）。
    public var fuzzyMask: UInt32 {
        var mask: UInt32 = 0
        for (id, bit) in InputScheme.fuzzyPairs where fuzzyPinyin.contains(id) { mask |= bit }
        return mask
    }

    /// 共享核心用户数据目录（调频与已学习词）。
    public static var chineseDirectory: URL { Paths.support.appendingPathComponent("chinese", isDirectory: true) }
    public static var customWordsPath: URL { Paths.support.appendingPathComponent("custom-words.tsv") }

    /// 读盘前先过共享核心的读侧规范化：默认值、类型鉗制、schema 迁移只有
    /// 一份实现（`shared/GogakuCore/settings_contract.cpp`）。规范化失败时
    /// 按无配置处理，与之前的解码失败一致。
    public static func normalize(_ data: Data) -> Data? {
        var buffer: UnsafeMutablePointer<CChar>?
        var length = 0
        var migrated: Int32 = 0
        let code = data.withUnsafeBytes { raw -> Int32 in
            guard let base = raw.bindMemory(to: CChar.self).baseAddress else { return 2 }
            return gc_settings_normalize(base, raw.count, &buffer, &length, &migrated)
        }
        guard code == 0, let output = buffer else { return nil }
        defer { gc_contract_free(output) }
        return Data(bytes: output, count: length)
    }

    public static func load(at directory: URL = Paths.support) -> Settings {
        guard let data = try? Data(contentsOf: directory.appendingPathComponent("settings.json")),
              let canonical = normalize(data),
              let value = try? JSONDecoder().decode(Settings.self, from: canonical) else { return Settings() }
        return value
    }

    /// 原子写入，不发送变更通知（通知由 SettingsStore 在成功落盘后发送，
    /// 避免失败时伪报成功）。文件权限仅当前用户可读写。
    public func save(at directory: URL = Paths.support) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try JSONEncoder().encode(self).write(to: directory.appendingPathComponent("settings.json"), options: .atomic)
    }
}
