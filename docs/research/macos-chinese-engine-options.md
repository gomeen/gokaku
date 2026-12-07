# macOS 中文引擎替代项：证据评估

> 范围：仅评估 macOS-only 未来（Windows 完全退役）；必须同时考虑 Intel 与 Apple Silicon 原生构建，但目前没有 Apple Silicon 测试机。仅做上游源码研究和未来离线、隔离、简单基准设计；本报告没有下载/安装引擎或数据、移植代码、安装输入源或注入按键。仓库事实固定于 Gogaku 隔离 worktree commit `62830d5b0c9124ea9d25ed0e032e95bc94732307`，不是主工作区未提交内容。

## 结论

当前没有足够证据建议替换 libime。最值得进入后续同条件 A/B 的唯一候选是 **librime core（不是鼠须管／Rime 整套前端）**：有独立引擎库和方案生态，理论上可映射所需能力；小鹤双拼、部分选词、调频、自定义词与外部词库接口、Intel＋arm64 原生构建、数据许可兼容，均须针对固定上游 revision 和实际数据逐项验证。本次不声称满足。

Fcitx `libpinyin` 暂不进入：虽然有上游源码，但其独立接口、Fcitx 依赖边界及功能/数据映射未证明适合此项目。`libchewing` 目标是注音而非拼音/小鹤，退出。Apple 系统中文输入源为不可替换的系统组件，不是可公开链接的引擎；整套体验混入前端、数据和私有实现，排除。

## 基线与边界

- 固定基线为 **libime 1.1.17 + 出厂词典/语言模型 + Xiaohe**，业务逻辑在共享核心，经版本化 C ABI 调用；macOS IMK/AppKit 与 EngineBridge 是薄前端。[仓库决策](../input-selection-decision.md)
- bench 文档区分公开 C ABI 逐键端到端测试和直接调用 libime 的分项归因。历史同机 profile 的约 **98%** 指特定工作负载中共享核心逐键成本的 libime decode，不是端到端、宿主延迟或所有语料的 98%。不能据此推论替代引擎速度。[bench 说明](../../shared/GogakuCore/bench/README.md)
- 固定数据为 `dict-20260907`、`lm_sc.arpa-20260629`；仓库许可表记录 libime/数据为 LGPL-2.1-or-later。准确哈希在实验门禁时查 `dependencies.lock.json`。候选自带词库必须单独审许可。[第三方许可](../third-party.md)
- 按用户范围 Windows 完全退役，但需考虑 Intel 与 Apple Silicon 原生构建；当前没有 Apple Silicon 测试机，不能外推。离线、响应、质量、小鹤/全拼、自定义词、调频、扩展词库仍为产品约束。[产品方向](../product.md)

## 候选

| 候选 | 决定 | 能力/架构证据与未知 | 许可/数据 |
|---|---|---|---|
| **librime core** | **唯一建议进入后续 A/B；先过门禁** | `rime/librime` 是独立核心；方案仓库含拼音配置。小鹤具体映射、部分选词语义、逐键调频、自定义词/扩展词库接口均需锁 revision 后查源码/API。CMake 可构建不等于 Intel/arm64 已验证；分别原生构建。只用 core，不调用鼠须管前端或私有接口。 | 对 core、依赖、方案和数据分别看锁定 revision 的 LICENSE/逐文件声明；不能由项目名推断许可。不得复制私人词库。上游核查入口：[`librime`](https://github.com/rime/librime)、[`plum`](https://github.com/rime/plum)、[`rime/home`](https://github.com/rime/home)。未锁定具体版本，兼容性未确认。 |
| **Fcitx libpinyin** | 暂不进入；若 librime 门禁失败再复核 | [`fcitx/libpinyin`](https://github.com/fcitx/libpinyin) 源码候选；需确认独立调用边界及 Fcitx 依赖，不能用全套 Fcitx 前端替代。小鹤、部分选词、调频、双架构构建未证实。 | 核心、依赖、模型/词典各自核许可；来源和数据许可本次未知，阻塞纳入。 |
| **libchewing** | 退出 | [`libchewing`](https://github.com/chewing/libchewing) 面向注音，不满足拼音/小鹤路线。 | 仍应分别审源码及数据许可，但不改变功能不匹配。 |
| **Apple 系统中文输入法** | 退出 | 无公开可替换核心；不可将整套系统体验当作引擎成绩，禁止私有 API。 | 系统数据/组件不是可复制、重新分发资产。 |

引擎负责解码/候选状态；前端负责 IMK、显示、按键、提交；数据包括词典、LM、词频和用户词。任何核心、依赖、方案、词表、模型分别锁 revision/hash 并审许可。若功能来自第三方前端，不能归功于核心。

## 最小可比方法（未来获准后）

1. **先查能力和许可，不测速**：锁 libime 1.1.17 与候选源码 revision；逐项核实全拼、小鹤、部分选词边界、用户调频、自定义词、扩展词接口。数据须已审许可；缺项记录为不匹配，不做适配掩盖。
2. **质量匹配**：冻结现有 120 条样例、目标答案/可接受候选、输入状态、候选数、调频初态和自定义词；测 top-1、top-10、覆盖率及分段/部分选择正确性。不得降搜索深度换速度。现行 109/120 top-1、112/120 top-10 是当前数据合同门槛；数据不兼容时单列“引擎＋数据”，不得伪装成纯引擎对比。
3. **同机离屏性能**：同一 Intel Mac、macOS、Release 工具链/优化、固定轨迹、热身和重复次数，报告 p50/p95/p99、原始样本、构建身份；分开纯解码和公开调用，不叫端到端 IMK。不得混硬件、工作负载或宣传成绩。Apple Silicon 另在对应机器同协议复测；机器缺席时标未知，不从 Intel 外推。
4. **宿主不在本 ticket**：不安装输入源、不注入按键。离屏结果不代表 IMK 焦点安全、提交正确或真实输入体验。

## 行动

保留 libime 基线；只对 librime 做源码/API/许可门禁，过门禁后才安排同机离屏 A/B。不同语料须先获准并建立独立质量基线。Apple Silicon 未测前，不作完整 macOS 替代结论；不恢复旧排名，不把 98% decode profile 说成全链路成本。

## 第一方来源

仓库证据固定于顶部 commit：[`docs/input-selection-decision.md`](../input-selection-decision.md)、[`shared/GogakuCore/bench/README.md`](../../shared/GogakuCore/bench/README.md)、[`docs/third-party.md`](../third-party.md)、[`docs/product.md`](../product.md)。

引擎源码入口：[`rime/librime`](https://github.com/rime/librime)、[`rime/plum`](https://github.com/rime/plum)、[`rime/home`](https://github.com/rime/home)、[`fcitx/libpinyin`](https://github.com/fcitx/libpinyin)、[`libchewing`](https://github.com/chewing/libchewing)。实际门禁应读取锁定 commit 的 README、构建脚本、API、LICENSE/COPYING 及数据仓库逐文件声明。本次未锁定/下载第三方源码，因此不将具体版本、许可文本、架构构建结果或运行能力表述为已验证。
