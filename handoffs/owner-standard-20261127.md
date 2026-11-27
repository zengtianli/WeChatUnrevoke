# WeChatUnrevoke · 微信防撤回：按本人的标准过一遍（2026-11-27 盘点）

> 依据 ~/Apps/docs/owner-standard.md，做法 ~/Apps/docs/list-pages.md。这份是盘点和方案，代码还没动。各款的先后和共用的先做什么，看 ~/Apps/docs/owner-standard-plan.md。

## 结论

要改几处。这是单窗口的状态工具，没有要逐条处理的列表，勾选、批量用不上。最要紧的一条：默认开着的“微信更新后自动打回补丁”只在窗口开着时才起作用，本人这台 Mac 现在窗口没开、开机自动运行也没开，所以微信手动升级后补丁丢了，既不会自动补，也不会提醒。另外，补丁已经生效时切换防撤回方式其实不生效，界面也不说；找不到微信时“复制诊断报告”点了没反应，状态卡还一直写“正在处理…”。其余是几处小的：回车按不动主按钮、通知不能直接办、开机自动运行不在设置里且不读回系统状态、出事时详情不自动展开、还原要连点两个确认框、状态配色不合规矩、命令行没用共享命令登记。

## 这款有哪些页

| 页 | 本人在这页定什么 | 一次多少条（怎么量的） | 最常做的事现在要几下 | 源文件 |
|---|---|---|---|---|
| 主窗口（状态卡与操作） | 开不开、补不补、还不还原防撤回；用“保留提示”还是“静默”；第二个微信建不建、更新、打开、移除；开不开“更新后自动打回”和“开机自动运行” | 一份微信，外加一份可选的第二个微信；详情固定 11 行（`Sources/ContentView.swift:250-262`），没有列表。2026-11-26 用只读命令实测：`unrevoke doctor --json` 为 overall=protected、build 270102（4.1.15.22）、running=true、available_variants=[keeptip, silent]、keeptip=patched、silent=pristine、update_block=patched；`unrevoke second status --json` 为 exists=false；`unrevoke versions --json` 补丁库 54 个版本（界面不列）；`unrevoke settings --json` 为 gui_running=false、auto_repatch=true（缺省值，没存过）、ever_protected=true；`unrevoke login status --json` 为 status=notFound（开机自动运行没开，见“没查到的”） | 看状态：打开就看到，0 下。微信手动升级后补回：窗口开着、微信已退出、不用密码时自动补，0 下；常态是微信在跑，这时收到通知 → 切到窗口 1 下 → 「开启防撤回」1 下 → 确认框「退出微信并继续」1 下，共 3 下，补完自动重开微信；窗口没开时（本人现状）什么提醒都没有。已生效时换方式：点选择器 1 下后什么都没发生；真要换得「还原微信」1 + 确认 1 + 退出微信 1，再「开启防撤回」1 + 退出微信 1，约 5 下、重签两次，界面不说。还原：微信在跑时 3 下（两个确认框）。更新第二个微信：「更新副本」1 下，副本在跑再加 1 下 | `Sources/ContentView.swift`、`Sources/ViewModel.swift`、`Sources/Models.swift` |
| 设置窗（⌘,） | 界面语言、防撤回方式、更新后自动重打、重新检查的快捷键（开关、按键）、iCloud 记住配置、导入导出、软件更新各项 | 5 组 14 行：共享壳的语言 1 行、配置 2 行、软件更新 7 行（`Sources/AppLifecycleUI.swift:445-470`），产品自己的“微信保护偏好”2 行、“应用快捷键”2 行（`Sources/ProductBasics.swift:92-101`）。菜单栏组只在装了 MenuBarHotKey 时出现，这款没装 | ⌘, 1 下打开，每项再 1 下；“开机自动运行”不在这里，只在主窗口（`Sources/ContentView.swift:302`） | `Sources/ProductBasics.swift`（产品两组）、`Sources/AppLifecycleUI.swift`（共享副本，不在本仓改） |

## 要改的

按先后排。标“（补）”的是这次核实时补上的，其余是盘点原有、核过成立的。

### 1. “更新后自动打回”只在窗口开着时管用，开关上没写

根 2（系统先做完、界面说的要和实际一致）· **高** · 主窗口、设置窗

现在：
- `AppModel` 是 `ContentView` 的 `@StateObject`（`Sources/ContentView.swift:12`、`:17`），跟窗口一起生灭：窗口出现才 `model.start()`（`:69`），窗口消失就 `model.stop()`（`:70` → `Sources/ViewModel.swift:194-198`，停掉 60 秒定时器和微信起停监听，定时器在 `:121-124`）。
- 开关默认开（`Sources/ViewModel.swift:75`）。主窗口说明（`Sources/Models.swift:246`，中文「微信更新可能清除补丁。曾成功开启完整保护、无需密码且微信已退出时，自动重新应用；条件不满足时只发提醒。」）和设置窗说明（`Sources/ProductBasics.swift:95-96`，中文「仍须无需密码、微信已退出、曾成功保护…」）都没说要开着窗口。公开 README 的功能表也没说（`README.md:49`、`README_EN.md:29`），只有资源占用一段写了「关窗即停，无常驻后台服务」（`README.md:65`、`README_EN.md:45`）。“这个版本拦不了自动更新，更新后这个 App 会提醒你”（`Sources/Models.swift:191`、`README.md:93`）同样要窗口开着才成立。
- 本机实测：gui_running=false、auto_repatch=true、ever_protected=true，开机自动运行没开；11-24 装机时界面装前装后都没开（`handoffs/agent-cli-install-20261124.md:7-8`）。也就是说，本人现在微信手动升级后，补丁丢了，既不会自动补，也不会提醒，要等他自己想起来打开。
- 按代码看（没实测）：`UnrevokeAppDelegate` 没实现 `applicationShouldTerminateAfterLastWindowClosed`（`Sources/UnrevokeApp.swift:76-88`），SwiftUI 的 WindowGroup 默认关掉最后一个窗口也不退出，所以 ⌘W 之后 App 还在 Dock 里，看着像在跑，其实已经不守了。开机自动运行开着时，每次登录都会弹出主窗口，关掉就不守。

改成：
- 第一步不改样子，可以直接做：说实话。两处说明（`Sources/Models.swift:246`、`Sources/ProductBasics.swift:96`）都加上「WeChatUnrevoke 开着时」，例如「WeChatUnrevoke 开着时，每分钟看一次微信有没有更新……；关掉窗口就不再检查」。新文字走 `chapter l10n vendor --app unrevoke-mac --write` → `chapter l10n run --app unrevoke-mac`，在待译清单里填英文再导入，不手改 `.xcstrings`。
- 第二步由本人定（见“要本人定的”）：(a) 就到说实话为止；(b) 关了窗口也守。
- 选 (b) 的做法：
  - 把 `AppModel` 提到 App 这一级（`UnrevokeApp` 里持有或交给 `UnrevokeAppDelegate`，在 `applicationDidFinishLaunching` 里 `start()`），`ContentView` 改成接收这一份，`onDisappear` 不再 `stop()`。
  - 接共享的 `MenuBarResident`（`Sources/AppLifecycleUI.swift:949-966`，共享副本，`vendor-lifecycle.py` 已在下发；接法见 `~/Dev/tools/dev/lib/tools/macapp/swift-shared/README.md:31` 和 `~/Apps/chapter/docs/PRD-product-basics.md:16`、`:20`）：关主窗只隐藏，菜单栏留一个图标，下拉里要有「退出」，委托的 `applicationShouldTerminateAfterLastWindowClosed` 返回 false。已接的先例：`~/Apps/clip/mac/Sources/ClipbookApp.swift`、`~/Apps/tally/Sources/ProductBasics.swift`、`~/Apps/ipsafer/Sources/ClaudeGuardApp.swift`；开机自动运行时不弹窗口，照这几款的做法。
  - 不常驻的另一条路是 launchd 盯 `/Applications/WeChat.app/Contents/Info.plist`、一变就跑命令。盘点里说“命令行已经带同样的三条前提”不准：`unrevoke patch` 微信开着时拒绝（75）、要密码不带 `--sudo` 时拒绝（77），但不看 autoRepatch 和 everProtected（`cli/main.swift` 写命令里没有这两项的判断，只在 `:1049-1063` 改 everProtected），也发不了系统通知。走这条要先给命令加一个“自动”模式，还要借 App 发通知，比接 `MenuBarResident` 费事。
  - 选 (b) 要改公开 README 的「关窗即停，无常驻后台服务」（`README.md:65`、`README_EN.md:45`）和资源占用的测量说明，菜单栏图标在样板里画给本人看。

共享模块：选 (b) 用 `MenuBarResident`；(a) 不用。
工作量：说实话 小；(b) 中。

### 2. 补丁已生效时切换防撤回方式不生效，界面不说

根 2（他要能核对、界面显示真实状态）· **中**（盘点原定“高”；这是一次性的偏好，本人现在没存过方式、生效的是保留提示，没踩到，消息也不会丢，降为中）· 主窗口、设置窗

现在：
- 主窗口在 protected / antiRevokeOnly 时照样显示方式选择器（`Sources/ContentView.swift:184-189`）。切到「静默」只是写了偏好（`Sources/ViewModel.swift:32-34`），主按钮仍然只有「重新检查」（`Sources/ContentView.swift:119-120`），选择器下面的说明却换成了静默那句（`:206-207`），看着像改好了。真正生效的方式只在默认收起的详情里写着「已应用 · 保留提示」（`:245-249`）。
- 设置窗的「防撤回方式」弹出菜单一样只写偏好（`Sources/ProductBasics.swift:79`），显示的是存下的偏好（`:64-65`），不是生效的那种。
- 命令行也一样：已生效时 `unrevoke patch --variant silent` 返回 already_protected、退出 0（`cli/main.swift:970-973`，帮助在 `:810-811`）。
- 要等下次微信更新触发自动重打，才不声不响换成新方式（`Sources/ViewModel.swift:250`）。

改成：
- 选中的方式和 `status.activeVariant`（`Sources/Models.swift:105-109`，就是“现在生效的方式”）不一样时，选择器下面明说「现在生效的是保留提示；改成静默要重打一次（微信会退出再打开，约几十秒）」，旁边一个按钮「改用静默」。设置窗的弹出菜单旁边也标出现在生效的是哪种。
- 引擎先行：给 `unrevoke patch` 加“已生效但方式不同就换”的路径，在同一把写锁里做完（锁在 `cli/main.swift:955-961`），`--dry-run` 输出 before、after 和要跑的引擎命令。动手前先查引擎能不能一次写过去：引擎注释说 keeptip 的 expected 容许 silent 已在（`~/Apps/vendor/WeChatTweak/Sources/WeChatTweak/Command.swift:286-292`），反方向没查；能一次写就只重签一次，不能就先 restore 再 patch、重签两次。界面按钮走 `AppModel` 里和 `protectNow` 同一套确认、退出、重开微信的流程。这次只在手写的 `patch` 上加参数，不顺手迁到共享命令登记（见第 11 条）。
- 不加按钮的话，至少把说明改成实话（这一半不改样子，可以直接改）。

共享模块：无。
工作量：中。改了操作，先进样板。

### 3. 找不到微信或第一次体检出错时，“复制诊断报告”点了没反应

功能“办完说结果”；根 1 · **中** · 主窗口页脚

现在：找不到微信时 `status` 置 nil（`Sources/ViewModel.swift:207-210`）；第一次体检就出错时 `status` 一直是 nil（`:224-227`）。这时 `diagnosticsReport` 直接返回 nil（`:469-470`），`copyReport` 不声不响 return（`:505-506`）。按钮只在忙时禁用（`Sources/ContentView.swift:310`、`:318`），所以最需要诊断报告的时候，点了既没复制也没提示。

改成：`status` 为 nil 也出一份报告：App 版本、目标微信路径（`Engine.weChatPath`）、`errorMessage`、`Engine.activeConfigSummary(build: nil)`、`configRefresh`、last engine log、last write error、write history error；复制后照常提示「已复制」。

共享模块：无。工作量：小。不改样子，可以直接改。

### 4. （补）找不到微信或体检出错时，状态卡一直写“正在处理…”，也没有去下载的按钮

根 2（界面显示真实状态）、根 1 · **低** · 主窗口状态卡

现在：状态卡 `look` 的 `.none` 分支是沙漏加「正在处理…」、副标题为空（`Sources/ContentView.swift:167-168`）。这个分支同时用于“第一次体检还没回来”和“没找到微信 / 体检出错”。后两种情况下卡上一直写正在处理，下面错误框却说「在 /Applications 里没找到 WeChat.app。请先从 mac.weixin.qq.com 装上微信。」（`Sources/Models.swift:181`），两句打架；主按钮是「重新检查」（`Sources/ContentView.swift:127-129`），「下载微信」只给 brokenBundle / mixed（`:121-126`）；详情点开是空的（`:235`）。

改成：只有第一次体检真在跑时才显示沙漏。`status` 为 nil 且有 `errorMessage` 时换一张卡：没找到微信 → 标题「没找到微信」，主按钮「下载微信」（同 `:122-124` 那个链接），次按钮「重新检查」；体检出错 → 标题写没查成，主按钮「重新检查」。

共享模块：无。工作量：小。卡片样子变了，进样板。

### 5. 补丁被抹掉的通知不能直接办

根 1（办一件要点几下）· **低** · 系统通知、主窗口

现在：通知只有一句话（`Sources/ViewModel.swift:257-259`、`:539-545`），没有动作按钮，也没设通知代理（源码里没有 `UNUserNotificationCenterDelegate`、`UNNotificationAction`、`categoryIdentifier`）。文字说「打开 WeChatUnrevoke 点一下就能装回来」（`Sources/Models.swift:249`），可微信在跑时实际是切到窗口、点「开启防撤回」、再在确认框点「退出微信并继续」，共 3 下（`Sources/ViewModel.swift:267-287`）。另外，按第 1 条，窗口关着时这条通知根本不会发。

改成：通知带一个按钮「退出微信并补回」（`UNNotificationCategory` 加代理），点了走 `protectNow` 同一条路：等于本人当面点了按钮、同意退出微信；要密码时仍弹系统授权框。点通知本身时把窗口带到前台。通知文字改成和实际下数一致。

共享模块：无。工作量：中。和第 1 条一起做才有意义。

### 6. 回车按不动蓝色主按钮（已做 11-27，见 apple-gestures-20261127.md；11-28 补：按住回车的连发进不了确认框，同文件“补四件”一节）

根 6（蓝色默认键就是回车）；功能“键盘能走完” · **低** · 主窗口

现在：这页最像系统设置里的「软件更新」：一张状态块，一个蓝色主按钮。主按钮画成 `.borderedProminent`（`Sources/ContentView.swift:114-129`），但没加 `.keyboardShortcut(.defaultAction)`，按回车没反应。产品源码里没有 `keyboardShortcut`、`onKeyPress`、`onDrop`、`contextMenu`；唯一的键是共享 `AppShortcuts` 的 ⌘R「重新检查」（`Sources/ProductBasics.swift:36-38`、`:68`），⌘, 是共享设置。空格预览、⌫、⌘A、⌘F、拖放、双击在这页没有对象可用，不算缺。

改成：给当下唯一的主按钮（开启防撤回 / 补齐 / 下载微信 / 未收录时的重新检查）加 `.keyboardShortcut(.defaultAction)`。注意：微信没开时「开启防撤回」不弹确认框、直接开始写（`Sources/ViewModel.swift:270` 只在微信开着时确认），回车也一样直接开始；这和点按钮一样，写错了有「还原微信」，可以接受。「还原微信」不是主按钮，不挂回车。

共享模块：无。工作量：小。不改样子，可以直接改。

### 7. 开机自动运行不在设置里；开关不读回系统状态（后半条为补）（已做 11-27，见 apple-gestures-20261127.md；11-28 补：设置窗回到前台重读、读回好了清掉旧原因、命令行 notFound 当没开，同文件“补四件”一节）

功能“设置和语言”；根 6、根 2 · **低** · 设置窗、主窗口

现在：
- 「开机自动运行」只在主窗口（`Sources/ContentView.swift:302`），⌘, 设置里产品自己的两组（`Sources/ProductBasics.swift:92-101`）没有它；而「防撤回方式」「更新后自动重打」两处都有。
- （补）`applyLaunchAtLogin`（`Sources/ViewModel.swift:522-533`）register 成功后不再读状态。系统要本人在「登录项」里允许（requiresApproval）时，开关显示开着，实际没生效，也不提示。命令行那边写完会读回，并把 requiresApproval 单独报出来给下一步（`Sources/AppCommandMode.swift:65-72`、`:138-146`）。

改成：在 `ProductSettings.groups()` 的「微信保护偏好」组加一行「开机自动运行」，用同一个 `SMAppService.mainApp`，和主窗口的开关互相跟着（同 `unrevokePreferencesChanged` 通知）。写完读回：requiresApproval 时开关下写「还要在系统设置 → 通用 → 登录项里允许 WeChatUnrevoke」，旁边一个按钮打开那一页（`SMAppService.openSystemSettingsLoginItems()`）。如果第 1 条选 (b)，开机自动运行就是“守着”的一部分，这一行和守护的说明放在一起。

共享模块：无（共享设置壳 `AppLifecycleUI` 的 `productGroups` 已在用）。工作量：小。不改样子，可以直接改。

### 8. 出事时详情不自动展开

好看·密（全正常收成一句，有事才展开）· **低** · 主窗口

现在：详情永远默认收起（`Sources/ContentView.swift:13`、`:215`）。部分保护、签名权限掉了、包坏了、写入被拒这些出事的时候，也要本人自己点开，才知道是哪一项不对。

改成：overall 不是 protected / antiRevokeOnly 时自动展开；本人这次手动收起后，本次运行里不再自动展开。

共享模块：无。工作量：小。不改样子，可以直接改。

### 9. （补）还原、移除第二个微信时连弹两个确认框

根 1（办一件要点几下）· **低** · 主窗口

现在：`restoreNow` 先弹「还原微信？」（`Sources/ViewModel.swift:292`），微信在跑再弹「微信正在运行……退出微信并继续」（`:293-299`）：点「还原微信」1 + 确认 1 + 退出微信 1，共 3 下。`removeSecondWeChat` 一样：先确认移除（`:411-412`），副本在跑再确认退出（`:413` → `:431`）。

改成：要退出时合成一个确认框，写清全部后果，例如「还原微信？会先退出微信，还原完重新打开。防撤回会失效，微信的自动更新会恢复。」，按钮「退出微信并还原」，2 下。写之前那次体检照旧（`Sources/ViewModel.swift:326-328` 微信还在跑就拒绝写）。移除第二个微信同样合并。

共享模块：无。工作量：小。只改确认框文字和流程，页面不变；新文字走 l10n 流水线。

### 10. 状态配色不合规矩

根 3；好看·颜色有固定的意思（好坏只用绿、橙、红、灰，红只给出错）、淡色整块不描边 · **低** · 主窗口

现在：「还没打补丁」的状态卡用 `.accentColor` 蓝（`Sources/ContentView.swift:156`），不在绿、橙、红、灰里。出错框（写入被拒、体检报错、补丁库联网失败，调用处 `:53-56`）用橙（`:174`、`:179`），和「部分保护」「版本未收录」「字节对不上」的橙分不开。状态卡除了淡色底还描了一圈边（`:101-102`）；卡片标题用的是默认文字色（`:90`），不是同色系的深色。

改成：状态色只留四种：已生效绿；部分保护、未收录、字节对不上橙；包坏了和出错红；等待中灰。「还没打补丁」用灰还是橙，在样板里并排给本人挑。出错框改成红色淡底。去掉 `strokeBorder`，只留淡色底，标题用同色系深色。

共享模块：没有现成的状态色共享模块；淡色取值照 `~/Apps/tally/Sources/Views/DesignSystem.swift` 或 Docket `Sources/Views.swift` 的 `BlockConfig.tally`（owner-standard.md:103）。工作量：小。进样板。

### 11. 命令行是手写的，没接共享命令登记

根 5（做过一次的做成共用的）· **低** · 命令行 `unrevoke`（给 agent 用，不是界面）

现在：`cli/main.swift` 共 1435 行，分发、帮助、`--json` 结构、退出码都是自己写的（辅助函数在 `:30-216`，分发在 `:1424-1433`）。`build.sh:16` 只下发 `--cli --shortcuts`，没接共享的命令登记。`project.yaml:87-167` 里 39 项界面功能对照是手抄的。命令本身是全的：2026-11-24 agent_cli 验收 passed（`handoffs/agent-cli-install-20261124.md:10`）。

改成：等下次要加一批命令时，改用共享 `AppCommands.swift` 声明（`build.sh` 的 `vendor-lifecycle.py` 加 `--commands`），已有的 patch、restore、second 用 `Mount` 原样挂进去；功能清单用 `agent_cli_manifest.py --adopt` 生成。第 2 条只加一个参数，不算“一批”，不在那一轮迁移。本仓是公开仓，推送前照旧跑 `scripts/accept/public_boundary.py`。

共享模块：`AppCommands.swift`（swift-shared，`vendor-lifecycle.py --commands`）。工作量：大。不影响本人日常，排最后。

## 已经对的

- 主按钮永远只有一个，文字就是下一步要发生的事，放在状态卡上一下办完：系统先替他挑好要做什么（`Sources/ContentView.swift:4-9`、`:105-142`）。
- 自动重打有三条前提（不用密码、微信没开、之前确实打过），够不着只发通知，不背着人弹授权框或强退微信（`Sources/ViewModel.swift:231-261`）。
- 每次写入后无条件重新体检一次，界面显示的是真实状态（`Sources/ViewModel.swift:314-353`）。
- 能撤销：「还原微信」就是开启的反操作（`Sources/ContentView.swift:312-314`、`Sources/ViewModel.swift:289-310`）；移除第二个微信是移进废纸篓并提示「聊天记录已保留」（`Sources/ViewModel.swift:409-421`）。
- 全量可核对：详情 11 行，外加完整诊断报告（`Sources/ContentView.swift:234-263`、`Sources/ViewModel.swift:469-503`）；详情值可选中复制（`:221`）。
- 正常时收成一句：已生效时状态卡只写一句话加版本号（`Sources/ContentView.swift:83-103`）；状态卡是淡色整块底（`:101`，0.08 透明度）。
- 一页看全、没有页签、单窗口，去掉了「新建窗口」（`Sources/UnrevokeApp.swift:93-101`）。
- ⌘, 设置与界面语言用的是共享壳：语言排第一组，产品只往里放两组，没有手写 ⌘,（`Sources/AppLifecycleUI.swift:443-470`、`Sources/ProductBasics.swift:50-61`、`:92-101`）。共享副本 AppLifecycle、AppLifecycleUI、AppLifecycleCLI、AppConfiguration、AppShortcuts、LaneSignal 与 swift-shared 原版逐字节一致（2026-11-26 cmp 核过），由 `build.sh:16` 的 `vendor-lifecycle.py` 下发。
- ⌘R「重新检查」放在共享「操作」菜单，可改键，冲突和保留键会被拒（`Sources/ProductBasics.swift:29-38`、`:63-74`，自测在 `:178-184`）。
- 每个动作都有命令：命令行 `unrevoke` 覆盖 39 项界面功能，2026-11-24 agent_cli 验收 passed（`project.yaml:87-167`、`handoffs/agent-cli-install-20261124.md:10`）；读命令带 `--json`；界面开着且目标是同一份微信时命令拒绝写，避免和自动重打抢同一个包（`cli/main.swift:989`）。
- 轻：原生 SwiftUI；定时检查先比 5 个路径的文件指纹，包没变就不起引擎（`Sources/ViewModel.swift:127-145`）。README 里的空闲内存 29.4 MB、CPU 0% 是 v1.0.13 的历史实测（`README.md:56-63` 自己写明了“新版待测”），不代表当前 1.0.18。
- 对外的事逐条问：这款不往外发任何消息；退出微信、还原这类动作每次都先确认（`Sources/ViewModel.swift:270-277`、`:292-300`）。
- 中文名和英文名都在：display_name 为「WeChatUnrevoke · 微信防撤回」（`project.yaml:4`）；界面中英两套（`Localizable.xcstrings`）。

## 先做哪一步

- **要先出样板。** 第 1 条的 (b)、第 2 条、第 4 条、第 10 条会改样子或操作，先出一页能点的主窗口 HTML 样板给本人定（亮色、满宽），他定之前不改这几处。样板里要有：
  - 状态卡各状态并排：已生效（保留提示）、已生效但选了静默（带「改用静默」按钮和实话说明）、还没打补丁（灰、橙两版）、部分保护、版本未收录、签名权限掉了、没找到微信、体检出错；出错框红色淡底、去掉描边；
  - 守护两版：(a) 只改说明；(b) 菜单栏图标加下拉（下拉里有「退出」）；
  - 能点：切状态、切方式、点主按钮弹出确认框文字（含第 9 条合并后的确认框）、回车触发主按钮。
  - 数据由一个脚本从只读命令现取：`unrevoke doctor --json`、`unrevoke settings --json`、`unrevoke second status --json`、`unrevoke versions --json`。本仓是公开仓，数据里有本机路径（如 `/Users/tianli/Applications/WeChat2.app`），数据文件写在不入库的地方（`build.noindex/` 已在 `.git/info/exclude` 里），样板页放 `docs/`，推送前跑 `scripts/accept/public_boundary.py`。
  - 自己先用无头 Chrome 把每个状态、每个按钮点一遍，没有报错再给本人。
- **不用等样板、可以直接改的**：第 3 条（复制诊断报告）、第 6 条（回车）、第 7 条（开机自动运行进设置并读回）、第 8 条（详情自动展开）、第 9 条（合并确认框）、第 1 条的“说实话”文案、第 2 条的“说明改成实话”。新文字走 `chapter l10n vendor --app unrevoke-mac --write` → `chapter l10n run --app unrevoke-mac`（停在 needs_translation 时在 `perf/acceptance/l10n/todo-en.json` 填英文，再按它给的 `chapter l10n strings … --import … --write` 导入），然后 `chapter sop run --app unrevoke-mac --test-only --now`；本机装用 `scripts/install-local.py`；本人没说发就不发版。
- **引擎要先补的命令**：第 2 条的“已生效但方式不同就换”（`unrevoke patch`，带 `--dry-run` 的 before/after），界面再调同一条。第 1 条只有选 launchd 那条路才要给命令加“自动”模式；选 `MenuBarResident` 不用新命令。
- **第一步具体做什么**：写取数脚本和主窗口样板页（上面列的各状态、两版守护、两版“还没打补丁”配色），无头浏览器点一遍后给本人看；同一轮先把第 3、6、7、8 条直接改掉。

## 登记

没有做事的列表页，在 `project.yaml` 的 `sop:` 下写：

```yaml
sop:
  interaction: {not_applicable: 只有一个状态窗口（一份微信加一份可选的第二个微信），主按钮在状态卡上一下办完；没有十条以上要逐条定的列表，设置窗用的是共享的}
```

## 要本人定的

1. 守护方式：(a) 只把开关说明改成实话（要开着 WeChatUnrevoke 才守）；还是 (b) 关了窗口也守，代价是菜单栏多一个常驻图标（或者走 launchd，更费事），并且要改公开 README 里「关窗即停，无常驻后台服务」的说法。
2. 「还没打补丁」的状态卡用灰还是橙（样板里两版并排）。
3. 防撤回方式已生效时：加「改用静默 / 改用保留提示」按钮（会退出微信、重签一到两次，几十秒）；还是只把说明改成实话、不给按钮。

## 没查到的

- 键位全部只看了源码，没在真窗口里按过（硬约束：不启动 App）。
- 确认框（NSAlert）的取消按钮标题是本地化的「取消」（`Sources/Models.swift:210`），中文界面下按 Esc 能不能取消没实测；不行的话给第二个按钮显式设 Esc。
- 没设通知代理时，点通知能不能把窗口带到前台、App 在前台时横幅显不显示，没实测。
- ⌘W 关窗后 App 留在 Dock 里、开机自动运行时弹窗口，是按 SwiftUI WindowGroup 的默认行为推的，没实测。
- `unrevoke login status --json` 在本机（2026-11-26）返回 ok=false、status=notFound、error=service_unavailable、退出 1；界面那边同一状态显示为“关”（`Sources/ViewModel.swift:76` 只认 `.enabled`）。没查是 `SMAppService.mainApp` 从没登记过时就报 notFound，还是这份装机的登录项服务真有问题；如果是前者，命令行把正常的“没开”报成了错误，agent 读回会失败。（11-28 已改：按前者处理，命令行和界面一样把 notFound 当“没开”，`login status` 退出 0，`login on` 照常登记；只有 unknown 才算读不到。）
- 本人现在没开界面（gui_running=false，11-24 装机前后都没开），没查到是有意靠手动打开，还是忘了开。
- 引擎能不能在保留提示已生效时直接写成静默、只重签一次（`~/Apps/vendor/WeChatTweak/config.json` 各版本的 expected 列表）没查。
- 11-11 的交接（`handoffs/second-wechat-20261111.md:27`）说本机有 9 月手工做的 WeChat2（4.1.13，一直在用）；今天 `unrevoke second status --json` 为 exists=false，没查是谁、什么时候移走的。
- 这是公开产品：改了界面会影响 README 截图（`README.md:23` 的 `docs/screenshots/main-zh.png`）和导览绑定（`docs/demo/current-guide.json` 的 `reused_for`）；发版时要重录导览，或在 `not_covered` 里如实写上。
