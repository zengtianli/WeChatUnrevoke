# WeChatUnrevoke · 照苹果的直觉来（2026-11-27）

依据 `~/Apps/docs/owner-standard.md` 第 6 条和 `~/Apps/handoffs/apple-gestures-rollout-20261127.md` 的通用任务书。本款方案在 `~/Apps/handoffs/archive/批量合并-20261223/owner-standard-20261127.md`，这一轮只做其中标了“根 6”的两条，加上已定八件的第 8 件。做法细节在本仓 `CLAUDE.md`「照苹果的直觉来」一节（本机文件，不入库），这里记做了什么、验到哪、还差什么。

## 做了哪几条

| 条 | 做成什么 |
|---|---|
| 方案第 6 条：回车按主按钮 | 状态卡上那个蓝色主按钮认回车。主按钮是什么只在 `AppModel.primaryAction` 一处定，点按钮和按回车都走 `AppModel.pressPrimary`；整页只有这一个默认键。 |
| 方案第 7 条：开关读回系统的实际状态 | 「开机自动运行」不再自己记值。开关显示的是系统登录项的状态，写完一定读回：系统还没放行时开关开着、下面写明并给「打开登录项设置…」；被系统拒绝时开关弹回去并写原因。 |
| 已定八件第 8 件：设置里也放一份 | ⌘, 设置的「微信保护偏好」组多一行「开机自动运行」，和主窗口那个读写同一个系统登录项，互相跟着；主窗口那个位置没动。 |

没有跳过的条目。方案里别的根（配色、详情自动展开、合并确认框、守护方式等）没碰。

## 试键表（给本人按一遍）

主窗口：

| 现在的状态 | 蓝色主按钮 | 按回车 |
|---|---|---|
| 还没打补丁 | 开启防撤回 | 同点按钮。微信没开：直接开始打补丁；微信开着：先弹「微信正在运行」确认框 |
| 部分保护 | 补齐 | 同上 |
| 签名权限掉了 / 字节对不上 | 下载微信 | 在浏览器打开 mac.weixin.qq.com |
| 版本未收录 | 重新检查 | 重新拉补丁库再体检（正在拉补丁库时按钮是灰的，回车不做事） |
| 还没查出结果（刚打开） | 重新检查 | 重新体检 |
| 防撤回已生效 | 没有蓝色按钮（「重新检查」是普通按钮） | 不做事 |
| 正在写（重签中） | 没有按钮 | 不做事 |

- 按住回车不放：只算第一下，连发的不算。
- 「还原微信」「移除…」不挂回车，只能点。
- 「微信正在运行」确认框里，回车 = 第一个按钮「退出微信并继续」（系统默认，原来就是这样，这一轮没改）。11-28 起只认新按下的一次，按住不放的连发进不了框，见下面“补四件”。
- ⌘R 重新检查、⌘, 设置：原来就有，没动。

开机自动运行（主窗口最下面，和 ⌘, 设置 →「微信保护偏好」里各一个）：

| 操作 | 看到什么 |
|---|---|
| 拨开，系统直接允许 | 两处开关都开 |
| 拨开，系统要你去放行 | 两处开关都开，下面一行橙字「已登记，但系统还没允许。请在系统设置 → 通用 → 登录项里打开 WeChatUnrevoke。」，旁边「打开登录项设置…」 |
| 在系统设置里放行后切回来 | 提示行自己消失（切回前台时重读） |
| 拨开，系统拒绝 | 开关弹回关，下面写「开机自动运行没改成：<系统给的原因>」 |
| 在一处拨 | 另一处跟着变 |
| 终端里 `unrevoke login on --yes` / `off --yes` | 开着的窗口跟着变 |

## 改了哪些文件

- `Sources/AppCommandMode.swift`：新增 `LoginItem`（和 `unrevoke login` 共用同一个 `LoginService`，就是 `SMAppService.mainApp`）；`--login on|off --yes` 跑完发一条通知让开着的窗口重读。
- `Sources/ViewModel.swift`：`PrimaryAction`、`primaryAction`、`primaryEnabled`、`pressPrimary`；去掉自己记的 `launchAtLogin` 和对 `SMAppService` 的直接调用；`openURL` 可注入（自检里不真开浏览器）。
- `Sources/ContentView.swift`：主按钮改成按 `primaryAction` 画一个，挂 `.keyboardShortcut(.defaultAction)`；开关绑到 `LoginItem`，加待放行提示行；切回前台重读；自检替身 `LoginItemFixture`；`NativeUISelfTest` 加回车和登录项的检查。
- `Sources/ProductBasics.swift`：设置里加「开机自动运行」一行；`ProductBasicsSelfTest` 点真实开关。
- `Sources/UnrevokeApp.swift`：启动时 `LoginItem.shared.follow()`。
- `Sources/Models.swift`、`Localizable.xcstrings`：三句新文字，中英都有。
- `cli/main.swift`：顶层帮助「仅在窗口中」加一行「打开登录项设置…」；`project.yaml` 的 `sop.agent_cli` 同步登记为 human 项（`project.yaml`、`CLAUDE.md` 在本仓是忽略文件，只在本机）。
- `scripts/accept/native_ui.py`：补四个假状态（微信开着的未打补丁 / 部分保护、签名权限掉了、版本未收录），截图从 5 张变 6 张。
- `scripts/render-current-guide.py`：导览渲染的源文件清单加 `AppCommandMode.swift`（`ContentView` 现在用到 `LoginItem`；旧清单编译报 22 处错，新清单 0 处，只做了类型检查，没重录导览）。
- `tests/test_dispatcher.py`、`tests/LoginCommandTests.swift`、`tests/WriteFailureTests.swift`：跟着新写法改钉子，加登录项状态机测试和“只有一份系统状态”的对照测试。

## 验到哪（全部离屏，没动键盘鼠标剪贴板）

- **离屏界面验收** `scripts/accept/native_ui.py`：24/24，6 张离屏截图。其中回车 7 项是把真实的回车按键事件（keyCode 36）送进离屏的生产视图：未打补丁且微信开着 → 弹确认框（自检里拒绝，没写任何东西）；部分保护 → 同；签名权限掉了 → 记下要开的网址（不真开浏览器）；已生效 → 事件没人接；还没查出结果 → 跑了一次体检；版本未收录只核对主按钮是「重新检查」（按下去要联网，没按）；连发不算数。登录项 6 项用替身：读回待放行、切回前台重读、关掉、被拒弹回、全程没碰真实登录项。
- **反向验证**：把 `.keyboardShortcut(.defaultAction)` 去掉重跑，6 项变红；恢复后全过。
- **设置窗自检**（`--product-basics-self-test`，Chapter 候选包 172 上跑）：界面 21/21，其中登录项 5 项：打开设置时读系统状态、点真实开关并读回待放行、点「打开登录项设置…」、主窗口那边改了这边跟着变、被拒弹回。
- **本款测试** `tests/run.sh`：全过。pytest 138 项、LoginCommandTests 102 条断言（含登录项状态机）、WriteFailure / WriteHistory / ConfigRefresh 全 PASS。
- **Chapter**：`chapter sop run --test-only --now` 测试 ok；`chapter sop accept` 的 native_ui、agent_cli（界面功能对照 40 项：命令 33、只在窗口 7、暂缺 0）、functionality、cli_entry 都 passed；`chapter l10n run` passed（中英截图各 6 张，中文那张待放行提示看过）。
- **真实启动**：`scripts/launch-check.py` 对同一份源码的候选包（build 172，临时签名）PASS，8 秒后仍在运行，走的是产品自己的包名和真实的 `LoginItem.shared`。
- **装机**：`scripts/install-local.py` 装进 `/Applications/WeChatUnrevoke.app`，回读 1.0.18 (172)，`codesign --verify --deep --strict` 过，`unrevoke --version` 为 1.0.18 (172)，`unrevoke --help` 里有「打开登录项设置…」。装之前界面没在跑，所以装完没有替本人打开。

## 红的

- **`product_basics` 验收红，原来就红，不是这一轮引入**：界面自检 21 项全过之后，脚本接着跑命令行，`update options --auto-check off --interval 6 --yes` 返回 ok 但选项没变（仍是自动检查开、24 小时）。把改动前的提交 60c7854 另建一份对照包跑同一个脚本，死在同一步、同样的现象。上次通过是 11-08，之后 11-24 同步过共享副本（隔离运行的更新选项改存到支持目录里的文件）。单独跑这一条命令是好的，要在界面自检写过更新选项、又拨过 iCloud 同步之后才出现。属于共享命令层或这份验收脚本的次序问题，这一轮没动。
- **Chapter 契约项 `tests/clean_env.py:17`**（验收写死测 /Applications）：原来就红，11-18 的文件，这一轮没碰。
- **`launch-check.py` 对装机那份 FAIL（SIGKILL）**：装机那份是本机 Developer ID 签名，检查要改副本的 Info.plist，改完封印失效被系统杀掉；同源码的临时签名候选包 PASS。这是检查方式和本机签名不兼容，不是启动崩溃。

## 没上屏验的

- 真窗口里按回车：窗口在最前面时回车到不到主按钮、小键盘 Enter、按住回车的真实连发（连发只在分派函数上验了）。
- 「微信正在运行」确认框里 Esc 能不能取消（方案“没查到的”里原来就有，这一轮没碰确认框）。
- 真实登录项一次没拨：本机 `unrevoke login status --json` 读回 `notFound`（界面按“关”显示），真的登记、系统要放行时的样子、「打开登录项设置…」真的打开系统设置，都没在真系统上做过（会改本人的登录项、会弹系统设置）。
- `unrevoke login on|off --yes` 让开着的窗口跟着变：只有源码对照测试，没有跨进程实跑（同样会改真实登录项）。
- 主窗口那个开关本身的点击：离屏点不到 SwiftUI 开关，验的是它绑定的 `LoginItem.set` / `isOn`。
- 装机那份的界面没真实启动过（见上“红的”第三条）。
- 导览视频没重录，README 截图没重拍：正常状态下主窗口样子没变，只有登录项待放行时多一行。

## 留给下一轮或要本人定的

- `unrevoke login status` 在本机返回 `notFound`、退出 1（没登记过的 App 系统就报这个）。界面按“关”处理、拨开时照常登记；命令行把它当错误，`login on` 也因此拒绝。要不要让命令行也把 `notFound` 当“没开”，这一轮没改。（11-28 已改，见下面“补四件”一节。）
- Chapter 本地化流水线发现不了英文作键的新文字（它只扫中文字面量）：这款的键是英文，新加的三句不会自己进待译清单。这一轮用流水线自己的读写函数把三条键的骨架加进 `Localizable.xcstrings`，再照流水线出清单、填中文、`--import --write` 导入。
- `chapter l10n run` 会把当前工作区构建装进 /Applications（这一轮提交前它装过一次，当时 build 号还是 171）；之后用装机脚本装的 172 覆盖了。
- 发版时：`docs/demo/current-guide.json` 的 `reused_for` 要按新源码摘要补，`not_covered` 里写上“开机自动运行待放行提示、设置里的开机自动运行”。

## 提交

- a413a7c WeChatUnrevoke：回车按蓝色主按钮；开机自动运行读回系统状态，设置里也放一份
- 本文件和方案里的“已做”标注另一个提交。

没有推送、没有发版、没有升版本号。

## 11-28 补四件（第一轮核验留下的，主会话定了补上）

依据 `~/Apps/handoffs/apple-gestures-rollout-20261127.md`「批 1 结果」里给 WeChatUnrevoke 定的后续。只做这四件，方案里别的根没碰，没有跳过的。

| 件 | 做成什么 |
|---|---|
| 按住回车的连发进了确认框 | 所有确认框（微信正在运行、还原微信、第二个微信的创建 / 移除 / 正在运行）都走 `ConfirmDialog.ask`（`Sources/ViewModel.swift`）。框开着时，连发的按键（`isARepeat`）一律丢掉，所以默认按钮「退出微信并继续」只认新按下的那一次。框一关，过滤器就撤掉，别处的键不受影响。 |
| 只开着设置窗时，放行后提示不消失 | 设置窗自己听“App 回到前台”，回来时先让 `LoginItem` 重读系统状态再画（`ProductSettings.appBecameActive`）。主窗口关着、只开着设置窗，去系统设置放行后切回来，橙色提示自己消失。 |
| `LoginItem.refresh()` 不清 failure | `refresh()` 和 `set()` 读回之后，如果状态已经是那次被拒的改动想要的样子（想开、现在开着；想关、现在关着），就清掉原因；还不是就留着。 |
| 命令行 `login status` 把 notFound 当失败 | 和界面一致：notFound（系统里从没登记过）就是“没开”。`unrevoke login status` 退出 0，写「开机自动运行没开（系统里还没有登记过本应用）。」，JSON 里 `status: notFound`、`enabled: false`；`login off` 视为已经关着、不动；`login on` 照常登记，读回 enabled 才算成。只有 unknown 才报 `service_unavailable`。`unrevoke login --help` 加了一行说明。 |

### 试键表（这一轮变了的）

| 操作 | 现在 |
|---|---|
| 微信开着、还没打补丁，按住回车不放 | 第一下按蓝色主按钮，弹「微信正在运行」；之后一直按着什么都不会发生；松开再按一次回车 = 退出微信并继续；点「取消」照旧取消 |
| 同上，按住小键盘 Enter | 同上 |
| 只开着 ⌘, 设置：拨开「开机自动运行」，系统要放行 → 去系统设置放行 → 切回来 | 橙字提示和「打开登录项设置…」自己消失，开关开着 |
| 上次拨开被拒（下面写着原因）→ 之后在系统设置里打开 → 切回来 | 原因那行消失，开关开着 |
| 终端 `unrevoke login status`（本机从没登记过） | 「开机自动运行没开（系统里还没有登记过本应用）。」，退出 0 |
| 终端 `unrevoke login on --yes` | 照常登记、读回；系统要放行时报 `requires_approval` |

### 验到哪（全部离屏，没动键盘、鼠标、剪贴板）

- **本款测试** `tests/run.sh`：全过。pytest 138 项、登录命令 123 条断言（含 notFound 的 status / off / on / dry-run、读回 notFound 的 off、仍读 notFound 的 on 报 state_mismatch，和 failure 的留与清）、WriteFailure / WriteHistory / ConfigRefresh 全 PASS。编译 0 警告：上一轮新加的 `ConfirmDialog.ask` 默认参数有一条主线程隔离警告，这一轮把参数标成 `@MainActor` 修掉。
- **离屏界面验收** `scripts/accept/native_ui.py`：27/27（原 24 项 + 新 3 项），6 张离屏截图。新 3 项：`held_return_never_confirms_the_dialog`（用真的 NSAlert 和它的过滤器，`present` 替身代替 runModal、不出窗口；框开着时把按住的回车和小键盘 Enter，即 `isARepeat` 的 keyCode 36 / 76，经 `NSApp.sendEvent` 送进去，两下都被丢掉、没确认；框关后过滤器撤掉；默认按钮仍是回车）、`fresh_return_still_reaches_the_dialog`（新按下的一次放行、连发的不放）、`login_failure_clears_once_the_system_reads_on`（被拒后系统改成开着，回到前台原因清掉）。
- **设置窗自检**（`product_basics`，Chapter 候选包 1.0.18 (174)，源码摘要 1141f918…）：整项 39/39，其中设置窗界面 23/23（新 2 项：`settings.login_rereads_when_app_becomes_active`、`settings.login_failure_clears_once_the_system_reads_on`）。上一轮红的 update options 那步（根因在共享原版）随 Dev 53eabef 的副本同步变绿。
- **反向验证**（改完都还原，逐字节核对过）：① 把确认框的过滤器改成全放行，native_ui 新 2 项变红；② 把设置窗回到前台时的 `login.refresh()` 去掉，同源码离屏包里跑设置窗自检，两项登录重读变红。②用的临时包没放更新源，`updates.real_check_result_in_window` 在好坏两版都红，跟这项无关，正式验收里是过的。
- **Chapter `sop accept`**：functionality、recovery（9 项）、privacy（运行 6 项、公开边界 9 项）、native_ui、product_basics、agent_cli（界面功能对照 40 项：命令 33、只在窗口 7、暂缺 0）、cli_entry、图标、主页、视频都 passed；localization 见“装机”一行。

### 装机

- `chapter l10n run --app unrevoke-mac`：passed（strings → 装机 → 中英离屏截图 → 检查）。这一轮没有新界面文字，跑它是因为源码变了截图要按当前源码重验。装机那步走 `sop.install`（`scripts/install-local.py`，经共享替换入口）。
- 回读 `/Applications/WeChatUnrevoke.app`：1.0.18 (176)，`codesign --verify --deep --strict` 过，`unrevoke --version` 为 1.0.18 (176)，构建回执源码摘要 1141f918… 与验收用的候选包 174 是同一份源码（提交 5c86d40，工作区干净）。
- 装之前界面没在跑，装完也没有替本人打开（装完核过没有进程）。
- 装机那份真跑只读的 `unrevoke login status`：本机从没登记过，读成「Launch at login is off (this app has never been registered with the system).」，退出 0；`--json` 为 `ok: true, status: notFound, enabled: false`。`unrevoke login --help` 里有 notFound 那行。
- `chapter sop run --test-only --now`：测试 ok（03:04）。看板上 contract 那条红是原来就红的 `tests/clean_env.py:17`；“未验证覆盖”是因为整套 `accept --all` 那一次判了 ok=false（见下），逐项单跑的证据在 `perf/acceptance/`。

### 红的、要说的

- **Chapter 整套 `accept --all` 第一次跑，四项判“候选包构建失败”，不是这一轮源码的问题**：几项并行时第二条候选包构建被放进预热的克隆槽（`~/Library/Caches/chapter/clones/062e611c1d4c-1`，11-08 建的）。克隆按 `git ls-files` 只带没被忽略的文件，本仓 `project.yaml` 是忽略文件，不在里面；`build.sh` 第 196 行签名前跑 `display_name.py stamp --project`，找不到 project.yaml 就退出 1（“没给 --name，…/project.yaml 也不存在”）。recovery、privacy、native_ui、product_basics 因此判红，后面几项又复用了“同一份源码刚构建失败”。逐项单跑（走仓里的候选包）都过。属于共享件（Chapter 克隆不带忽略的 project.yaml，或 display_name 在没有 project.yaml 时该怎么办），这一轮没改，报给主会话。
- `tests/clean_env.py:17` 契约项（验收写死测 /Applications）：原来就红，这一轮没跑也没碰。

### 没上屏验的

- 真窗口里按住回车：确认框出来后，真实模态循环里系统派来的连发回车是不是也先过本地监听器，没上屏按过（自检验的是同一个过滤器在 `NSApp.sendEvent` 上的效果）。
- 真的切到系统设置再切回来：自检里是发“App 回到前台”的通知来模拟。
- 真实登录项一次没拨（`login on` 会改本人的登录项）；`login on` 照常登记只在替身上验过。`unrevoke login status` 在装机那份上真跑过（只读，见“装机”）。

### 提交

- f09d33c WeChatUnrevoke：同步 swift-shared 共享副本到现行原版（Dev 53eabef）
- 5c86d40 WeChatUnrevoke：按住回车的连发进不了确认框；设置窗回到前台重读登录项；读回已是想要的状态就清掉旧的被拒原因；命令行 login 把 notFound 当没开
- 本节和方案里的标注另一个提交。

没有推送、没有发版、没有升版本号。
