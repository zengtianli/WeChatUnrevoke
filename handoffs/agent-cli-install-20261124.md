# 2026-11-24 命令行补齐后的本机装机与窗口跟随核验

接 d338f63（命令行补齐界面漏项）。那一轮只改了源码，没装机，Chapter 的 agent_cli 验收是 unchecked。

## 做了什么

- 装前 `unrevoke doctor`：`overall = protected`（keeptip 与拦截更新都在），界面没在运行，装机不会触发自动重打。
- `scripts/install-local.py` 本机快装：1.0.17 (163) → 1.0.18 (167)。引擎沿用已装的那份，装前装后 SHA-256 相同；封印 strict 通过；
  `~/.local/bin/unrevoke` 指向新包。界面装前没开，装后也没有打开。没有运行 patch、restore，微信没有退出。
- `chapter sop accept --app unrevoke-mac --check agent_cli`：passed（39 项：命令 33、只在窗口 6、暂缺 0）。
- 装后再 `unrevoke doctor`：仍是 protected。

## “窗口开着时，命令改了设置，窗口跟着变”

现有手段核不了这一条：`--ui-self-test` 的主窗口不接偏好通知（`automaticallyStart: false`），`--product-basics-self-test`
不挂跟随也不跑外部命令，静默副本读的是产品真实偏好域且窗口状态从外面读不到；原有的
`test_settings_set_reaches_the_running_window` 用替身 `onChange` 只证明通知送到。

所以补了一条自动测试 `tests/test_dispatcher.py::test_open_windows_change_with_the_command`：

- 把 `Sources/` 全部源码原样编进一个一次性包（只去掉 `UnrevokeApp.swift` 的 `@main` 标记），由 AppKit 在启动时调用真实的
  `UnrevokeAppDelegate`，用设置窗自己的离屏构造建出设置窗，再按 WindowGroup 的方式建主窗口的 `ContentView` 与 `AppModel`。
  禁止激活、窗口不上屏（测试断言可见窗口数为 0）。
- 隔离：独立包名即独立偏好域，私有通知频道，目标微信、第二个微信、补丁库缓存都指向用例目录里不存在的位置，包里没有引擎，
  进程内拒绝联网。用例结束删偏好域并取消 LaunchServices 登记。
- 真命令（现编的 `cli/main.swift`）依次跑 `settings set variant silent`、`settings set auto-repatch off`、
  `shortcuts set shift-cmd-r --yes`、`shortcuts off --yes`，再全部改回；每一步读窗口进程报出的状态：设置窗的方式下拉、
  自动重打开关、快捷键开关与下拉、⌘R 菜单项的按键，以及主窗口 `AppModel` 的 `variant`、`autoRepatch`。
- 反证（在源码的临时副本上各切一刀，不动本仓）：去掉 `AppLifecycleCLI.follow(configuration)`、去掉 `onChange` 里的
  `settings.refresh()`、去掉 `model.reloadPortablePreferences()`，三种都让这条测试失败，且失败在对应的那一半。

`PYTHON=… bash tests/run.sh`：Python 137 项与全部 Swift 回归通过。

## 没做、没测

- 没有在装好的 `/Applications` 那份上开着真窗口改真实偏好看一遍：那要写产品的真实偏好域。接线由上面的测试钉在当前源码上，
  装机包是同一份源码构建的。
- 没有重跑 functionality、recovery、privacy、product_basics、native_ui 这几项验收；它们的回执仍是装机前的。
- 不发版、不公证、不更新任何渠道，公开发行不变。本轮只本地提交，没有推送。
