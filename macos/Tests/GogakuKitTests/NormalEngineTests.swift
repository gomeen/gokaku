import XCTest
@testable import GogakuKit
import CGogakuCore

/// 共享 C++ 普通模式核心的 Swift 桥接回归。
/// 详细事件轨迹向量在 shared/GogakuCore/tests（348 项检查断言）；这里覆盖桥接层合同：
/// 配置传递、事件映射、自定义词语读写与校验。
final class NormalEngineTests: XCTestCase {
    var dir: URL!
    var dictPath: URL!
    var wordsPath: URL!
    var englishPath: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        dictPath = dir.appendingPathComponent("sc.dict")
        wordsPath = dir.appendingPathComponent("custom-words.tsv")
        englishPath = dir.appendingPathComponent("english.txt")
        // 与既有 Swift 测试一致：使用本机 libime 出厂数据。
        let source = URL(fileURLWithPath: engineModelPath().replacingOccurrences(of: "/zh_CN.lm", with: "/sc.dict"))
        try XCTSkipIf(!FileManager.default.fileExists(atPath: source.path), "缺 libime 出厂数据")
        try FileManager.default.copyItem(at: source, to: dictPath)
        try "company 1000\ncompare 900\n".write(to: englishPath, atomically: true, encoding: .utf8)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir)
    }

    private func engine() -> NormalEngine {
        var config = NormalEngineConfig(dictPath: dictPath.path, modelPath: engineModelPath())
        config.customWordsPath = wordsPath.path
        config.englishWordsPath = englishPath.path
        config.englishEnabled = true
        config.freqEnabled = false   // 桥接测试不写用户目录
        return NormalEngine(config: config)!
    }

    private func engineModelPath() -> String {
        if let env = ProcessInfo.processInfo.environment["GOGAKU_ENGINE_DATA"] {
            return env + "/zh_CN.lm"
        }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Caches/Gogaku/libime-1.1.17/data/zh_CN.lm").path
    }

    private func type(_ keys: String, on engine: NormalEngine) -> NormalSnapshot? {
        var snap: NormalSnapshot?
        for ch in keys { snap = engine.handle(.text(String(ch)), app: "test.app", field: "f", timeMs: 0) }
        return snap
    }

    func testBridgeAbiVersion() {
        // v3 新增学习会话；普通会话接口（v2）保持原样。
        XCTAssertEqual(gc_abi_version(), GOGAKU_CORE_ABI_VERSION)
        XCTAssertEqual(gc_abi_check(GOGAKU_CORE_ABI_VERSION), 0)
        XCTAssertEqual(gc_abi_check(GOGAKU_CORE_ABI_VERSION + 1), 1)
    }

    func testXiaoheCommitAndEnglishCandidates() throws {
        let engine = engine()
        let snap = try XCTUnwrap(type("nihc", on: engine))
        XCTAssertTrue(snap.composing)
        XCTAssertEqual(snap.rawInput, "nihc")
        XCTAssertEqual(snap.marked, snap.preedit)
        XCTAssertEqual(snap.preedit, "ni'hao")
        XCTAssertEqual(snap.candidates.first?.text, "你好")
        XCTAssertEqual(snap.candidates.first?.kind, Int32(GC_CAND_CHINESE))
        let commit = try XCTUnwrap(engine.handle(.space, app: "test.app", field: "f", timeMs: 0))
        XCTAssertEqual(commit.commit, "你好")
        XCTAssertFalse(commit.composing)
        XCTAssertEqual(commit.marked, "")
        XCTAssertEqual(commit.rawInput, "")
    }

    func testShiftClickCommitAndToggle() throws {
        let engine = engine()
        _ = type("nihc", on: engine)
        // 组合中 Shift：暂存＋剩余原编码一次上屏，同一事件进入临时英文。
        let shift = try XCTUnwrap(engine.handle(.shiftClick(side: 0), app: "test.app", field: "f", timeMs: 0))
        XCTAssertEqual(shift.commit, "nihc")
        XCTAssertEqual(shift.english, 1)
        XCTAssertEqual(shift.toast, 2)
        XCTAssertFalse(shift.composing)
        // 提交后的字母按英文直输交还宿主。
        let pass = try XCTUnwrap(engine.handle(.text("x"), app: "test.app", field: "f", timeMs: 0))
        XCTAssertFalse(pass.consumed)
        // 再按 Shift 切回中文（临时英文→中文，不回按应用默认）。
        let back = try XCTUnwrap(engine.handle(.shiftClick(side: 0), app: "test.app", field: "f", timeMs: 0))
        XCTAssertEqual(back.english, 0)
        XCTAssertEqual(back.toast, 1)
        // 中文组合恢复正常（出厂词典）。
        let snap = try XCTUnwrap(type("nihc", on: engine))
        XCTAssertEqual(snap.candidates.first?.text, "你好")
    }

    /// ABI v4：英文候选开关热更新即时生效（2026-11 整改 #11）。
    func testEnglishCandidatesHotUpdate() throws {
        let engine = engine()
        func englishTexts(_ snap: NormalSnapshot?) -> [String] {
            (snap?.candidates ?? []).filter { $0.kind == Int32(GC_CAND_ENGLISH) }.map { $0.text }
        }
        XCTAssertTrue(englishTexts(type("comp", on: engine)).contains("company"))
        engine.update(scheme: Int32(GC_SCHEME_XIAOHE.rawValue), fuzzyMask: 0,
                      fullPinyinPreedit: true, freqEnabled: false, englishEnabled: false)
        _ = engine.handle(.esc, app: "test.app", field: "f", timeMs: 0)
        XCTAssertTrue(englishTexts(type("comp", on: engine)).isEmpty)
        engine.update(scheme: Int32(GC_SCHEME_XIAOHE.rawValue), fuzzyMask: 0,
                      fullPinyinPreedit: true, freqEnabled: false, englishEnabled: true)
        _ = engine.handle(.esc, app: "test.app", field: "f", timeMs: 0)
        XCTAssertTrue(englishTexts(type("comp", on: engine)).contains("company"))
    }

    /// ABI v4：提交意图不学习，确认宿主插入成功后才落盘（2026-11 整改 #14）。
    func testCommitConfirmedAppliesLearning() throws {
        var config = NormalEngineConfig(dictPath: dictPath.path, modelPath: engineModelPath())
        let userDir = dir.appendingPathComponent("user")
        config.userDir = userDir.path
        config.freqEnabled = true
        config.englishEnabled = false
        let engine = try XCTUnwrap(NormalEngine(config: config))
        _ = type("nihc", on: engine)
        _ = engine.handle(.space, app: "test.app", field: "f", timeMs: 0)
        let learnedPath = userDir.appendingPathComponent("learned.txt").path
        XCTAssertFalse(FileManager.default.fileExists(atPath: learnedPath))
        XCTAssertTrue(engine.confirmCommit())
        XCTAssertTrue(engine.flush())
        XCTAssertTrue(FileManager.default.fileExists(atPath: learnedPath))
    }

    /// ABI v4：清空调频清内存＋删文件，重开回到出厂排序（2026-11 整改 #10）。
    func testClearFrequencyDataRemovesPersistentFiles() throws {
        var config = NormalEngineConfig(dictPath: dictPath.path, modelPath: engineModelPath())
        let userDir = dir.appendingPathComponent("user")
        config.userDir = userDir.path
        config.freqEnabled = true
        config.englishEnabled = false
        let engine = try XCTUnwrap(NormalEngine(config: config))
        _ = type("nihc", on: engine)
        _ = engine.handle(.space, app: "test.app", field: "f", timeMs: 0)
        XCTAssertTrue(engine.confirmCommit())
        XCTAssertTrue(engine.flush())
        XCTAssertTrue(FileManager.default.fileExists(atPath: userDir.appendingPathComponent("learned.txt").path))
        XCTAssertTrue(engine.clearFrequencyData())
        XCTAssertFalse(FileManager.default.fileExists(atPath: userDir.appendingPathComponent("learned.txt").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: userDir.appendingPathComponent("model.userlm").path))
        XCTAssertTrue(engine.flush())   // 无脏数据：不把旧状态写回
        XCTAssertFalse(FileManager.default.fileExists(atPath: userDir.appendingPathComponent("learned.txt").path))
    }

    /// ABI v4：词表读取失败与「文件不存在」区分（2026-11 整改 #13）。
    func testCustomWordReadErrorDistinctFromMissing() throws {
        let dirPath = dir.appendingPathComponent("dir.tsv")
        try FileManager.default.createDirectory(at: dirPath, withIntermediateDirectories: true)
        let errored = CustomWordStore.readRecoveringCorrupt(path: dirPath.path)
        XCTAssertTrue(errored.readError)
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent("dir.tsv.corrupt").path))
        let missing = CustomWordStore.readRecoveringCorrupt(path: dir.appendingPathComponent("absent.tsv").path)
        XCTAssertTrue(missing.words.isEmpty)
        XCTAssertFalse(missing.corrupt)
        XCTAssertFalse(missing.readError)
    }

    func testCustomWordsRoundTripAndValidation() throws {
        let words = [
            CustomWord(kind: Int32(GC_WORD_SHORTCODE), enabled: true, code: "zj", pinyin: "", content: "早安！"),
            CustomWord(kind: Int32(GC_WORD_PINYIN), enabled: true, code: "", pinyin: "hui'yi", content: "会议纪要"),
        ]
        XCTAssertTrue(CustomWordStore.write(path: wordsPath.path, words: words))
        let loaded = try XCTUnwrap(CustomWordStore.read(path: wordsPath.path))
        XCTAssertFalse(loaded.corrupt)
        XCTAssertEqual(loaded.words, words)
        XCTAssertNotNil(CustomWordStore.validate(kind: Int32(GC_WORD_SHORTCODE), code: "ZJ", pinyin: "", content: "内容"))
        XCTAssertNil(CustomWordStore.validate(kind: Int32(GC_WORD_SHORTCODE), code: "zj", pinyin: "", content: "含 制表\\测试"))
        XCTAssertNotNil(CustomWordStore.validate(kind: Int32(GC_WORD_PINYIN), code: "", pinyin: "hui'yi", content: "会议纪"))
    }

    func testFactoryCustomPinyinInBothSchemesAndReload() throws {
        let word = CustomWord(kind: Int32(GC_WORD_PINYIN), enabled: true,
                              code: "", pinyin: "ji'shi'jiao", content: "极视角")
        for (scheme, keys) in [(GC_SCHEME_XIAOHE, "jiuijn"), (GC_SCHEME_FULLPINYIN, "jishijiao")] {
            for reload in [false, true] {
                XCTAssertTrue(CustomWordStore.write(path: wordsPath.path, words: reload ? [] : [word]))
                let engine = engine()
                engine.update(scheme: Int32(scheme.rawValue), fuzzyMask: 0,
                              fullPinyinPreedit: true, freqEnabled: false, englishEnabled: false)
                if reload {
                    XCTAssertTrue(CustomWordStore.write(path: wordsPath.path, words: [word]))
                    XCTAssertTrue(engine.reloadCustomWords())
                }
                let snapshot = try XCTUnwrap(type(keys, on: engine))
                XCTAssertEqual(snapshot.preedit, "ji'shi'jiao")
                XCTAssertEqual(snapshot.candidates.first?.text, "极视角")
                XCTAssertEqual(snapshot.candidates.first?.kind, Int32(GC_CAND_PINYIN_WORD))
                let commit = try XCTUnwrap(engine.handle(.space, app: "test.app", field: "f", timeMs: 0))
                XCTAssertEqual(commit.commit, "极视角")
            }
        }
    }

    func testFactoryAutoPinyinUsesCommonReadings() {
        for (word, pinyin) in [("极视角", "ji'shi'jiao"), ("角", "jiao"), ("会议", "hui'yi")] {
            XCTAssertEqual(CustomWordStore.autoPinyin(dictPath: dictPath.path, hanzi: word), pinyin)
        }
        XCTAssertNil(CustomWordStore.autoPinyin(dictPath: dir.appendingPathComponent("missing.dict").path,
                                              hanzi: "极视角"))
    }

    func testFocusSyncAndAppDefaults() throws {
        let engine = engine()
        engine.setAppDefaults(["com.raycast.macos"])
        let sync = try XCTUnwrap(engine.handle(.focusSync, app: "com.raycast.macos", field: "f1", timeMs: 0))
        XCTAssertEqual(sync.english, 2)
        let letter = try XCTUnwrap(engine.handle(.text("a"), app: "com.raycast.macos", field: "f1", timeMs: 0))
        XCTAssertFalse(letter.consumed)
        let esc = try XCTUnwrap(engine.handle(.esc, app: "com.raycast.macos", field: "f1", timeMs: 0))
        XCTAssertEqual(esc.english, 2)   // 已是默认：Esc 交还宿主
        XCTAssertTrue(esc.consumed == false)
    }

    /// 切应用提示（2026-11 裁决）：焦点同步快照在应用变化时带「中／英」；同应用
    /// 换字段、失焦后重新聚焦不提示。与核心 tests/normal_session_test.cpp 的
    /// test_app_switch_toast 同一组输入与期望。
    func testAppSwitchToast() throws {
        let engine = engine()
        engine.setAppDefaults(["com.raycast.macos"])
        let first = try XCTUnwrap(engine.handle(.focusSync, app: "com.tencent.xinWeChat", field: "f1", timeMs: 0))
        XCTAssertEqual(first.english, 0)
        XCTAssertEqual(first.toast, 1)   // 普通应用＝中
        XCTAssertEqual(engine.handle(.focusSync, app: "com.tencent.xinWeChat", field: "f2", timeMs: 0)?.toast, 0)
        XCTAssertEqual(engine.handle(.shiftClick(side: 0), app: "com.tencent.xinWeChat", field: "f2", timeMs: 0)?.english, 1)
        let blur = try XCTUnwrap(engine.handle(.focusSync, app: "", field: "", timeMs: 0))
        XCTAssertEqual(blur.english, 1)   // 失焦同步不改状态
        XCTAssertEqual(blur.toast, 0)
        let refocus = try XCTUnwrap(engine.handle(.focusSync, app: "com.tencent.xinWeChat", field: "f3", timeMs: 0))
        XCTAssertEqual(refocus.english, 1)   // 临时英文跨失焦保留
        XCTAssertEqual(refocus.toast, 0)
        let raycast = try XCTUnwrap(engine.handle(.focusSync, app: "com.raycast.macos", field: "f1", timeMs: 0))
        XCTAssertEqual(raycast.english, 2)
        XCTAssertEqual(raycast.toast, 2)
        let back = try XCTUnwrap(engine.handle(.focusSync, app: "com.tencent.xinWeChat", field: "f1", timeMs: 0))
        XCTAssertEqual(back.english, 0)   // 临时英文不跨应用
        XCTAssertEqual(back.toast, 1)
    }

    func testRestoreChineseDraftInDefaultAndTemporaryEnglish() throws {
        let engine = engine()
        let app = "default.english.app"
        engine.setAppDefaults([app])
        XCTAssertEqual(engine.handle(.focusSync, app: app, field: "f", timeMs: 0)?.english, 2)
        var restored = try XCTUnwrap(engine.restoreRawInput("nihc", app: app, field: "f", timeMs: 0))
        XCTAssertEqual(restored.english, 0)
        XCTAssertTrue(restored.composing)
        XCTAssertEqual(restored.rawInput, "nihc")
        XCTAssertEqual(restored.candidates.first?.text, "你好")
        _ = engine.handle(.esc, app: app, field: "f", timeMs: 0)
        XCTAssertEqual(engine.handle(.shiftClick(side: 0), app: app, field: "f", timeMs: 0)?.english, 1)
        // 临时英文态下 restoreRawInput 仍能回到中文并组合：
        // Shift 覆盖为中文后一次性重放（临时英文→中文不再经过按应用默认）。
        restored = try XCTUnwrap(engine.restoreRawInput("nihc", app: app, field: "f", timeMs: 0))
        XCTAssertEqual(restored.english, 0)
        XCTAssertEqual(restored.rawInput, "nihc")
        let next = try XCTUnwrap(engine.handle(.text("n"), app: app, field: "f", timeMs: 0))
        XCTAssertEqual(next.rawInput, "nihcn")
        XCTAssertTrue(next.composing)
    }

    func testSettingsNormalFieldsDecodeLegacyFiles() throws {
        let legacy = Data(#"{"recording":false,"excludedApplications":["com.example.App"]}"#.utf8)
        let settings = try JSONDecoder().decode(Settings.self, from: legacy)
        XCTAssertFalse(settings.recording)
        XCTAssertEqual(settings.inputScheme, .xiaohe)
        XCTAssertTrue(settings.glossEnabled)
        XCTAssertTrue(settings.inputLettersEnabled)
        XCTAssertEqual(settings.candidateFontSize, 14)
        XCTAssertEqual(settings.appDefaultEnglish.count, 9)
        let outOfRange = try JSONDecoder().decode(Settings.self, from: Data(#"{"candidateFontSize": 99}"#.utf8))
        XCTAssertEqual(outOfRange.candidateFontSize, 16)
    }
}
