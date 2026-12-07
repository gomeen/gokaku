# macOS 原生接入与渲染方案核对

调查范围：仅评估“未来只支持 macOS、Windows 完全退役”的方案；所有候选仍须覆盖 Intel x86_64 与 Apple Silicon arm64。当前没有 Apple Silicon 测试机，因此 arm64 是待验证构建/运行目标，不是已验收能力。按要求只做文档与源码调查：未运行基准、未安装或变更输入源、未注入按键、未改产品代码。

## 结论摘要

1. **保留 InputMethodKit 是唯一可行的系统输入法接入路线。** AppKit/Core Text 或 Swift/C++互操作都不能替代 macOS 输入法服务及其宿主回调合同。IMK 的关键边界是宿主提供的 `IMKTextInput`：选区、marked text、插入、光标矩形等调用要跨宿主边界；改变语言或渲染框架不会消除长行宿主文本系统的布局成本。
2. **候选渲染值得做有限 A/B，而非预判赢家。** AppKit 原生文字/绘制可以少掉自建字体文件解析、HarfBuzz shaping、FreeType 栅格、像素缓冲与 CGImage 贴图的工作；但候选窗口定位、层级、生命周期、主题、交互和 IMK 宿主工作仍在。现有系统渲染路径已保留，适合作为对照。当前默认的共享位图方案确保跨端一致性，但其字体回退与系统字体可读性并不完全等价，冷图解码也有已知成本。
3. **不建议为“纯 macOS”迁移整个核心到 Swift 或引入 C++互操作改造。** 现有版本化 C ABI 是窄、稳定、跨边界显式的 seam；Swift C++ interop 可减少包装层，但本身不消除 IMK/宿主耗时，可能扩大 Swift/C++类型与构建耦合。Objective-C++ 可减少 ObjC/C++桥接层，但将核心生命周期/状态机移入平台胶水，跨 Intel/arm64 与性能收益都必须实测。
4. **历史宿主归因只支持“当时那一构建、那台 Intel Mac”的结论。** `pre-user-test.md` 的长行对照中，4500 字单段同步 marked 写入 p95 约 10.9ms，分段约 4.1ms；该报告称长度成本主要在宿主 `setMarkedText`，但明确属于 2026-11-01 历史测试，不能外推当前源码或新机器。它反而意味着先替换候选绘制，未必触及长行主因。

## 接入与平台边界

Apple 的 [InputMethodKit 文档](https://developer.apple.com/documentation/inputmethodkit)描述输入法服务、`IMKInputController` 与 `IMKTextInput`；[IMKTextInput](https://developer.apple.com/documentation/inputmethodkit/imktextinput)面向输入法客户端提供 marked text、插入、选择与文本几何接口。应用仍拥有正文及其文本系统；输入法不能把渲染器或语言层替代成宿主编辑器。Apple 的 [AppKit `NSTextInputClient`](https://developer.apple.com/documentation/appkit/nstextinputclient)也体现宿主文本输入客户端合同。访问辅助功能树/全局键盘监听并非绕过 IMK 的等价方案；产品方向明确不申请该能力。

本仓库当前实现证据固定于 **worktree commit `62830d5b0c9124ea9d25ed0e032e95bc94732307`**（隔离 worktree HEAD；不是主工作区可能有未提交改动的内容）。`macos/Sources/GogakuHost/Host.m` 将宿主状态读取、`setMarkedText`、`insertText` 和异常保护集中在 ObjC 边界；`GogakuInput/InputController.swift` 持有 IMK 生命周期及应用/PID/锚点身份检查。`Package.swift` 显式链接 InputMethodKit。接口没有“插入成功回执”，代码因此不对结果不明自动重试。上述是当前源码事实，不等于所有宿主都按相同方式实现 IMK。

## 候选渲染方案对比

| 组合 | 可少做/潜在收益（待测） | 不能少做、风险与未知 |
|---|---|---|
| **现状：IMK + Swift/AppKit 面板 + C ABI 共享 C++位图器** | 主题、布局、HarfBuzz/FreeType 渲染和命中几何同一实现；离屏测试可复用 | CoreText 仍负责字体解析，平台仍建 CGImage/窗口。不能避免 IMK 宿主 marked/insert、IPC、面板呈现；系统字体文件不可读时回退。 |
| **IMK + AppKit 原生文字/绘制（Core Text）** | 可避开共享位图器的像素栅格/缓冲与部分字体发现/回退代码；候选文字交给系统排版，或降低冷启动解码工作 | 仍需自绘主题背景、横竖布局、字体/emoji行为、点击区域和窗口定位；CoreText/CoreGraphics 绘制是否更快、外观差异、首帧/稳定帧必须实测。共享渲染一致性会减少。 |
| **IMK + SwiftUI 面板/视图** | 声明式布局与 macOS UI 状态管理可能减少自有 view 代码 | SwiftUI 视图生命周期/布局/窗口层级是否适用于非激活候选浮层需验证；不能取代 IMK 客户端协议或宿主文本写入。无证据表明逐键路径更快，不应以采用 SwiftUI 推断性能。 |
| **IMK + 原生 Core Text 排版，仍用 C ABI 共享主题/布局** | 可能只替换最值得测的文字 shaping/raster 层，保留已验证的业务与布局合同 | 会形成平台绘制分支；必须对字体回退、行宽、emoji、DPI/缩放、命中框做同向量比较。 |

当前仓库 `docs/bitmap-rendering.md`、`shared/GogakuCore/panel_render/panel_render.cpp` 及 `macos/Sources/GogakuInput/SharedPanelBitmap.swift` 显示：共享 C++ 层负责布局、HarfBuzz 整形、FreeType 栅格、PNG、合成、截断和点击命中；Swift 用 CoreText 找系统字体文件并将 RGBA 包为 CGImage。系统路径仍作为回退。`docs/third-party.md` 记录固定上游 FreeType/HarfBuzz/libpng/zlib 及许可义务；改原生渲染可减少运行路径/随包组件的可能性，但只有确认依赖无其他用途、测过包闭包与许可证后才可删依赖。

## 核心调用边界

- **继续版本化 C ABI（推荐基线）**：Swift 调用小型 C 接口，核心仍 C++。职责清晰、错误/所有权合同可显式约束，最少改动；不能消掉一次 FFI 调用的理论开销，也没有证据证明其是当前主瓶颈。
- **Swift C++互操作**：Swift 官方[使用 C++与 Objective-C API](https://www.swift.org/documentation/cxx-interop/)与[互操作设置](https://www.swift.org/documentation/cxx-interop/status/)说明这是可用能力，但不是把任意 C++工程零成本直连：需配置模块/头文件、语言模式和兼容边界；要审查导入类型、模板、异常、内存所有权及构建配置。即便可编译，也不会绕开宿主文本服务。值得评估的前提是减少包装/维护成本有具体证据，而不是追求语言统一。
- **Objective-C++桥接**：将 ObjC宿主接口与 C++调用放同一 `.mm` 可省一层 C 包装，但增加 Apple 专属边界并使 ObjC异常、对象生命周期和 C++异常/所有权的转换更敏感。不能把共享核心整体搬入其中；平台侧应只做系统对象转换。

共享业务规则（会话、规范化、契约）继续只保留 C++一份；这是产品工程约束，不因 Windows 退役自动转为 Swift 重写需求。源证据：`shared/GogakuCore/include/gogaku_core.h`、`macos/EngineBridge/engine.cpp`、`macos/Sources/CGogakuCore/module.modulemap`（worktree pin 同上）。

## Intel 与 Apple Silicon 构建/打包检查

Apple 的 [Xcode 构建设置](https://developer.apple.com/documentation/xcode/build-settings-reference)中 `ARCHS`/`ONLY_ACTIVE_ARCH`/SDK 与 [Universal Binary](https://developer.apple.com/documentation/apple-silicon/building-a-universal-macos-binary)说明可构造多架构产物；“编译器支持架构”不等于依赖闭包、宿主运行或交付已通过。

- 对每个可执行文件（输入法、设置、翻译进程）和动态库，检查 `lipo -archs`/`file`，确保 x86_64 与 arm64 切片齐备；`otool -L` 和 `@rpath` 检查两切片依赖闭包、install name、系统库部署目标及是否意外引用 Homebrew 绝对路径。
- 现有 `macos/EngineBridge/CMakeLists.txt` 明确要求本机 Boost 路径、固定 libime/Fcitx 构建目录并生成共享库；`shared/GogakuCore/CMakeLists.txt` 链接 libime、Fcitx Utils、Boost 与渲染源码。对每个依赖分别核对 Intel/arm64 可重建来源、版本、许可证、静/动态方式、传递依赖及随包文件。当前 `docs/third-party.md` 是 Intel 本机已记录的依赖账目，不是两架构闭包证明。
- 对包和插件 bundle 做 `plutil`/安装清单核对；包内 dylib 与可执行均需双切片；验证最低 macOS 版本、代码签名/公证策略（目前产品方向记为未做 Developer ID/公证）、TIS 注册/安装脚本在两架构可用。不能默认 Intel-only Boost 路径或本机依赖缓存可用于 arm64。
- **缺 Apple Silicon 机器时未知**：SwiftPM/CMake全量 arm64 构建能否成功；libime及全部动态依赖的实际 slice/ABI；安装包启动与 InputMethodKit 注册/宿主兼容；缓存/性能/功耗；Universal 与分架构包的大小/签名及维护成本。先做可重复 CI/构建产物审计，再取得 arm64 真机做安装、宿主矩阵和性能验收；在此之前不要宣称支持 Apple Silicon。

## 建议的少量 A/B（主调查后续执行，不在本票运行）

统一机器、OS、Release配置、输入序列、主题/字体、缩放、宿主、冷/热状态；分别报告阶段分位数和观感/像素差异，绝不以离屏耗时代替宿主端到端：

1. **渲染 A/B**：同一 IMK、核心和 `InputController`，只切系统 AppKit/Core Text 与共享位图；探针记录按键回调、面板首帧/稳态提交、窗口呈现，且验证候选几何/点击行为。先在现有 Intel 机器，Apple Silicon 到设备可用后同协议复测。
2. **宿主文本调用 A/B**：只比较 marked text 开/关、原始码/展开显示、空/短/长单行/长分段；重点拆 `setMarkedText` 与 `insertText` 宿主耗时。任何异步/合并写入会改变可见反馈语义，不作为无损优化假设。
3. **接口 A/B（仅在 profiler 证明 FFI/桥接占显著成本时）**：同一核心、同一宿主与构建，比较现有 C ABI 与最小 Swift C++互操作/ObjC++原型，测完整回调与维护复杂度；若只有微基准差异而端到端无差异，保持 C ABI。

## 一手来源与源码固定点

- Apple [InputMethodKit](https://developer.apple.com/documentation/inputmethodkit)、[`IMKTextInput`](https://developer.apple.com/documentation/inputmethodkit/imktextinput)、[`NSTextInputClient`](https://developer.apple.com/documentation/appkit/nstextinputclient)、[Core Text](https://developer.apple.com/documentation/coretext)、[Xcode Build Settings](https://developer.apple.com/documentation/xcode/build-settings-reference)、[Universal macOS Binary](https://developer.apple.com/documentation/apple-silicon/building-a-universal-macos-binary)。
- Swift.org [C++ interoperability](https://www.swift.org/documentation/cxx-interop/)（项目状态/限制见其状态页）。
- 项目源码与历史证据均锚定仓库提交 [`62830d5b0c9124ea9d25ed0e032e95bc94732307`](https://github.com/gomeen/gogaku/tree/62830d5b0c9124ea9d25ed0e032e95bc94732307)：`macos/Sources/GogakuHost/Host.m`、`macos/Sources/GogakuInput/InputController.swift`、`macos/Sources/GogakuInput/SharedPanelBitmap.swift`、`macos/Package.swift`、`macos/EngineBridge/CMakeLists.txt`、`shared/GogakuCore/CMakeLists.txt`、`shared/GogakuCore/panel_render/panel_render.cpp`、`docs/bitmap-rendering.md`、`docs/third-party.md`、`docs/validation/pre-user-test.md`。

上述报告不声称这些方案已有实际性能比较结果。最可执行的决策是保持 IMK 与 C ABI，先完成现有渲染路径对照和宿主 marked text 归因；是否换绘制路径取决于同条件端到端数据，arm64 支持须以真实依赖闭包和真机宿主验收另行确认。
