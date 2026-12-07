# librime 离屏对照资格核查

**结论（门禁）**：当前范围下**不进入离屏 A/B**。librime core 值得保留为已核查的备选，但证据不足以证明它能在不引入一套 Rime 前端／部署器的情况下实现 Gogaku 的组合状态、部分选择、用户词与扩展词库生命周期；更关键的是，小鹤方案仓库的许可证并不与当前“核心＋数据逐项可分发”的门槛自动相容。先维持 `libime 1.1.17 + 已测出厂数据 + Xiaohe`，不要把 librime 的候选能力或构建成功写成可替代结论。

## 固定上游身份（可复核）

- core 固定 **librime 1.13.1**，tag 指向 commit [`1c23358157934bd6e6d6981f0c0164f05393b497`](https://github.com/rime/librime/tree/1c23358157934bd6e6d6981f0c0164f05393b497)；上游 API 入口是该 commit 的 [`src/rime_api.h`](https://github.com/rime/librime/blob/1c23358157934bd6e6d6981f0c0164f05393b497/src/rime_api.h)，构建／插件边界见 [`CMakeLists.txt`](https://github.com/rime/librime/blob/1c23358157934bd6e6d6981f0c0164f05393b497/CMakeLists.txt)。GitHub 的仓库许可证元数据将 librime 标为 **BSD-3-Clause**；最终包仍须按实际依赖闭包核对，不可把 core 许可证外推给方案和数据。
- 小鹤方案候选固定为 `rime/rime-double-pinyin` 的当前上游提交 `cdda3e9a58eb8e980004c69daecd7692df48c02b`（不可变链接：[树](https://github.com/rime/rime-double-pinyin/tree/cdda3e9a58eb8e980004c69daecd7692df48c02b)，[`double_pinyin_flypy.schema.yaml`](https://github.com/rime/rime-double-pinyin/blob/cdda3e9a58eb8e980004c69daecd7692df48c02b/double_pinyin_flypy.schema.yaml)）。该仓库 GitHub 许可证元数据为 **GPL-3.0**，不是可忽略的“配置文件许可”。
- 词典／通用配置候选固定为 `rime/rime-prelude` 提交 `0c6861ef7420ee780270ca6d993d18d4101049d0`（[树](https://github.com/rime/rime-prelude/tree/0c6861ef7420ee780270ca6d993d18d4101049d0)）；GitHub 许可证元数据为 **LGPL-3.0**。若使用 `rime/rime-pinyin-simp` 的简体拼音配置，固定提交为 `d95eeae056df429ecf993038c325a216f0b28c5b0`（[树](https://github.com/rime/rime-pinyin-simp/tree/d95eeae056df429ecf993038c325a216f0b28c5b0)），许可证元数据为 **Apache-2.0**。这些是具体 revision，不是泛称“Rime 数据”。本次没有下载或运行任何数据集。

## 第一方 API／能力核对

`rime_api.h` 的公开会话 API 确实提供 `RimeGetContext`、候选菜单状态、`RimeSelectCandidate`、`RimeCommitComposition`、删除／回退与 option/property 操作；这证明可以做**候选观察和选择的离屏探针**，但不等于 Gogaku 合同：API 的候选选择以 session/menu index 为单位，没有公开“消费恰好源范围、保留剩余编码并继续编辑”的 Gogaku 部分选择对象或提交资格合同。`RimeSelectCandidate` 是否在每种 schema／分段状态下只提交目标段，仍须锁定源码后运行轨迹确认；当前禁止把它推断为已满足。

公开 API 还包含用户词典迭代／修改接口（`RimeUserDict*`）以及配置／部署入口（`RimeConfig*`、`RimeDeployer*`）。这足以支持“有用户词机制”和“可离线部署”，但不能替代产品所需的合同：用户调频要限定为普通模式完整中文上屏，且切应用／切字段时旧提交资格失效；Rime 的公开 user-dict API 没有这些宿主状态约束，必须由共享核心另行实现。

没有查到一个等价于 Gogaku `gc_normal_dicts_apply`／`gc_learning_dicts_apply` 的公开运行时多词典 mount/unmount API。Rime 的多词典通常由 schema 的 `translator/dictionary`、`engine/dictionaries` 配置和部署产物决定；这是一种**部署时配置选择**，不是在组合进行中接受完整目标集合、停用中间槽位、延迟到下一事件且无重建竞态的公开会话操作。把每本词库改写进 schema 后调用 deploy，会扩大重建／切换边界，不能冒充当前扩展词库合同。

## 与 Gogaku 合同的逐项差异

本地合同要求见 [`docs/product.md` §“已选工程路线与资源门槛`](../product.md)、[`docs/dictionaries.md` §四、五、六](../dictionaries.md) 和核心实现 [`shared/GogakuCore/dict_contract.h`](../../shared/GogakuCore/dict_contract.h)、[`shared/GogakuCore/dict_mount.h`](../../shared/GogakuCore/dict_mount.h)。

| 门禁 | librime 证据 | 结论 |
|---|---|---|
| 小鹤双拼 | 有固定的 `double_pinyin_flypy.schema.yaml` | 仅证明有配置，不证明与 libime Xiaohe 键位、模糊音和显示编码完全相同 |
| 部分选择／剩余继续编辑 | 有通用选候选 API，无 Gogaku 源范围／资格合同 | 未证明；不能进入对照 |
| 用户词 | 有 `RimeUserDict*` API | 可研究，但持久化、调频门禁、删除语义需另写共享核心逻辑 |
| 多词库启停 | schema／部署配置可列多个词典；未见公开会话级全量 mount/unmount | 不满足已发布 apply、组合中延迟、学习 8/16 MiB 过滤合同 |
| 离线 | deploy/config 可在本地执行 | 可做部署；不应让输入法在线拉配置或数据 |
| 双架构 | librime CMake 本身不是 Intel／arm64 证据 | 必须分别在 Intel 与 Apple Silicon 原生构建；本票据没有机器验收 |
| 许可 | core BSD-3；小鹤方案 GPL-3；prelude LGPL-3；pinyin-simp Apache-2 | 不能把“librime BSD”当整套 Rime 资源许可；小鹤方案进入分发前是实质阻塞 |

## deploy 与 online 的边界

可以在**部署／安装前**做：固定上述 commit，审核每个 schema、词典和生成数据的许可证与哈希；把小鹤映射、词典列表和配置生成成只读产物；离线构建两架构的 librime core；用探针记录 context/menu/commit 的事实。部署器本身可放在设置进程或构建阶段，不能阻塞逐键输入。

不应在**在线**做：产品核心离线可用，联网默认关闭；不能为了 librime 的方案、词库或 deploy 在输入时拉取资源。若未来提供用户导入词库，原始文件应像当前合同一样在设置进程解析、校验、转换，输入法只接触已校验产物；这仍需要为 librime 重新设计加载和生命周期，不能直接复用其 schema deploy。

## 为什么离屏原型也不能宣称等价

离屏原型最多验证：固定 schema 下输入串、候选序列、选择某一 index 后的 commit 文本，以及 user-dict API 的单独读写。它无法保留／证明 IMK 的 marked text、光标旁浮窗、宿主选区身份复核、失焦清理、一次上屏、切字段取消和“组合中不重载词库”等特征；这些正是产品把平台侧限定为薄调用方的原因。若用 Rime deploy 重建 schema 代替运行时 mount，还会测到部署器／配置状态而非引擎本体。

## 最终裁决与下一道门

**Gate：REJECT（当前 ticket 不进入离屏对照）。** 不是因为 librime 已被证明性能差，而是功能契约、动态词库 API 和资源许可证三项关键证据未过；没有数据下载或 benchmark，不能作速度推断。

只有在以下前置条件全部满足后，才重新开票：

1. 选定可合法分发的小鹤 schema／词典／数据 revision，并为每个文件记录许可证、来源和哈希；GPL-3 方案若无明确许可路径则直接淘汰。
2. 针对上述固定 core commit 写最小源码对拍，证明部分选择的源范围、剩余编码、user-dict 调频边界；证明多词典集合变更在组合中被拒绝并在下一事件安全生效，或明确承认不兼容。
3. 在 Intel 与 Apple Silicon 各自原生构建，且只测公开 librime API；再与现有 [`docs/input-selection-decision.md`](../input-selection-decision.md)、[`docs/third-party.md`](../third-party.md) 中的 libime 锁定基线做同轨迹质量／离屏延迟对照。

## 来源与本地证据

本报告承接历史短名单 [`origin/research/macos-chinese-engines` commit `0094a1ca9b0c5020b70dfcb4b6f0a8c9e2141d7d`](https://github.com/gomeen/gogaku/tree/0094a1ca9b0c5020b70dfcb4b6f0a8c9e2141d7d/docs/research/macos-chinese-engine-options.md)，但没有重复其泛化排序。当前产品范围与离线／双端约束见 [`README.md`](../../README.md) 与 [`docs/product.md`](../product.md)；扩展词库生命周期与 C ABI 见 [`docs/dictionaries.md`](../dictionaries.md)；当前采用版本与许可见 [`docs/third-party.md`](../third-party.md)。上游链接均固定到 commit 或不可变 tag commit，便于复核。
