# WeChatUnrevoke · 微信防撤回：当前进度

2026-12-22 以前的逐次记录整份在 [archive/current-至20261222.md](archive/current-至20261222.md)，查某次改动的经过、验证和回执去那里搜日期或提交号。公开仓，只本地提交，推送按公开仓规矩走。

## 现状（2026-12-23 核）

- 本机装机 1.0.18 (198)，公开版 1.0.18 (164)，没发新版（发版要本人说）。
- 测试和功能验收 12-22 转绿：根因是队列工人被系统按后台优先级限速，不是产品问题，现在用 `taskpolicy -a nice -n 10` 跑。
- 12-23 补丁库收录官网 4.2.1 新构建 270692 并推上 WeChatTweak（`9585078`），本机联网刷新到 58 条、体检 `protected`；1.0.18 自带引擎在新版副本上回合通过。App 没发版，GitHub 上没回复。
- GitHub 反馈 12-13 收尾：补丁库已收录官网 270690，#1、#15、#16 三条回复已发，等对方确认（[issues-20261213.md](issues-20261213.md)）。
- 导入：配置的多形态导入（文件夹、ZIP / RAR / 7z、原始偏好、设置窗拖放和确认）12-04 已提交 `046c43f`。

## 没做完的

- **导入逐种读回没验完**，项目登记里 `sop.shareable.import` 也还写着“缺文件夹、RAR、7z……”，要跑过下面第 1 步再改登记。
- **性能**还是 10-11 按 1.0.13 测的；12-22 重测被跳过，因为装机不是当前源码出的（引擎补丁库、文案、源码都改过）。
- 演示素材 12-04 录制后界面又改过 1 次，要看是否重录。
- Intel 没有真机验过；没有用真实聊天验过。
- 界面这块按本人标准没做的，见文末。

## 怎么接着做

1. 导入：`python3 tests/import_forms.py --app "$PWD/build/candidate/WeChatUnrevoke.app"`，再 `chapter sop accept --app unrevoke-mac --check product_basics --check localization --json`。
2. 装新版：`~/Dev/.venv/bin/python scripts/install-local.py`，再 `chapter sop verify-build-receipt --app unrevoke-mac --artifact /Applications/WeChatUnrevoke.app --json`、`chapter sop accept --app unrevoke-mac --check installed_icon --json`。
3. 性能：`chapter sop run --app unrevoke-mac --stage perf --offline --json`。

**手工对微信副本跑引擎必须带 `WECHATTWEAK_KEEP_PRIVACY_GRANTS=1`**，否则会清掉真微信的录屏、麦克风、摄像头授权（副本和真微信同包名）。测试一律对临时目录里的微信副本做，不碰真的。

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
