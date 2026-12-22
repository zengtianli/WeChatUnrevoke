# Chapter 源码与测试交接（2026-10-08）

## 2026-12-22：测试与功能验收转绿的根因

- 12-15 的 4 红和验收 480 秒超时同一个来源：队列工人由 launchd 以 `ProcessType=Background` 起，整组只用能效核、磁盘限速。同一段 CPU 循环终端 1.1 秒、launchd Background 22.9 秒（约 20 倍）、其中加 `taskpolicy -a` 0.4 秒；队列工人若由命令行带起则是普通优先级，所以时快时慢。`taskpolicy -b` 起的进程 `-a` 拉不回来，复现要用 launchd 任务。
- 启动两条（`tests/test_startup.py`）是 `swiftc` 编译超过 180 秒，不是产品问题；日志里的 `Precondition failed: App.init…` 是旧版 v1.0.11 对照组预期的失败。
- 改法：`tests/run.sh` 和 `scripts/accept/functionality.py` 用 `taskpolicy -a nice -n 10` 跑；启动夹具改整模块编译（编译 10 秒→5 秒）；`test_functionality_runner.py` 两条改按事件先后判定，不再把解释器启动算进 0.6／0.7 秒。时限都没加长。
- **功能验收以前每跑一次都会清掉真微信的录屏、麦克风、摄像头授权**：副本与真微信同包名，引擎换签名身份后会 `tccutil reset`。现在传 `WECHATTWEAK_KEEP_PRIVACY_GRANTS=1`，验收程序没有它就拒绝写。手工对副本跑引擎也必须带它（12-22 17:02 手工计时漏带过一次）。

## 2026-12-04 配置导入与本机收尾

- 开工只见上轮点名的三个文件，无其他暂存。沿 Chapter 原 claims 核对后，站点与导览定向测试 23 项通过，八种材料夹具均可生成，当前源码三个中文状态可以离屏渲染。三文件已按路径本地提交 `ae49bda`。
- 旧装机 1.0.18（176）的隔离复现中，JSON 导入返回成功，新进程回读“保留提示”，实际一次性偏好文件为空字典。产品端改动集中于 `ProductLifecycle.swift` 的备份识别、CLI 路由与成组写入，`ProductBasics.swift` 的原导入按钮、拖入、预览和取消，及同包 CLI 的调用和帮助。CLI 编译用共享 BuildSlot，GUI 构建仍由 sim_lane.build 管理槽。共享原版和微信引擎保持原来源。
- 验收按被测包分别记录。导入运行 `python3 tests/import_forms.py --app /Applications/WeChatUnrevoke.app`，拖入与确认回读走 product_basics 的离屏设置窗。新版须以 `chapter sop verify-build-receipt --app unrevoke-mac --artifact /Applications/WeChatUnrevoke.app --json` 核实来源。
- 本轮结果（写入权中途收回，派单 PID 已退出）：配置多形态识别（文件夹、ZIP／RAR／7z、原始偏好、设置窗拖放与确认、偏好成组写入）已提交 `046c43f`；中英文各 30 项界面检查通过、各 6 张截图；导览重录 504 帧全部解码并与三个状态逐帧核对，已提交 `3a04e3e`（`docs/demo/current-guide.mp4`）。下面 12-02 节说的三个遗留文件和“导入全失败”已由 `ae49bda`、`046c43f` 处理，那段只作历史。
- 全量测试：首轮 138 项 Python 测试全过；Swift 组第二轮通过，但启动回归夹具（`tests/test_startup.py`）编译超过 180 秒，Chapter 12-04 18:38 的离线 run 记当前代码测试失败（`build/accept/dec04-full-retry.json`，日志 `~/Library/Logs/app-sop/unrevoke-mac-test-20261204-183124.log`），还没有一次完整通过。
- 待办（按顺序）：① 新版八种导入形态逐项读回与拖放确认：`python3 tests/import_forms.py --app "$PWD/build/candidate/WeChatUnrevoke.app"`，`chapter sop accept --app unrevoke-mac --check product_basics --check localization --json`；② 修启动测试夹具编译超时，跑通 `chapter sop run --app unrevoke-mac --test-only --now --offline --json`；③ 装新版：`scripts/install-local.py`（用 Dev 的 venv Python 跑），再 `chapter sop verify-build-receipt --app unrevoke-mac --artifact /Applications/WeChatUnrevoke.app --json`、`python3 tests/import_forms.py`、`chapter sop accept --app unrevoke-mac --check installed_icon --json`；④ 性能样本：app-lightweight 技能的 `batch_measure.py unrevoke-mac`（或 `chapter sop run --app unrevoke-mac --stage perf --offline --json`）。12-09 回读本机已装仍是 1.0.18 (176)，`perf/build-receipt.json` 仍是 11-27 那份。（会话落地核对）

## 2026-12-02 本机验收与装机

- 功能实测复用 Chapter 在 10:05 写入的通过回执，原件为 `perf/acceptance/run-2gzcig_k/functionality.json`。装机前回读为 1.0.18 (176)，当时构建输入校验失败，候选为 (182)。
- 隐私固定脚本从 Chapter 指定的原仓读取本机边界策略、发布物与 Git 引用，运行时检查仍使用隔离副本。热更新固定脚本使用隔离的当前与旧版 CLI 检查目录更新和回退。
- 完成条件是装机回执核到实际 App、各项固定验收读回、当前输入的测试和性能样本。执行入口为本仓的 `scripts/install-local.py`、Chapter 的 `l10n shots`、`sop accept` 和 `sop run`。共享编译槽与性能安静门由原调度管理。
- 热更新三项通过（`perf/acceptance/run-c2mi5_yt/hot_update.json`），隐私六项运行时与九项公开边界扫描通过（`perf/acceptance/run-e_jpo75c/privacy.json`）。采样门记录负载 32.5、12 核且有构建，退出 75。待原队列续测。
- 配置导入形态用 `python3 tests/import_forms.py` 核验，原件在 `build/import-forms/report.json`。共享配置导入和窗口拖放能力仍待补齐。两种语言用 `chapter l10n shots --app unrevoke-mac` 生成截图后运行 `chapter sop accept --app unrevoke-mac --check localization --json`。实装后核 `chapter sop verify-build-receipt --app unrevoke-mac --artifact /Applications/WeChatUnrevoke.app --json` 和 installed_icon。
- 这一轮在写入权到期时中断（本节是那时写的，之后才入库）。没提交的还有 `scripts/build-site.py`、`scripts/render-current-guide.py`（导览按本地化源码重绑）和新文件 `tests/import_forms.py`；已提交的是 `a9531e0`（干净环境验收读 `SOP_INSTALLED_APP`）、`b57e67b`（隐私扫描用源码检出）。最后核到的装机与回执都是 1.0.18 (176)，新版装机、installed_icon、双语截图、导览逐帧复核、全量测试（`chapter sop run --app unrevoke-mac --test-only --now --offline --json`）和性能样本都没做完。配置导入实测：候选包接受 JSON 但隔离读回是默认值，文件夹和五种压缩包导入全失败，设置窗也没有拖放和识别预览（`build/import-forms/report.json`）；MacKit、Podium、Tempo 是在各自 App 里实现的多形态导入，可参照。Chapter 重新派活后先 `git status --short`、`git diff --check` 核这三个文件再按路径提交。（会话落地时发现；12-04 已提交并修导入，见上节）

## 2026-12-02：干净环境验收的被测 App

- `tests/clean_env.py` 读取 `SOP_INSTALLED_APP`，缺省使用 `/Applications/WeChatUnrevoke.app`。共享运行器从所选包的隔离副本解析 CLI 和主程序。单独复验 11 月 18 日的发行同款构建时，构建后运行 `python3 tests/clean_env.py --app "$PWD/build/clean-env/WeChatUnrevoke.app"`。
- 用共享配置加载器分别读入候选和缺省路径，核对各包的主程序并执行包内 CLI 的 `version --json`。候选回报 1.0.18 (182)，已装回报 1.0.18 (176)，均与各自 Info.plist 一致。本轮验证包选择，未执行微信副本补丁流程。
- `chapter contract --app unrevoke-mac --json` 在修改前报 1 处，修改后扫描 58 个文件，退出 0、零发现。另按派单执行的 `chapter sop accept --app unrevoke-mac --check contract --json` 返回 `unknown_check`。SOP 离线只读审计里已无 contract 失败项，其他阶段仍有待办。

## 2026-11-18：在“别人的 Mac”上从装到用走一遍（干净环境）

- 新增 `tests/clean_env.py`（共享 `clean_env.py` 原生模式的配置）。跑法：先 `INSTALL_APP=0 CONFIG=Release UNREVOKE_OUTPUT_APP="$PWD/build/clean-env/WeChatUnrevoke.app" bash build.sh`（发行同款：本仓与引擎仓当前源码现编），再 `python3 tests/clean_env.py`；记录 `build/clean-env/report.json`。不用 `build/candidate`：候选包沿用本机已装引擎（sudo 免密规则按摘要钉着它），别人拿到的包里的引擎是按源码现编的。
- 走的内容：第一次打开的默认值（keeptip、自动重打开、目标 /Applications/WeChat.app、随包补丁库、没有写入记录、没有第二个微信）；补丁库联网更新与断网（断网几秒内给“联网失败”原因、缓存不动）；检查更新读 GitHub Releases 与断网；只读体检真实微信；在临时目录的微信副本（APFS 克隆，隐藏目录）上还原 → 默认 keeptip 开启 → 重复开启是空操作 → 还原 → 设置里改 silent → 计划与开启用上存下的方式 → 还原，每步独立 doctor 复核，最后副本签名 `codesign --verify --deep --strict` 通过。真实 `/Applications/WeChat.app` 与已装 App 用共享的 `protect` 挡写，另核真实微信关键文件前后摘要一致。2026-11-18 44 项全过，约 2.5 分钟。
- 走查发现引擎两处问题，已在引擎仓本地提交 `0ff9649`（未推送）：读微信 build 号走 AppleScript `do shell script "defaults read …"`，没有图形登录会话（SSH、launchd、沙箱）时报 -600、连 doctor 都跑不了，改为直接读 Info.plist；非 root 时签名身份放在密码库给的家目录而不是 Foundation 的家目录，改为 `NSHomeDirectory`；读不出的签名钥匙串原来会被删掉重建，改为挪到旁边（`signing.keychain-db.unreadable-<时间>`）。这些要等下次发版（发布器按源码编引擎）才到用户手里；本机已装的引擎没换，sudo 免密摘要不受影响。
- 偏好只写一次：挡了 cfprefsd 后 CF 直写只能新建偏好文件、改不了已有的（共享原版文件头有实测），所以走查里设置只改一次。开机自动运行、管理员授权框、通知授权和窗口本身要真人与系统，不在这里（窗口另有 Chapter native_ui 离屏验收）。

## 2026-11-09：候选副本构建与两项验收

- 本轮仅修 `build.sh`、`scripts/accept/product_basics.py`、三项对应回归测试和本交接；目标是 privacy、product_basics 取得当前源码的真实结论。沿 Chapter 原声明核对写入，不修改共享引擎、不推送、不发版、不升版本、不安装。
- 原候选包在 APFS 副本内沿用已装引擎，却从副本旁不存在的 vendor 目录读配置，报“引擎仓缺 config.json”。构建支持 `SOP_SOURCE_REPO`；现行候选入口未传该环境时，预构建引擎可读取同包配置，显式配置路径缺失仍失败。核对过本机引擎仓与已装包配置逐字节一致。
- SDK 编译无 Git 元数据的副本时只投影完整 Xcode 输入，避免将副本的登记文件当成已登记组件；仍调用 `sim_lane.build`，使用其共享 BuildSlot，Chapter 继续核候选输入与产物回执。候选代码来自副本，未改成构建原工作区。
- 构建通过后实际暴露验收脚本的副本路径错误：证据目录和相对引用应写原仓库，候选生产源码校验应使用副本根目录。已分别修正，保留真实来源、产物、签名和四项行为断言。
- 定向测试均用 `pytest -n auto`：构建两文件 11 passed、7 subtests passed；基础验收绑定 10 passed。
- 最终 `chapter sop accept --app unrevoke-mac --check privacy --check product_basics --json` 退出 0，两项 passed、input_stable=true。privacy：6 项运行时检查、9 项公开边界扫描，证据 `perf/acceptance/run-bylz7mlk/privacy.json`。product_basics：APFS 候选副本的设置、快捷键、iCloud、更新四项真实隔离行为全部通过，证据 `perf/acceptance/run-zkac_2qw/product_basics.json`。
- 验收对象均为候选，未改变已装版本；无 Git 的 APFS 候选沿原规则使用构建号 1，原仓库候选为 1.0.15 (153)，两者各自有 Chapter 构建回执，不能当成已安装或已发布版本。没有剩余受阻项。

## 2026-10-18：delivery-localization 编译超时定向修复

- 本轮范围仅 `scripts/accept/native_ui.py` 与本交接，预算 20 分钟；复用 Chapter `--pid 52908 --session chapter-task:526d30de49a74875822d14d5c3099bbf` claims，写前核对，不另开或释放声明；开工工作区干净，不推送、发版、装机、部署或改授权。
- 原失败回执的内部退出码为 75，构建被安静窗口保护延期；本轮获准进入 BuildSlot 后，复现全部生产 Swift 文件逐文件优化编译超过默认 180 秒，真实 traceback 由共享截图入口写入 command.log。未将该超时解释为翻译缺失或通过。
- 隔离验收构建改为整模块优化，并给编译显式 420 秒上限（仍在共享截图命令默认 600 秒预算内）；BuildSlot、源码集合、资源编译、45 秒运行上限、双语断言和 OCR 均保留，未修改生产代码。
- 改后共享 `l10n_tool.py shots --app unrevoke-mac` 退出 0，两种语言各 12 项真实视图断言通过、各生成 5 张离屏截图；英文 OCR 无中文残留，10 张截图已目视复核。机器生成证据位于 `perf/acceptance/l10n/{en,zh-Hans}/{receipt,result}.json`，不手写通过、不入库。
- 同入口 `check --app unrevoke-mac` 退出 0、passed=true，英文覆盖 125/125、current_binding=true、issues=[]；`git diff --check` 通过。
- 截图使用真实 ContentView/AppModel 与隔离 doctor 夹具，不代表装机或真实微信写入复验；固定 delivery-localization 由原 jobs 队列在本地提交后自动复验。共享 Chapter 对 75 的外层语义问题沿前节记录，本轮没有修改其源码。

## 2026-10-18：delivery-localization 固定检查续轮（待队列复验）

- 本轮仅处理 `run-eb18jide/localization.log` 的截图绑定失效，预算 15 分钟；沿 Chapter 原 claims 身份核对截图、临时构建和本交接路径，没有另开或释放声明。工作区开工时干净，本轮不改产品逻辑，不推送、发版、装机、部署或变更授权。
- 原固定脚本 detail 显示英文资源覆盖 125/125、资源问题为空，但双语截图 `current_binding=false`；这只证明旧截图绑定不被接受，不能据此认定翻译缺失或源码存在缺陷。
- 实际执行共享 `l10n_tool.py shots --app unrevoke-mac`，它调用已有 `native_ui.py --localization`。产品脚本被共享 BuildSlot 的安静测量保护挡住，退出 75，日志为“开机/测量在等安静窗口”；没有开始 Swift 编译或生成新截图，不绕保护、不忙轮询，待原 jobs 队列有界接续。
- 同时发现 Chapter `engine/l10n_tool.py:shots` 将子进程 75 写成两种语言 `ok=false` 的回执，外层退出 1；此处应由 Chapter 保留环境延期语义，超出本轮可写范围。证据为 `perf/acceptance/l10n/command.log`、`perf/acceptance/l10n/en/receipt.json` 和 `perf/acceptance/l10n/zh-Hans/receipt.json`；这些文件均由共享脚本产生，没有手写通过。
- 接续入口：`/Users/tianli/Dev/.venv/bin/python /Users/tianli/Apps/chapter/engine/l10n_tool.py shots --app unrevoke-mac`，成功后执行同入口 `check --app unrevoke-mac`，再由原队列运行固定 localization 检查。本轮只提交交接记录，不把环境延期或旧轮通过算作当前通过。

## 2026-10-18：delivery-localization 定向修复

本轮只修本地化失败；未推送、发版、装机、部署或变更授权。沿派出任务原 claims 身份核对写入范围，不另开或释放声明。

- 将已有 125 条中英文案迁入根目录 `Localizable.xcstrings`；生产界面使用 `String(localized:)`，保留插值和原恢复提示。下载版 Info 声明 en/zh-Hans，Xcode 资源阶段纳入目录；商店版的项目生成源也消费同一份目录并声明两种语言。
- 复用 `scripts/accept/native_ui.py --localization`，共享 BuildSlot 只包编译，槽忙退出 75；共用 Chapter 的目录编译、截图 OCR 和输入绑定实现，不另造本地化验收器。编译/运行失败打印真实子进程输出。
- 本机登记接入 `sop.localization.shots.command`，并将目录加入源码、界面及性能输入；公开登记示例见 `scripts/accept/README.md`。登记与生成回执按既有约定不入库。
- 发布包精确白名单同步加入 en/zh-Hans 两份字符串资源和目录，保持额外文件、缺文件和重复条目拒绝；两种语言各缺一份资源均有回归覆盖。本轮没有运行发行脚本。
- `PYTHON=… bash tests/run.sh` 通过：76 项 Python、18 项写入恢复检查、83 项登录夹具断言、6 项写入历史检查；后续白名单变更单独重跑其 pytest 通过。Info 与 Xcode 工程 `plutil -lint`、`git diff --check` 通过。
- `chapter l10n shots --app unrevoke-mac` 通过：两种语言各 12 项真实视图断言、5 张离屏截图；英文 OCR 无中文残留，标题与整数/字符串插值均核对，10 张截图已目视检查。`chapter l10n check --app unrevoke-mac` 为 passed，当前源码绑定有效、英文覆盖 125/125、issues 为空。
- 机器生成证据在 `perf/acceptance/l10n/{en,zh-Hans}/receipt.json` 与各语言 `result.json`；截图为真实 ContentView 加受控 doctor 夹具，不代表已装版本已更新或真实微信写入复验。本轮结案后固定脚本结果由原 jobs 队列自动复验。

## 2026-10-10 续轮：补资产独立 build 与隔离构建缺包恢复

接续 `2275e3f` 的两处实物缺口，固定预算 10 分钟，仅修改 `scripts/build-site.py`、`tests/test_site_release_assets.py` 和本交接；2026-10-10 00:32（上海）源码、重建与必要回归通过。此前九包 GitHub 摘要证据直接沿用，没有重做 Release 核验；没有发版、装机、push 或部署。原 `2275e3f/201b4d3` 保留，Lintel 任务二与 root 统一冻结后发布。

- 每个资产都在核 SHA256/bytes 后读取自身 ZIP 的 `Info.plist`，校验 `CFBundleShortVersionString`，取真实 `CFBundleVersion`，并读取自身主程序 SHA256 与包内展开文件字节数。当前 build 还必须匹配当前发行登记；最终 manifest 前再核对每个资产的 version/build/包内数据与实际 ZIP，拒绝把当前 build 继承给历史包。
- 历史资产显式写 `source_commit: null`，`source` 指向自己的正式 Release；`version/build/executable_sha256/installed_file_bytes/download/sha256/download_bytes` 均为自身值，因此 Lintel 以顶层与 asset 合并时不会继承当前发行的这些字段。当前资产保留当前真实 source_commit。
- 白名单包本地缺失时，沿原 `gh release download v<该版本> --repo zengtianli/WeChatUnrevoke --pattern WeChatUnrevoke-<该版本>.zip --dir <本次ROOT>/dist` 恢复，然后核固定 SHA256/bytes 和 ZIP 内 version/build；不 dist 通配、不复制其他工作区、不自动覆盖损坏的已有文件。隔离 ROOT 没有 dist 时先创建本次目录，当前缺包入口也补齐父目录创建。
- 专项测试扩展为 **16 项**：用九个假 ZIP 的独立 plist 逐资产核 version/build，覆盖历史不得继承当前 commit/包内数据、空 ROOT 无 dist 时录制九条精确 Release 下载命令并恢复、已存在包不重复下载、下载长度损坏/等长摘要损坏拒绝、即使摘要正确仍拒绝 ZIP 内版本或当前 build 失配。没有真实下载历史包，没有新增未公开字节。
- Mac mini 按文件并行执行全部 6 个 Python 测试文件：18 + 2 + 4 + 2 + 1 + 16，**共 43 项全部通过**（保留原 37 项回归，新增 6 项）；`git diff --check` 通过。`python3 scripts/build-site.py` 退出 0，实物逐包读取 plist 对照清单通过，当前仍唯一为 **1.0.11 (54)**。
- 实物 build 对照：**1.0.3→12、1.0.4→13、1.0.5→19、1.0.6→21、1.0.7→22、1.0.8→23、1.0.9→26、1.0.10→34、1.0.11→54**。历史 commit 均为 null；当前 commit 为 `8b4ece941b37c119f4e002b7b4b45e340c283aac`。九包 ZIP 字节未变化，完整 SHA 证据仍见下节原表。
- 更新候选位于 `/Users/tianli/Apps/unrevoke/dist/site`；`release.json` SHA256 **`d15f514dde0a1b7df3a87cdfc5446813e0a8ca04651dec615c3f7469f3266076`**，`site-manifest.json` SHA256 **`655c90eb3d9c170ba832453421cac16d4f934b64f117a14db89ddb6542c2d948`**，取代下节旧候选摘要。本轮未重跑视觉/播放验收或统一发布，静态与隔离构建的最终合并验证由 Lintel 原任务接续，不沿用旧清单的 ready 作为新候选通过记录。
- 本轮写前复用 Chapter `--pid 48511 --session chapter-task:b6dee4aaffdb493f80912f694121ef49` 精确身份核 claims，通过；不另开、不释放。仅提交上述三个文件；提交保留凭证与消息检查，单次省掉自动向另一台 Mac 推送的 post-commit 钩子，不改全局配置。

## 2026-10-10：v35 前置收尾，登记八个历史包并保留当前发行

本轮接续 `201b4d3`，固定预算 20 分钟，仅完成站点构建、发行清单、适用测试与本交接；2026-10-10 00:13（上海）校验完成。原提交保留，下面 2026-10-09 的“只带当前版本”处理已由本节修正。没有部署、push、重跑发版、变更 GitHub Release/Homebrew，也没有新公开安装包或源码；后续由 **Lintel 原 task2** 接续合并与统一发布。本轮构建/发行清单源码已完成并冻结，发布阶段使用完成后的候选，不边发布边改源码。

- `scripts/build-site.py` 的显式历史白名单只含已公开的 **1.0.3–1.0.10**，SHA256/字节数以对应 GitHub Release 资产核验结果固定；当前发行仍从最新稳定 Release 校验，唯一当前版本为 **1.0.11 (54)**。保留每次清空 `dist/site` 的干净构建，只复制这 8 个历史 ZIP 与当前 ZIP；不 glob 纳入 `dist/` 残留，不依赖旧站点目录。
- `dist/site/release.json assets` 登记 9 包各自的版本、文件名、下载路径、真实 SHA256/字节数、Release 来源与 `current`；仅 1.0.11 标记当前。顶层 `version/build/download/sha256` 仍只描述当前发行。`downloads/SHA256SUMS.txt` 同步列全 9 包；生成 `site-manifest.json` 前校验 ZIP 集合和登记恰好一致，历史摘要/大小必须匹配固定白名单，拒绝漏登记、重复、额外包、缺包及篡改（即使文件与资产清单摘要同时被改也会拒绝）。
- `tests/test_build_contract.py` 修复共享渲染器新增“安装后占用 未测”的三项失配：当前区有 installed/memory/cpu/speed 四个未测项，当前展开字节数与旧版安装实测数字继续分开；Chapter 分区读到当前未测与历史实测，全页 `numbers_on_page` 仍无混写问题。
- 新增 `tests/test_site_release_assets.py`：10 项临时 ZIP 回归，无联网、大包下载或真实微信操作，覆盖正常清单/manifest SHA+bytes、未登记 ZIP、漏登记历史、历史/当前文件篡改、文件与历史清单同步伪造、缺历史 ZIP、重复登记、当前资产与顶层失配、历史误标当前。
- 在 **Mac mini** 按文件并行执行全部 6 个 Python 测试文件：`test_build_contract.py` 18、`test_functionality_runner.py` 2、`test_publish_engine.py` 4、`test_publish_preflight.py` 2、`test_release_manifest.py` 1、`test_site_release_assets.py` 10，**共 37 项全部通过**。本轮没有 App/Swift 源码改动，未重编或重跑真实微信写入验收；`git diff --check` 通过。
- `python3 scripts/build-site.py` 退出 0。向旧输出注入 `partial.contract-test` 与未登记 ZIP 后再走同一入口，两项残留均被清除；最终目录只有批准的 9 个 ZIP。全部 **29 个公开文件 + site-manifest.json** 实际回读，29 个文件 SHA256/bytes 与 manifest 一致，9 包同时匹配 `release.json assets` 和 `SHA256SUMS.txt`。
- 最终 `lintel site check --site unrevoke --out /Users/tianli/Apps/unrevoke/dist/site --json`：退出 0，`ok=true/ready=true`，`issues=[]/warnings=[]`。这次仅静态检查，`visual_verified=false/playback_verified=false`，视觉/播放与统一发布仍交原 task2；没有运行 `lintel site ship` 或 `deploy-site.sh`。
- 交付目录：`/Users/tianli/Apps/unrevoke/dist/site`（生成物不入 Git）。最终 `release.json` SHA256：`bbd399242bf2f9207e9392a954ad18a3b9d3faedf93fc60eedaca2165fecbd17`；`site-manifest.json` SHA256：`783319d2146cf3ecfd8f1d8bbc35bbd5ccf7a29bcaa6510cb4d969e21dc416c7`。
- 写前逐路径使用 Chapter 原 `--pid 19232 --session chapter-task:e49443ddfc434986b708d77c60a66630` claims check，通过；子 agent 复用同一身份，没有新增或释放声明。限定提交 `scripts/build-site.py`、`tests/test_build_contract.py`、`tests/test_site_release_assets.py`、`handoffs/current.md`，其余路径不纳入提交。

### 九包 SHA256 证据

2026-10-10 00:10:19（上海）以官方 `gh api repos/zengtianli/WeChatUnrevoke/releases/tags/v<版本>` 现场核验：下列本地 `dist/WeChatUnrevoke-<版本>.zip` 的 SHA256、bytes 均与同名 GitHub 资产的 `digest/size` 一致；9 个 Release 均 `draft=false/prerelease=false`，仓库 public。本轮未重新下载远端 ZIP；证据范围是官方资产摘要/大小与本地文件一致，随后又校验站点复制文件。资产下载地址统一为 `https://github.com/zengtianli/WeChatUnrevoke/releases/download/v<版本>/WeChatUnrevoke-<版本>.zip`。

| Release | bytes | SHA256 | GitHub asset ID |
| --- | ---: | --- | ---: |
| [1.0.3](https://github.com/zengtianli/WeChatUnrevoke/releases/tag/v1.0.3) | 2759288 | `ffa9a0aba790fc9f13eee5f6d899225b1353e9484dd9246b0dacfa9d6a5bfac6` | 554436968 |
| [1.0.4](https://github.com/zengtianli/WeChatUnrevoke/releases/tag/v1.0.4) | 2760244 | `ca508683522418171f718ff6d9e8a3b6c454ab4821a0a4e77570e2097b7c5f8f` | 554537155 |
| [1.0.5](https://github.com/zengtianli/WeChatUnrevoke/releases/tag/v1.0.5) | 2798239 | `fd3c4ae4da5c022e234a5e9b34fa7a1183bc4e4453db187e2d4165e183df2921` | 570567742 |
| [1.0.6](https://github.com/zengtianli/WeChatUnrevoke/releases/tag/v1.0.6) | 2806701 | `05b66067822cc7f3631eb32ddb6a3bbeacab76468f65f9ced24144190749a1ee` | 585402999 |
| [1.0.7](https://github.com/zengtianli/WeChatUnrevoke/releases/tag/v1.0.7) | 2816468 | `531af8e88f8e5afcf2b145e08888ec986b8a4b057f9ff8c8d2d807d533473e53` | 585453386 |
| [1.0.8](https://github.com/zengtianli/WeChatUnrevoke/releases/tag/v1.0.8) | 2817589 | `d8308bbce97a7c52893d6518ddb3ded6b51c8434dd0a063a337fe10ff5bfb1c8` | 586517567 |
| [1.0.9](https://github.com/zengtianli/WeChatUnrevoke/releases/tag/v1.0.9) | 2392417 | `6a1774c06efa832c70bb8e7feb8ef4c7a752096170829b1ebdeb3a3d77ed1f47` | 589701260 |
| [1.0.10](https://github.com/zengtianli/WeChatUnrevoke/releases/tag/v1.0.10) | 2449790 | `25d1a22fe526dda96635d15707fbc1eeec41ed3d76c89dc94503e4bbed1e8b56` | 594603693 |
| [1.0.11 当前](https://github.com/zengtianli/WeChatUnrevoke/releases/tag/v1.0.11) | 2670275 | `f3d0a9a2de3a2f91cc40edeaff59a4815cd871a920aaa3b425a27b710e7a20db` | 608339924 |

## 2026-10-09：发布入口改经 Lintel 上线，站点只带当前版本

本轮只改源码、说明和测试，本机提交；没有发版、推送或部署。

- `scripts/publish.py` 最后一步不再直接跑 `scripts/deploy-site.sh`（它的闸会拒绝未经 Lintel 验收的目录），改为调用 `lintel site ship --site unrevoke --work ~/Library/Caches/unrevoke-site-ship --json` 并读 `shipped`。主页未上线时打印停在哪一步、原因和续接命令，以退出码 3 结束，不抛异常；GitHub Release 与 Homebrew 已公开的部分不动，不要重跑发布入口。工作目录可用 `UNREVOKE_SITE_WORK` 改。
- `scripts/build-site.py` 每次从空目录生成 `dist/site`，站点只带当前版本安装包。原先目录里的 1.0.3–1.0.10 旧包和 `partial.*` 是历次构建的残留：页面与 Homebrew 都不引用，构建也只核对当前版本的摘要。旧包与 GitHub Releases 上的摘要逐个一致，仍可从那里下载；下次部署后站内旧包地址不再可用。
- 自查：`lintel site check --site unrevoke --out dist/site` 为 ready，0 项问题；站点目录 21 个公开文件加清单。
- 未解决（本轮之前就有，非本轮引入）：`tests/test_build_contract.py` 有 3 项失败，都在“新版本已发、资源实测仍是旧版本”的历史实测分支，起因是共享渲染器现在会多输出一张“安装后占用 未测”卡片。当前版本与实测同为 1.0.11，不走这条分支；但发布入口先跑 `tests/run.sh`，这 3 项不修，下次发版会在任何对外动作之前停住。

## 2026-10-08：当前构建装机

本人授权安装一次后，已装 **1.0.11 (74)**，包内主程序与构建来源回执的 SHA256 一致；bundle ID、原引擎摘要、偏好和既有常驻配置保留，没有操作真实微信写入或退出。

固定验收由 app_sop 执行并写证据：installed_icon、cli_entry、agent_cli、native_ui 全部 passed；命令对照 26 项中命令 21 项、真人/窗口 5 项、暂缺 0 项，原生自检 9 项 / 5 张离屏截图。八项登记已据已装入口改为 command，没有手写通过记录。

本轮只完成本机安装，没有发布、推送或推广页动作；配置和回执沿原入口保留，后续阶段由 Chapter 重检。

## 2026-10-08：命令模式与诊断记录源码

本轮仅修改源码和测试，本地提交；没有装机、发版、推送或部署，未修改签名身份、bundle ID 和公开范围。

- 共享生命周期命令层通过总部 vendor 脚本取得逐字节副本；`ProductLifecycle` 统一界面与命令使用的配置白名单（仅 variant / autoRepatch）和更新渠道。
- 包内主程序新增 `--login status|on|off` 命令模式，界面启动前分派；写入需要显式确认，支持 JSON 和 dry-run，系统需要批准时只报告状态，不打开窗口或设置。
- 界面写入完成并刷新后，保存原始引擎日志与写入错误；本机记录采用 0700 目录 / 0600 原子文件，不参与配置导出或同步，读取和保存错误不替代真实写入结果。
- Xcode 工程及独立编译入口已接入新源文件；现有写后无条件体检及引擎单一判决规则保留。

Mini 在独立快照中执行本仓测试：23 项 Python、15 项 Swift 运行检查、83 项登录断言、6 组日志检查全部通过；Xcode Debug 工程未签名编译通过。没有使用真实登录项登记、剪贴板、微信写入或退出动作。

收尾续轮再次核对当前代码与测试快照一致，并重跑 `tests/run.sh`，退出 0；只提交本轮上述源码、测试、编译接线和交接。原 Chapter 写入声明继续由 Chapter 持有，没有自行释放。

安装版尚未包含本轮入口，登记继续保持 missing，原因已更新为源码就绪但未装机；这轮不把源码测试扩写为装机验收。复验入口仍为 `bash tests/run.sh`，后续装机必须沿现有授权和回执入口。

本轮复用 Chapter 原 pid/session claims 身份，不自行释放其声明；保留开工前已有改动。

## 2026-10-01 无人值守资源实测登记

- 起因：版本一变，Chapter 的自动测量就报「启动测量缺少 App 路径」（`sop.measure` 只有 `inputs`）。现在本机 `project.yaml` 登记了 `archive: release`、`start_args: ['-autoRepatch', 'NO', '-everProtected', 'NO']`、`in_use: true`，公开示例见 `scripts/accept/README.md`。
- 共享改动：Apps 仓 `8073ace`（共享测量脚本把 `start_args` 带到每次冷启动并在方法里写明；参数格式不对就在解包、启动之前失败；解出的发行副本测完从 LaunchServices 注销并删除；副本也记 `measured_artifact`）；Chapter `ec9e41b`（发布记录写了本地 `download` 时就测这一个文件，且须与记录的 sha256 一致）。
- 隐藏启动实测（`in_use` 的依据）：一次单独试启动，加上正式测量全程的被动观察（只读窗口列表和前台 App，不碰输入）。副本的主窗口创建了，但从未上屏、从未成为前台 App；子进程只有 `wechattweak doctor`（正式测量 5 次启动各 1 次），没有 sudo/osascript；微信包 5 个路径的指纹、本 App 偏好前后不变；测完无残留进程，副本已删除。
- 正式测量走 Chapter 自己的测量动作（`app_sop.measure`，持全局锁，过采样门），提交 `acd7cb4` 并推送：1.0.10 (34)，空闲 33.0 MiB（页面 34.6 MB）、CPU 0.0%，冷启动到窗口出现中位 289 ms（5 次），安装包 2,449,790 字节。标签从 `1.0.10` 变成 `1.0.10 (34)`，按共享规则旧的状态检查计时、30 分钟检查折算 CPU、后台任务记录移入 `history`；之后每次换版本都会这样。
- 产品页生成器原先写死了人工测量才有的字段（`cold_start_to_status`、`background.status_check`、`cpu_pct_with_checks`），也按字符串比较 `1.0.10 (34)` 和 `1.0.10`，自动实测后建站失败。现在所有数字都取自共享渲染器的摘要，版本按发行号比较；新增回归测试用自动实测的证据格式建页。README 正文里写死版本和日期的那句改成不带版本，版本和日期只留在生成块里（测试同步改）。`perf/lightweight.json` 的 `data`/`data_en` 改成不带版本号的测量说明。
- `chapter sop run --app unrevoke-mac --stage perf --now --json`：perf、size、budget、speed、test 都是 ok，没有 input-binding 失效项。

## 2026-10-01 免密复核

- 管理员已于 2026-09-30 刷新 `/etc/sudoers.d/claude-nopasswd`（文件时间 09-30 10:53）；`perf/lightweight.json` 的 `availability.local_unattended_engine` 当日已记为 `verified`（以 root 对微信副本真实 patch 并核验）。
- 本轮复核：`sudo -k` 后 `sudo -n <已装引擎> patch --help` 不要密码、退出码 0；已装引擎 SHA256 仍为 `738c112e…`。现有证据比这次只读复核更强，未改实测文件、README 和页面，因此没有新的部署。下文「管理员免密引擎摘要」一节的步骤已执行完毕，仅作记录。

## 2026-10-01 功能验收超时的根因与修复

- 现象：Chapter `functionality` 在 2026-10-01 00:16 记为失败，公开仓部分「超过 480 秒」。本轮单独复跑同样超时（共 581 秒）；同一时段整机 1 分钟负载约 400–620（10 核），三次写入各要对 1.3 GB 的微信副本完整重签，整条进程链只拿到约 41 秒 CPU。根因是整机过载，不是 AppModel 或引擎逻辑出错。负载降到约 120 时，单独计时引擎还原 83 秒、补丁 84 秒。
- 验收脚本自身的缺陷：`subprocess.run(timeout=)` 只杀测试进程，引擎和 codesign 子进程会继续重签副本，同时 `finally` 在删临时目录，结果残留了 `build/accept/functionality-*`。`scripts/accept/functionality.py` 改为超时（或任何中断）时先逐个停住、再整棵杀掉测试进程树，仍留在调用方进程组里，Chapter 的整组超时照样有效；超时摘要附上当时负载。用合成进程树验证过：超时 2 秒触发，无残留进程。两份残留临时副本已删除。
- 复跑：`chapter sop accept --app unrevoke-mac --check functionality` 用时约 5 分钟，passed（微信 build 269627 的独立副本：还原基线 → protected → unprotected；防撤回与更新拦截都是 patched，权限保留，来源关键文件未变）。`installed_icon` 由内置离屏验收判定 passed（不再用本人确认）；`native_ui`、`cli_entry` 复跑 passed。`bash tests/run.sh` 全部 PASS。

## 2026-09-29 主页数字文件上线

- apps-site 会话提交了 `2f4df4b`：`scripts/build-site.py` 从本产品 perf 与发行记录生成 `facts.json`（门户卡片与 Chapter 读它）。本轮 `bash tests/run.sh` 19 项 + Swift 检查通过后，按 `bash scripts/deploy-site.sh` 部署；线上 `https://unrevoke.tianli.cyou/facts.json` 200，与本地构建逐字节一致（1.0.10 (34)，空闲 CPU 0.03%，内存 32.5 MB 为 31 MiB 的十进制换算）。日志 `build/accept/facts-deploy.log`。

## 2026-09-29 1.0.10 资源实测（05:38，空闲门开：空闲 13878 秒、负载 4.8）

- 对象：公开 1.0.10 发行 ZIP（SHA256 25d1a22f…）解到 /tmp 的隔离副本，主程序 SHA256 与 release.json 一致；`open -n -g -j`，参数域 `autoRepatch=NO`、`everProtected=NO`，未执行任何补丁；测完用 SIGTERM 退出，无残留进程。
- 结果（整机负载约 4.5）：空闲 31 MB / 界面 CPU 0.02%，含每 30 分钟完整检查折算约 0.03%；后台打开到首个状态检查结束中位 1862 ms，到窗口出现中位 281 ms（各 5 次）；完整检查 `wechattweak doctor` 中位 1640 ms / CPU 0.26 s；安装包 2,449,790 字节，装好后 4,316 KiB。原始数据 `perf/raw/current-1.0.10.json`，1.0.9 记录移入 `history`。
- README 中英版由共享 perf_block 重写并改掉「待测」说明；`tests/test_build_contract.py` 的相关断言改为按实测版本通用；`bash tests/run.sh` 19 项 + Swift 检查通过。
- 按 `bash scripts/deploy-site.sh` 部署，线上 200、ZIP/教程 SHA256、4 段视频 Range 通过，线上页面显示「资源实测：v1.0.10，2026-09-29」，Chapter `numbers_on_page` 无缺项。日志 `build/accept/perf-1.0.10-deploy.log`。

## 2026-09-29 复查轮

- `cli_entry` 重新走固定验收：passed（Chapter 报的「验收材料与缓存不一致」源于检查报告缓存早于最新证据；app_sop check-only 当时返回 busy，由 Chapter 排队的只读重检刷新）。
- 1.0.10 资源实测：空闲门未开（`app_sop.steady()` 先后返回「有构建在跑」、03:4x「负载 13.8 ≥ 10」），按快节奏约束未采样；接手命令仍见下文「1.0.10 运行资源待空闲补测」。
- 管理员免密摘要：已装引擎 SHA256 仍为 `738c112e…`，未执行 sudo。

## 2026-09-29：发行包清单门

- `release.sh` 在解压自检处新增「文件清单白名单」门：公开 ZIP 的条目（含目录项）必须恰好等于批准的 12 条，多一条、少一条或重复都拒绝发布；`tests/test_release_manifest.py` 直接抽取 `release.sh` 里的同一段门代码，对正常、多出、缺少、重复四种 ZIP 做回归。当前 1.0.10 公开 ZIP 正好 12 条，门通过。
- `bash tests/run.sh`：19 项 Python + Swift 运行时检查通过。公开 ZIP、Release、cask、官网本轮都没有变化，没有发版或推送。
- 本机装机来源与维护方式记在本机私有指引（不入库）；装机后 `cli_entry`、`native_ui` 两项固定验收通过，构建回执与装机一致。

## 最新一轮：安装占用缺项与性能补测

- 两个子 agent 并行负责页面小修与性能入口只读核查，复用已有 `scripts/accept/_common.py`；主 agent 集成、执行完整测试和既有部署入口，未修改共享模块。
- 页面缺项根因是“当前发行 ZIP 展开文件长度总和”与“历史已装占用”共用 `installed` 指标标记；现在可见地分别注明当前 **1.0.10 / 4.402604 MB** 与历史 **1.0.9 / 2026-09-26 / 4.3008 MB**。两项对象、版本和方法不同，不隐藏数值、不修改历史证据或共享检查器。
- 主 agent `bash tests/run.sh`：**18 项 Python + 13 项 Swift 检查通过**，日志 `build/accept/page-fix-tests.log`。新增回归检查直接调用 Chapter 的页面解析器，避免复制另一套判定。
- 已按 `bash scripts/deploy-site.sh` 重建并部署；线上 HTTP 200、ZIP/教程 SHA256、4 段视频 Range 请求核验通过，日志 `build/accept/page-fix-deploy.log`；主 agent 回读线上 HTML 并调用 Chapter `numbers_on_page` 返回空缺项列表，页面快照 `build/accept/page-fix-online.html`。
- 受影响的桌面/手机固定验收均于 14:36 通过（1440px / 390px，无溢出、4 张图片均加载），主 agent 复核截图及回执/日志哈希；结果见 `build/accept/page-fix-acceptance.json`，证据只由 app_sop 写入 `perf/delivery-evidence.json`。App 源码、图标、视频和业务输入未变化，不重复此前其他通过项。
- 线上发行、本机安装和 build-receipt 回读仍一致为 **1.0.10 (34)**，没有重复发版或装机；本轮只推送页面生成器、回归测试和交接。仓库无 GitHub Actions、ci_scripts 或 Xcode Cloud 配置，推送本身不触发 CI；既有 app_sop 后台监听保留。
- 性能空闲门实测未通过（用户 0 秒前有操作），依本轮要求直接跳过长采样；当前没有完整测量脚本或 `sop.measure`，仅有候选 idle 入口，不能把旧版资源值改成当前通过。
- Chapter 的 test-only 登记返回 **75 / busy**；没有终止其他作业或重复抢锁，独立测试通过结果保留，锁释放后的登记命令在下方“受阻与 CLI 接手”。
- 管理员免密摘要和本人装机图标确认仍属范围外，原有前置材料保留；`memory/` 未变化，跳过备份。

## 上一轮发布与素材记录

上一轮按 2026-09-28 起的长期授权，完成本产品的素材更新、1.0.10 (34) 发版、推送、本机装机和官网部署。三个子 agent 分别负责素材、发版前置检查、页面资源口径；主 agent 集成、执行发布/装机/部署、复核截图并统一验收。此前的四个固定验收入口已随本版发布。

## 已交付

- 发行：<https://github.com/zengtianli/WeChatUnrevoke/releases/tag/v1.0.10>；源码提交 `54a8ea65806f2441ca3010f30ca3664d7cae9db7`，版本 **1.0.10 (34)**；GitHub 回读非草稿、资产摘要一致，既有发布脚本同步了本产品 Homebrew cask。
- 官网：<https://unrevoke.tianli.cyou/>；线上 release.json、下载 ZIP、当前教程 SHA256 与本地发行记录一致，4 段视频 Range 请求为 206。
- 装机：`/Applications/WeChatUnrevoke.app` 已安装校验过的公开发行 ZIP 内容；主程序 SHA256 与发布记录及 Chapter build-receipt 三方一致，adhoc 签名通过；保留 bundle ID、用户数据、偏好、登录项配置，没有强退用户实例。
- 当前教程：用真实生产 ContentView 离屏重新生成三种状态、21 秒字幕视频；虚构状态说明界面，页面明确其范围，旧 1.0.4 实机补丁录像仍标为历史操作演示。正常 UI 未改，重新渲染的图片/视频字节与旧素材相同，元数据已核验当前源码和版本。
- 页面和双语 README：当前包体数据来自校验后的发行 ZIP；1.0.10 内存/CPU/速度明确待测，1.0.9 历史实测单独说明。后台 app_sop 提交 `6ae4a1a` 曾覆盖标记内提示，现已移到生成标记外并加回归检查；保留该后台提交。
- 发行包 2,449,790 字节（2.45 MB）；展开文件总和 4,402,604 字节（4.40 MB），后者不是文件系统实际分配空间。

发行 ZIP SHA256：`25d1a22fe526dda96635d15707fbc1eeec41ed3d76c89dc94503e4bbed1e8b56`。

已装主程序 SHA256：`245ddfbbea2bf431e5f62c56538ee4ddeab2d08aa42ad48d638fb162102c4f98`。

第一次单独 Release 重建的主程序字节与公开 ZIP 不同，未把它当成同一发行物；随后改为安装校验过的发行 ZIP。最终 `perf/build-receipt.json` 由 app_sop 包装安装命令生成，绑定发行源码、引擎输入和实际已装主程序。源码输入共 34 个文件，摘要 `43eb91e6e0b20ca255166221df41dcffeeddcc140c71a447b757c62b6d12fadd`。之后仅 README、测试及交接变化，不重复发版。

## 主 agent 验收

以下 7 项固定验收全部 passed，回执由 app_sop 写入 `perf/delivery-evidence.json`。主 agent 核验每项回执/日志哈希，复核桌面/手机页面及当前原生界面截图，未手写证据。

| 验收 | 实际范围 |
| --- | --- |
| functionality | 微信 build 269627 独立副本：还原基线 → protected → unprotected；防撤回/更新拦截均 patched，权限保留，来源关键文件未变 |
| recovery | 9 项真实控制器恢复路径，受控故障引擎 fixture |
| privacy | 6 项网络请求/缓存/隔离边界；不是 vendor 引擎内部审计 |
| native_ui | 进程内直接调用动作，9 项断言、5 张离屏截图，无合成输入 |
| homepage_desktop | 1440px，HTTP 200，无横向溢出，4 张图片均加载 |
| homepage_mobile | 390px，HTTP 200，无横向溢出，4 张图片均加载 |
| media_playback | 4 个本地视频全量解码通过，推广页 3 个视频真实无界面播放 |

完整结果：`build/accept/release-acceptance.json`，最后 functionality 于 2026-09-28 13:43 通过。更早为替换安装来源而主动中断的一次验收记录，已由最终验收自动更新。

最终 `bash tests/run.sh` 通过：16 项 Python 测试、13 项 Swift 运行时检查，日志 `build/accept/final-tests.log`；发布前同套测试、universal 构建、解包后两架构和签名检查也通过。Xcode 的 Intel 弃用提示不改变已检查的引擎 minos 12.0；App 支持仍为 macOS 15+。

```bash
~/Dev/.venv/bin/python ~/Apps/chapter/engine/app_sop.py accept --app unrevoke-mac \
  --check functionality --check recovery --check privacy --check native_ui \
  --check homepage_desktop --check homepage_mobile --check media_playback --json
```

`icon_review` 输入未变，复用原结果；`installed_icon` 不替本人确认。没有验证真实账号聊天撤回，没有重试管理员免密业务。

## 自动化与改动边界

- `project.yaml` 沿本仓约定仅留本机，登记四个 sop.accept、ui_self_test_flag 和 12 个引擎源码/配置依赖；公开登记示例在 `scripts/accept/README.md`。
- `perf/acceptance/`、`perf/delivery-evidence.json`、`perf/build-receipt.json` 是本机生成回执，已忽略且未提交；开工前他人已有产物保留。
- 推送前检查全部领先提交，均为本组件完成内容；未 force、改历史或公开范围。GitHub Actions 数量为 0，无 ci_scripts、工作流或 Xcode Cloud 配置；推送无 CI 部署钩子，发布脚本显式更新 Release/cask 并部署本产品。现有每小时及 /Applications 监听的 app_sop 作业保留，可能刷新 README、推送及部署。
- 只修改本组件；为既有构建入口已用 claims 声明引擎仓 `.build` 缓存写入，没有修改共享模块或 vendor 引擎源码（保持 `111e3d4` 且工作树干净）。
- `memory/` 自指定备份以来无变化，跳过备份。

## 受阻与 CLI 接手

### Chapter 汇总检查锁（可自动重试，owner: chapter）

最终 test-only/check-only 返回 exit 75 / busy：另一轮 app_sop 全局作业占锁，未终止或绕过它。产品测试和 7 项 accept 已独立通过，仅缺 Chapter 汇总/测试绑定更新，不能声称所有维度全绿。原已排队的只读重检可在锁释放后执行，进本仓后的命令：

```bash
~/Dev/.venv/bin/python ~/Apps/chapter/engine/app_sop.py run --app unrevoke-mac --stage test --test-only --now --offline --json
~/Dev/.venv/bin/python ~/Apps/chapter/engine/app_sop.py run --app unrevoke-mac --check-only --json
```

### 1.0.10 运行资源待空闲补测（已于 2026-09-29 05:38 完成，以下为原接手记录）

遵照本轮快节奏约束，没有做长时间采样、反复 A/B 或架构优化；`perf/lightweight.json` 仍属 1.0.9 / 2026-09-26，未改版本或日期。当前没有 `sop.measure`，不能直接用 batch_measure 声称可完整测量；页面已明确待测。

CLI 接手需排定延迟执行后离开键盘（现场输入命令会重置闲置时间），空闲门要求接电源、用户至少 10 分钟无操作、低负载、无构建；任一失败即停止。以下只启动本次禁用自动写入的测量进程，不修改默认偏好，不操作已有实例：

```bash
(
  sleep 610
  ~/Dev/.venv/bin/python -c 'import sys; sys.path.insert(0,"/Users/tianli/Apps/chapter/engine"); import app_sop; ok,why=app_sop.steady(); print(why); raise SystemExit(0 if ok else 75)' || exit 75
  if pgrep -x Unrevoke >/dev/null; then
    echo "已有 Unrevoke 实例，停止以避免混测。"
    exit 75
  fi
  open -n -g -j /Applications/WeChatUnrevoke.app --args -autoRepatch NO
  sleep 45
  ~/Dev/.venv/bin/python -c 'import sys; sys.path.insert(0,"/Users/tianli/Apps/chapter/engine"); import app_sop; ok,why=app_sop.steady(); print(why); raise SystemExit(0 if ok else 75)' || exit 75
  python3 /Users/tianli/Apps/.claude/skills/app-lightweight/scripts/measure.py \
    --out build/accept/idle-1.0.10.json --product unrevoke-mac --version 1.0.10 \
    idle Unrevoke --seconds 60 --with-helpers
)
```

该命令只补内存/空闲 CPU 候选；还需沿原方法补齐启动和周期状态检查样本，核对当前发行版本、原始数据和辅助进程口径后再正式更新 perf 和页面，不把部分候选作为完整通过。

## 需要本人处理的前置材料（本轮范围外）

### 管理员免密引擎摘要

**2026-09-30 已完成**：本人执行了下列步骤，规则已钉 `738c112e…`；随后 `sudo -n` 以 root 对 WeChat（269627）的 APFS 副本执行 `patch -v keeptip`，防撤回与拦截更新均 applied、重签严格校验通过、doctor 为 protected，正在运行的微信未动；`perf/lightweight.json` 的 `availability.local_unattended_engine` 已改为 `verified`。以后引擎摘要再变时，把 OLD/NEW 换成当时的值，照同样步骤执行。

在本机（Tianli MacBook Air M4）的「终端」里由管理员执行，要输入 Mac 登录密码；不要在聊天里发密码。`/etc/sudoers.d/claude-nopasswd`（root 0440，最后修改 2026-09-25）有 4 条规则用 sha256 钉住本机引擎的 `patch`、`patch *`、`restore`、`restore *`，旧值是 1.0.8 引擎 `af9c60d5…`；当前已装引擎（自用构建沿用公开 1.0.10 ZIP，未重签）为 `738c112e…`。本 Agent 读不了该文件，旧值来自 `build/refresh-installed-engine-digest.py`，因此第 2 步先核对。该脚本硬编码 1.0.9 界面摘要，对当前装机会拒绝执行，不要用。规则不含 `doctor`，验证用无副作用的 `patch --help`。

```bash
ENGINE=/Applications/WeChatUnrevoke.app/Contents/Resources/wechattweak
OLD=af9c60d50eaea331fd6bf5909907a2f8a1cac8a2076265a99f4b87fddba808a7
NEW=738c112e09e9c032a61adb348b1d4e20ca601937a26cdebb2e2bdcc1cf5c2bb4
shasum -a 256 "$ENGINE"                                               # 1. 必须等于 $NEW
sudo grep -c "sha256:$OLD $ENGINE" /etc/sudoers.d/claude-nopasswd     # 2. 必须是 4；不是就停，先 sudo grep -n wechattweak 看现值
sudo cp -p /etc/sudoers.d/claude-nopasswd /var/root/claude-nopasswd.before-unrevoke-1.0.10   # 3. 备份
sudo sed "s/sha256:$OLD /sha256:$NEW /" /etc/sudoers.d/claude-nopasswd | sudo tee /var/root/claude-nopasswd.new >/dev/null
sudo diff /etc/sudoers.d/claude-nopasswd /var/root/claude-nopasswd.new                     # 4. 只应有这 4 行摘要不同
sudo visudo -c -f /var/root/claude-nopasswd.new                                            # 5. 必须 parsed OK
sudo install -m 440 -o root -g wheel /var/root/claude-nopasswd.new /etc/sudoers.d/claude-nopasswd && sudo rm /var/root/claude-nopasswd.new
sudo -k; sudo -n "$ENGINE" patch --help >/dev/null && echo "免密生效"                        # 6. 不应再要密码
```

回滚：`sudo install -m 440 -o root -g wheel /var/root/claude-nopasswd.before-unrevoke-1.0.10 /etc/sudoers.d/claude-nopasswd`。只读 `patch --help` 免密成功不等于后台自动重打通过；业务验证仍须满足微信已退出、确曾成功保护、可写等条件，不据此手改 availability 证据。

### 装机图标

正式图标资源未改，1.0.10 已装好，安装回执含图标摘要。本人在 Chapter 确认 Finder/Dock 实际显示；没有等价 CLI 视觉确认，未替写 installed_icon。

## 按本人标准还没做的（11-27 盘点，12-23 从 owner-standard-20261127.md 并入）

标题里没标“已做”的才列在这；之后有没有顺手做掉没逐条核，动手前先看代码。每条的现状、改法、行号：`git -C ~/Apps/unrevoke show 17dfec3:handoffs/owner-standard-20261127.md`

- 1. “更新后自动打回”只在窗口开着时管用，开关上没写（高）
- 2. 补丁已生效时切换防撤回方式不生效，界面不说（中）
- 3. 找不到微信或第一次体检出错时，“复制诊断报告”点了没反应（中）
- 4. （补）找不到微信或体检出错时，状态卡一直写“正在处理…”，也没有去下载的按钮（低）
- 5. 补丁被抹掉的通知不能直接办（低）
- 8. 出事时详情不自动展开（低）
- 9. （补）还原、移除第二个微信时连弹两个确认框（低）
- 10. 状态配色不合规矩（低）
- 11. 命令行是手写的，没接共享命令登记（低）

要本人定的：

1. 守护方式：(a) 只把开关说明改成实话（要开着 WeChatUnrevoke 才守）；还是 (b) 关了窗口也守，代价是菜单栏多一个常驻图标（或者走 launchd，更费事），并且要改公开 README 里「关窗即停，无常驻后台服务」的说法。
2. 「还没打补丁」的状态卡用灰还是橙（样板里两版并排）。
3. 防撤回方式已生效时：加「改用静默 / 改用保留提示」按钮（会退出微信、重签一到两次，几十秒）；还是只把说明改成实话、不给按钮。
