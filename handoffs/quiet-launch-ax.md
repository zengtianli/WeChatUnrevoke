# 静默启动与控件名称

旧隔离副本 PID 81658 在正确的日志子系统写出了 `lane-quiet accessory`，90 秒内一直没有 `lane-ready`。此前只有性能测量入口在体检后通知就绪。普通静默入口现在使用主窗口的真实内容，在首次只读体检返回后通知就绪。

候选 1.0.18 (185) 在 2.217 秒发出就绪日志，离屏生成了可读的 1240 × 1440 首屏。验收回执 `build/accept/quiet-doctor.json` 记录窗口未上屏、未取得焦点、进程类型为 UIElement。截图在 `build/accept/quiet-doctor.png`。

主窗口的防撤回方式选择器和详情折叠控件有了稳定标识。设置页的五个选择器或开关沿用对应行的本地化标题作为辅助功能名称。

控件审计等待解锁。此次候选的 `ax_names` 返回 deferred（75），尚无控件数量或缺名清单。解锁后由原队列在本仓执行：

```sh
~/Dev/.venv/bin/python ~/Apps/chapter/engine/app_sop.py accept --app unrevoke-mac --check ax_names --json
```

若报告缺名控件，按报告的位置补标识或本地化名称，再运行同一命令，直到状态为 passed。

## 结项（会话落地核对）

- 12-03 09:47 Chapter 重检 `ax_names` passed：1 个窗口、10 个可操作控件都有标识或名字，回执 `perf/acceptance/ax_names.json`。上面“等待解锁”一段已过。
