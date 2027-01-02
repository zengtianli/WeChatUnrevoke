import Foundation
import AppKit
import SwiftUI
import UserNotifications

// =============================================================================
// AppModel — 全部状态与流程
//
// 三条铁律：
//  1. 判决不在这里算。`status.overall` 来自引擎，这里只渲染和分派动作。
//  2. 任何会写微信的动作，前提条件（微信没在跑 / 要不要密码）都由**这一次**的
//     doctor 结果决定，不用上一次缓存的 —— 用户可能刚把微信打开。
//  3. 自动重打只在「不需要密码、微信没开、而且用户之前确实打过」时发生。
//     够不着这三条就只发通知，绝不背着人弹授权框。
// =============================================================================

@MainActor
final class AppModel: ObservableObject {
    /// The app's one model: the main window and the menu bar icon show and drive the same state.
    static let shared = AppModel()
    /// What keeps the background checks going. They run while at least one of these is there.
    /// `login`: started by the system at login, which opens no window; holds the checks until a window takes over.
    enum Watcher: Hashable { case window, menuBar, login }
    @Published private(set) var watchers: Set<Watcher> = []
    /// The menu bar icon is there, so closing the main window does not stop the checks.
    var outlivesWindow: Bool { watchers.contains(.menuBar) }
    /// The one-minute check is scheduled.
    var isWatching: Bool { timer != nil }
    enum CheckIssue { case missingWeChat, failed }
    @Published private(set) var status: DoctorStatus?
    @Published private(set) var checkIssue: CheckIssue?
    @Published private(set) var isBusy = false
    @Published private(set) var busyMessage = ""
    @Published private(set) var lastLog = ""
    @Published private(set) var writeHistoryError: String?
    /// 最近一次拉补丁库的结果；nil = 本次运行还没拉过。
    @Published private(set) var configRefresh: ConfigRefresh?
    @Published private(set) var updatingConfig = false
    /// 第二个微信的现状；每次体检后与写动作后重读。
    @Published private(set) var second = SecondWeChat(path: Engine.secondWeChatPath, exists: false)
    @Published var errorMessage: String?
    @Published var toast: String?
    @Published var variant: PatchVariant {
        didSet { defaults.set(variant.rawValue, forKey: Keys.variant) }
    }
    @Published var autoRepatch: Bool {
        didSet {
            defaults.set(autoRepatch, forKey: Keys.autoRepatch)
            if autoRepatch && !restoringPreferences { Task { await requestNotificationPermission() } }
        }
    }

    private let engine = Engine()
    private let defaults = UserDefaults.standard
    private let readOnly: Bool
    private let writeHistoryStore: WriteHistoryStore?
    private var restoringPreferences = false
    private let confirmAction: ((String, String, String) -> Bool)?
    private let openURL: (URL) -> Void
    private let notifications: SystemNotifications
    private let weChatIsOpen: @MainActor () -> Bool
    /// 最近一次申请授权或发提醒失败的原因，进诊断报告；nil = 没有失败记录。
    private(set) var notificationIssue: String?
    private var lastWriteError: String?
    private var automaticWriteBlocked = false
    private var writeGeneration = 0
    private var writeLock: WriteLock?
    private var timer: Timer?
    private var checkedFingerprint: String?
    private var lastFullCheck = Date.distantPast
    private var configTask: Task<ConfigRefresh, Never>?
    private var lastConfigAttempt: Date?
    private var observers: [NSObjectProtocol] = []
    private var quitCheck: Task<Void, Never>?

    private enum Keys {
        static let variant = "variant"
        static let autoRepatch = "autoRepatch"
        static let lastBuild = "lastBuild"
        /// 用户上一次成功打过补丁 —— 自动重打的前提，避免对「从没用过」的人自作主张。
        static let everProtected = "everProtected"
    }

    init(confirmAction: ((String, String, String) -> Bool)? = nil, readOnly: Bool = false,
         writeHistoryStore: WriteHistoryStore? = WriteHistoryStore.forProductBundle(),
         openURL: @escaping (URL) -> Void = { NSWorkspace.shared.open($0) },
         notifications: SystemNotifications = .live,
         weChatIsOpen: @escaping @MainActor () -> Bool = { !AppModel.weChatApps().isEmpty }) {
        self.confirmAction = confirmAction
        self.weChatIsOpen = weChatIsOpen
        self.notifications = notifications
        self.openURL = openURL
        self.readOnly = readOnly
        self.writeHistoryStore = readOnly ? nil : writeHistoryStore
        variant = readOnly ? .keeptip : PatchVariant(rawValue: defaults.string(forKey: Keys.variant) ?? "") ?? .keeptip
        autoRepatch = readOnly ? false : defaults.object(forKey: Keys.autoRepatch) as? Bool ?? true
        do {
            if let previous = try self.writeHistoryStore?.load() {
                lastLog = previous.lastEngineLog
                lastWriteError = previous.lastWriteError
                errorMessage = previous.lastWriteError
            }
        } catch {
            writeHistoryError = error.localizedDescription
        }
    }

    // MARK: - 生命周期

    /// Restoring a preference never carries authorization to patch this Mac or show a permission prompt.
    func reloadPortablePreferences() {
        guard !readOnly else { return }
        restoringPreferences = true
        defer { restoringPreferences = false }
        variant = PatchVariant(rawValue: defaults.string(forKey: Keys.variant) ?? "") ?? .keeptip
        autoRepatch = defaults.object(forKey: Keys.autoRepatch) as? Bool ?? true
    }

    func start(for watcher: Watcher = .window) {
        guard watchers.insert(watcher).inserted else { return }
        guard watchers.count == 1 else {
            if watcher == .window { watchers.remove(.login) }
            // 已经有人看着：不再起第二份定时器。打开主窗口时补一次体检；首次体检还没回来就不重复。
            if watcher == .window, status != nil || checkIssue != nil { Task { await refresh() } }
            return
        }
        // 先体检再联网：拉 config.json 最长要 15 秒，让界面先干等着那 15 秒
        // 是在拿一个「大多数时候没变化」的更新，换掉整个首屏。
        Task {
            await refresh()
            if await updateConfig() == .updated {
                toast = L.foot_configUpdated
                await refresh()
            }
        }
        // 微信起停会改变「能不能打补丁」，所以两个事件都要重新看一眼。
        let wc = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            observers.append(wc.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                guard app?.bundleIdentifier == Engine.wechatBundleID else { return }
                Task { @MainActor in
                    guard let self else { return }
                    self.quitCheck?.cancel()
                    guard name == NSWorkspace.didTerminateApplicationNotification else { return await self.refresh() }
                    self.quitCheck = Task { await self.checkAfterQuit() }
                }
            })
        }
        // 微信的更新是整包替换，没有事件可听，只能定时看。60s 足够——
        // 更新后用户总要重开微信，那一下也会触发上面的事件。
        // 每一跳只 stat 几个文件；包没变就不起引擎（见 periodicCheck）。
        timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            Task { @MainActor in await self?.periodicCheck() }
        }
        timer?.tolerance = 15
    }

    /// 定时检查：微信包的文件指纹与上次完整体检时一样，就跳过这一次。
    /// 一次 `doctor` 要起 codesign/csrutil 等子进程，实测约 1.4 秒、0.25 秒 CPU；
    /// stat 五个路径不到 1 毫秒。更新（整包替换）、打补丁/还原（改 dylib、重签）、
    /// 改属主或权限都会改变指纹；指纹覆盖不到的变化（系统授权、微信偏好）
    /// 靠每 30 分钟一次的完整体检兜底，用户也可以随时 ⌘R。
    func periodicCheck() async {
        // 停在「还没收录」时补丁库是唯一能让它变的东西：开着的 App 也要能等到服务端新增的版本。
        if status?.overall == .unsupportedBuild, configTask == nil,
           Date().timeIntervalSince(lastConfigAttempt ?? .distantPast) >= AppModel.configRetryInterval,
           await updateConfig() == .updated {
            await refresh()
            return
        }
        // 上次体检说「在跑」而微信主程序已经不在：那是还没退净的辅助进程，包没变也要重查，
        // 否则自动补回要等到 30 分钟兜底。微信真开着时照旧跳过，不必每分钟起一次引擎。
        let leftover = status?.running == true && !weChatIsOpen()
        if !leftover, let current = AppModel.bundleFingerprint(Engine.weChatPath), current == checkedFingerprint,
           Date().timeIntervalSince(lastFullCheck) < AppModel.fullCheckInterval {
            return
        }
        await refresh()
    }

    /// 微信主程序退出后，辅助进程还会活几秒，这时体检仍说「在跑」，不能补回。
    /// 所以隔几秒再查，直到引擎也认为退净了，或到时限为止（之后由 periodicCheck 接着看）。
    func checkAfterQuit(every interval: TimeInterval = 2.5, limit: TimeInterval = 30) async {
        let deadline = Date().addingTimeInterval(limit)
        await refresh()
        while status?.running == true, Date() < deadline {
            do { try await Task.sleep(nanoseconds: UInt64(interval * 1_000_000_000)) } catch { return }
            await refresh()
        }
    }

    static let fullCheckInterval: TimeInterval = 30 * 60
    static let configRetryInterval: TimeInterval = 30 * 60

    /// 拉线上补丁库。同一时间只拉一次，后到的直接等前一次的结果——
    /// 两份响应交错落盘，旧的可能盖掉新的。
    func updateConfig() async -> ConfigRefresh {
        if let running = configTask { return await running.value }
        let engine = engine
        let task = Task { await engine.refreshConfig() }
        configTask = task
        updatingConfig = true
        let result = await task.value
        configTask = nil
        updatingConfig = false
        lastConfigAttempt = Date()
        configRefresh = result
        return result
    }

    /// 「重新检查」。任何状态都先体检再拉补丁库，有新内容就用它再体检一次：没收录的版本等的是它（#12），
    /// 已支持的版本也会收到改进过的补丁（2027-01-02 #17），只体检就得重开 App 才拿得到。
    /// 没拉到或没变化，停在第一次体检的结果。正在写微信时不拉：写入和写后的体检要读同一份补丁库。
    func recheck() async {
        await refresh()
        guard !isBusy else { return }
        if await updateConfig() == .updated {
            toast = L.foot_configUpdated
            await refresh()
        }
    }

    /// 会随「更新 / 打补丁 / 还原 / 重签 / 改权限」变化的几个路径的 inode、大小、
    /// 修改与状态变更时间。包不存在返回 nil（交给 refresh 报「找不到微信」）。
    static func bundleFingerprint(_ appPath: String) -> String? {
        let parts = ["", "/Contents/Info.plist", "/Contents/MacOS/WeChat",
                     "/Contents/Resources/wechat.dylib", "/Contents/_CodeSignature/CodeResources"]
        var out: [String] = []
        for (index, part) in parts.enumerated() {
            var st = stat()
            guard stat(appPath + part, &st) == 0 else {
                if index == 0 { return nil }
                out.append("-")
                continue
            }
            out.append("\(st.st_ino):\(st.st_size):\(st.st_mode):\(st.st_uid):"
                + "\(st.st_mtimespec.tv_sec).\(st.st_mtimespec.tv_nsec):"
                + "\(st.st_ctimespec.tv_sec).\(st.st_ctimespec.tv_nsec)")
        }
        return out.joined(separator: "|")
    }

    /// 关窗口只撤掉窗口这一份；菜单栏图标还在，检查就照常跑。
    func stop(for watcher: Watcher = .window) {
        watchers.remove(watcher)
        guard watchers.isEmpty else { return }
        timer?.invalidate()
        timer = nil
        quitCheck?.cancel()
        observers.forEach(NSWorkspace.shared.notificationCenter.removeObserver)
        observers.removeAll()
    }

    // MARK: - 只读检查

    func refresh(duringWrite: Bool = false, reactToChanges: Bool = true) async {
        // Signing temporarily changes entitlements. Background checks must not
        // publish an intermediate bundle state or overwrite the final write check.
        guard !isBusy || duringWrite else { return }
        let generation = writeGeneration
        guard FileManager.default.fileExists(atPath: Engine.weChatPath) else {
            status = nil
            // Installed somewhere else is not missing: say where, and offer the check again instead of a download.
            let elsewhere = Engine.weChatElsewhere()
            checkIssue = elsewhere == nil ? .missingWeChat : .failed
            errorMessage = elsewhere.map(L.err_weChatElsewhere) ?? L.err_noWeChat
            return
        }
        // 指纹取在体检之前：体检期间包若又变了，下一跳会看到不同的指纹再查一次。
        let fingerprint = AppModel.bundleFingerprint(Engine.weChatPath)
        do {
            let fresh = try await engine.doctor()
            guard generation == writeGeneration, !isBusy || duringWrite else { return }
            checkedFingerprint = fingerprint
            lastFullCheck = Date()
            refreshSecond()
            let previous = status
            status = fresh
            checkIssue = nil
            errorMessage = lastWriteError
            if reactToChanges { await reactToChange(from: previous, to: fresh) }
        } catch {
            guard generation == writeGeneration, !isBusy || duringWrite else { return }
            checkIssue = .failed
            errorMessage = error.localizedDescription
        }
    }

    /// 版本变了、或补丁不在了 —— 决定是自己动手还是只提醒。
    private func reactToChange(from previous: DoctorStatus?, to fresh: DoctorStatus) async {
        guard !readOnly else { return }
        let knownBuild = defaults.string(forKey: Keys.lastBuild)
        if let build = fresh.build, build != knownBuild {
            defaults.set(build, forKey: Keys.lastBuild)
        }
        // 已经打上了 = 这人要这个功能，不管是谁打的。
        // 少了这一句，用命令行打过补丁再来装 GUI 的人（这个 fork 的现有用户基本都是）
        // everProtected 永远是 false，自动重打永远不触发，而且**一点声音都没有**。
        if fresh.overall == .protected || fresh.overall == .antiRevokeOnly {
            defaults.set(true, forKey: Keys.everProtected)
        }
        guard fresh.overall == .unprotected || fresh.overall == .partial else { return }
        guard autoRepatch, defaults.bool(forKey: Keys.everProtected), !isBusy, !automaticWriteBlocked else { return }

        // 够得着就自己打回去：不用密码、微信没开、补丁库认识这个版本。
        if !fresh.needsAdmin && !fresh.leavesOriginal && !fresh.running && fresh.configKnown {
            guard beginWrite(automatic: true) else {
                // 命令行正在写：这次不插手，下一跳定时检查再看结果。
                checkedFingerprint = nil
                return
            }
            defer { endWrite() }
            let succeeded = await write(action: "automaticPatch", message: L.flow_resigning) { current in
                guard !current.needsAdmin else { throw EngineError.launchFailed(L.det_admin) }
                return try await self.engine.patch(variant: current.onlyVariant ?? self.variant, admin: false)
            }
            if succeeded && (status?.overall == .protected || status?.overall == .antiRevokeOnly) {
                await notify(L.notif_repatched(fresh.build ?? "?"))
            } else {
                await notifyPatchNeeded(fresh)
            }
        } else if previous?.overall == .protected || previous?.overall == .antiRevokeOnly || knownBuild != fresh.build {
            // 够不着 —— 只说一声，绝不背着人弹授权框或强退微信。
            await notifyPatchNeeded(fresh)
        }
    }

    // MARK: - 主按钮（回车）

    /// The status card's one blue button. Its title is what happens next, and Return presses it.
    enum PrimaryAction: String {
        case protect, repair, downloadWeChat, recheck

        var title: String {
            switch self {
            case .protect: return L.btn_protect
            case .repair: return L.btn_repair
            case .downloadWeChat: return L.btn_reinstall
            case .recheck: return L.btn_recheck
            }
        }
    }

    static let weChatDownload = URL(string: "https://mac.weixin.qq.com")!

    /// nil: no button is the default right now (already protected, or a write is in progress).
    var primaryAction: PrimaryAction? {
        guard !isBusy else { return nil }
        if let checkIssue { return checkIssue == .missingWeChat ? .downloadWeChat : .recheck }
        switch status?.overall {
        case .unprotected: return .protect
        case .partial: return .repair
        case .brokenBundle, .mixed: return .downloadWeChat
        case .unsupportedBuild, .none: return .recheck
        case .protected, .antiRevokeOnly: return nil
        }
    }

    /// The patch database is being downloaded: "Check again" is shown but cannot be pressed yet.
    var primaryEnabled: Bool { primaryAction == .recheck ? !updatingConfig : primaryAction != nil }

    var detailsNeedAttention: Bool {
        if checkIssue != nil || errorMessage != nil { return true }
        guard let status else { return false }
        return ![.protected, .antiRevokeOnly].contains(status.overall) || !status.entitlementsOK
    }

    /// The one place a click on the blue button, the Return key and the menu bar item go through.
    /// A held-down Return (key repeat) presses nothing: one press, one action. `then` runs when the action is over.
    @discardableResult
    func pressPrimary(keyRepeat: Bool = false, then: (() -> Void)? = nil) -> PrimaryAction? {
        guard !keyRepeat, primaryEnabled, let action = primaryAction else { return nil }
        switch action {
        case .protect, .repair: Task { await protectNow(); then?() }
        case .downloadWeChat: openURL(AppModel.weChatDownload)
        case .recheck: Task { await recheck(); then?() }
        }
        return action
    }

    // MARK: - 写动作

    /// 打补丁。微信开着就先问再退，打完原样打开回去。
    /// 防撤回与拦截自动更新由引擎各自独立执行：拦不了更新不影响防撤回，结果看体检。
    func protectNow() async { await protectNow(notificationTarget: nil) }

    /// A notification is consent to quit only the exact build and path it described.
    /// Recheck before acting: old notifications can outlive upgrades or target changes.
    func reapplyFromNotification(_ target: ReapplyNotification.Target) async {
        guard !readOnly, !isBusy, target.path == Engine.weChatPath else { return }
        await refresh(reactToChanges: false)
        guard checkIssue == nil, target.path == Engine.weChatPath, status?.build == target.build,
              [.unprotected, .partial].contains(status?.overall) else { return }
        await protectNow(notificationTarget: target)
    }

    private func protectNow(notificationTarget: ReapplyNotification.Target?) async {
        guard !isBusy, !readOnly else { return }
        guard let current = status else { return }
        if current.running && notificationTarget == nil {
            guard confirm(title: L.flow_wechatRunning, body: L.flow_wechatRunningBody,
                          ok: L.btn_quitWeChatAndGo) else { return }
        }
        guard beginWrite() else { return }
        defer { endWrite() }
        if current.running {
            guard await quitWeChat() else {
                errorMessage = L.err_wechatStillRunning
                return
            }
        }
        let shouldReopen = current.running
        let succeeded = await write(action: "patch", message: L.flow_resigning) { fresh in
            if let target = notificationTarget {
                guard Engine.weChatPath == target.path, fresh.build == target.build,
                      [.unprotected, .partial].contains(fresh.overall) else {
                    throw EngineError.launchFailed(L.st_checkFailed)
                }
            }
            return try await self.engine.patch(variant: fresh.onlyVariant ?? self.variant, admin: fresh.needsAdmin)
        }
        if succeeded && (status?.overall == .protected || status?.overall == .antiRevokeOnly) {
            defaults.set(true, forKey: Keys.everProtected)
            if shouldReopen { await reopenWeChat() }
            toast = shouldReopen ? L.flow_doneProtect : nil
            requestNotificationPermissionIfGuarding()
        }
    }

    func restoreNow() async {
        guard !isBusy, !readOnly else { return }
        guard let current = status else { return }
        guard confirm(title: L.flow_restoreConfirm,
                      body: current.running ? L.flow_restoreRunningBody : (status?.keptOriginals.contains { $0.matchesInstalled } == true ? L.flow_restoreKeptBody : L.flow_restoreBody),
                      ok: current.running ? L.btn_quitAndRestore : L.btn_restore) else { return }
        guard beginWrite() else { return }
        defer { endWrite() }
        if current.running {
            guard await quitWeChat() else {
                errorMessage = L.err_wechatStillRunning
                return
            }
        }
        let shouldReopen = current.running
        // 动手之前就记下「不要了」：还原写回原始字节后还要重签几十秒，这中间应用没了，或还原后只剩
        // 拦截更新没退掉（partial），都不能让自动重打把补丁打回去。真没还原成（写后体检仍是
        // protected / antiRevokeOnly）时，reactToChange 会记回来。
        defaults.set(false, forKey: Keys.everProtected)
        let succeeded = await write(action: "restore", message: L.flow_resigning) { fresh in
            try await self.engine.restore(admin: fresh.needsAdmin)
        }
        if succeeded && status?.overall == .unprotected {
            if shouldReopen { await reopenWeChat() }
            toast = L.flow_doneRestore
        }
    }

    /// 占住忙区间。用户确认之后马上占，一直占到写完、复查、重新打开微信为止：
    /// 等微信退出的那十几秒若不占，微信的退出事件会让后台自动重打抢先写，用户点的那次反而被丢掉。
    /// 应用自己的退出和更新安装也按这一段等（WriteActivity）。
    /// 写锁与命令行共用；命令行正在写就不开始，手动操作给出说明，后台的 `automatic` 不出声。
    private func beginWrite(automatic: Bool = false) -> Bool {
        guard !isBusy else { return false }
        guard let lock = WriteLock.acquire() else {
            if !automatic { errorMessage = L.err_cliWriting }
            return false
        }
        writeLock = lock
        isBusy = true
        WriteActivity.shared.begin()
        writeGeneration += 1
        busyMessage = L.flow_working
        return true
    }

    private func endWrite() {
        writeLock = nil
        isBusy = false
        busyMessage = ""
        WriteActivity.shared.end()   // 最后：等着的退出会在这里接着走
    }

    /// 在 beginWrite / endWrite 之间跑一个写动作：执行 → 无论成败都重新体检一次。
    /// 「重新体检」不能省：失败也可能已经写了一半，界面必须显示真实状态而不是我以为的状态。
    private func write(action: String, message: String, _ body: @escaping (DoctorStatus) async throws -> String) async -> Bool {
        busyMessage = message
        lastWriteError = nil
        automaticWriteBlocked = false
        errorMessage = nil
        lastLog = ""
        var succeeded = false
        do {
            let fresh = try await engine.doctor()
            status = fresh
            guard !fresh.running else { throw EngineError.launchFailed(L.err_wechatStillRunning) }
            lastLog = try await body(fresh)
            succeeded = true
        } catch {
            lastLog = (error as? EngineError)?.diagnosticOutput ?? error.localizedDescription
            switch error {
            case EngineError.writePermissionDenied, EngineError.writeBlocked:
                // Do not retry a denied write on every background check. The
                // user can retry explicitly after correcting permissions.
                automaticWriteBlocked = true
            default: break
            }
            lastWriteError = error.localizedDescription
            errorMessage = lastWriteError
        }
        await refresh(duringWrite: true)
        // Persist the same raw output and write error as the diagnostic report. A failed
        // history save must never replace the engine's result or skip the final doctor.
        do {
            try writeHistoryStore?.save(WriteHistoryRecord(
                action: action, succeeded: succeeded, lastEngineLog: lastLog,
                lastWriteError: lastWriteError, overall: status?.overall.rawValue))
            writeHistoryError = nil
        } catch {
            writeHistoryError = error.localizedDescription
        }
        return succeeded
    }

    // MARK: - 第二个微信

    func refreshSecond() {
        var fresh = Engine.secondWeChat()
        fresh.running = !secondRunningApps().isEmpty
        if fresh != second { second = fresh }
    }

    /// 主微信的判决允许做副本吗：副本要能关掉更新器才留得住，引擎做不到时会拒绝，这里提前把按钮收起来。
    var canMakeSecond: Bool {
        guard let status else { return false }
        switch status.overall {
        case .brokenBundle, .mixed: return false
        case .unsupportedBuild: return status.installChannel == "appStore"
        default: return true
        }
    }

    /// 同一个微信能直接再开一个（引擎报告单实例检查已解除）。补丁库没有这个版本的点时不出现。
    var canOpenAnother: Bool { status?.multiInstance == "patched" }

    /// 再开一个主微信的进程，两边共用数据文件夹；先说清要登另一个账号。
    func openAnotherWeChat() {
        guard !isBusy, !readOnly, canOpenAnother,
              confirm(title: L.flow_anotherConfirm, body: L.flow_anotherBody, ok: L.btn_openAnother) else { return }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: Engine.weChatPath), configuration: configuration)
    }

    /// 副本落后于主微信（微信升级过）。
    var secondOutdated: Bool {
        guard second.exists, let main = status?.build, let copy = second.build else { return false }
        return main != copy
    }

    /// 创建，或按主微信当前版本重做。主微信只读、可以开着；副本在跑就先问再退。
    func makeSecondWeChat() async {
        guard !isBusy, !readOnly, canMakeSecond else { return }
        refreshSecond()
        if !second.exists {
            guard confirm(title: L.flow_secondCreateConfirm, body: L.flow_secondCreateBody(second.path),
                          ok: L.btn_secondCreate) else { return }
        }
        guard beginWrite() else { return }
        defer { endWrite() }
        guard await quitSecondIfRunning() else { return }
        busyMessage = L.flow_secondMaking
        errorMessage = nil
        do {
            lastLog = try await engine.makeSecond()
            lastWriteError = nil
            toast = L.flow_secondDone
        } catch {
            lastLog = (error as? EngineError)?.diagnosticOutput ?? error.localizedDescription
            errorMessage = error.localizedDescription
        }
        refreshSecond()
    }

    func openSecondWeChat() {
        guard second.exists else { return }
        NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: second.path), configuration: NSWorkspace.OpenConfiguration())
    }

    /// 副本进废纸篓；聊天记录在包外，不动。
    func removeSecondWeChat() async {
        guard !isBusy, !readOnly, second.exists else { return }
        let running = !secondRunningApps().isEmpty
        let data = Engine.secondDataPath
        guard confirm(title: L.flow_secondRemoveConfirm,
                      body: running ? L.flow_secondRemoveRunningBody(data) : L.flow_secondRemoveBody(data),
                      ok: running ? L.btn_secondQuitAndRemove : L.btn_secondRemove) else { return }
        guard beginWrite() else { return }
        defer { endWrite() }
        if running { guard await quitSecond() else { return } }
        guard secondRunningApps().isEmpty else {
            errorMessage = L.err_secondStillRunning
            return
        }
        do {
            try FileManager.default.trashItem(at: URL(fileURLWithPath: second.path), resultingItemURL: nil)
            toast = L.flow_secondRemoved
        } catch {
            errorMessage = error.localizedDescription
        }
        refreshSecond()
    }

    private func secondRunningApps() -> [NSRunningApplication] {
        let target = URL(fileURLWithPath: Engine.secondWeChatPath).resolvingSymlinksInPath().standardizedFileURL
        return NSRunningApplication.runningApplications(withBundleIdentifier: Engine.secondBundleID)
            .filter { $0.bundleURL?.resolvingSymlinksInPath().standardizedFileURL == target }
    }

    private func quitSecondIfRunning() async -> Bool {
        guard !secondRunningApps().isEmpty else { return true }
        guard confirm(title: L.flow_secondRunning, body: L.flow_secondRunningBody, ok: L.btn_secondQuitAndGo) else { return false }
        return await quitSecond()
    }

    private func quitSecond() async -> Bool {
        secondRunningApps().forEach { _ = $0.terminate() }
        for _ in 0..<20 {
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            if secondRunningApps().isEmpty {
                // 主进程退出后辅助进程还会活几秒，引擎按整个 Contents/MacOS/ 判断。
                try? await Task.sleep(nanoseconds: 3_000_000_000)
                return true
            }
        }
        errorMessage = L.err_secondStillRunning
        return false
    }

    // MARK: - 微信进程

    /// 正开着的目标微信（只看主程序，不含辅助进程；别处的副本不算）。
    static func weChatApps() -> [NSRunningApplication] {
        let target = URL(fileURLWithPath: Engine.weChatPath).resolvingSymlinksInPath().standardizedFileURL
        return NSRunningApplication.runningApplications(withBundleIdentifier: Engine.wechatBundleID)
            .filter { $0.bundleURL?.resolvingSymlinksInPath().standardizedFileURL == target }
    }

    private func quitWeChat() async -> Bool {
        AppModel.weChatApps().forEach { _ = $0.terminate() }
        // 主进程退出后，辅助进程还会活几秒；引擎的 pgrep 看的是整个 Contents/MacOS/，
        // 所以这里必须等到引擎也认为它没在跑，而不是等 NSRunningApplication 变空。
        for _ in 0..<20 {
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            if let fresh = try? await engine.doctor(), !fresh.running {
                status = fresh
                return true
            }
        }
        return false
    }

    /// 等系统接手打开再返回：应用可能紧接着就退出。
    private func reopenWeChat() async {
        let url = URL(fileURLWithPath: Engine.weChatPath)
        _ = try? await NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
    }

    // MARK: - 杂项

    private var doctorReport: String {
        guard let s = status else { return "overall        : unavailable" }
        return """
        overall        : \(s.overall.rawValue)
        build          : \(s.build ?? "unknown")
        full version   : \(s.fullVersion ?? "unknown")
        short version  : \(s.shortVersion ?? "unknown")
        install channel: \(s.installChannel ?? "unknown")
        host arch      : \(s.hostArch ?? "unknown")  arch supported: \(s.archSupported)
        write blockers : \(s.writeBlockers.isEmpty ? "none" : s.writeBlockers.joined(separator: ", "))
        write method   : \(s.writeMethod ?? "n/a")  kept originals: \(s.keptOriginals.isEmpty ? "none" : s.keptOriginals.map { ($0.build ?? "?") + ($0.matchesInstalled ? "" : " (stale)") }.joined(separator: ", "))
        config known   : \(s.configKnown)  targets: \(s.configTargets.joined(separator: ", "))
        sip            : \(s.sip)
        running        : \(s.running)
        writable       : \(s.writable)
        signature      : \(s.signature)
        entitlements   : \(s.entitlementsOK ? "ok" : "STRIPPED") (\(s.entitlementKeyCount) keys)
        anti-revoke    : silent=\(s.antiRevokeSilent ?? "n/a") keeptip=\(s.antiRevokeKeeptip ?? "n/a")
        update block   : \(s.updateBlock ?? "n/a") [\(s.updateSource)]
        verdict        :
        \(s.verdict.map { "  - " + $0 }.joined(separator: "\n"))
        """
    }

    var diagnosticsReport: String? {
        """
        WeChatUnrevoke diagnostics
        app version    : \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "unknown") (\(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "unknown"))
        WeChat path    : \(Engine.weChatPath)
        current error  : \(errorMessage ?? "(none)")
        \(doctorReport)
        config in use  : \(Engine.activeConfigSummary(build: status?.build))
        config refresh : \(configRefresh.map { $0.diagnostic + (lastConfigAttempt.map { " at " + ISO8601DateFormatter().string(from: $0) } ?? "") } ?? "not attempted")

        last engine log:
        \(lastLog.isEmpty ? "(none)" : lastLog)

        last write error:
        \(lastWriteError ?? "(none)")

        write history error:
        \(writeHistoryError ?? "(none)")

        notification error:
        \(notificationIssue ?? "(none)")
        """
    }

    /// 提示显示 2.5 秒后收起。中途换了新提示，这一次就作废，不能去清新提示。
    func expireToast(_ shown: String) async {
        do { try await Task.sleep(nanoseconds: 2_500_000_000) } catch { return }
        if toast == shown { toast = nil }
    }

    func copyReport() {
        guard let report = diagnosticsReport else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(report, forType: .string)
        toast = L.btn_copied
    }

    private func confirm(title: String, body: String, ok: String) -> Bool {
        if let confirmAction { return confirmAction(title, body, ok) }
        return ConfirmDialog.ask(ConfirmDialog.make(title: title, body: body, ok: ok))
    }

    private func requestNotificationPermission() async {
        do {
            notificationIssue = try await notifications.requestAccess() ? nil : "notifications are not allowed"
        } catch {
            notificationIssue = error.localizedDescription
        }
    }

    /// 自动重打缺省就是开的，用户不动开关就走不到 autoRepatch 的 didSet。所以打完补丁、自动重打又开着时
    /// 补一次申请；系统只在从没问过时弹框，允许或拒绝过都直接返回。启动时不在这里问：那是首次引导的事（FirstRun）。
    private func requestNotificationPermissionIfGuarding() {
        guard !readOnly, autoRepatch, defaults.bool(forKey: Keys.everProtected) else { return }
        Task { await requestNotificationPermission() }
    }

    private func notifyPatchNeeded(_ status: DoctorStatus) async {
        let target = status.build.map { ReapplyNotification.Target(build: $0, path: Engine.weChatPath) }
        await notify(L.notif_needsYou(status.build ?? "?"), target: target)
    }

    /// 等系统接手再返回：写完后应用可能紧接着就退出。
    private func notify(_ body: String, target: ReapplyNotification.Target? = nil) async {
        let content = UNMutableNotificationContent()
        content.title = "WeChatUnrevoke"
        content.body = body
        if let target {
            content.categoryIdentifier = ReapplyNotification.categoryID
            content.userInfo = target.userInfo
        }
        let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        do {
            try await notifications.post(request)
            notificationIssue = nil
        } catch {
            notificationIssue = error.localizedDescription
        }
    }
}

/// 系统通知的两个动作。测试换成替身，不弹真实的授权框、不发真实的通知。
struct SystemNotifications {
    var requestAccess: () async throws -> Bool
    var post: (UNNotificationRequest) async throws -> Void

    static let live = SystemNotifications(
        requestAccess: { try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) },
        post: { try await UNUserNotificationCenter.current().add($0) })
}

enum ReapplyNotification {
    static let categoryID = "weChatPatchNeeded"
    static let actionID = "reapplyProtection"
    static let requested = Notification.Name("WeChatUnrevokeReapplyRequested")
    @MainActor static var pending: Target?

    struct Target: Equatable {
        let build: String
        let path: String

        var userInfo: [AnyHashable: Any] { ["build": build, "path": path] }
        init(build: String, path: String) { self.build = build; self.path = path }

        init?(action: String, category: String, userInfo: [AnyHashable: Any]) {
            guard action == ReapplyNotification.actionID, category == ReapplyNotification.categoryID,
                  let build = userInfo["build"] as? String, !build.isEmpty,
                  let path = userInfo["path"] as? String, !path.isEmpty else { return nil }
            self.init(build: build, path: path)
        }
    }
}

/// 正在写微信的流程，含写完后的体检、写入记录和重新打开微信。引擎是独立进程，应用退出带不走它，
/// 后半段却没人做了，所以退出应用要等流程走完（见 UnrevokeAppDelegate.applicationShouldTerminate）。
/// 范围就是 AppModel 的 beginWrite / endWrite 之间。
@MainActor
final class WriteActivity: ObservableObject {
    static let shared = WriteActivity()
    /// 用户已经要求退出，正在等写完。
    @Published private(set) var quitPending = false
    private var depth = 0
    private var quit: (() -> Void)?
    var isRunning: Bool { depth > 0 }

    func begin() { depth += 1 }

    func end() {
        depth -= 1
        guard depth == 0, let quit else { return }
        self.quit = nil
        quitPending = false
        quit()
    }

    func quitWhenDone(_ action: @escaping () -> Void) {
        quit = action
        quitPending = true
    }
}

/// The "are you sure?" dialogs (quit WeChat and continue, restore, the second WeChat).
/// Return on the main window can open one; if Return is still held down, the system keeps
/// repeating it and those repeats would land on the dialog's default button. While a dialog
/// is up, every repeated key-down is dropped: its buttons only take a fresh press.
@MainActor
enum ConfirmDialog {
    static func make(title: String, body: String, ok: String) -> NSAlert {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = body
        alert.addButton(withTitle: ok)
        alert.addButton(withTitle: L.btn_cancel)
        return alert
    }

    /// What reaches the dialog: a held-down key's repeats never do.
    nonisolated static func admits(_ event: NSEvent) -> Bool {
        !(event.type == .keyDown && event.isARepeat)
    }

    /// Whether the repeat filter is in place (only while a dialog is up).
    private(set) static var guarding = false
    /// Repeated key-downs dropped while a dialog was up (read by the self-test).
    private(set) static var dropped = 0

    /// `present` is `runModal` in the app; the self-test passes its own and never shows a window.
    static func ask(_ alert: NSAlert,
                    present: @MainActor (NSAlert) -> NSApplication.ModalResponse = { $0.runModal() }) -> Bool {
        let monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if admits(event) { return event }
            MainActor.assumeIsolated { dropped += 1 }
            return nil
        }
        guarding = monitor != nil
        defer {
            if let monitor { NSEvent.removeMonitor(monitor) }
            guarding = false
        }
        return present(alert) == .alertFirstButtonReturn
    }
}
