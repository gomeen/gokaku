import AppKit
import InputMethodKit
import Carbon
import CGogakuCore
import GogakuKit
import GogakuHost

private struct FocusTarget: Equatable {
    let application: String
    let pid: pid_t
    let anchor: NSRange        // 该输入框的锚定选区（首次定位或提交后重锚），组合内粘性
    let selection: NSRange     // 当前选区（复查与展示用；组合中会被字母推动）
    let markedRange: NSRange   // 宿主报告的字母范围（location NSNotFound = 无）
    let rect: NSRect           // 本次读取有效的宿主光标矩形；未读取或无效时为零矩形
    // 宿主自报窗口层级（IMKTextInput.windowLevel，经 GogakuHost 快照带回）。
    // 只用于候选窗排序，不参与目标身份相等判断（见 ==）；未知时 valid=false、值为 0。
    let windowLevel: Int
    let windowLevelValid: Bool
    // IMK 每次返回的 client 代理不是同一实例，uniqueClientIdentifierString 也
    // 实测逐次变化；组合中字母会移动宿主选区，目标身份用「应用／进程＋锚点」
    // 比较，同框判断含字母范围规则（FocusRule，有单元测试）。
    static func == (lhs: FocusTarget, rhs: FocusTarget) -> Bool {
        lhs.application == rhs.application && lhs.pid == rhs.pid && lhs.anchor == rhs.anchor
    }
    var fieldID: String { "\(pid):\(anchor.location):\(anchor.length)" }
}

enum ShiftHeldEnglishKey {
    static func textToPassThrough(_ event: NSEvent, composing: Bool) -> String? {
        let otherModifiers: NSEvent.ModifierFlags = [.command, .control, .option, .function]
        guard !composing, event.type == .keyDown,
              event.modifierFlags.contains(.shift),
              event.modifierFlags.intersection(otherModifiers).isEmpty,
              let characters = event.characters,
              characters.unicodeScalars.count == 1,
              let scalar = characters.unicodeScalars.first,
              (65...90).contains(scalar.value) else { return nil }
        return characters
    }
}

/// Shift 单击判定：按住期间无其他按键且按时长 <600ms（规格表）。
struct ShiftClickTracker {
    // 与共享核心按键规格一致。修饰键的边沿判定由宿主前端负责。
    private static let maxDuration: TimeInterval = 0.6
    private var pressTime: TimeInterval?
    private var side: Int64 = 0
    private var otherKeySeen = false

    @discardableResult
    mutating func press(at timestamp: TimeInterval, side: Int64) -> Bool {
        if let pressTime, timestamp - pressTime < Self.maxDuration {
            // Orca 可能重复投递同一边沿。保留起始时间，另一侧 Shift 算第二个键。
            if self.side != side { markOtherKey() }
            return !otherKeySeen
        }
        // 部分宿主会漏掉释放沿。过期的按下沿不能挡住下一次单击。
        pressTime = timestamp
        self.side = side
        otherKeySeen = false
        return true
    }

    mutating func release(at timestamp: TimeInterval, side: Int64) -> Int64? {
        guard let pressTime, timestamp >= pressTime else { return nil }
        defer { self.pressTime = nil }
        guard !otherKeySeen, side == self.side, timestamp - pressTime < Self.maxDuration else { return nil }
        return side
    }

    mutating func markOtherKey() { otherKeySeen = true }

    /// 轮询代发后失效按下沿，宿主迟到的释放沿不能再次切换。
    mutating func expirePress() { pressTime = nil; otherKeySeen = true }

    var pressing: Bool { pressTime != nil }
}

/// 修饰键事件依赖宿主投递；Orca（Chromium 系）会投递但每个过渡双投递
/// （2026-11-02 侧车实测，已由事件通路幂等化修复）；企业微信（2026-11
/// 用户报告）投递按下沿但释放沿无产出，旧「全程无事件才代发」互斥守卫被
/// 按下沿事件满足，兜底与事件通路一起静默。现改为物理单击先立案，确认期
/// 按「释放沿证据」（noteReleaseHandled）判定归属：证据在按下后出现＝事件
/// 通路已负责，取消；缺失＝事件通路吞了释放沿，代发。正常宿主与 Orca 双
/// 投递的释放沿证据恒在，不双发。
private final class ShiftTapPoller {
    private var timer: Timer?
    private var shiftDown = false          // 上次采样的 Shift 状态
    private var pressTime: TimeInterval = 0
    private var otherKeySeen = false       // 按住期间出现过按键（含其他修饰键）
    /// 事件通路最近一次判定归属的 Shift 释放沿时刻。
    private var releaseEvidenceAt: TimeInterval = -10
    private var pendingFire: (press: TimeInterval, side: Int64)?
    private var pendingTimer: Timer?

    private let onShiftClick: (Int64) -> Void

    init(onShiftClick: @escaping (Int64) -> Void) { self.onShiftClick = onShiftClick }

    /// 25Hz 采样：兼顾快速单击捕获与开销（flagsState 为共享内存读取）。
    func start() {
        guard timer == nil else { return }
        shiftDown = Self.shiftNow()
        let t = Timer(timeInterval: 0.04, repeats: true) { [weak self] _ in self?.sample() }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    func stop() {
        timer?.invalidate(); timer = nil
        resetGesture()
    }

    /// 失焦时撤销在途单击，重新采样基线。进入时已经按着的 Shift 不属于新目标。
    func resetGesture() {
        pendingTimer?.invalidate(); pendingTimer = nil
        pendingFire = nil
        shiftDown = timer != nil && Self.shiftNow()
        pressTime = 0
        otherKeySeen = false
        releaseEvidenceAt = -10
    }

    /// 事件通路已接管单击或判定本轮无效，确认期据此取消代发。
    func noteReleaseHandled() { releaseEvidenceAt = ProcessInfo.processInfo.systemUptime }

    /// 按住期间出现按键（keyDown／其他修饰键事件）→ 取消单击资格。
    func markOtherKey() { if pressTime > 0 { otherKeySeen = true } }

    private static func flagsNow() -> CGEventFlags { CGEventSource.flagsState(.combinedSessionState) }
    private static func shiftNow() -> Bool { flagsNow().contains(.maskShift) }

    private func sample() {
        let now = ProcessInfo.processInfo.systemUptime
        let flags = Self.flagsNow()
        let shift = flags.contains(.maskShift)
        let other = flags.intersection([.maskCommand, .maskControl, .maskAlternate, .maskSecondaryFn]).rawValue != 0
        if shift && !shiftDown {
            shiftDown = true; pressTime = now; otherKeySeen = other
        } else if !shift && shiftDown {
            shiftDown = false
            let press = pressTime
            pressTime = 0
            // 与事件通路同一规格立案：<600ms、按住期间无其他按键／修饰键。
            // 是否代发改在确认期按「释放沿证据」判定（2026-11 企业微信兼容）：
            // 确认窗（200ms）内事件通路处理过释放沿形态事件（含迟到补投）→
            // 本轮归事件通路，取消；否则事件通路吞了释放沿（或以杂修饰形态
            // 判死单击）→ 代发。正常宿主与双投递宿主（Orca）的释放沿都在
            // 释放采样前处理完毕，证据时间不早于按下采样时间，恒取消不双发。
            if press > 0, !otherKeySeen, now - press < 0.6 {
                pendingFire = (press, 0)
                let t = Timer(timeInterval: 0.2, repeats: false) { [weak self] _ in self?.confirmPendingFire() }
                RunLoop.main.add(t, forMode: .common)
                pendingTimer = t
            }
        } else if other {
            markOtherKey()
        }
    }

    private func confirmPendingFire() {
        pendingTimer = nil
        guard let (press, side) = pendingFire else { return }
        pendingFire = nil
        // 按下观测之后事件通路处理过释放沿 → 本轮由事件通路负责，不代发。
        guard releaseEvidenceAt < press else { return }
        onShiftClick(side)
    }
}

@objc(GogakuInputController)
final class GogakuInputController: IMKInputController {
    /// 共享引擎（词库只加载一次）；本控制器只是调用方。
    private let hub = EngineHub.shared
    /// 活跃控制器弱引用：热更新退出请求按它结束当前组合。
    static weak var active: GogakuInputController?
    // 学习会话不再由控制器持有：共享会话在 EngineHub，全部经
    // hub.learningSession（创建）／existingLearningSession（读）访问。
    private var focus: UInt64 = 0
    private var target: FocusTarget?
    private var active: Bool { Self.active === self }
    private var engineAvailable = false
    private var pendingEdits = 0
    private var displayed: CompositionView?
    private var markedShown = ""
    private var markedCaret = -1
    #if GOGAKU_VALIDATION
    private var compositionStart: UInt64?
    #endif
    private var committed = Set<UUID>()
    private var settings = Settings.load()
    private var mode: InputMode = .normal
    private var direction: Direction = .zhToEn
    private var application = ""
    private var sourceIndex = 0
    private var requestedSpellStamp: InputStamp?
    private var shiftTracker = ShiftClickTracker()
    /// Shift 单击轮询兜底：覆盖不投递／只投按下沿／释放沿被吞的宿主
    /// （2026-11 企业微信兼容；判定细节见 ShiftTapPoller 注释）。
    /// 学习模式下的 Shift 单击：切中→英／英→中方向（2026-11 用户裁决），
    /// 不进普通模式的临时英文路径。
    private func handleShiftClickInLearning() {
        guard learningEnabled else { NSSound.beep(); return }
        toggleDirection(nil)
    }
    private lazy var shiftPoller = ShiftTapPoller { [weak self] side in
        self?.handleShiftClick(side, deliveredByHost: false)
    }

    private func handleShiftClick(_ side: Int64, deliveredByHost: Bool) {
        guard active, engineAvailable else { return }
        if !deliveredByHost { shiftTracker.expirePress() }
        if mode == .learning {
            if deliveredByHost { shiftPoller.noteReleaseHandled() }
            handleShiftClickInLearning()
            return
        }
        guard let current = currentTarget() else {
            // 读数如果只是暂时不可用，同一目标的轮询确认还可以再检查一次。
            if !deliveredByHost { suspend() }
            return
        }
        guard active else { return }
        if deliveredByHost { shiftPoller.noteReleaseHandled() }
        _ = handleNormalSync(.shiftClick(side: side), at: current, fieldChanged: target == nil)
    }
    private var flushWork: DispatchWorkItem?
    /// 当前有效显示位置（宿主光标矩形）；nil＝面板隐藏但组合保留。
    /// 与目标身份锚点分离：位置变化不改变目标身份。
    private var displayRect: NSRect?
    /// 上一组合的显示锚点（跨词保留）：无锚点回退（AnchorFallback，2026-11
    /// 企业微信兼容）的第一优先来源。换字段／失焦／配置复位时清零。
    private var carriedAnchorRect: NSRect?
    /// 字段证据丢失（hidePanelKeepComposition）标记：丢失期间无锚点不回退
    /// （旧锚点可能属于别的输入框）；复查恢复字段一致后清除。
    private var hiddenByFieldLoss = false
    /// 连续字段证据丢失次数：宿主在布局更新时会瞬时读不到字段（微信实测），
    /// 单次失败不能隐藏面板，否则候选窗一闪即失。
    private var fieldLossStreak = 0

    /// 引擎侧「当前确有组合」的独立事实（组合中的原编码）。
    ///
    /// 与 `displayed` 分开：`displayed` 是渲染缓存，目标读数失败、面板隐藏时
    /// 会被清空；而**组合本身还在**。破坏性按键的归属判定必须看这份事实，
    /// 否则宿主一次瞬时读不到身份，退格就漏给宿主、删掉用户已提交的正文
    /// （2026-11-13 用户事故）。
    private var composingRaw = ""
    /// 锚点瞬移过滤器（AnchorPlausibility）的连续可疑计数；组合开始/结束、
    /// 换目标、隐藏面板时随 displayRect 一并清零。
    private var anchorSuspectStreak = 0
    /// 锚点确立（displayRect 首次取得有效值）以来的有效读数序号，供宽限窗
    /// （AnchorPlausibility.graceReads）推进首入错位更快自愈；与 streak 同点
    /// 清零。零矩形冻结不推进（无有效读数）。
    private var anchorAgeReads = 0
    /// displayRect 只是组合前的临时锚点（首键 pre-read 或 AnchorFallback），尚无组合内
    /// 读数印证：组合内首个有效读数直接采纳，不过瞬移过滤（2026-11-10 Orca
    /// 终端：pre-read 可能是 shell 行的陈旧矩形）。仅在 displayRect 非空时有意义。
    private var displayRectProvisional = false
    /// 组合中的位置复查定时器（100ms；处理滚动／窗口移动；无组合或失焦立即停止）。
    private var positionTimer: Timer?
    // 学习功能门禁（2026-11-06 双端统一计划）：默认关闭；用户保存火山凭据并
    // 显式启用后才进入学习模式。完整版内 Lite 模式生效时同一门禁关闭（
    // 2026-11-18）；GOGAKU_LITE 构建没有学习代码。口径只有一处：
    // `Settings.learningEnabled`，与 EngineHub.learningSession 同源。
    private var learningEnabled: Bool { settings.learningEnabled }
    /// 学习快捷键（⌃⇧K／⌃⇧J）是否参与按键匹配。GOGAKU_LITE 保持既有行为
    /// （按下只提示未启用）；完整版内 Lite 模式入口已隐藏，按键交还宿主，
    /// 不切换也不蜂鸣。
    private var learningShortcutsActive: Bool {
        #if GOGAKU_LITE
        return true
        #else
        return !settings.liteModeEnabled
        #endif
    }

    private lazy var spelling: TranslationService = {
        // 与翻译共用同一个随包 helper 及其解析规则（bundle 内 → 已安装通道）。
        let service = TranslationService(executable: LearningTranslation.serviceConfiguration().executable,
                                         arguments: ["--spell"])
        service.onResult = { [weak self] result in
            guard let self else { return }
            // 拼写结果写入共享学习会话（引擎队列），随 publishLearning 渲染。
            // 结果带结果期 stamp，核心按同修订守卫拒绝过期结果（编辑使旧范围
            // 失效）；入会话后逐键发布不再覆盖丢失，译文未就绪阶段同样可见。
            self.hub.async {
                self.hub.existingLearningSession?.setIssues(result.issues ?? [], stamp: result.stamp)
                self.publishLearning(generation: result.stamp.focus)
            }
        }
        return service
    }()

    private var panel: CandidatePanel { CandidatePanel.shared }

    /// 「中／英」Shift 单击提示，0.8 秒自动消失。
    private lazy var toast: ToastWindow = {
        let t = ToastWindow()
        return t
    }()

    private let records = LearningStore()
    /// 学习中→英走普通核心路径时的应用哨兵：绕开按应用默认英文（学习组合
    /// 始终组中文），与真实应用隔离；核心按键语义与普通模式完全一致。
    private static let learningCoreApp = "org.gogaku.learning"
    /// 已知译文（学习中→英）：来自候选预译与历史提交；注释即提交文本。
    private var translationMemory: [String: String] = [:]
    /// 逐候选预译：高亮优先，串行逐个请求（同一服务内不超一个在飞，
    /// 避免 latest-wins 丢请求）。
    private var eagerInFlight: String?
    private var eagerBacklog: [String] = []
    /// 预译失败计次（按源文）：达到上限的候选不再自动重发——失败不入服务
    /// 缓存，曾构成同一候选无限重发的 busy loop。
    private var eagerAttempts: [String: Int] = [:]
    /// 在飞未返回时的兜底重泵任务与连续计数（上限≈10s，与服务超时对齐）。
    private var eagerPumpRetryWork: DispatchWorkItem?
    private var eagerPumpRetryCount = 0
    /// 预译专用服务：与提交／英→中请求隔离，避免互相顶掉在飞请求。
    private lazy var eagerTranslator = makeEagerTranslator()
    /// 译文未就绪的提交：缓冲后续按键，避免译文异步上屏与新组合交错。
    private struct PendingTranslatedCommit {
        let source: String
        let anchor: FocusTarget
        var buffer: [NSEvent]
    }
    private var pendingTranslatedCommit: PendingTranslatedCommit?
    /// 提交合并等待窗口（2026-11-20 裁决 B）：同一源文预译在飞时挂起提交
    /// 等待其结果直接上屏；超时回退自发 commit 请求（原有路径）。消除同一
    /// 源文 eager＋commit 双请求。语义见 GogakuKit.CommitMergeWindow。
    private lazy var commitMergeWindow = CommitMergeWindow { [weak self] source in
        // 超时兜底（主线程）：预译仍未回，按原路径自发 commit 请求；
        // pending 与按键缓冲保持原状，commit 结果由 finishCommitSwap 上屏。
        guard let self, let pending = self.pendingTranslatedCommit,
              pending.source == source else { return }
        self.translator.requestImmediately(TranslationRequest(
            stamp: InputStamp(mode: .learning, direction: .zhToEn),
            sourceID: "commit", source: source,
            resource: LearningTranslation.resourceID))
    }
    /// 英→中无译文阶段的延迟隐藏任务（防逐键闪烁）。
    private var enToZhHideWork: DispatchWorkItem?
    /// 本机本月请求字符统计：成功结果才计数，优先使用服务端计费口径
    /// `Extra.input_characters`，缺失时按 Unicode 标量估算；自然月自动清零。
    /// 该统计只代表本机发出且成功的请求，不代表账户余额或官方账本。
    private func meterVolcengineUsage(_ result: TranslationResult) {
        guard result.error == nil, result.cached != true,
              let target = result.target, !target.isEmpty else { return }
        let month = Self.currentMonthID()
        if settings.volcengineUsageMonth != month {
            settings.volcengineUsageMonth = month
            settings.volcengineUsageCharacters = 0
        }
        // 优先用服务端计费字符数（Extra.input_characters，与官方账本逐字对齐）；
        // 旧响应缺该字段时回退客户端标量估算。漏计余量：父进程超时杀 worker 时
        // 若服务端已处理则拿不到回包（少数；控制台用量统计页可核对全量）。
        settings.volcengineUsageCharacters += result.characters ?? result.source.unicodeScalars.count
        // 仅落盘用量字段（不发设置变更广播）：全量提交曾触发 reloadSettings→
        // suspend，火山后端下每句翻译成功即面板闪没（2026-11-04）。
        SettingsStore.shared.submitUsage(characters: settings.volcengineUsageCharacters,
                                         month: settings.volcengineUsageMonth)
    }

    /// 当前自然月标识（YYYY-MM，本地时区）。
    static func currentMonthID() -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM"
        return formatter.string(from: Date())
    }

    /// 学习翻译：随包 GogakuTranslator 辅助进程（火山 NMT）；设置开关变化时
    /// 销毁重建（rebuildLearningTranslatorIfNeeded）。请求按 sourceID 分路：
    /// commit＝提交替换（学习模式中→英）、eager＝高亮候选预译，
    /// 其余＝英→中组合会话请求。
    private lazy var translator = makeTranslator()

    private func makeTranslator() -> TranslationService {
        let configuration = LearningTranslation.serviceConfiguration()
        // 英→中连续输入防抖 300ms（2026-11 用户反馈）：逐键请求改停顿后单发；
        // 提交替换走 requestImmediately 不受影响。
        let service = TranslationService(executable: configuration.executable, arguments: configuration.arguments,
                                         debounceInterval: 0.30)
        service.onResult = { [weak self] result in
            guard let self else { return }
            // 计量收敛主线程：settings 状态只允许主线程变更。
            DispatchQueue.main.async { self.meterVolcengineUsage(result) }
            switch result.sourceID {
            case "commit":
                DispatchQueue.main.async { self.finishCommitSwap(result) }
            case "eager":
                DispatchQueue.main.async { self.applyEagerTranslation(result) }
            default:
                self.hub.async {
                    // 只有火山 NMT 的成功结果按 approved 进入候选；失败保留输入并
                    // 提示原文上屏。approved 不由「翻译成功」推导到其他资源。
                    if result.error == nil {
                        self.hub.existingLearningSession?.receive(result, approved: result.resource == LearningTranslation.resourceID)
                    } else {
                        self.hub.existingLearningSession?.translationFailed(
                            result, message: LearningTranslation.failureMessage(result.error ?? ""))
                    }
                    self.publishLearning(generation: result.stamp.focus)
                }
            }
        }
        return service
    }

    /// 预译专用服务：独立实例，避免与提交／英→中请求互相顶掉在飞请求。
    private func makeEagerTranslator() -> TranslationService {
        let configuration = LearningTranslation.serviceConfiguration()
        let service = TranslationService(executable: configuration.executable, arguments: configuration.arguments)
        service.onResult = { [weak self] result in
            DispatchQueue.main.async {
                self?.meterVolcengineUsage(result)
                self?.applyEagerTranslation(result)
            }
        }
        return service
    }

    /// 译文缓存有界；溢出直接清空（预译很快重建）。
    /// 英文输出统一小写（2026-11-04 用户裁决：全小写，不出现大写——
    /// 译文多在句子中间插入，机翻首字母大写观感不对）。
    private func storeTranslationMemory(_ source: String, _ target: String) {
        if translationMemory.count >= 256 { translationMemory.removeAll() }
        translationMemory[source] = target.lowercased()
    }

    /// 预译泵：applyNormal 重建 backlog 后立即执行（2026-11-20 用户裁决，
    /// 去掉 0.25s 防抖——「输入四键＋空格」全程常小于预译防抖＋火山 RTT，
    /// 注释从未来得及显示；首键即发，源文相同由 pump 去重，不增请求）。
    /// 结果链式续泵（applyEagerTranslation defer）不受影响。
    private func scheduleEagerPump() {
        pumpEagerBacklog()
    }

    /// 顺序泵出预译队列：一次只一个在飞请求；结果回来后续泵下一个。
    /// 用 requestImmediately 逐个发，避免同一服务的 latest-wins 丢请求。
    private func pumpEagerBacklog() {
        eagerPumpRetryWork?.cancel(); eagerPumpRetryWork = nil
        guard mode == .learning, direction == .zhToEn,
              let next = eagerBacklog.first(where: {
                  translationMemory[$0] == nil && (eagerAttempts[$0] ?? 0) < 2
              }) else { return }
        // 防重复请求（裁决 A）：同一源文已在飞或 backlog 与在飞相同均不重发——
        // applyNormal 每键重建 backlog 为同一高亮候选，逐键直泵不能放大请求。
        guard eagerInFlight != next else { return }
        guard eagerInFlight == nil else {
            // 在飞未返回：短延重泵兜底（上限≈10s，与服务超时对齐）。正常路径
            // 由在飞结果的续链先完成；此前泵遇在飞静默放弃且无重试，慢结果／
            // 丢结果（如设置重建 invalidate）会让停止后的译文无限期停摆。
            guard eagerPumpRetryCount < 40 else { return }
            eagerPumpRetryCount += 1
            let work = DispatchWorkItem { [weak self] in self?.pumpEagerBacklog() }
            eagerPumpRetryWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: work)
            return
        }
        eagerPumpRetryCount = 0
        eagerInFlight = next
        // 用当前组合 stamp 发起：applyEagerTranslation 以 stamp 匹配面板代次。
        let stamp = displayed?.stamp ?? InputStamp(mode: .learning, direction: .zhToEn)
        eagerTranslator.requestImmediately(TranslationRequest(stamp: stamp, sourceID: "eager", source: next,
                                                              resource: LearningTranslation.resourceID))
    }

    /// 预译结果：入译文缓存；把注释写进当前 displayed（注释＝真实提交文本）；
    /// 坐标可用时刷新面板；续泵下一个。
    private func applyEagerTranslation(_ result: TranslationResult) {
        let finished = eagerInFlight
        eagerInFlight = nil
        let stored = result.error == nil && result.target != nil && !result.target!.isEmpty && result.source == finished
        if stored, let translated = result.target {
            storeTranslationMemory(result.source, translated)
            eagerAttempts.removeValue(forKey: result.source)
        } else if let finished, result.source == finished {
            // 预译失败（错误或空译文）计次：超限后泵跳过该候选。
            eagerAttempts[finished, default: 0] += 1
        }
        // 提交合并（裁决 B）：该结果正是挂起提交等待的预译回包——直接完成
        // 提交上屏，不再等自发 commit 请求。必须在渲染 guard 之前：组合已随
        // 提交结束（displayed 已清空），渲染分支会提前 return，挂起提交就
        // 永远等不到结果（此前弹框从未显示英文的根因）。窗口已回退后的迟到
        // 结果不合并（fulfil 返回 false），照常只入 memory。
        if let pending = pendingTranslatedCommit, pending.source == result.source,
           commitMergeWindow.fulfilIfWaiting(source: result.source) {
            pendingTranslatedCommit = nil
            finishCommitSwap(result)
            pumpEagerBacklog()
            return
        }
        defer { pumpEagerBacklog() }
        // 注释入视图只受组合代次门控：渲染条件不满足（坐标暂不可读等）也要
        // 把注释留在 displayed——位置复查恢复显示时 re-enqueue 的就是已带
        // 注释的视图。此前渲染只有一次机会，失败后泵按 memory 判定完成，
        // 旧视图被原样盖回，停止输入后译文永不显示（2026-11 用户反馈）。
        guard mode == .learning, direction == .zhToEn,
              var view = displayed, view.stamp == result.stamp, pendingEdits == 0 else { return }
        view = view.annotatingHighlight(memory: translationMemory)
        displayed = view
        // 实际渲染仍需有效坐标与锚点；不可用时保留组合与已更新视图。
        guard let rect = displayRect, let anchor = target else { return }
        panel.render(view, at: rect, targetWindowLevel:
                     GGPanelTargetLevel(anchor.windowLevel, anchor.windowLevelValid))
    }

    /// 提交替换（学习模式中→英）：中文提交文本换成火山译文上屏。
    /// 纯非 CJK 提交（原编码、英文候选）按普通语义原样上屏。
    /// 中→英译文上屏后补一个尾随空格（2026-11 用户裁决：便于继续输入英文）。
    private static func withTrailingSpace(_ text: String) -> String {
        text.hasSuffix(" ") ? text : text + " "
    }

    private func commitLearningSwap(_ text: String, at anchor: FocusTarget, preWriteCheck: FocusTarget?) {
        let hasCJK = text.unicodeScalars.contains {
            (0x4E00...0x9FFF).contains($0.value) || (0x3400...0x4DBF).contains($0.value)
        }
        guard hasCJK else { insertCommit(text, at: anchor, preWriteCheck: preWriteCheck); return }
        if let translated = translationMemory[text] {
            insertCommit(Self.withTrailingSpace(translated), at: anchor, preWriteCheck: preWriteCheck)
            return
        }
        // 提交合并（裁决 B）：同一源文的预译在飞时挂起提交等待其结果
        //（≤400ms 兜底），不再自发重复请求；超时或失败走原 requestImmediately。
        if eagerInFlight == text {
            pendingTranslatedCommit = PendingTranslatedCommit(source: text, anchor: anchor, buffer: [])
            commitMergeWindow.begin(source: text)
            return
        }
        pendingTranslatedCommit = PendingTranslatedCommit(source: text, anchor: anchor, buffer: [])
        translator.requestImmediately(TranslationRequest(stamp: InputStamp(mode: .learning, direction: .zhToEn),
                                                         sourceID: "commit", source: text,
                                                         resource: LearningTranslation.resourceID))
    }

    private func finishCommitSwap(_ result: TranslationResult) {
        guard let pending = pendingTranslatedCommit, pending.source == result.source else { return }
        pendingTranslatedCommit = nil
        let translated = result.error == nil && result.target != nil && !result.target!.isEmpty
        let text = translated ? Self.withTrailingSpace(result.target!.lowercased()) : pending.source
        if translated {
            storeTranslationMemory(pending.source, result.target!)
        } else {
            toast.show("译文失败，已上屏原文", anchor: toastAnchor())
        }
        insertLearningCommit(text, at: pending.anchor)
        // 重放缓冲按键（重放前已清 pending，避免再次入队）。
        for event in pending.buffer { _ = handleEvent(event) }
    }

    /// 异步译文上屏：仅核对同应用（缓冲期无新组合，选区仍在提交点）；
    /// 宿主不可写时按草稿保留。
    private func insertLearningCommit(_ text: String, at anchor: FocusTarget) {
        guard let c = client(), let current = currentTarget(),
              current.application == anchor.application, current.pid == anchor.pid else {
            DraftStore.shared.save(application: anchor.application, mode: .learning, direction: .zhToEn, raw: text, literal: true)
            return
        }
        markedShown = ""; markedCaret = -1
        if !gg_insert_text(c, text) {
            DraftStore.shared.save(application: anchor.application, mode: .learning, direction: .zhToEn, raw: text, literal: true)
            return
        }
        target = currentTarget()
    }


    override init!(server: IMKServer!, delegate: Any!, client inputClient: Any!) {
        super.init(server: server, delegate: delegate, client: inputClient)
        hub.async { [weak self] in
            guard let self else { return }
            _ = self.hub.engine(self.settings)
            DispatchQueue.main.async { self.engineAvailable = true }
        }
        DistributedNotificationCenter.default().addObserver(self, selector: #selector(reloadSettings), name: Notification.Name("org.gogaku.settings.changed"), object: nil)
        // 扩展词库变更（设置应用导入／开关／删除／安装官方词库后发出）：
        // 后台串行队列解析，回引擎队列挂载；组合中核心延迟到组合结束后生效。
        DistributedNotificationCenter.default().addObserver(self, selector: #selector(reloadDictionaries), name: EngineHub.dictionariesChangedNotification, object: nil)
        // 设置页「清空调频数据」成功后通知：引擎队列上清内存＋删持久化文件，
        // 运行中的引擎不再把旧调频写回（2026-11 整改）。
        DistributedNotificationCenter.default().addObserver(self, selector: #selector(frequencyDataCleared), name: SettingsStore.frequencyClearedNotification, object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(applicationChanged), name: NSWorkspace.didActivateApplicationNotification, object: nil)
    }

    deinit {
        DistributedNotificationCenter.default().removeObserver(self)
        NSWorkspace.shared.notificationCenter.removeObserver(self)
    }

    /// 设置变更后热更新共享引擎参数（不重建会话，词库不重载）。
    private func applyEngineSettings() {
        let settings = self.settings
        hub.async { [weak self] in
            guard let self else { return }
            guard let normal = self.hub.engine(settings) else { return }
            normal.update(scheme: settings.inputScheme.coreValue,
                          fuzzyMask: settings.fuzzyMask,
                          fullPinyinPreedit: settings.fullPinyinPreedit,
                          freqEnabled: settings.frequencyEnabled,
                          englishEnabled: settings.englishCandidatesEnabled)
            normal.setAppDefaults(settings.enabledDefaultEnglishApps)
            EngineHub.applyPageSizes(to: normal, settings: settings)
            normal.reloadCustomWords()
        }
    }

    override func activateServer(_ sender: Any!) {
        // IMK 可以先激活新控制器再停用旧控制器。先结束旧控制器的轮询与浮层。
        if let previous = Self.active, previous !== self { previous.endActivation() }
        Self.active = self
        shiftTracker.expirePress()
        shiftPoller.resetGesture()
        shiftPoller.start()
        panel.choose = { [weak self] row in self?.panelChoose(row: row) }
        panel.pagePrevious = { [weak self] in self?.panelPage(-1) }
        panel.pageNext = { [weak self] in self?.panelPage(1) }
        panel.original = { [weak self] in
            guard let self, self.mode == .learning, self.direction == .enToZh,
                  self.pendingEdits == 0 else { return }
            self.commitLearningOriginal()
        }
        settings = Settings.load()
        panel.updateTheme(settings.resolvedCandidateTheme, fontSize: CGFloat(settings.candidateFontSize),
                          renderer: settings.candidateRenderer)
        application = gg_read_host(client())?.application ?? ""
        // 全局模式状态（2026-11-04 用户裁决）：切换应用保持一个普通／学习状态，
        // 不按应用记忆；学习开关关闭时学习状态不可用，普通模式始终可用。
        mode = learningEnabled ? settings.preferredMode : .normal
        direction = settings.preferredDirection
        applyEngineSettings()
        configure()
    }

    private func endActivation() {
        guard active else { return }
        shiftPoller.stop()
        suspend()
        if active { Self.active = nil }
    }

    override func deactivateServer(_ sender: Any!) { endActivation() }
    override func commitComposition(_ sender: Any!) { suspend() }
    override func inputControllerWillClose() { endActivation() }
    override func hidePalettes() { panel.dismiss(); toast.hide() }

    override func recognizedEvents(_ sender: Any!) -> Int {
        Int(NSEvent.EventTypeMask.keyDown.rawValue | NSEvent.EventTypeMask.flagsChanged.rawValue
            | NSEvent.EventTypeMask.leftMouseDown.rawValue | NSEvent.EventTypeMask.rightMouseDown.rawValue)
    }

    /// 读取宿主事实并按锚点规则判定目标。
    /// 浮层宿主（Spotlight／Raycast）：不用「前台应用＝输入目标」限制（浮层激活时
    /// 前台常常还是上一个应用，导致误判）；目标身份来自输入客户端自报的应用，
    /// 配合 IMK 激活／停用生命周期与插字前选区复查防串应用。
    /// 光标矩形三态：notRead（本次未读取）／valid／invalid；未读取不能被当成
    /// 当前有效位置，也不用鼠标位置或虚构屏幕尺寸回退（2026-11-02 二次确认：
    /// 曾试做鼠标/点击位置可信度校验，但 Orca 不转发 mouseDown 且锚点会在
    /// 真实位置与陈旧位置间跳变，无法可靠区分，裁决为完全信任宿主锚点；
    /// Orca 终端 TUI 偶发陈旧锚点属上游缺陷）。
    private enum RectState { case notRead, valid, invalid }

    private func hostFacts(readRectangle: Bool = false) -> (application: String, pid: pid_t, selection: NSRange,
                                                            markedRange: NSRange, rect: NSRect, rectState: RectState,
                                                            windowLevel: Int, windowLevelValid: Bool)? {
        #if GOGAKU_VALIDATION
        let readStart = DispatchTime.now().uptimeNanoseconds
        defer { ValidationMonitor.shared.phase("hostReadNs", duration: DispatchTime.now().uptimeNanoseconds - readStart) }
        #endif
        guard active else { return nil }
        guard !IsSecureEventInputEnabled() else { return nil }
        guard let c = client(), let snapshot = gg_read_host_state(c, readRectangle) else { return nil }
        // pid 仅能从工作区拿：前台应用与客户端自报一致时用真实 pid，否则置 0
        // （浮层宿主）；同框判定仍由应用标识与锚点区分。
        let frontmost = NSWorkspace.shared.frontmostApplication
        let pid = frontmost?.bundleIdentifier == snapshot.application ? frontmost!.processIdentifier : 0
        #if GOGAKU_VALIDATION
        ValidationMonitor.shared.selectionRead(snapshot.selection)
        #endif
        let state: RectState = !snapshot.rectangleRead ? .notRead : (snapshot.rectangleValid ? .valid : .invalid)
        #if GOGAKU_VALIDATION
        if readRectangle { diagIndexProbe(c, snapshot: snapshot) }
        #endif
        return (snapshot.application, pid, snapshot.selection, snapshot.markedRange, snapshot.rectangle, state,
                Int(snapshot.windowLevel), snapshot.windowLevelValid)
    }

    #if GOGAKU_VALIDATION
    /// 候选窗定位诊断（2026-11-10）：同一时刻用不同字符索引各读一次插入点矩形，
    /// 核对 IMKTextInput 索引语义（SDK：索引相对 inline session，无组合时传 0
    /// 取当前选区；生产路径传的是文档绝对位置 selection.location）。只记录
    /// 范围与坐标，不读正文。额外 IPC 只在验收构建发生。
    private func diagIndexProbe(_ c: IMKTextInput & NSObjectProtocol, snapshot: GGHostSnapshot) {
        func rect(_ index: Int) -> String {
            var r = NSRect.zero
            _ = c.attributes(forCharacterIndex: index, lineHeightRectangle: &r)
            return NSStringFromRect(r)
        }
        let sel = snapshot.selection, marked = snapshot.markedRange
        var fields = ["probe t=\(DispatchTime.now().uptimeNanoseconds / 1_000_000) app=\(snapshot.application)",
                      "composing=\(displayed != nil || !markedShown.isEmpty)",
                      "markedLen=\(markedShown.utf16.count) caret=\(markedCaret)",
                      "sel=\(NSStringFromRange(sel)) marked=\(NSStringFromRange(marked))",
                      "prod=\(NSStringFromRect(snapshot.rectangle)) valid=\(snapshot.rectangleValid)",
                      "idx0=\(rect(0))"]
        if marked.location != NSNotFound, marked.length > 0 {
            // 组合内光标的相对位置（选区相对组合起点）与组合末尾。
            if sel.location != NSNotFound, sel.location >= marked.location {
                let rel = sel.location - marked.location
                fields.append("idxRel\(rel)=\(rect(rel))")
            }
            fields.append("idxEnd\(marked.length)=\(rect(marked.length))")
        }
        if sel.location != NSNotFound, sel.location > 0 {
            fields.append("idxAbs\(sel.location)=\(rect(sel.location))")
        }
        fields.append("mouse=\(NSStringFromPoint(NSEvent.mouseLocation))")
        GogakuInput.diag(fields.joined(separator: " "))
    }
    #endif

    private func currentTarget(readRectangle: Bool = false, strictComposition: Bool = true) -> FocusTarget? {
        guard let facts = hostFacts(readRectangle: readRectangle) else { return nil }
        let freshRect = facts.rectState == .valid ? facts.rect : .zero
        // 英→中学习组合无宿主侧 marked text，光标漂移不应使组合失效：
        // strictComposition=false 时只取宿主事实（调用方自行校验同应用同进程）。
        if strictComposition, let previous = target, displayed != nil || !markedShown.isEmpty {
            guard FocusRule.isSameField(application: facts.application, pid: facts.pid,
                                        selection: facts.selection, markedRange: facts.markedRange,
                                        composing: true,
                                        anchorApplication: previous.application, anchorPid: previous.pid,
                                        anchor: previous.anchor,
                                        expectsMarkedText: settings.inputLettersEnabled && !markedShown.isEmpty) else {
                return nil
            }
            return FocusTarget(application: facts.application, pid: facts.pid, anchor: previous.anchor,
                               selection: facts.selection, markedRange: facts.markedRange, rect: freshRect,
                               windowLevel: facts.windowLevel, windowLevelValid: facts.windowLevelValid)
        }
        return FocusTarget(application: facts.application, pid: facts.pid, anchor: facts.selection,
                           selection: facts.selection, markedRange: facts.markedRange, rect: freshRect,
                           windowLevel: facts.windowLevel, windowLevelValid: facts.windowLevelValid)
    }

    private func configure() {
        guard active else { return }
        focus &+= 1; target = nil; displayed = nil; pendingEdits = 0
        displayRect = nil; carriedAnchorRect = nil; hiddenByFieldLoss = false
        anchorSuspectStreak = 0; anchorAgeReads = 0; stopPositionRefresh()
        composingRaw = ""
        markedShown = ""; markedCaret = -1
        panel.updateTheme(settings.resolvedCandidateTheme, fontSize: CGFloat(settings.candidateFontSize),
                          renderer: settings.candidateRenderer)
        panel.dismiss(); translator.invalidate(); spelling.invalidate(); requestedSpellStamp = nil
        records.policy(recording: settings.recording, excludedApplications: settings.excludedApplications)
        let generation = focus, selectedMode = mode, selectedDirection = direction
        let field = currentFieldID(), app = application
        hub.async { [weak self] in
            guard let self else { return }
            self.hub.existingLearningSession?.configure(focus: generation, mode: selectedMode, direction: selectedDirection)
            // 焦点同步：核心按应用恢复默认英文状态并取消旧组合。
            if let normal = self.hub.engine(self.settings) {
                let synced = self.hub.synchronizeNormalFocus(normal, app: app, field: field, timeMs: Self.nowMs())
                // 应用变化：核心快照带「中／英」，回主线程显示（仅普通模式）。
                // 经引擎队列再回主线程，晚到的 suspend()→toast.hide() 不会吃掉它。
                if selectedMode == .normal, let toast = synced?.toast, toast != 0 {
                    DispatchQueue.main.async { [weak self] in
                        guard let self, self.active else { return }
                        self.toast.show(toast == 1 ? "中" : "英", anchor: self.toastAnchor(), hidesOnKey: true)
                    }
                }
            }
        }
    }

    private func currentFieldID() -> String { "\(target?.pid ?? 0):\(focus)" }

    private static func nowMs() -> Int64 { Int64(Date().timeIntervalSince1970 * 1000) }


    /// 失焦／切换：先清空宿主字母再保存内存草稿（规格）；随后立即落盘调频数据，
    /// 缩小删除／学习记录被强杀丢失的窗口。
    /// clearMarked=false：宿主状态无法确认（如组合中宿主自行清空了文本）时，
    /// 对宿主的任何写入（含清除 marked text）都可能崩掉宿主，跳过写入。
    private func suspend(clearMarked: Bool = true, rawOverride: String? = nil) {
        guard active else { return }
        shiftTracker.expirePress()
        shiftPoller.resetGesture()
        let app = application, oldMode = mode, oldDirection = direction
        let raw = rawOverride ?? displayed?.raw ?? ""
        // 待插入译文未落地即失焦：原中文入草稿可恢复，缓冲与等待兜底丢弃。
        if let pending = pendingTranslatedCommit {
            commitMergeWindow.cancel()
            pendingTranslatedCommit = nil
            DraftStore.shared.save(application: app, mode: .learning, direction: .zhToEn,
                                   raw: pending.source, literal: true)
        }
        eagerBacklog = []
        // 预译泵状态随组合结束复位：eagerInFlight 残留曾让新组合的泵全程
        // 静默 no-op（只能靠 warmup 结果兜底）。残留请求的迟到结果不再写
        // memory（commit 路径会重新覆盖），换取泵状态与新组合的干净边界。
        eagerInFlight = nil
        eagerAttempts.removeAll()
        eagerPumpRetryWork?.cancel(); eagerPumpRetryWork = nil
        eagerPumpRetryCount = 0
        cancelEnToZhHide()
        // 先隐藏并使迟到渲染失效；宿主字母仅在仍有原字段证据时清除。
        stopPositionRefresh(); displayRect = nil; carriedAnchorRect = nil; hiddenByFieldLoss = false
        anchorSuspectStreak = 0; anchorAgeReads = 0
        panel.dismiss(); toast.hide()
        if clearMarked, !markedShown.isEmpty, let old = target, let facts = hostFacts(),
           facts.application == old.application, facts.pid == old.pid,
           facts.markedRange.length > 0, facts.markedRange.location != NSNotFound,
           (old.anchor.location == NSNotFound || facts.markedRange.location == old.anchor.location),
           let c = client() { _ = gg_clear_marked_text(c) }
        focus &+= 1; target = nil; displayed = nil; pendingEdits = 0
        markedShown = ""; markedCaret = -1
        translator.invalidate(); spelling.invalidate(); requestedSpellStamp = nil
        if !raw.isEmpty {
            DraftStore.shared.save(application: app, mode: oldMode, direction: oldDirection, raw: raw)
        }
        let generation = focus
        hub.async { [weak self] in
            guard let self else { return }
            self.hub.existingLearningSession?.configure(focus: generation, mode: oldMode, direction: oldDirection)
            if let normal = self.hub.engine(self.settings) {
                self.hub.synchronizeNormalFocus(normal, app: app, field: "", timeMs: Self.nowMs())
                normal.flush()
            }
        }
    }

    @objc private func applicationChanged() { if active { suspend() } }

    @objc private func frequencyDataCleared() {
        hub.async { [weak self] in
            guard let self, let normal = self.hub.engine(self.settings) else { return }
            _ = normal.clearFrequencyData()
        }
    }

    /// 自身提交偏好触发的 settings.changed 会同步回到本进程（reloadSettings→
    /// suspend→toast.hide），刚显示的切换提示会被立即杀掉；切换后的短窗口内
    /// 忽略自源通知（外部设置变更仍靠后续通知处理）。
    private var suppressSettingsReloadUntil = Date.distantPast

    /// 扩展词库变更：后台串行队列（QoS utility）加载词库，回引擎队列挂载。
    @objc private func reloadDictionaries() {
        EngineHub.shared.reloadDictionaries()
    }

    @objc private func reloadSettings() {
        guard Date() >= suppressSettingsReloadUntil else { return }
        let previous = settings
        suspend()
        settings = Settings.load()
        // 学习开关关闭（含切到 Lite 模式）即回门禁态：学习组合已随 suspend 结束，
        // 模式回普通，共享学习会话释放（第二份词库内存一并回收）。
        if !learningEnabled, mode == .learning { mode = .normal }
        rebuildLearningTranslatorIfNeeded(from: previous)
        applyEngineSettings()
        // configure 更新候选窗主题并沿用既有焦点／组合失效流程。
        configure()
        if !learningEnabled {
            hub.async { [weak self] in self?.hub.closeLearningSession() }
        }
    }

    /// 学习开关变更（含运行时切到／切回 Lite 模式）时销毁重建辅助进程：旧进程
    /// 由 deinit 终止，进行中的组合按现行失效规则处理（invalidate 丢弃迟到
    /// 结果）。凭据由 helper 按请求热读，保存／移除凭据无需重建进程。
    private func rebuildLearningTranslatorIfNeeded(from previous: Settings) {
        guard previous.learningEnabled != settings.learningEnabled else { return }
        translator.invalidate()
        translator = makeTranslator()
        eagerTranslator.invalidate()
        eagerTranslator = makeEagerTranslator()
    }

    private func match(_ shortcut: Shortcut, event: NSEvent) -> Bool {
        guard !shortcut.disabled, let combo = KeyCombo.from(event: event) else { return false }
        return combo.keyID == shortcut.key && combo.modifiers == shortcut.modifiers
    }

    /// 普通模式事件映射（按键 → NormalEvent）。
    private func normalEvent(for event: NSEvent) -> NormalEvent? {
        let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
        if flags.contains(.control) {
            switch event.keyCode {
            case 51: return .deleteWord            // Control＋Backspace 删个人学习词
            default: break
            }
            // Ctrl+Enter 不再被输入法消费（2026-11 用户裁决：暂时去掉），
            // 组合中按宿主快捷键规则交还当前应用。
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "a": return .ctrlA
            case "b": return .ctrlB
            case "e": return .ctrlE
            case "f": return .ctrlF
            case "n": return .ctrlN
            case "p": return .ctrlP
            default: return nil
            }
        }
        if flags.contains(.option) || flags.contains(.command) { return nil }  // 修饰组合交还宿主
        switch event.keyCode {
        case 36: return .enter
        case 49: return .space
        case 51: return .backspace
        case 53: return .esc
        case 115: return .home
        case 119: return .end
        case 116: return .pageUp
        case 121: return .pageDown
        case 123: return .left
        case 124: return .right
        case 125: return .down
        case 126: return .up
        default: break
        }
        if let chars = event.characters, !chars.isEmpty,
           !chars.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) {
            return .text(chars)
        }
        return nil
    }

    override func handle(_ event: NSEvent!, client sender: Any!) -> Bool {
        guard let event else { panel.dismiss(); return false }
        #if GOGAKU_VALIDATION
        let metricID = ValidationMonitor.shared.begin(type: UInt(event.type.rawValue), timestamp: event.timestamp, keyCode: Int(event.keyCode))
        #endif
        let consumed = handleEvent(event)
        #if GOGAKU_VALIDATION
        ValidationMonitor.shared.end(metricID, consumed: consumed)
        #endif
        return consumed
    }

    private func handleEvent(_ event: NSEvent) -> Bool {
        guard active else { return false }
        guard engineAvailable else {
            panel.dismiss()
            return false
        }
        // keyUp 不是新输入：一律透传（单字符原文提交竞态的历史修复）。
        if event.type == .keyUp { return false }
        // 状态提示（中／英）在按键按下时隐藏；修饰键释放不算按键——⌘Tab 在
        // 松开 ⌘ 时激活新应用，随后到达的松开事件不能吃掉刚显示的切应用提示。
        if event.type == .keyDown { toast.hideOnKey() }
        if event.type == .flagsChanged {
            // 只用左右 Shift 的事件识别边沿。其他修饰键变化取消单击资格。
            guard event.keyCode == 56 || event.keyCode == 60 else {
                shiftTracker.markOtherKey()
                shiftPoller.markOtherKey()
                return false
            }
            let side: Int64 = event.keyCode == 60 ? 1 : 0
            let modified = !event.modifierFlags.intersection([.command, .control, .option, .function]).isEmpty
            if event.modifierFlags.contains(.shift) {
                if modified {
                    shiftTracker.markOtherKey()
                    shiftPoller.markOtherKey()
                } else if !shiftTracker.press(at: event.timestamp, side: side) {
                    shiftPoller.markOtherKey()
                }
            } else {
                let hadPress = shiftTracker.pressing
                let click = shiftTracker.release(at: event.timestamp, side: side)
                if let click, !modified {
                    handleShiftClick(click, deliveredByHost: true)
                } else if hadPress || modified {
                    shiftPoller.noteReleaseHandled()
                }
            }
            return false   // 修饰键事件本身交还宿主
        }
        if event.type != .keyDown {
            suspend(); return false
        }
        if shiftTracker.pressing { shiftTracker.markOtherKey() }
        shiftPoller.markOtherKey()
        if match(settings.modeShortcut, event: event) { toggleMode(nil); return true }
        if match(settings.directionShortcut, event: event) { toggleDirection(nil); return true }
        if mode == .normal,
           ShiftHeldEnglishKey.textToPassThrough(event, composing: !composingRaw.isEmpty) != nil {
            return false
        }
        // 硬不变量（2026-11-13 用户事故）：组合存在时破坏性按键由输入法拥有。
        // 宿主读数失败、字段判定失败、渲染缓存已清都不能让它漏给宿主——
        // 漏一次就删掉用户已提交的正文。这里先于任何读数判定。
        if CompositionKeyPolicy.keepsKeyOwned(keyCode: event.keyCode, composing: !composingRaw.isEmpty) {
            if let cached = target, let current = currentTarget(readRectangle: false) {
                return handleNormalSync(event, at: current, fieldChanged: false)
            }
            return true   // 读数不可用：吞掉，绝不交给宿主
        }
        guard let current = currentTarget(readRectangle: displayed == nil && markedShown.isEmpty) else {
            // 宿主瞬时读不到身份（字段切换、微信类宿主布局重建）时旧代码直接
            // `return false` 把按键漏给宿主。组合中这是灾难：退格会删掉**已提交
            // 的正文**（2026-11-13 用户报告「有弹框时删除会删除之前的字」），
            // 因为候选窗还在、组合还在，用户以为在删拼音。
            // 组合中一律把按键路由给引擎（用上次目标），不交给宿主。
            if displayed != nil, let cached = target {
                return handleNormalSync(event, at: cached, fieldChanged: false)
            }
            suspend(); return false
        }
        let fieldChanged = target == nil || target?.application != current.application || target?.pid != current.pid
        if fieldChanged {
            // 跨字段不沿用旧字段的回退锚点（位置属于上一个输入框）。
            carriedAnchorRect = nil; hiddenByFieldLoss = false
        }
        target = current; application = current.application
        // 学习模式中→英与普通模式同一条核心路径（同候选、同上屏规则），
        // 仅提交时换译译文；英→中保留独立英语缓冲路径。
        // 学习中→英 Enter／⌘Enter（2026-11-06 用户裁决）：Enter 选就绪目标
        // （译文就绪即上屏英文，未就绪先上屏中文源文再异步换译），不再提交
        // 剩余原编码；⌘Enter 明确原文上屏（中文源文直接上屏，不换译）。
        if mode == .normal || (mode == .learning && direction == .zhToEn) {
            if mode == .learning, event.keyCode == 36, displayed?.raw.isEmpty == false {
                let rawCommit = event.modifierFlags.contains(.command)
                return handleNormalSync(.space, at: current, fieldChanged: fieldChanged,
                                        swapTranslation: !rawCommit)
            }
            // 消费键期间的待插入译文：缓冲而非直通，防止译文与新组合交错。
            if event.type == .keyDown, pendingTranslatedCommit != nil {
                pendingTranslatedCommit?.buffer.append(event)
                return true
            }
            return handleNormalSync(event, at: current, fieldChanged: fieldChanged)
        }
        return handleLearning(event)
    }

    // MARK: - 普通模式（共享 C++ 核心）

    /// 同步路径：普通模式按键在共享引擎队列执行，按 consumed 决定 IMK 是否吞键。
    /// 状态由进程级串行队列保持有序；多控制器（多应用）共用同一队列与同一会话。
    private func handleNormalSync(_ event: NSEvent, at target: FocusTarget, fieldChanged: Bool) -> Bool {
        guard let normalEvent = normalEvent(for: event) else {
            // Command／Option 组合按宿主快捷键规则交还宿主（规格：普通模式
            // Command＋Enter 是宿主快捷键，不是原文上屏；仅未映射普通键在
            // 组合中先上屏原编码再交还宿主）。
            if event.modifierFlags.intersection([.command, .option]).rawValue != 0 {
                panel.dismiss()
                return false
            }
            // 未映射按键（Tab、F1…）：组合中先上屏原编码再交还宿主。
            // 破坏性按键例外：退格（51）与前向删除（117）在组合中绝不能
            // 「先上屏再交还宿主」——宿主会把刚上屏的字立即删掉。直接吞掉。
            if CompositionKeyPolicy.keepsKeyOwned(keyCode: event.keyCode, composing: displayed != nil) {
                return true
            }
            if displayed != nil {
                _ = handleNormalSync(.enter, at: target, fieldChanged: false)
                refreshAfterEngine(at: target)
            }
            panel.dismiss()
            return false
        }
        return handleNormalSync(normalEvent, at: target, fieldChanged: fieldChanged)
    }

    private func handleNormalSync(_ normalEvent: NormalEvent, at target: FocusTarget, fieldChanged: Bool,
                                  swapTranslation: Bool = true) -> Bool {
        guard active else { return false }
        self.target = target
        application = target.application
        let settings = self.settings
        // 学习模式中→英用应用哨兵：核心始终组中文，绕开按应用默认英文。
        let learningSwap = mode == .learning && direction == .zhToEn
        let app = learningSwap ? Self.learningCoreApp : target.application
        let field = currentFieldID(), time = Self.nowMs()
        #if GOGAKU_VALIDATION
        let coreStart = DispatchTime.now().uptimeNanoseconds
        let enqueueNs = coreStart
        var coreWaitNs: UInt64 = 0
        #endif
        let snapshot: NormalSnapshot? = hub.sync {
            #if GOGAKU_VALIDATION
            let innerStart = DispatchTime.now().uptimeNanoseconds
            coreWaitNs = innerStart > enqueueNs ? innerStart - enqueueNs : 0
            ValidationMonitor.shared.phase("queueWaitNs", duration: coreWaitNs)
            defer { ValidationMonitor.shared.phase("coreExecNs", duration: DispatchTime.now().uptimeNanoseconds - innerStart) }
            #endif
            guard let engine = self.hub.engine(settings) else { return nil }
            if case .focusSync = normalEvent {
                return hub.synchronizeNormalFocus(engine, app: app, field: field, timeMs: time)
            }
            if fieldChanged || hub.lastAppField != (app, field) {
                guard hub.synchronizeNormalFocus(engine, app: app, field: field, timeMs: time) != nil else { return nil }
            }
            return engine.handle(normalEvent, app: app, field: field, timeMs: time)
        }
        #if GOGAKU_VALIDATION
        ValidationMonitor.shared.core(DispatchTime.now().uptimeNanoseconds - coreStart)
        #endif
        guard let snap = snapshot else { suspend(); return false }
        applyNormal(snap, target: target, swapTranslation: swapTranslation)
        if !snap.consumed {
            if snap.composing { suspend() } else { panel.dismiss() }
        }
        return snap.consumed
    }

    /// 把核心快照落到宿主（提交／字母）与面板。swapTranslation=false：提交文本
    /// 不换译直接上屏（学习中→英 ⌘Enter 明确原文上屏）。
    private func applyNormal(_ snap: NormalSnapshot, target: FocusTarget, swapTranslation: Bool = true) {
        let learningSwap = mode == .learning && direction == .zhToEn
        guard active, let current = currentTarget(),
              current.application == target.application, current.pid == target.pid else {
            if !snap.commit.isEmpty {
                DraftStore.shared.save(application: target.application, mode: .normal, direction: direction,
                                       raw: snap.commit, literal: true)
            }
            suspend(clearMarked: false, rawOverride: snap.rawInput)
            return
        }
        if snap.beep { NSSound.beep() }
        if snap.toast != 0 { toast.show(snap.toast == 1 ? "中" : "英", anchor: toastAnchor(), hidesOnKey: true) }
        // 无组合的瞬态说明（如删词结果）用提示浮层；组合中状态走面板状态行。
        if !snap.composing && !snap.status.isEmpty { toast.show(snap.status, anchor: toastAnchor()) }
        if snap.candidates.contains(where: { $0.kind == GC_CAND_LEARNED }) {
            scheduleFlush()
        }
        if !snap.composing { panel.dismiss() }
        if !snap.commit.isEmpty {
            if learningSwap && swapTranslation {
                commitLearningSwap(snap.commit, at: target, preWriteCheck: current)
            } else {
                insertCommit(snap.commit, at: target, preWriteCheck: current)
            }
        }
        let caret = PreeditCaret.utf16Offset(in: snap.preedit, utf8Offset: snap.preeditCaret)
        updateMarked(snap.marked, caret: caret, at: target)
        var view = CompositionView(stamp: InputStamp(mode: .normal, direction: .zhToEn))
        view.raw = snap.rawInput
        view.preedit = snap.preedit
        // 分色与光标分别取核心报告，UTF-8 字节偏移不能直接用作 AppKit 选区。
        view.typedPrefix = String(String.UnicodeScalarView(snap.preedit.unicodeScalars.prefix(snap.typedPrefixLen)))
        view.preeditCaretUTF16 = caret
        view.totalCandidates = snap.total
        view.page = snap.page
        view.selected = snap.selected
        view.normalPageSize = settings.effectiveNormalPageSize
        view.candidateLayoutHorizontal = settings.candidateLayout == .horizontal
        // 横排释义行：编译形态与运行时 Lite 模式任一生效即关闭（与竖排注释同源）。
        #if GOGAKU_LITE
        view.horizontalGlossRowEnabled = false
        #else
        view.horizontalGlossRowEnabled = settings.effectiveGlossEnabled
        #endif
        view.candidates = snap.candidates.map { item in
            let isHighlighted = item.text == highlightedCandidateText(snap)
            return Candidate(stamp: view.stamp,
                      sourceID: "normal:\(item.kind)",
                      source: item.text,
                      range: RawRange(start: 0, length: 0),
                      target: item.text,
                      // 学习中→英：仅高亮候选显示真实提交文本（火山译文，
                      // 2026-11 用户裁决：其余不显示）；历史缓存不外溢。
                      explanation: learningSwap
                          ? (isHighlighted ? (translationMemory[item.text] ?? "") : "")
                          // 竖排注释与释义行同一口径：Lite 模式生效即不发释义文本
                      // （生效值强制 false，存储的 glossEnabled 不被覆写）。
                      : (settings.effectiveGlossEnabled ? item.gloss : ""),
                      resource: "gogaku-core")
        }
        view.status = snap.status
        // 引擎侧组合事实：组合中记原编码，组合结束即清（与渲染缓存无关）。
        composingRaw = snap.composing ? snap.rawInput : ""
        if snap.composing {
            // 学习中→英：只预译高亮候选（2026-11 用户裁决：仅第一个显示英文）。
            // 不再发送固定文本预热请求（2026-11-06）：云端按请求计费，固定
            // “你好/hi” 预热会污染本月字符统计且无必要；TLS 复用由 URLSession
            // 在首次真实请求后保持。
            if learningSwap {
                let psz = settings.effectiveNormalPageSize
                let inPage = snap.selected - snap.page * psz
                if snap.candidates.indices.contains(inPage) {
                    let highlight = snap.candidates[inPage].text
                    eagerBacklog = translationMemory[highlight] == nil ? [highlight] : []
                    // 高亮候选已有缓存时注释即时就绪（缓存合并进候选人选，无需等预译）。
                }
            }
            // 显示位置用当前有效插入点：组合刚开始且本次读取到有效矩形时采用；
            // 否则按 AnchorFallback 回退（2026-11 企业微信兼容：该类宿主组合中
            // 不再返回有效矩形，无锚点＝整词无候选窗）。字段证据丢失时不回退。
            #if GOGAKU_VALIDATION
            GogakuInput.diag("applyNormal preRead=\(NSStringFromRect(target.rect)) hidden=\(hiddenByFieldLoss) carried=\(carriedAnchorRect == nil ? "nil" : NSStringFromRect(carriedAnchorRect!)) composing=\(snap.composing)")
            #endif
            if displayRect == nil {
                // 微信实测会回报整屏矩形；不可信读数一律当「无读数」走回退，
                // 否则 PanelPlacement 会把它算成屏幕上翻，面板钉死左上角。
                let usable = AnchorPlausibility.isPlausibleCaret(target.rect, screens: Self.screenFrames())
                #if GOGAKU_VALIDATION
                if target.rect != .zero && !usable {
                    GogakuInput.diag("implausible-preRead rect=\(NSStringFromRect(target.rect))")
                }
                #endif
                if usable {
                    displayRect = target.rect
                    // 首键 pre-read 是锚点确立点：宽限窗从这里起算。
                    anchorAgeReads = 0
                    displayRectProvisional = true
                } else if !hiddenByFieldLoss,
                          let fallback = AnchorFallback.resolve(preRead: .zero,
                                                                carried: carriedAnchorRect,
                                                                mouseCaret: carriedAnchorRect == nil ? Self.mouseCaretRect() : nil) {
                    displayRect = fallback
                    anchorAgeReads = 0
                    displayRectProvisional = true
                    #if GOGAKU_VALIDATION
                    GogakuInput.diag("fallback-engaged rect=\(NSStringFromRect(fallback))")
                    #endif
                }
            }
            startPositionRefresh()
            #if GOGAKU_VALIDATION
            if displayed == nil { compositionStart = ValidationMonitor.shared.startTime(ValidationMonitor.shared.currentEvent) }
            let metricID = ValidationMonitor.shared.currentEvent, start = compositionStart
            let firstDisplay = !panel.contentVisible
            displayed = view
            if let rect = displayRect {
                panel.enqueue(view, at: rect, targetWindowLevel:
                              GGPanelTargetLevel(target.windowLevel, target.windowLevelValid)) {
                    ValidationMonitor.shared.rendered(metricID, compositionStart: start, first: firstDisplay)
                }
            } else {
                panel.dismiss()
                ValidationMonitor.shared.rendered(metricID, compositionStart: start, first: false)
            }
            #else
            displayed = view
            if let rect = displayRect {
                panel.enqueue(view, at: rect, targetWindowLevel:
                              GGPanelTargetLevel(target.windowLevel, target.windowLevelValid))
            } else {
                panel.dismiss()
            }
            #endif
            // marked text 更新后读取最新插入位置（合并刷新：同一事件内只读一次；
            // 额外宿主读取经 ValidationMonitor 的 hostReadNs 纳入性能测量）。
            refreshDisplayPosition()
            // displayed 已更新为当前视图后立即泵预译队列（stamp 匹配面板代次；
            // 2026-11-20 裁决：不再防抖，首键即发）。
            scheduleEagerPump()
        } else {
            displayed = nil
            // 本词锚点留给下一词回退（2026-11 企业微信兼容）；字段证据状态复位。
            carriedAnchorRect = displayRect ?? carriedAnchorRect
            displayRect = nil
            hiddenByFieldLoss = false
            anchorSuspectStreak = 0
            anchorAgeReads = 0
            stopPositionRefresh()
            panel.dismiss()
            eagerBacklog = []
            eagerPumpRetryWork?.cancel(); eagerPumpRetryWork = nil
            eagerPumpRetryCount = 0
        }
    }

    // MARK: - 显示位置复查

    /// 组合存在时以 100ms 间隔复查宿主光标位置（滚动／窗口移动）。
    /// 同一坐标不重复布局；旧代次刷新由面板 generation 检查拒绝，不会使已
    /// 关闭面板复活。额外宿主读取在 hostFacts 中计入 hostReadNs。
    private func startPositionRefresh() {
        guard positionTimer == nil else { return }
        let timer = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in
            self?.refreshDisplayPosition()
        }
        RunLoop.main.add(timer, forMode: .common)
        positionTimer = timer
    }

    private func stopPositionRefresh() {
        positionTimer?.invalidate()
        positionTimer = nil
    }

    /// 隐藏面板但保留组合与字母；坐标恢复有效且字段一致后由复查重新显示。
    /// 字段证据丢失期间无锚点不回退（旧锚点可能属于别的输入框）。
    private func hidePanelKeepComposition() {
        #if GOGAKU_VALIDATION
        if let a = target {
            GogakuInput.diag("hidePanelKeepComposition app=\(a.application) pid=\(a.pid) anchor=\(NSStringFromRange(a.anchor)) sel=\(NSStringFromRange(a.selection)) marked=\(NSStringFromRange(a.markedRange))")
        }
        #endif
        displayRect = nil
        hiddenByFieldLoss = true
        anchorSuspectStreak = 0
        anchorAgeReads = 0
        fieldLossStreak = 0
        panel.dismiss()
    }

    /// 读取最新插入位置并更新面板位置；仅在显示层面生效，不改目标身份。
    private func refreshDisplayPosition() {
        guard active, displayed != nil, target != nil else { stopPositionRefresh(); return }
        guard let current = currentTarget(readRectangle: true), let anchor = target,
              current.application == anchor.application, current.pid == anchor.pid else {
            // 单次读数失败不足以判字段证据丢失（微信等宿主会瞬时读不到
            // 应用身份）；连续两次才隐藏，避免候选窗闪失。
            fieldLossStreak += 1
            if fieldLossStreak >= 2 { hidePanelKeepComposition() }
            return
        }
        fieldLossStreak = 0
        // 字段证据恢复（同应用同进程）：后续无锚点可安全回退。
        #if GOGAKU_VALIDATION
        GogakuInput.diag("refresh rect=\(NSStringFromRect(current.rect)) anchorAge=\(anchorAgeReads) streak=\(anchorSuspectStreak) hiddenFlag→0")
        #endif
        hiddenByFieldLoss = false
        // 微信实测会回报整屏矩形（2026-11-13）：先当不可信读数丢弃，再走
        // 零矩形冻结与瞬移过滤，否则面板会被钉到左上角。
        let rectUsable = AnchorPlausibility.isPlausibleCaret(current.rect, screens: Self.screenFrames())
        #if GOGAKU_VALIDATION
        if current.rect != .zero && !rectUsable {
            GogakuInput.diag("implausible-refresh rect=\(NSStringFromRect(current.rect))")
        }
        #endif
        if current.rect == .zero || !rectUsable {
            // 已有有效锚点时冻结在组合内最后测得的位置（不追逐、不隐藏，
            // 矩形恢复后重新跟随）。
            if displayRect != nil { return }
            // 从未获得过锚点（含陈旧／不可信锚点被拒、字段证据刚恢复）：
            // 这里必须走回退补显。旧代码只 return，首个 pre-read 无效的
            // 宿主（微信组合中恒返零矩形）面板就永久不出现——用户表现为
            // 「输入一个字母弹框立即消失」。回退链与首键同一套：
            // carried（同字段上一组合）＞鼠标位置。
            if hiddenByFieldLoss { return }
            guard let fallback = AnchorFallback.resolve(
                    preRead: .zero, carried: carriedAnchorRect,
                    mouseCaret: carriedAnchorRect == nil ? Self.mouseCaretRect() : nil) else { return }
            displayRect = fallback
            anchorAgeReads = 0
            displayRectProvisional = true
            anchorSuspectStreak = 0
            #if GOGAKU_VALIDATION
            GogakuInput.diag("refresh-fallback rect=\(NSStringFromRect(fallback))")
            #endif
            if enToZhGraceHidden { return }
            if let view = displayed {
                panel.enqueue(view, at: fallback, targetWindowLevel:
                              GGPanelTargetLevel(current.windowLevel, current.windowLevelValid))
            }
            return
        }
        // 瞬移过滤器（2026-11-03 用户报告 Orca 打字中面板无规律跳到无关位置）：
        // 布局抖动／选择闪断时 Orca 会短暂回报非零但错误的矩形（控件原点、
        // 缓冲区首行），零矩形冻结拦不住。同一组合内新锚点若离上次有效锚点
        // 超过 teleportLimit 则先冻结在原位；连续 escapeAfter 拍仍报远处新
        // 位置才接受（窗口真实拖动／滚动的逃生门）。组合开始时 displayRect
        // 为空，第一拍直接采纳。
        let decision = AnchorPlausibility.classify(previous: displayRect,
                                                   next: current.rect,
                                                   suspectStreak: anchorSuspectStreak,
                                                   anchorAge: anchorAgeReads,
                                                   previousProvisional: displayRectProvisional)
        #if GOGAKU_VALIDATION
        GogakuInput.diag("decision=\(decision) provisional=\(displayRectProvisional) prev=\(displayRect.map(NSStringFromRect) ?? "nil") next=\(NSStringFromRect(current.rect))")
        #endif
        // 有效读数推进宽限窗龄（零矩形冻结已在上方提前返回，不消耗窗龄）。
        anchorAgeReads += 1
        switch decision {
        case .accept, .escapeAccept:
            anchorSuspectStreak = 0
        case .freeze:
            anchorSuspectStreak += 1
            return
        }
        let changed = displayRect != current.rect
        displayRect = current.rect
        displayRectProvisional = false
        if changed, let view = displayed {
            // 宽限隐藏已执行时保持收起（停下且确实无译文）；其余情况面板跟随
            // 位置刷新（含首键即显的原文无候选阶段——首键矩形不可用时由这里
            // 在矩形恢复后补显，不再等首条译文。旧守卫「候选为空就不显示」
            // 属首键即显之前时代，与首键即显矛盾，已删）。
            if enToZhGraceHidden {
                return
            }
            panel.enqueue(view, at: current.rect, targetWindowLevel:
                          GGPanelTargetLevel(current.windowLevel, current.windowLevelValid))
        }
    }


    private func refreshAfterEngine(at target: FocusTarget) {
        // 未映射键上屏原编码后清理面板与字母（无快照可用）。
        displayed = nil
        panel.dismiss()
        if let c = client(), !markedShown.isEmpty { _ = gg_clear_marked_text(c) }
        markedShown = ""
    }

    private func updateMarked(_ marked: String, caret: Int, at target: FocusTarget) {
        guard settings.inputLettersEnabled else {
            if !markedShown.isEmpty, let c = client() { _ = gg_clear_marked_text(c) }
            markedShown = ""; markedCaret = -1
            return
        }
        guard marked != markedShown || (!marked.isEmpty && caret != markedCaret) else { return }
        guard let c = client() else { return }
        let needsReanchor = markedShown.isEmpty && !marked.isEmpty
        #if GOGAKU_VALIDATION
        let markedStart = DispatchTime.now().uptimeNanoseconds
        #endif
        let ok = marked.isEmpty ? gg_clear_marked_text(c) : gg_update_marked_text(c, marked, UInt(max(caret, 0)))
        #if GOGAKU_VALIDATION
        ValidationMonitor.shared.phase("markedWriteNs", duration: DispatchTime.now().uptimeNanoseconds - markedStart)
        #endif
        if ok {
            markedShown = marked; markedCaret = marked.isEmpty ? -1 : caret
            // 提交后首次读到的选区可能仍是旧值。以刚写入的宿主字母位置
            // 重锚，避免第二个字母因旧锚点而被误判为换框。
            #if GOGAKU_VALIDATION
            let anchorStart = DispatchTime.now().uptimeNanoseconds
            defer { ValidationMonitor.shared.phase("anchorReadNs", duration: DispatchTime.now().uptimeNanoseconds - anchorStart) }
            #endif
            if needsReanchor, let state = gg_read_host_state(c, false),
               state.application == target.application,
               state.markedRange.location != NSNotFound, state.markedRange.length == marked.utf16.count {
                self.target = FocusTarget(application: target.application, pid: target.pid,
                                          anchor: NSRange(location: state.markedRange.location, length: 0),
                                          selection: state.selection, markedRange: state.markedRange, rect: target.rect,
                                          windowLevel: target.windowLevel, windowLevelValid: target.windowLevelValid)
            }
        }
    }

    /// 提交上屏；下一组合按当前选区定位，字母写入后用实际 marked 位置重锚。
    private func insertCommit(_ text: String, at anchor: FocusTarget,
                              preWriteCheck: FocusTarget? = nil) {
        // 同一写入阶段的焦点核对合并：applyNormal 在 insertCommit 前刚读过宿主事实
        //（两者之间只有面板隐藏等本地操作，没有状态变化），复用该快照，避免同一
        // 事件内第三次跨进程读取；调用方未提供时（其他路径）仍自行读取。
        guard let current = preWriteCheck ?? currentTarget(),
              current.application == anchor.application, current.pid == anchor.pid else {
            DraftStore.shared.save(application: anchor.application, mode: .normal, direction: direction, raw: text, literal: true)
            return
        }
        guard let c = client() else {
            DraftStore.shared.save(application: anchor.application, mode: .normal, direction: direction, raw: text, literal: true)
            return
        }
        // 不先显式清除 marked：insertText(NSNotFound) 自动替换 marked 区间，
        // 一次 IMK 调用完成提交；额外的 setMarkedText(empty) 会 destabilize
        // 客户端会话（实测提交后 1–3 个按键绕过输入法直达宿主）。
        #if GOGAKU_VALIDATION
        let commitStart = DispatchTime.now().uptimeNanoseconds
        defer { ValidationMonitor.shared.commit(DispatchTime.now().uptimeNanoseconds - commitStart) }
        #endif
        let previousShown = markedShown, previousCaret = markedCaret
        markedShown = ""; markedCaret = -1
        if !gg_insert_text(c, text) {
            // IMK insertText 无成功回执；结果不明不自动重试，也不能重锚。
            // 宿主在插入前抛异常时字母仍留在正文：恢复字母跟踪，让本事件
            // 随后的 updateMarked("") 与后续 suspend 仍能尝试清除残留（2026-11 整改）。
            markedShown = previousShown; markedCaret = previousCaret
            DraftStore.shared.save(application: anchor.application, mode: .normal, direction: direction, raw: text, literal: true)
            return
        }
        // 上屏成功（ABI v4）：通知核心确认提交，此刻才写入调频与已学习词。
        let settings = self.settings
        hub.async { [weak self] in
            guard let self, let normal = self.hub.engine(settings) else { return }
            _ = normal.confirmCommit()
        }
        DispatchQueue.main.async { [weak self] in self?.scheduleFlush() }
    }

    private func scheduleFlush() {
        flushWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.hub.async { self.hub.engine(self.settings)?.flush() }
        }
        flushWork = work
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 30, execute: work)
    }

    // MARK: - 面板点击与学习模式（保持既有路径）

    private func panelPage(_ delta: Int) {
        guard pendingEdits == 0, let view = displayed, !view.candidates.isEmpty,
              let anchor = target,
              let current = currentTarget(strictComposition: mode == .normal || direction == .zhToEn),
              current.application == anchor.application, current.pid == anchor.pid else { return }
        if mode == .normal || direction == .zhToEn {
            _ = handleNormalSync(delta < 0 ? .pageUp : .pageDown, at: current, fieldChanged: false)
        } else {
            edit { try $0.page(delta) }
        }
    }

    private func panelChoose(row: Int) {
        // 学习中→英与普通模式同一套点击选词；英→中走学习候选直选。
        guard mode == .normal || (mode == .learning && direction == .zhToEn),
              let snapDisplayed = displayed, pendingEdits == 0 else {
            panelChooseLearning(row: row)
            return
        }
        let psz = settings.effectiveNormalPageSize
        let index = snapDisplayed.selected - (snapDisplayed.selected % psz) + row
        guard index < snapDisplayed.totalCandidates else { return }
        // 核心按「当前页内序号」选择：数字键路径与点击共用页内序号。
        let pageStart = snapDisplayed.page * psz
        let inPage = index - pageStart
        guard inPage >= 0, inPage < psz, let target = target else { return }
        _ = handleNormalSync(.text(String(inPage + 1)), at: target, fieldChanged: false)
    }

    private func panelChooseLearning(row: Int) {
        guard let view = displayed, hub.existingLearningSession != nil else { return }
        let pageStart = view.page * CandidatePage.size
        let index = pageStart + row
        if view.candidates.indices.contains(index) { choose(view.candidates[index]) }
    }

    /// 英→中专用按键（学习中→英走普通核心路径）。快捷键与普通模式一致
    /// （2026-11 用户裁决）：数字 1–9 直接选编号候选，不再用 ⌥数字；
    /// 空格保留为英文空格输入（英语短句需要），Enter/数字选中文译文。
    /// 英→中按键（学习中→英走普通核心路径）。返回是否消费。
    /// 无输入时不拦截任何按键（2026-11 用户裁决）：仅 a–z 开始英→中缓冲，
    /// 其余（空格、数字、标点、修饰组合、方向键…）全部透传宿主。
    /// 有输入后：数字 1–9 选词、Enter 选中文译文、空格保留英文空格、
    /// ⌘↩ 原文上屏、Esc 取消——与普通模式的偏差仅为输入内容含空格。
    private func handleLearning(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
        let composing = !(displayed?.raw.isEmpty ?? true)
        if !composing {
            if flags.intersection([.command, .control, .option]).rawValue != 0 { return false }
            guard let text = event.characters, !text.isEmpty,
                  !text.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }),
                  text.unicodeScalars.allSatisfy({ (97...122).contains($0.value) }) else { return false }
        } else {
            if flags.contains(.command) {
                if event.keyCode == 36, let view = displayed, !view.raw.isEmpty {
                    commitLearningOriginal()
                }
                return true
            }
            if flags.contains(.control) { return true }
        }
        if composing, let delta = pageDelta(for: event), let view = displayed, !view.raw.isEmpty {
            edit { try $0.page(delta) }
            return true
        }
        let text = event.characters ?? ""
        switch event.keyCode {
        case 53 where composing: cancelLearning(); return true
        case 51 where composing: edit { try $0.backspace() }; return true
        case 116 where composing: edit { try $0.page(-1) }; return true
        case 121 where composing: edit { try $0.page(1) }; return true
        case 125, 124 where composing: edit { $0.navigate(1) }; return true
        case 126, 123 where composing: edit { $0.navigate(-1) }; return true
        case 36 where composing: chooseCurrent(); return true
        default: break
        }
        // 数字 1–9 直接选编号候选；无对应候选并入源文（普通模式超页数字的简化）。
        if let n = Int(event.charactersIgnoringModifiers ?? text), (1...CandidatePage.size).contains(n), flags.isEmpty {
            if let view = displayed, pendingEdits == 0 {
                let index = view.page * CandidatePage.size + n - 1
                if view.candidates.indices.contains(index) { choose(view.candidates[index]); return true }
            }
            edit { try $0.type(text) }
            return true
        }
        if flags.contains(.option) { return true }
        guard !text.isEmpty, !text.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else { return true }
        edit { try $0.type(text) }
        return true
    }

    private func pageDelta(for event: NSEvent) -> Int? {
        let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
        guard modifiers.isEmpty else { return nil }
        switch event.keyCode {
        case 116: return -1
        case 121: return 1
        default: break
        }
        switch event.charactersIgnoringModifiers {
        case ",": return -1
        case ".": return 1
        default: return nil
        }
    }

    private func edit(_ body: @escaping (CompositionSession) throws -> Void) {
        let generation = focus
        pendingEdits += 1; displayed = nil
        hub.async { [weak self] in
            guard let self else { return }
            guard let session = self.hub.learningSession(self.settings) else {
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    self.pendingEdits = 0; self.suspend()
                }
                return
            }
            // 共享会话按需同步代次／模式／方向（首次创建与切向后的安全网；
            // 已在组合中的会话不被重置）。
            let stamp = session.view.stamp
            if stamp.focus != generation || stamp.mode != self.mode || stamp.direction != self.direction {
                session.configure(focus: generation, mode: self.mode, direction: self.direction)
            }
            // 火山翻译请求：sourceID／source 来自 publishLearning 的 source 表；
            // resource 标记火山 NMT（approved 只认该资源）。
            session.translationNeeded = { [weak self] stamp, source in
                self?.translator.request(TranslationRequest(stamp: stamp, sourceID: source.id,
                                                            source: source.text,
                                                            resource: LearningTranslation.resourceID))
            }
            do { try body(session) } catch { session.viewError() }
            self.publishLearning(generation: generation, completesEdit: true)
        }
    }

    /// 英→中无译文时的延迟隐藏：防逐键显示/隐藏闪烁（2026-11 用户反馈）。
    /// 宽限期内译文到达（candidates 非空）即取消隐藏原地刷新。
    /// 宽限隐藏已执行（面板已收起）标志：位置复查据此不再把面板复活。
    /// （旧守卫「候选为空就不显示」与首键即显原文矛盾：首键矩形不可用时，
    /// 位置复查拿到矩形也被拦住，面板要等首条译文才出现——打到一半才弹框。）
    private var enToZhGraceHidden = false
    /// 宽限期内译文到达（candidates 非空）即取消隐藏原地刷新。
    /// 学习英→中激活／切换时预热 worker（2026-11-04）：云端 worker 冷首请求
    /// 含 TLS／签名握手（实测 ~470ms），放在激活期而非首组合——首组合期预热
    /// 曾占住串行通道并取消真实首句请求（b66 已撤）。仅 worker 冷时发一条
    /// "hi"（计入用量计量，约 2 字符），结果被会话按 sourceID 丢弃。
    private func scheduleEnToZhHide(delay: TimeInterval = 0.7) {
        enToZhHideWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.mode == .learning, self.direction == .enToZh,
                  self.displayed?.candidates.isEmpty != false else { return }
            let busy = self.translator.hasPendingWork
            if busy {
                // 在途请求（防抖／排队／在飞）尚未返回：顺延等待，不隐藏。
                // 云端后端（火山）时延可超固定宽限，按时长猜会复现先隐后显闪烁
                //（2026-11-04 用户反馈英→中闪烁回归；本地 0.7s 经验值仅作首延）。
                self.scheduleEnToZhHide(delay: 0.25)
                return
            }
            self.enToZhGraceHidden = true
            self.panel.dismiss()
        }
        enToZhHideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }
    private func cancelEnToZhHide() {
        enToZhHideWork?.cancel()
        enToZhHideWork = nil
        enToZhGraceHidden = false
    }

    private func publishLearning(generation: UInt64, completesEdit: Bool = false) {
        guard let value = hub.existingLearningSession?.view else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, self.focus == generation else { return }
            if completesEdit { self.pendingEdits = max(0, self.pendingEdits - 1) }
            guard self.pendingEdits == 0 else { return }
            self.displayed = value
            if value.raw.isEmpty {
                self.panel.dismiss(); self.target = nil; return
            }
            // 英→中无宿主侧组合：只校验同应用同进程（与 applyNormal 口径一致），
            // 光标漂移跟随新插入点；组合起点全等会误杀组合（每键入一次即 suspend）。
            guard let current = self.currentTarget(strictComposition: false) else {
                self.suspend(); return
            }
            guard let previous = self.target else {
                self.suspend(); return
            }
            if current.application != previous.application || current.pid != previous.pid {
                // 诊断：无原文内容，仅失败原因与选区形状，供真机回归定位。
                NSLog("GogakuLearning: publish lost field app=%d pid=%d sel=%ld:%ld anchor=%ld:%ld",
                      current.application == previous.application ? 1 : 0,
                      current.pid == previous.pid ? 1 : 0,
                      current.selection.location, current.selection.length,
                      previous.anchor.location, previous.anchor.length)
                self.suspend(); return
            }
            self.target = current
            // 英→中预热已移除（2026-11-04）：旧版首组合发 requestImmediately("hi")
            // 占住串行 worker 通道，会取消 translationNeeded 刚排入的真实首句
            // 请求（防抖被清），且 "hi" 结果被 receive 按 sourceID 丢弃——火山
            // 冷握手 472ms 全花在废请求上。真实首句由 translationNeeded 直发。
            // 学习路径没有 applyNormal：首次显示用锚点矩形（组合首键
            // currentTarget(readRectangle: true) 已读取）；若首键未读到矩形，
            // 由位置复查在恢复后补上。后续由位置复查跟随插入点。
            if self.displayRect == nil, let anchor = self.target, anchor.rect != .zero {
                self.displayRect = anchor.rect
                // 英→中首次显示锚点确立点：宽限窗从这里起算。
                self.anchorAgeReads = 0
            }
            // 拼写检查仅英→中且开发版开关打开时走现有 --spell 通路。
            if self.learningEnabled, self.mode == .learning, self.direction == .enToZh, self.requestedSpellStamp != value.stamp {
                self.requestedSpellStamp = value.stamp
                self.spelling.request(TranslationRequest(stamp: value.stamp, sourceID: "spelling", source: value.raw,
                                                         resource: "NSSpellChecker:en_US", ignoredWords: Array(self.settings.ignoredWords)))
            }
            self.displayed = value
            startPositionRefresh()
            // 英→中无译文结果不立即隐藏（宽限 0.4s 防逐键闪烁，2026-11 用户裁决）；
            // 期间译文到达即原地刷新；停下且确实无译文才隐藏。
            if self.mode == .learning, self.direction == .enToZh, value.candidates.isEmpty {
                // 首键即显原文（2026-11-04 用户反馈：等译文才显示＝打字无反馈＋
                // 输入延迟感）；译文到达后原地补候选。持续无译文且停顿时由宽限
                // 工作项收起（busy 时顺延，自适应云端时延）。
                self.enToZhGraceHidden = false
                if let rect = self.displayRect {
                    self.panel.render(value, at: rect, targetWindowLevel:
                        GGPanelTargetLevel(current.windowLevel, current.windowLevelValid))
                }
                self.scheduleEnToZhHide()
                return
            }
            self.cancelEnToZhHide()
            guard let rect = self.displayRect else {
                self.panel.dismiss(); return
            }
            self.panel.render(value, at: rect, targetWindowLevel:
                              GGPanelTargetLevel(current.windowLevel, current.windowLevelValid))
        }
    }

    private func chooseCurrent() {
        guard pendingEdits == 0, let view = displayed, view.candidates.indices.contains(view.selected) else { NSSound.beep(); return }
        choose(view.candidates[view.selected])
    }

    private func choose(_ candidate: Candidate) {
        // 英→中无宿主侧组合：同应用同进程即可（与 publishLearning 口径一致）。
        guard pendingEdits == 0, displayed?.stamp == candidate.stamp, let anchor = target,
              let current = currentTarget(strictComposition: false),
              current.application == anchor.application, current.pid == anchor.pid else { suspend(); return }
        target = current
        let generation = focus
        pendingEdits += 1; displayed = nil
        hub.async { [weak self] in
            guard let self else { return }
            guard let session = self.hub.learningSession(self.settings) else {
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    self.pendingEdits = max(0, self.pendingEdits - 1)
                    self.suspend()
                }
                return
            }
            let intent = try? session.choose(candidate)
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                if let intent { self.insertLearning(intent, anchor: anchor, generation: generation) }
            }
            self.publishLearning(generation: generation, completesEdit: true)
        }
    }

    private func commitLearningOriginal() {
        guard let view = displayed, !view.raw.isEmpty, let anchor = target,
              let current = currentTarget(strictComposition: false),
              current.application == anchor.application, current.pid == anchor.pid, let c = client() else { return }
        let raw = view.raw, selectedMode = mode, selectedDirection = direction
        cancelLearning()
        func saveDraft() {
            DraftStore.shared.save(application: anchor.application, mode: selectedMode, direction: selectedDirection, raw: raw)
        }
        if raw.utf16.count == 1 {
            guard gg_mark_confirmed_text(c, raw), let markedTarget = currentTarget(strictComposition: false) else { saveDraft(); return }
            target = markedTarget
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                guard self.pendingEdits == 0, let nowTarget = self.currentTarget(strictComposition: false),
                      nowTarget.application == markedTarget.application, nowTarget.pid == markedTarget.pid else {
                    saveDraft(); return
                }
                if !gg_insert_text(c, raw) { saveDraft() }
                self.target = self.currentTarget()
            }
        } else {
            if !gg_insert_text(c, raw) { saveDraft() }
            target = currentTarget()
        }
    }

    private func insertLearning(_ intent: CommitIntent, anchor: FocusTarget, generation: UInt64) {
        guard !committed.contains(intent.id) else { return }
        committed.insert(intent.id)
        guard generation == focus, let current = currentTarget(strictComposition: false),
              current.application == anchor.application, current.pid == anchor.pid, let c = client() else {
            DraftStore.shared.save(application: anchor.application, mode: intent.stamp.mode, direction: intent.stamp.direction, raw: intent.recoveryRaw)
            suspend(); return
        }
        if !gg_insert_text(c, intent.text) {
            DraftStore.shared.save(application: anchor.application, mode: intent.stamp.mode, direction: intent.stamp.direction, raw: intent.recoveryRaw)
        }
        target = currentTarget()
    }

    private func cancelLearning() {
        focus &+= 1; let generation = focus
        pendingEdits = 0; displayed = nil
        cancelEnToZhHide()
        panel.dismiss(); translator.invalidate(); spelling.invalidate(); requestedSpellStamp = nil
        let m = mode, d = direction
        hub.async { [weak self] in self?.hub.existingLearningSession?.configure(focus: generation, mode: m, direction: d) }
    }

    private func persistPreference() {
        // 全局模式状态：写入设置，切换应用／重启后保持（2026-11-04 用户裁决）。
        settings.preferredMode = mode
        settings.preferredDirection = direction
        // 磁盘操作不放入按键回调：串行协调器合并最新改动，失败保留待保存。
        SettingsStore.shared.submit(settings)
    }

    /// 当前高亮候选文本（页内索引换算；越界返回 nil）。
    private func highlightedCandidateText(_ snap: NormalSnapshot) -> String? {
        let psz = settings.effectiveNormalPageSize
        let inPage = snap.selected - snap.page * psz
        return snap.candidates.indices.contains(inPage) ? snap.candidates[inPage].text : nil
    }

    /// 切换提示的输入位置锚点：与候选窗首键同一套规则（`ToastAnchor`）：
    /// 组合中的显示锚点 ＞ 本次宿主读数（与上一组合锚点相容时用本次，更精确）
    /// ＞ 同一输入框上一组合锚点 ＞ 鼠标位置；屏幕外读数不算数。无组合时宿主
    /// 读数可能陈旧（Orca 终端按选区读 shell 行），故不当首选项（2026-11-11
    /// 用户报告）。全部不可得（密码字段／宿主不支持矩形读取／无选区）时退回
    /// 鼠标位置：切换本身成功就必须有提示，不能因宿主读不出光标而静默吞掉。
    private func toastAnchor() -> NSRect? {
        // 组合中已有经过验证的锚点，不再多读一次宿主（性能：额外读取计入 hostReadNs）。
        if let rect = displayRect, rect != .zero { return rect }
        // 无组合时（Shift 单击切中／英、⌃⇧M／⌃⇧J 切模式、译文失败提示）宿主读数
        // 不可靠：IMKTextInput 契约里索引相对 inline session，无组合时按选区读到的
        // 是陈旧值或在相邻字符格间循环（2026-11-10 Orca 实测、2026-11-13 微信整屏
        // 矩形）。上一组合锚点才是同一输入框里最近的真实光标位置，优先用它，
        // 不再读宿主（省一次 IPC）——否则提示会落到鼠标位置，表现为「中／英提示
        // 跑到窗口右上角」（用户 2026-11-16 报）。
        let carried = carriedAnchorRect.flatMap {
            AnchorPlausibility.isPlausibleCaret($0, screens: Self.screenFrames()) ? $0 : nil
        }
        let raw = carried != nil ? .zero
            : (currentTarget(readRectangle: true, strictComposition: false)?.rect ?? .zero)
        // 整屏等不可信读数当无读数（同候选窗，2026-11-13 微信实测）。
        let preRead = AnchorPlausibility.isPlausibleCaret(raw, screens: Self.screenFrames()) ? raw : .zero
        let anchor = ToastAnchor.resolve(preRead: preRead, carried: carried,
                                         mouseCaret: Self.mouseCaretRect(),
                                         screens: Self.screenFrames())
        #if GOGAKU_VALIDATION
        GogakuInput.diag("toastAnchor carried=\(carriedAnchorRect.map(NSStringFromRect) ?? "nil") preRead=\(NSStringFromRect(preRead)) anchor=\(anchor.map(NSStringFromRect) ?? "nil")")
        #endif
        return anchor
    }

    /// 屏幕几何（与候选窗／提示浮层共用一份转换，避免两处各写一遍）。
    static func screenFrames() -> [ScreenFrame] {
        NSScreen.screens.map { ScreenFrame(frame: $0.frame, visibleFrame: $0.visibleFrame) }
    }

    /// 鼠标位置光标矩形：无任何可信插入点时的最终兜底（与切换提示同语义：
    /// 必须出现在操作者注意力附近；候选窗回退仅在本会话无历史锚点时使用）。
    private static func mouseCaretRect() -> NSRect {
        let mouse = NSEvent.mouseLocation
        return NSRect(x: mouse.x, y: mouse.y - 8, width: 0, height: 18)
    }

    @objc private func toggleMode(_ sender: Any?) {
        // 学习开关打开时才可切换；关闭保持门禁态（蜂鸣）。
        guard learningEnabled else { NSSound.beep(); return }
        let anchor = toastAnchor()   // 在 suspend 清理（会清空 displayRect／carried）前读
        suppressSettingsReloadUntil = Date().addingTimeInterval(0.5)
        suspend()
        mode = mode == .normal ? .learning : .normal
        persistPreference()
        // 进入学习模式时同屏显示当前学习方向（2026-11-04 用户裁决：一个浮层
        // 讲完状态，省一次 ⌃⇧J 探视）；退回普通模式方向无意义，仅示普通。
        toast.show(mode == .learning
            ? "学习 · \(direction == .zhToEn ? "中→英" : "英→中")"
            : "普通", anchor: anchor)
        configure()
    }

    @objc private func toggleDirection(_ sender: Any?) {
        guard learningEnabled else { NSSound.beep(); return }
        let anchor = toastAnchor()
        suppressSettingsReloadUntil = Date().addingTimeInterval(0.5)
        suspend()
        direction = direction == .zhToEn ? .enToZh : .zhToEn
        persistPreference()
        toast.show(direction == .zhToEn ? "中→英" : "英→中", anchor: anchor)
        configure()
    }

    @objc private func openSettings(_ sender: Any?) {
        suspend()
        // 按当前包打开配套设置：Lite 输入法 → Gogaku Lite Settings（dev 通道带 Dev 后缀）。
        let apps = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications")
        #if GOGAKU_LITE
        let liteName = (Bundle.main.bundleIdentifier ?? "").hasSuffix(".dev") ? "Gogaku Lite Settings Dev.app" : "Gogaku Lite Settings.app"
        NSWorkspace.shared.open(apps.appendingPathComponent(liteName))
        #else
        NSWorkspace.shared.open(apps.appendingPathComponent("Gogaku Settings.app"))
        #endif
    }

    @objc private func restoreDraft(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? UUID, let draft = DraftStore.shared.drafts.first(where: { $0.id == id }),
              draft.application == application, draft.mode == mode, draft.direction == direction,
              let current = currentTarget() else { return }
        suspend(); configure(); target = current
        if draft.literal {
            guard let c = client(), gg_insert_text(c, draft.raw) else { return }
            _ = DraftStore.shared.take(id: id)
            return
        }
        if draft.mode == .normal || (draft.mode == .learning && draft.direction == .zhToEn) {
            // 普通模式与学习中→英同一条核心路径；学习中→英用应用哨兵恢复组合。
            let settings = self.settings
            let app = draft.mode == .learning ? Self.learningCoreApp : current.application
            let field = currentFieldID()
            let snapshot: NormalSnapshot? = hub.sync {
                guard let engine = self.hub.engine(settings) else { return nil }
                EngineHub.shared.lastAppField = (app, field)
                return engine.restoreRawInput(draft.raw, app: app, field: field, timeMs: Self.nowMs())
            }
            guard let snapshot else { return }
            _ = DraftStore.shared.take(id: id)
            applyNormal(snapshot, target: current)
            return
        }
        _ = DraftStore.shared.take(id: id)
        edit { try $0.restore(draft.raw) }
    }

    @objc private func clearDrafts(_ sender: Any?) { DraftStore.shared.clear() }

    // MARK: 热更新交接

    /// 就地更新后的优雅退出（org.gogaku.inputmethod.restart）：
    /// 延迟 1.5 秒（让在途组合／待插入译文落地），先结束当前组合再
    /// NSApp.terminate 正常退出。绝不 SIGKILL；imklaunchagent 在连接断开后
    /// 按需拉起新版进程。已请求则不再重复（进程退出前只走一次）。
    static func requestGracefulExitForUpdate() {
        DispatchQueue.main.async {
            guard !gracefulExitScheduled else { return }
            gracefulExitScheduled = true
            GogakuInputController.active?.suspend()
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                NSApp.terminate(nil)
            }
        }
    }

    private static var gracefulExitScheduled = false

    override func menu() -> NSMenu! {
        // 菜单精简（2026-11-04 用户裁决）：模式状态由菜单栏状态项图标填充态
        // 承担（kiho 式交互），菜单只留设置入口。
        let menu = NSMenu()
        let settings = NSMenuItem(title: "设置…", action: #selector(openSettings(_:)), keyEquivalent: "")
        settings.target = self
        menu.addItem(settings)
        return menu
    }
}

/// 「中／英」等模式切换提示浮层：深色圆角背景（音量 HUD 风格，深浅外观均
/// 可读），1 秒自动隐藏，状态提示（中／英）另在任一按键时立即隐藏；位置跟随
/// 输入插入点（优先锚点上方，复用 PanelPlacement 几何），无可信插入点时锚到
/// 鼠标位置。
final class ToastWindow: NSPanel {
    private let box = NSView()
    private let label = NSTextField(labelWithString: "")
    private var hideWork: DispatchWorkItem?
    /// 当前显示的是否为状态提示（「中／英」）：按键即隐藏。模式切换、译文
    /// 失败等说明只按定时消失（2026-11 裁决）。
    private var hidesOnKey = false

    init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 32, height: 24),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        level = .statusBar
        isFloatingPanel = true
        hidesOnDeactivate = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        // 深色圆角背景：白字在任何宿主背景上都可读（用户反馈：加背景）。
        box.wantsLayer = true
        box.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.78).cgColor
        box.layer?.cornerRadius = 6
        box.layer?.masksToBounds = true
        // 2026-11 用户反馈：提示整体缩小（22pt → 16pt → 14pt，盒子与内边距同步）。
        label.font = .systemFont(ofSize: 14, weight: .medium)
        // 固定白字：深色 HUD 底上浅色外观的默认黑字不可读（用户反馈：亮色兼容）。
        label.textColor = .white
        label.alignment = .center
        label.translatesAutoresizingMaskIntoConstraints = false
        box.frame = NSRect(x: 0, y: 0, width: 44, height: 36)
        box.addSubview(label)
        NSLayoutConstraint.activate([
            label.centerXAnchor.constraint(equalTo: box.centerXAnchor),
            label.centerYAnchor.constraint(equalTo: box.centerYAnchor),
        ])
        contentView = box
    }

    func show(_ text: String, anchor: NSRect? = nil, hidesOnKey: Bool = false) {
        hideWork?.cancel()
        // 按文本自适应尺寸（固定 44×36 会截断「中→英」等提示）。
        let textSize = text.size(withAttributes: [.font: label.font!])
        let size = NSSize(width: max(32, ceil(textSize.width) + 14), height: 24)
        // 用户裁决：提示必须在输入附近；不放固定角落。宿主光标矩形不可得时
        // 锚到鼠标位置，保证切换成功必有提示（2026-11 用户报告「有时无提示」）。
        guard let caret = anchor, caret != .zero,
              let origin = PanelPlacement.toastOrigin(
                  anchor: caret, panelSize: size, screens: GogakuInputController.screenFrames()) else { return }
        label.stringValue = text
        label.frame = NSRect(x: 0, y: 0, width: size.width, height: size.height)
        setContentSize(size)
        setFrameOrigin(origin)
        orderFrontRegardless()
        self.hidesOnKey = hidesOnKey
        let work = DispatchWorkItem { [weak self] in self?.hide() }
        hideWork = work
        // 2026-11 用户反馈：时长 2s → 1s；切应用提示与之同一规则。
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0, execute: work)
    }

    func hide() {
        hideWork?.cancel()
        hidesOnKey = false
        orderOut(nil)
    }

    /// 按键到达时收起状态提示；非状态提示不受影响。
    func hideOnKey() { if hidesOnKey { hide() } }
}
