# 双端功能对照（macOS／Windows）

更新于 2026-11-27。当前发布基线为 `0.5.4 / b136 stable`。双端完整版和 Lite 已发布，fast 7/7、release 14/14、公开清单 4/4 验签通过。macOS 0.5.3 更新器在两种形态下分别通过隔离升级。host 获书面豁免，真实设置窗口及输入源交接、Windows 真机、完整升级恢复／卸载仍待验收。见[发布记录](validation/release-0.5.4.json)、[产品方向](product.md)及[更新合同](update.md)。

b110 之后，官方精选词库渠道已随 0.5.0 发布（catalog-1 上架 `gomeen/gogaku-dicts`，见[验收记录](validation/dictionaries-0.5.0.md)），「发布侧见 D5」的历史表述不再使用。b110 时期只有发布侧和自动化验证证据；此前用户授权的 Windows VM 限定运行结果属于 b94–b99，不能自动延伸到后续构建。下表的“已编译”仍只表示已进入构建，未经相应运行验证的能力不据此改为通过。

平台可在系统控件、字体栅格化、应用身份和系统拼写词典上有所不同；输入规则、设置效果、数据格式与失败行为仍按统一目标实施。

## 普通输入

| 功能 | macOS 现状 | Windows 现状 | 合同／边界 |
| --- | --- | --- | --- |
| 小鹤／全拼、九组模糊音 | 核心及限定宿主有证据 | 共享核心＋七页设置＋代理配置已编译 | 每页 9 候选 |
| 自然码／微软双拼／智能ABC／紫光双拼／拼音加加／国标双拼 | 共享核心已支持；Mac `InputScheme` 枚举与设置页仍只有小鹤／全拼，待接 | 共享核心＋设置下拉已编译（x64 交叉编译通过，UI 未运行） | 键位表只在 libime；`inputScheme` 字符串↔枚举由 `gc_scheme_id`／`gc_scheme_from_id` 单一映射；分号键在微软／紫光里是 ing |
| 分页、部分选择、消费范围 | 核心及限定宿主有证据 | 共享核心与 TSF 映射已编译 | 当前 Windows 宿主待用户验证 |
| 完整提交、撤销、调频确认 | 核心及限定宿主有证据 | TSF 编辑会话确认后才发送 `GC_EV_COMMIT_CONFIRMED` | 失败／不明结果不自动重试 |
| 标点、引号、数字规则 | 核心及限定宿主有证据 | 同一 `normal_session.cpp`，已编译 | 按键时序待用户验证 |
| Shift 原码上屏与临时英文 | 核心及限定宿主有证据 | TSF Shift 单击判定与共享事件已编译；b99 会话未就绪时的恢复 Shift 点击挂起补发 | VS Code／Electron 类宿主矩阵受限；合成键／组合修饰键待用户验证 |
| 输入区字母 | AppKit 有限定证据 | b95 临时文本存储只在候选窗显示编码；组合终止撤销代理资格并更新字段身份；b97 首次安全判定复核，修复 scope 滞后吞首键；两次切框与三次密码采样通过 | 原生持久文本存储可关闭字母；密码／private 拒绝；缺 scope 只兜底已确认归属的原生 Edit／RichEdit |
| 英文候选、词性释义 | 核心与资源有证据 | SCOWL×wordfreq、gloss.tsv 已随包 | 普通模式完全离线 |
| 按应用默认英文 | Mac 应用列表已实现 | EXE 名／包 AUMID 列表与核心默认已接通 | 尚不支持按不同目录区分同名 EXE |
| 切应用显示当前中／英 | 核心有向量；`configure()` 接住焦点同步快照并显示，按键即隐藏已实现；真实输入源外观与时序待验 | 代理 `open` 视图带出提示，沿用「读到光标矩形才显示」（无鼠标兜底）；提示定时器 1000ms，已交叉编译，运行未验收 | 每次切应用都显示，不做按应用记忆；同一应用换字段与从无文本字段的应用切回不提示；失焦同步（应用为空）不算应用变化，临时英文在同一应用内保留（Windows 由此与 macOS 对齐）；仅普通模式 |
| 调频、清空、删词 | 核心有回归 | 每用户代理、30 秒 flush、Windows 原子替换已编译；b98 起落盘避开活跃输入窗口，修复持锁致响应超时 | 跨通道并发调频尚未统一代理 |
| 自定义短码／拼音词 | 核心与设置有证据 | TSV 读写、自动读音、搜索／启停／排序／重试已编译 | 设置运行效果待用户验证 |

## 学习、翻译与拼写

| 功能 | macOS 现状 | Windows 现状 | 合同／边界 |
| --- | --- | --- | --- |
| 全局模式与方向 | 已实现 | 快捷键＋托盘菜单＋全局偏好已编译 | 不恢复按应用学习模式记忆 |
| 双向学习源文与目标 | 已实现，完整宿主未验收 | 学习 C ABI＋TSF＋异步火山请求已编译 | 中→英当前只请求首个完整来源，多候选预译未补齐 |
| 翻译后端 | 只保留火山 NMT | 原生 WinHTTP＋CNG HMAC V4 请求签名 | Windows 不依赖外装 Python；不含本地模型 |
| 凭据与连接测试 | 设置页／固定向量有证据 | 保存／移除、当前用户 ACL、显式连接测试已编译 | 凭据不进包、主题或日志；真实火山调用未验收 |
| 失败与取消 | 已实现 | 失败保留源文、Esc 取消、Ctrl+Enter 原文上屏已编译 | 不自动提交、不切语言；Windows 错误路径待用户验证 |
| 缓存、失焦与迟到结果 | 已实现 | 1 MiB／5 分钟内存缓存、stamp 校验与取消已编译 | 更换凭据、方向或字段使旧工作失效 |
| 提交协调与等待期间编辑 | Mac 平台层仍有协调代码 | 逐键编辑会取消旧请求并发起新修订 | 原计划的共享等待／缓冲模块尚未完成 |
| 拼写标记与点击说明 | NSSpellChecker，核心有回归 | 后台 Windows Spell Checking API、忽略词、UTF-16 波浪线点击已编译 | 只检查用户英语，不自动纠正；词典缺失明确不可用 |
| 学习片段 | 采集门禁仍关闭 | 七页入口与隐私偏好存在，采集仍关闭 | Windows 未实现 SQLite 历史片段完整管理 |
| 语法检查 | 未启用 | 未启用 | 不在本轮解锁 |

## 设置与外观

| 功能 | macOS 现状 | Windows 现状 | 合同／边界 |
| --- | --- | --- | --- |
| 七页原生设置 | 已实现 | DPI 缩放、侧栏、固定页头／保存状态栏；Windows 200% 下七页切换通过 | 尚未完成所有控件与跨屏 DPI 操作矩阵 |
| 立即保存、文本合并、失败重试 | 有测试 | 合并保存、失败状态与重试已接通 | schema 2，原子落盘后通知代理 |
| 快捷键录制、禁用、恢复、冲突 | 已实现 | 两命令录制与校验已编译 | 不恢复快速添加；不检测外部应用快捷键 |
| 内置主题、用户主题、单／双色 | 离屏测试通过；内置数据与覆盖补丁（`gc_themes_effective`／`gc_theme_override_make`）走共享契约，`CandidateThemeTests`／`SettingsStoreTests`／`SkinEditorSessionTests` 覆盖套用、求差、回退与字段保留 | 主题数据由同一契约供给；有效内置主题已入自检包（`theme_contract_test`），`resolvedTheme` 夹具已编译（`probes/build-windows-theme-fixture.py`，随 b113 构包），VM 运行待测 | 缺字体使用系统回退；旧默认 `rime-macos-like` 不受覆盖影响 |
| 固定九条预览、字体、布局、透明度 | 离屏测试通过 | Windows 200% 下最小窗口完整显示九条预览；中文使用微软雅黑 UI | 其余字体、主题、布局组合未完成运行矩阵 |
| 背景图片与主题包 | ZIP 往返等测试通过 | 有限长 ZIP v1、PNG／JPEG／WebP 容器校验与 WIC 解码已编译 | WebP 依赖系统 codec，尚未随包固定解码器 |
| 关于页更新入口 | 检查、下载与数据修复有回归测试 | 关于页与两步下载安装已构包 | 自动检查默认关闭，24 小时节流 |

## 数据、安装与更新

| 功能 | macOS 现状 | Windows 现状 | 合同／边界 |
| --- | --- | --- | --- |
| 设置与调频目录 | `~/Library/Application Support/Gogaku/` | `%LOCALAPPDATA%\Gogaku\` | 凭据另存 `translation/`；用户数据不进安装包 |
| 旧本地模型配置 | schema 2 迁移为关闭（共享契约） | 读侧规范化与迁移已接入共享契约，同一实现；b93 启动／设置有证据，迁移专项待测 | 旧 Windows `settings.txt` 完整迁移仍缺 |
| stable／dev | 独立身份，共用数据 | 独立 CLSID／语言档案／安装目录／管道 | 每通道代理独立；共享调频并发需继续完善 |
| 对外安装件 | 应用 `.pkg` 与数据 `.pkg` | Inno Setup EXE 含出厂数据 | 资产与哈希见[0.5.4 发布记录](validation/release-0.5.4.json) |
| 安装与注册 | pkg 单次实装、隔离事务有证据 | UAC、双架构注册、失败中止、开始菜单、可选用户自启已编译 | 不设置默认输入法，不修改系统语言 |
| 安装即启用（用户输入法列表） | 不适用（IMK 安装即入输入源） | 安装器 `ssPostInstall` 以 `ExecAsOriginalUser` 静默调 `GogakuAgent.exe --register-profile`（退出码进安装日志），幂等调 `InstallLayoutOrTip`；设置页状态卡片提供「立即启用／打开系统设置／重启资源管理器」已编译 | 只写 HKCU、只执行一次、不设默认输入法、失败不重试；需真机验收（含剔除复查与静默安装） |
| 升级与恢复 | 备份／替换／恢复已实现 | 版本目录、当前／上一根指针、注册失败恢复已实现；b94 默认升级、既有自启动迁移与数据保留通过 | 完整故障恢复／卸载矩阵和旧版本自动清理未完成；不强杀宿主或安排重启替换 |
| 卸载与数据 | 默认保留数据 | 双架构撤销注册、删除程序、保留用户数据已编译 | 运行验收未完成；隔离夹具在预检被 Defender 阻止 |
| 检查更新 | 0.5.3 更新器隔离安装 0.5.4 通过 | Ed25519、GitHub 分页、通道／构建号、大小／SHA-256、取消／重试与安装交接已构包 | macOS 真实设置窗口与输入源交接、Windows 运行待验收 |
| 系统签名 | ad-hoc；无 Developer ID／公证 | 无 Authenticode | 更新签名独立于系统信任 |

## 当前证据

- [b110 发布记录](validation/release-b110.json)：`0.1.3 / build 110` stable 双端资产、公开清单签名和 host 豁免记录；发布侧已完成，真实宿主与客户端更新闭环未完成。
- [历史 b99 挂起 Shift 补发](validation/dev-b99-fix.json)：切框／密码／记事本无回归验证通过；VS Code／Electron 类宿主与 Windows Terminal 记为受限项（未通过）。完整验收未通过。
- [历史 b98 修复及限定回归](validation/dev-b98-fix.json)：13 轮矩阵通过（切框×2、首组×4、密码×3、记事本暖×2冷×2）；b96 密码 `ihc ` 与 b97 `hc你好` 失败证据及修复机制归档。
- [b94 扩大宿主验收失败](validation/dev-b94-acceptance.json)：Chrome 跨字段提交两次，首组输入间歇异常；后续矩阵暂停。记事本四次限定复测和 Chrome 合成密码字段通过。安装回滚／卸载夹具被安全软件阻止，未执行。
- [b110 自动化验证]：当前 fast／release 报告路径记录在[发布记录](validation/release-b110.json)；host 豁免已明确写入发布记录，不代表真实宿主通过。
- [构建 94 实装证据](validation/dev-b94.json)：Windows 在旧 DLL 加载时默认升级成功，71 个文件、双架构注册、既有自启动迁移与数据保留通过；双架构各两次冷启动、各一次暖启动及七页设置通过。冷启动激活 656–750ms，属于启动准备时间，不代表逐键性能达标；5 秒握手超时路径仍不能保证首键接管。
- [构建 93 历史证据](validation/dev-b93.json)：Mac PKG 实装与 14 项 AppKit 冒烟通过；Windows 当时独立目录安装、暖启动通过，冷启动失败且默认升级受阻。Mac b94 本轮只重建，未复用 b93 实装结果。
- [b95 ASan／UBSan quick](validation/verify/report-asan-ubsan-quick-dev-b95.json)：新缓存重跑 2,000 序列无错误；首次因旧目录 CMake 缓存配置失败已归档。报告整体 release gate 仍未通过，不代表十万序列或完整发布检查。
- [b99 ASan／UBSan quick](validation/verify/report-asan-ubsan-quick-dev-b99.json)：2,000 序列无错误；报告整体 release gate 仍未通过，不代表十万序列或完整发布检查。
- [历史 Windows 构包报告](validation/windows-setup-build.json)：b91 的 PE 架构、DLL 依赖闭包、payload 与安装件哈希、Inno 编译及包文件检查；b110 资产身份见[发布记录](validation/release-b110.json)。
- [构建 91 运行证据](validation/windows-desktop-b91.json)：七页设置、图标、记事本候选／“你好”提交、32／64 位合成 Edit 及兜底函数检查通过；代理完全退出后的第一组输入仍有失败，不能称为稳定版。安装前曾人工迁走占用文件，不是无干预升级验收。真实火山、在线更新、完整宿主、升级恢复／卸载及性能矩阵仍未验收。

## 横排候选窗（2026-11-13 起）

| 功能 | macOS | Windows | 说明 |
| --- | --- | --- | --- |
| 竖排／横排设置 | 普通输入页 | 普通输入页组合控件 | 共享 `candidateLayout`／`horizontalPageSize`／`verticalPageSize` |
| 分页核心 | `gc_normal_set_layout`＋附加导出 `gc_normal_set_vertical_page_size` | 代理 `applySettings` | 竖排 4–9（默认 9，2026-11-19 裁决）；横排 4–9 |
| 横排渲染 | 共享 `gc_panel_render`＋CGImage；AppKit 系统回退 | 同源 `GogakuPanelRender` x86／x64＋分层窗口；D2D 系统回退 | 宽 [320,860]；完整版高亮释义行；长文本省略但保留全页候选命中 |
| 渲染引擎设置 | 普通输入页「自绘／系统」 | 普通输入页「自绘／系统」 | 共享 `candidateRenderer`，默认自绘，失败自动系统回退 |
| 离屏回归 | 共享 C++ 向量＋`SharedPanelBitmapTests` | 同一 C++ 向量＋`appearance_test.cpp` 自检程序 | 运行与构建证据分列于[接入记录](validation/bitmap-rendering.md)，真实宿主仍待验 |

## 扩展词库

0.5.0 发布导入、挂载和官方渠道。0.5.2 增加四本入门推荐并调整列表留白，两端随包使用同一配置。四本公开资产已下载并经共享核心在临时目录安装，设置窗口的点击和外观仍待真机验收。见[词库合同](dictionaries.md)、[0.5.0 验收](validation/dictionaries-0.5.0.md)及[0.5.2 验收](validation/native-development.md)。

| 功能 | macOS 现状 | Windows 现状 | 合同／边界 |
| --- | --- | --- | --- |
| 引擎多词典挂载 | 已实现（dict_mount 向量＋EngineHub 重载链路） | 已编译，运行未验收 | 附加 C ABI（ABI 版本保持 4）；槽位从 2 起，权重 0 全参与；学习引擎单本 ≤8MiB／累计 ≤16MiB；组合结束后下一个事件前生效 |
| 导入转换（scel／Rime yaml／libime txt·dict／纯词表） | 已实现（设置应用后台线程＋取消＋重复导入拒绝） | 已编译，运行未验收 | 转换只在共享核心一份；丢弃按原因计数；同一源文件重复导入拒绝 |
| 设置页「扩展词库」 | 已实现（完整版 9 页、Lite 6 页，有页面集合测试） | 已构包（完整版 9 页、Lite 6 页），运行待验收 | 排在「自定义词语」后，内存估算超 200 MB 时提醒 |
| 输入行为（自动重载、组合中延迟、删词提示、调频保留） | 已实现（组合中延迟＋删词提示有向量） | 已编译（代理 reload-dictionaries＋500ms 目录轮询兜底），运行未验收 | 扩展词 Ctrl＋Backspace 不删词；删词库后已学词保留 |
| 官方精选词库渠道 | 客户端已实现，覆盖离线、404 与验签失败。四本入门推荐有配置解码测试 | 渠道客户端及推荐入口已构包，运行待验收 | `gomeen/gogaku-dicts` 公开 12 本词库。用户点击后拉取并验证 Ed25519 签名清单 |

## Gogaku Lite（实施中）

| 项 | 状态 |
| --- | --- |
| 构建 | `scripts/build.py --flavor lite`（`GOGAKU_LITE`、核心学习桩、独立 bundle ID） |
| 设置页 | macOS 侧栏五个功能页（含扩展词库）＋关于页，快捷键隐藏学习项；Windows 按 `PageNames`/build-identity 裁功能页 |
| 更新清单 | `update-manifest-lite.json`（`make-update-manifest.py --product lite`；发布可 `--lite-macos-pkg` 同 Draft） |
| Mac 打包 | 不随包 `GogakuTranslator`／`gloss.tsv`；`check-bundle.py --lite` |
| Win 打包 | `compile-win-native.py --flavor lite` → `build-win-app.py --flavor lite`：**已验证可交叉编译并暂存**（隔离 AppId／`GogakuLiteDev` 目录／`GogakuLite-` 前缀，出厂数据不含 gloss）；agent 无学习会话，设置裁到功能页 |
| 形态隔离 | Mac 按 flavor＋validation 分 scratch 目录；CMake 显式 `-DGOGAKU_LITE=ON/OFF`；Windows 编译收据写入并校验 `flavor`（跨形态打包被拒） |
| 清单隔离 | Mac 的 `bundle-manifest` 文件名带形态（`-lite`）：Lite 与完整版 dev 同为 dev 通道，共用文件名会互相覆盖、装第二个时清单校验必然失败（2026-11-16 修） |
| 本地命令 | Mac：`python3 scripts/build.py --flavor lite --prepare`。Win：`python3 scripts/compile-win-native.py --flavor lite` → `python3 scripts/build-win-app.py --flavor lite` |
| 数据目录 | 与完整版共用；并发写为已知受限项 |
| 完整版内 Lite 模式 | 完整版内 Lite 模式：Mac 已实现，Windows UI 待跟进（设置字段已经由共享契约规范化）：首次引导、侧栏开关、功能页过滤（关于页除外）、快捷键与学习门禁同一口径；真机外观未验收 |
| 真实宿主双产品验收 | 欠账与完整版同门槛，未豁免 |

尚未达到双端功能完全一致。多候选预译、共享学习协调、WebP 随包解码、旧文本设置迁移、历史片段管理与跨通道调频仍是实现缺口；Windows 完整故障恢复／卸载和旧版本清理仍待补齐，不因成功生成 EXE 改写为已完成。
