# WeChatUnrevoke · 照苹果的直觉来（2026-11-27）

依据 `~/Apps/docs/owner-standard.md` 第 6 条和 `~/Apps/handoffs/apple-gestures-rollout-20261127.md` 的通用任务书。本款方案在 `handoffs/owner-standard-20261127.md`，这一轮只做其中标了“根 6”的两条，加上已定八件的第 8 件。做法细节在本仓 `CLAUDE.md`「照苹果的直觉来」一节（本机文件，不入库），这里记做了什么、验到哪、还差什么。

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
- 「微信正在运行」确认框里，回车 = 第一个按钮「退出微信并继续」（系统默认，原来就是这样，这一轮没改）。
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

- `unrevoke login status` 在本机返回 `notFound`、退出 1（没登记过的 App 系统就报这个）。界面按“关”处理、拨开时照常登记；命令行把它当错误，`login on` 也因此拒绝。要不要让命令行也把 `notFound` 当“没开”，这一轮没改。
- Chapter 本地化流水线发现不了英文作键的新文字（它只扫中文字面量）：这款的键是英文，新加的三句不会自己进待译清单。这一轮用流水线自己的读写函数把三条键的骨架加进 `Localizable.xcstrings`，再照流水线出清单、填中文、`--import --write` 导入。
- `chapter l10n run` 会把当前工作区构建装进 /Applications（这一轮提交前它装过一次，当时 build 号还是 171）；之后用装机脚本装的 172 覆盖了。
- 发版时：`docs/demo/current-guide.json` 的 `reused_for` 要按新源码摘要补，`not_covered` 里写上“开机自动运行待放行提示、设置里的开机自动运行”。

## 提交

- a413a7c WeChatUnrevoke：回车按蓝色主按钮；开机自动运行读回系统状态，设置里也放一份
- 本文件和方案里的“已做”标注另一个提交。

没有推送、没有发版、没有升版本号。
