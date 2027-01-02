// Shared first-run guide for Mac apps handed to other people. Edit the shared source, then vendor (vendor-lifecycle.py --guide).
#if os(macOS)
import AppKit
import ApplicationServices
import Combine
import SwiftUI
import UserNotifications

/// What one app's guide says. The app supplies its own words (already in its own language); the shell supplies the
/// sheet, the remembered "seen", the Help menu items, the offline manual opener and the `<command> guide …` commands.
/// Kept small on purpose: three sentences and one flow, so someone new needs no walkthrough.
/// It asks for what the app needs by itself and lets every feature be tried on the spot.
struct AppGuideContent {
    /// `action` does the thing for real; the card then has a 「试一下」 button and the guide stays open beside the app.
    struct Step { let symbol: String; let title: String; let detail: String; var action: (() -> Void)? = nil }
    enum Access { case granted, notAsked, refused }
    /// One system permission. `ask` brings up the system's own question; after a no only System Settings can change it (`pane`, like "Privacy_Microphone").
    /// Microphone, camera, calendar… come from the app itself, so that an app without them does not link them: see Screenlog's FirstRun.swift.
    struct Permission {
        let id: String, symbol: String, title: String, why: String
        /// Without it the app cannot do its main work: the guide comes back at every launch until it is given.
        var needed = false
        let pane: String
        let state: () -> Access
        let ask: () -> Void
    }
    var title: String
    var sentences: [String]
    var steps: [Step]
    var permissions: [Permission] = []
    var shortcuts: String? = nil
    /// The offline manual shipped in the bundle (or the repo copy when run from source); nil when there is none.
    var manual: () -> URL? = { nil }
    var accent: Color = .accentColor
}

extension AppGuideContent.Permission {
    private static func t(_ english: String, _ chinese: String) -> String { LifecycleText.pick(english, chinese) }
    /// The system says only yes or no for these, so whether it was asked before is remembered here.
    private static func access(_ id: String, _ given: Bool) -> AppGuideContent.Access { given ? .granted : AppGuide.defaults.bool(forKey: "appGuide.asked." + id) ? .refused : .notAsked }
    private static func asked(_ id: String) { AppGuide.defaults.set(true, forKey: "appGuide.asked." + id) }

    static func accessibility(_ why: String, needed: Bool = false) -> Self {
        .init(id: "accessibility", symbol: "accessibility", title: t("Accessibility", "辅助功能"), why: why, needed: needed, pane: "Privacy_Accessibility", state: { access("accessibility", AXIsProcessTrusted()) }, ask: {
            asked("accessibility"); _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
        })
    }
    static func screen(_ why: String, needed: Bool = false) -> Self {
        .init(id: "screen", symbol: "rectangle.inset.filled.badge.record", title: t("Screen & System Audio Recording", "录屏与系统录音"), why: why, needed: needed, pane: "Privacy_ScreenCapture", state: { access("screen", CGPreflightScreenCaptureAccess()) }, ask: {
            asked("screen"); _ = CGRequestScreenCaptureAccess()
        })
    }
    static func inputMonitoring(_ why: String, needed: Bool = false) -> Self {
        .init(id: "input", symbol: "keyboard", title: t("Input Monitoring", "输入监控"), why: why, needed: needed, pane: "Privacy_ListenEvent", state: { access("input", CGPreflightListenEventAccess()) }, ask: {
            asked("input"); _ = CGRequestListenEventAccess()
        })
    }
    /// Nothing asks for this one: the system only has its switch. An app that decides the same thing elsewhere (a banner, a settings row,
    /// its own engine) adds `.given { its answer }`, so that the two never disagree.
    static func fullDisk(_ why: String, needed: Bool = false) -> Self {
        .init(id: "disk", symbol: "internaldrive", title: t("Full Disk Access", "完全磁盘访问"), why: why, needed: needed, pane: "Privacy_AllFiles",
              state: { diskAccess ? .granted : .refused }, ask: { AppGuide.settings("Privacy_AllFiles") })
    }
    /// The app's own answer instead of the one looked up here. 2027-01-02: Sift's engine said "given" while its guide, which looked at another
    /// file, went on asking for what the owner had given.
    func given(_ own: @escaping () -> Bool) -> Self {
        .init(id: id, symbol: symbol, title: title, why: why, needed: needed, pane: pane, state: {
            if own() { return .granted }
            let seen = state(); return seen == .granted ? .refused : seen
        }, ask: ask)
    }
    /// Whether this app has Full Disk Access, for the app's own use too. macOS moves the files it protects and not every Mac has each of them,
    /// so a missing one says nothing and the next is looked at; when none says anything, nothing is missing.
    static var diskAccess: Bool { diskProbes.lazy.compactMap(readable).first ?? true }
    /// Files read only with Full Disk Access; the last one is on every Mac. Tests put their own in.
    static var diskProbes = [NSHomeDirectory() + "/Library/Safari/History.db", "/Library/Application Support/com.apple.TCC/TCC.db"]
    /// Whether the system lets this app read the file; nil when opening it says nothing about that (no such file).
    static func readable(_ path: String) -> Bool? {
        let file = Darwin.open(path, O_RDONLY); if file >= 0 { Darwin.close(file); return true }
        return errno == EPERM || errno == EACCES ? false : nil
    }
    static func notifications(_ why: String, needed: Bool = false, options: UNAuthorizationOptions = [.alert, .sound, .badge]) -> Self {
        .init(id: "notifications", symbol: "bell.badge", title: t("Notifications", "通知"), why: why, needed: needed, pane: "com.apple.Notifications-Settings.extension?id=" + (Bundle.main.bundleIdentifier ?? ""), state: {
            guard !AppGuide.offscreen, let noticesAnswer else { return .notAsked }
            // The system answers later; the guide looks again in a moment.
            noticesAnswer { now in DispatchQueue.main.async { notices = now } }
            return notices ?? .granted // not answered yet: nothing is missing. Who decides on it waits first (`settle`).
        }, ask: { if bundled, !AppGuide.offscreen { UNUserNotificationCenter.current().requestAuthorization(options: options) { _, _ in } } })
    }
    private static var notices: AppGuideContent.Access?
    /// UserNotifications ends a process that is no app.
    private static let bundled = Bundle.main.bundleURL.pathExtension == "app"
    /// The system's answer about notifications; nil outside an app. Tests put their own in.
    static var noticesAnswer: ((@escaping (AppGuideContent.Access) -> Void) -> Void)? = bundled ? { done in
        UNUserNotificationCenter.current().getNotificationSettings { s in done(s.authorizationStatus == .notDetermined ? .notAsked : s.authorizationStatus == .denied ? .refused : .granted) }
    } : nil
    /// Goes on once the system has said whether notifications are given. 2027-01-02: the guide decided before that, on "nothing is missing",
    /// so an update that brought notifications never asked for them. A system that says nothing for three seconds is not waited for.
    static func settle(_ permissions: [Self], then: @escaping () -> Void) {
        guard notices == nil, !AppGuide.offscreen, let noticesAnswer, permissions.contains(where: { $0.id == "notifications" }) else { return then() }
        var waiting = true
        func go() { if waiting { waiting = false; then() } }
        noticesAnswer { now in DispatchQueue.main.async { notices = now; go() } }
        DispatchQueue.main.asyncAfter(deadline: .now() + 3, execute: go)
    }
    /// Telling another app what to do (Apple events): one question for each app. That app has to run to be asked about, so asking starts it in the background.
    static func automation(_ app: String, name: String, _ why: String, needed: Bool = false) -> Self {
        let id = "automation." + app
        func said() -> AppGuideContent.Access { AppGuide.defaults.bool(forKey: "appGuide.given." + id) ? .granted : .notAsked } // what it said last
        return .init(id: id, symbol: "applescript", title: t("Control \(name)", "控制\(name)"), why: why, needed: needed, pane: "Privacy_Automation", state: {
            // While the system's question is on screen every other look waits for its answer, so looking never happens on the main thread.
            if !AppGuide.offscreen, looking.insert(app).inserted {
                DispatchQueue.global().async {
                    let answer = automationAnswer(app, false)
                    DispatchQueue.main.async {
                        looking.remove(app)
                        switch answer { case noErr: AppGuide.defaults.set(true, forKey: "appGuide.given." + id); controls[app] = .granted
                        case OSStatus(errAEEventNotPermitted): AppGuide.defaults.set(false, forKey: "appGuide.given." + id); controls[app] = .refused
                        case -1744: AppGuide.defaults.set(false, forKey: "appGuide.given." + id); controls[app] = .notAsked // errAEEventWouldRequireUserConsent
                        default: controls[app] = said() } // not running (procNotFound), or an answer that says neither yes nor no
                    }
                }
            }
            return controls[app] ?? said()
        }, ask: {
            func put() { DispatchQueue.global().async { _ = automationAnswer(app, true) } } // waits for the answer
            guard NSRunningApplication.runningApplications(withBundleIdentifier: app).isEmpty, let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: app) else { return put() }
            let quietly = NSWorkspace.OpenConfiguration(); quietly.activates = false; quietly.hides = true
            NSWorkspace.shared.openApplication(at: url, configuration: quietly) { _, _ in put() }
        })
    }
    private static var controls: [String: AppGuideContent.Access] = [:], looking: Set<String> = []
    /// The system's answer about controlling an app; with `prompt` it asks the owner. Tests put their own in.
    static var automationAnswer: (_ app: String, _ prompt: Bool) -> OSStatus = { app, prompt in
        var target = AEAddressDesc(); let bytes = Data(app.utf8)
        guard bytes.withUnsafeBytes({ AECreateDesc(DescType(typeApplicationBundleID), $0.baseAddress, bytes.count, &target) }) == noErr else { return OSStatus(procNotFound) }
        defer { AEDisposeDesc(&target) }
        return AEDeterminePermissionToAutomateTarget(&target, AEEventClass(typeWildCard), AEEventID(typeWildCard), prompt)
    }
}

/// Usage, once at launch:
///     AppGuide.content = AppGuideContent(title: …, sentences: […], steps: […], manual: { … })
///     if AppGuide.handles(words.first) { exit(AppGuide.run(words, command: "brief")) }   // before NSApplication
///     help menu: AppGuide.helpMenuItems().forEach { help.addItem($0) }
///     after the main window is on screen: AppGuide.showOnFirstLaunch(over: window); an app without a window passes nil
/// It shows when it was never seen, when an update brought a permission nobody was asked about yet, and while a `needed` one is missing.
enum AppGuide {
    static var content: AppGuideContent?
    /// How the manual is opened; an app in demo/screenshot mode replaces this to open nothing.
    static var open: (URL) -> Void = { NSWorkspace.shared.open($0) }
    static let seenKey = "appGuide.seen"

    /// The app's own defaults; an isolated run (APP_LIFECYCLE_SUPPORT_DIR) gets its own domain and never touches them.
    static var defaults: UserDefaults {
        if let isolated = AppUpdatePreferences.isolatedDomain() { return UserDefaults(suiteName: isolated + ".guide") ?? .standard }
        return home
    }
    /// A command that is a link to the app's program runs outside the app: the app's own domain is found from the program it points to.
    private static let home: UserDefaults = {
        guard Bundle.main.bundleIdentifier == nil, var at = Bundle.main.executableURL?.resolvingSymlinksInPath() else { return .standard }
        while at.pathExtension != "app" { guard at.pathComponents.count > 1 else { return .standard }; at.deleteLastPathComponent() }
        return Bundle(url: at)?.bundleIdentifier.flatMap { UserDefaults(suiteName: $0) } ?? .standard
    }()
    static var seen: Bool {
        get { defaults.bool(forKey: seenKey) }
        set { defaults.set(newValue, forKey: seenKey) }
    }
    static var manualURL: URL? { content?.manual() }

    @discardableResult static func openManual() -> Bool {
        guard let url = manualURL else { return false }
        open(url); return true
    }

    // MARK: Sheet

    private static var presented: NSWindow?

    private static let offeredKey = "appGuide.permissions"
    /// Permissions the guide has already put before the owner.
    private static var offered: Set<String> { get { Set(defaults.stringArray(forKey: offeredKey) ?? []) } set { defaults.set(newValue.sorted(), forKey: offeredKey) } }
    static var due: Bool { content.map { c in !seen || c.permissions.contains { ($0.needed || !offered.contains($0.id)) && $0.state() != .granted } } ?? false }
    /// Shows the guide by itself when there is something to say or to ask (`due`). An app that was started in the background
    /// (at login, after an update) waits until its owner comes to it, unless it cannot work without what is missing. Opening
    /// what hangs in the menu bar counts too: that makes a window key without making the app active.
    static func showOnFirstLaunch(over window: NSWindow?) {
        AppGuideContent.Permission.settle(content?.permissions ?? []) { decide(over: window) }
    }
    private static func decide(over window: NSWindow?) {
        guard due, !offscreen else { if due { requests += 1 }; return }
        if NSApp.isActive || (content?.permissions.contains { $0.needed && $0.state() != .granted } ?? false) { return show(over: window) }
        guard coming.isEmpty else { return }
        coming = [NSApplication.didBecomeActiveNotification, NSWindow.didBecomeKeyNotification].map { name in
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { _ in
                coming.forEach(NotificationCenter.default.removeObserver); coming = []
                // What they came for shows first.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { if due { show(over: NSApp.mainWindow ?? window) } }
            }
        }
    }
    private static var coming: [NSObjectProtocol] = []
    static func settings(_ pane: String) { if !offscreen, let url = URL(string: "x-apple.systempreferences:" + (pane.hasPrefix("com.apple.") ? pane : "com.apple.preference.security?" + pane)) { NSWorkspace.shared.open(url) } }

    /// Self-tests and screenshot runs set this: show() then only counts the request and puts nothing on screen.
    static var offscreen = false
    private(set) static var requests = 0

    static func show(over window: NSWindow?) {
        requests += 1
        guard !offscreen else { return }
        guard let content, presented == nil else { presented?.makeKeyAndOrderFront(nil); return }
        let sheet = NSWindow(contentViewController: NSHostingController(rootView: AppGuideView(content: content) { close() }))
        sheet.styleMask = [.titled]; sheet.isReleasedWhenClosed = false
        sheet.title = content.title
        presented = sheet
        // A sheet would lock the window the features are tried in, and keep the system's questions waiting.
        let free = !content.permissions.isEmpty || content.steps.contains { $0.action != nil }
        if !free, let window, window.isVisible { window.beginSheet(sheet); return }
        sheet.styleMask.insert(.closable); sheet.level = .floating; sheet.delegate = Actions.shared
        sheet.contentView?.layoutSubtreeIfNeeded(); sheet.setContentSize(sheet.contentView?.fittingSize ?? sheet.frame.size); sheet.center()
        // An app started in the background shows it in front without taking the keyboard from whoever is typing.
        if NSApp.isHidden { NSApp.unhideWithoutActivation() }
        if #available(macOS 14, *) { NSApp.activate() } else { NSApp.activate(ignoringOtherApps: true) }
        sheet.orderFrontRegardless(); sheet.makeKey()
        // In front of the app's own windows, never in front of System Settings.
        watch = [(NSApplication.didResignActiveNotification, NSWindow.Level.normal), (NSApplication.didBecomeActiveNotification, .floating)].map { name, level in
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak sheet] _ in sheet?.level = level }
        }
        watch.append(NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: sheet, queue: .main) { _ in finish() })
    }
    private static var watch: [NSObjectProtocol] = []

    static func close() {
        guard let sheet = presented else { return }
        noted()
        if let parent = sheet.sheetParent { parent.endSheet(sheet); finish() } else { sheet.close() }
    }
    /// The button, ⌘W and the red button: the owner is done with it. The app quitting closes the window too (an update, or
    /// the system reopening it after a permission was given); that says nothing about the owner, so the guide comes back.
    private static func noted() { seen = true; offered = offered.union(content?.permissions.map(\.id) ?? []) }
    private static func finish() {
        watch.forEach(NotificationCenter.default.removeObserver); watch = []; presented = nil
    }

    // MARK: Help menu

    private final class Actions: NSObject, NSWindowDelegate {
        static let shared = Actions()
        func windowShouldClose(_ sender: NSWindow) -> Bool { AppGuide.noted(); return true }
        @objc func manual() { AppGuide.openManual() }
        @objc func guide() { AppGuide.show(over: NSApp.mainWindow ?? NSApp.windows.first { $0.isVisible && $0.sheetParent == nil }) }
    }

    /// 「使用说明 ⌘?」and「首次引导」for the app's Help menu; the manual item only when a manual exists.
    static func helpMenuItems() -> [NSMenuItem] {
        var items: [NSMenuItem] = []
        if manualURL != nil {
            let manual = NSMenuItem(title: LifecycleText.pick("User Guide", "使用说明"), action: #selector(Actions.manual), keyEquivalent: "?")
            manual.target = Actions.shared; items.append(manual)
        }
        let guide = NSMenuItem(title: LifecycleText.pick("Welcome Guide", "首次引导"), action: #selector(Actions.guide), keyEquivalent: "")
        guide.target = Actions.shared; items.append(guide)
        return items
    }

    // MARK: Command line — `<command> guide status | reset | seen | picture [--json]`

    static func handles(_ verb: String?) -> Bool { verb == "guide" }

    /// Answers before any NSApplication exists. status is read-only; reset makes the guide show at the next launch.
    static func run(_ words: [String], command: String) -> Int32 {
        let json = words.contains("--json")
        let action = words.dropFirst().first { !$0.hasPrefix("-") } ?? "status"
        func emit(_ body: [String: Any], _ text: String, code: Int32 = 0) -> Int32 {
            if json, let data = try? JSONSerialization.data(withJSONObject: body, options: [.sortedKeys]) { print(String(decoding: data, as: UTF8.self)) }
            else if code == 0 { print(text) } else { fputs(text + "\n", stderr) }
            return code
        }
        if words.contains("--help") || words.contains("-h") {
            print("""
            用法：\(command) guide status|reset|seen|picture [--json]
              status  读：首次引导是否看过、步骤、离线使用说明在哪（只读）
              reset   下次打开 App 时再显示首次引导
              seen    记为已看过，打开 App 不再显示
              picture --out 图.png  把引导画成图，不上屏（权限都画成“没问过”）；APP_LIFECYCLE_LANGUAGE=en 画英文的
            退出码：0 成功；2 用法错误或本 App 没有首次引导
            """)
            return 0
        }
        guard let content else {
            return emit(["ok": false, "command": "guide " + action, "error": ["code": "no_guide", "message": "本 App 没有登记首次引导"]],
                        "本 App 没有登记首次引导", code: 2)
        }
        switch action {
        case "status": break
        case "reset": seen = false; offered = []
        case "seen": seen = true
        case "picture":
            guard let at = words.firstIndex(of: "--out"), at + 1 < words.count else { return emit(["ok": false, "command": "guide picture", "error": ["code": "usage", "message": "要给 --out 图.png"]], "要给 --out 图.png", code: 2) }
            let size = MainActor.assumeIsolated { picture(to: URL(fileURLWithPath: (words[at + 1] as NSString).expandingTildeInPath)) }
            guard let size else { return emit(["ok": false, "command": "guide picture", "error": ["code": "write_failed", "message": "没画成：\(words[at + 1])"]], "没画成：\(words[at + 1])", code: 1) }
            return emit(["ok": true, "command": "guide picture", "path": words[at + 1], "width": size.width, "height": size.height], "\(words[at + 1])  \(Int(size.width))×\(Int(size.height))")
        default:
            return emit(["ok": false, "command": "guide " + action, "error": ["code": "usage", "message": "未知子命令：\(action)（status | reset | seen | picture）"]],
                        "未知子命令：\(action)（status | reset | seen | picture）", code: 2)
        }
        let manual = manualURL, given = action == "status" ? askedAsApp(content.permissions) : [:]
        let body: [String: Any] = ["ok": true, "command": "guide " + action, "seen": seen, "title": content.title,
                                   "sentences": content.sentences, "steps": content.steps.map { ["title": $0.title, "detail": $0.detail, "try": $0.action != nil] as [String: Any] },
                                   "permissions": content.permissions.map { ["id": $0.id, "title": $0.title, "why": $0.why, "needed": $0.needed, "given_to_this_app": given[$0.id] ?? NSNull()] as [String: Any] },
                                   "manual": manual?.path ?? NSNull(), "manual_found": manual.map { FileManager.default.fileExists(atPath: $0.path) } ?? false]
        let text = "首次引导：\(seen ? "已看过" : "下次打开时显示")；步骤 \(content.steps.map(\.title).joined(separator: " → "))；要的权限 \(content.permissions.isEmpty ? "无" : content.permissions.map(\.title).joined(separator: "、"))；使用说明：\(manual?.path ?? "无")"
        return emit(body, text)
    }

    /// What the guide would show for each permission. Only when the system started this process itself (`open -n -g App --args guide status --json`):
    /// a command typed in a terminal has the terminal's permissions, not the app's, and says null. `lint-guide.py live` asks this way.
    private static func askedAsApp(_ permissions: [AppGuideContent.Permission]) -> [String: Any] {
        guard getppid() == 1 else { return [:] }
        for p in permissions { _ = p.state() }
        // Notifications and automation answer a moment later.
        var settled = false
        AppGuideContent.Permission.settle(permissions) { settled = true }
        while !settled { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
        if permissions.contains(where: { $0.id.hasPrefix("automation.") }) { RunLoop.main.run(until: Date().addingTimeInterval(1)) }
        return Dictionary(permissions.map { ($0.id, $0.state() == .granted) }, uniquingKeysWith: { a, _ in a })
    }

    /// The guide as a picture, drawn off screen; nothing is asked. Nil when it could not be written.
    @MainActor static func picture(to url: URL) -> NSSize? {
        guard var content else { return nil }
        let was = offscreen; offscreen = true; defer { offscreen = was }
        _ = NSApplication.shared
        content.permissions = content.permissions.map { p in .init(id: p.id, symbol: p.symbol, title: p.title, why: p.why, needed: p.needed, pane: p.pane, state: { p.id == "disk" ? .refused : .notAsked }, ask: {}) }
        let view = NSHostingView(rootView: AppGuideView(content: content) {}.background(Color(nsColor: .windowBackgroundColor)))
        view.frame = NSRect(origin: .zero, size: view.fittingSize)
        let window = NSWindow(contentRect: view.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false; window.contentView = view
        RunLoop.main.run(until: Date().addingTimeInterval(0.3)); view.layoutSubtreeIfNeeded()
        guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return nil }
        view.cacheDisplay(in: view.bounds, to: rep)
        guard let png = rep.representation(using: .png, properties: [:]), (try? png.write(to: url)) != nil else { return nil }
        return view.bounds.size
    }

    // MARK: Self-test — rendered off screen, nothing shown or opened

    @MainActor static func selfTest() -> [String: Bool] {
        guard let content else { return ["guide_registered": false] }
        let wasOffscreen = offscreen, before = requests
        offscreen = true; defer { offscreen = wasOffscreen }
        if let item = helpMenuItems().last, let action = item.action { NSApp.sendAction(action, to: item.target, from: item) }
        let view = NSHostingView(rootView: AppGuideView(content: content) {})
        view.frame = NSRect(origin: .zero, size: view.fittingSize)
        view.layoutSubtreeIfNeeded()
        let manual = manualURL
        return ["guide_registered": true,
                "guide_renders": view.fittingSize.width > 300 && view.fittingSize.height > 150,
                "guide_short": !content.sentences.isEmpty && content.sentences.count <= 3 && (2...6).contains(content.steps.count),
                "guide_manual_found": manual.map { FileManager.default.fileExists(atPath: $0.path) } ?? true, // an app without one shows no button for it
                "guide_permissions_explained": content.permissions.allSatisfy { !$0.title.isEmpty && !$0.why.isEmpty && ($0.pane.hasPrefix("Privacy_") || $0.pane.hasPrefix("com.apple.")) } && Set(content.permissions.map(\.id)).count == content.permissions.count,
                "guide_menu_items": helpMenuItems().count == (manual == nil ? 1 : 2),
                "guide_menu_opens": requests == before + 1]
    }
}

/// Three sentences, what the app has to be allowed, one flow of steps that can be tried, the shortcuts line, and two buttons.
struct AppGuideView: View {
    let content: AppGuideContent
    let done: () -> Void
    @State private var states: [String: AppGuideContent.Access] = [:]
    @State private var asked: Set<String> = []
    @State private var last = Date.distantPast
    @State private var tried: Set<Int> = []
    private let clock = Timer.publish(every: 0.7, on: .main, in: .common).autoconnect()

    /// Asks for the next one by itself: each system question comes up after the one before it was answered.
    private func look() {
        for p in content.permissions { states[p.id] = p.state() }
        guard !AppGuide.offscreen, !content.permissions.contains(where: { asked.contains($0.id) && states[$0.id] == .notAsked }),
              !(asked.isEmpty && !NSApp.isActive), let next = content.permissions.first(where: { states[$0.id] == .notAsked && !asked.contains($0.id) }) else { return }
        // One that is given in System Settings only is left alone until the owner is back here.
        guard asked.isEmpty || NSApp.isActive, Date().timeIntervalSince(last) > 2 else { return }
        put(next)
    }
    private func put(_ p: AppGuideContent.Permission) { asked.insert(p.id); last = Date(); p.ask() }
    /// Steps that can be tried are features side by side; the others are one flow, in order.
    private var features: Bool { content.steps.contains { $0.action != nil } }
    private func row(_ p: AppGuideContent.Permission) -> some View {
        let state = states[p.id] ?? .notAsked
        return HStack(spacing: 10) {
            Image(systemName: p.symbol).font(.system(size: 16)).foregroundStyle(content.accent).frame(width: 24)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    Text(p.title).font(.system(size: 12.5, weight: .semibold))
                    Text(p.needed ? LifecycleText.pick("needed", "必须") : LifecycleText.pick("optional", "可选")).font(.system(size: 10)).foregroundStyle(.secondary)
                }
                Text(p.why).font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 12)
            switch state {
            case .granted: Label(LifecycleText.pick("Allowed", "已允许"), systemImage: "checkmark.circle.fill").font(.system(size: 12)).foregroundStyle(.green)
            case .notAsked: Button(LifecycleText.pick("Allow…", "允许…")) { put(p) }.buttonStyle(.borderedProminent)
            case .refused: Button(LifecycleText.pick("Turn On in System Settings…", "去系统设置打开…")) { AppGuide.settings(p.pane) }
            }
        }.padding(.horizontal, 12).padding(.vertical, 8)
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(content.title).font(.system(size: 20, weight: .semibold, design: .serif))
            VStack(alignment: .leading, spacing: 6) {
                ForEach(Array(content.sentences.enumerated()), id: \.offset) { Text("· " + $0.element) }
            }.font(.system(size: 13)).fixedSize(horizontal: false, vertical: true)
            if !content.permissions.isEmpty {
                VStack(spacing: 0) {
                    ForEach(Array(content.permissions.enumerated()), id: \.offset) { index, p in
                        if index > 0 { Divider().padding(.leading, 46) }
                        row(p)
                    }
                }.background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.04)))
                    .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.primary.opacity(0.08)))
            }
            HStack(alignment: .top, spacing: features ? 10 : 6) {
                ForEach(Array(content.steps.enumerated()), id: \.offset) { index, step in
                    let card = VStack(spacing: 6) {
                        Image(systemName: step.symbol).font(.system(size: 20)).foregroundStyle(content.accent).frame(height: 26)
                        Text(step.title).font(.system(size: 12, weight: .semibold))
                        Text(step.detail).font(.system(size: 10.5)).foregroundStyle(.secondary).multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                        if let action = step.action {
                            Spacer(minLength: 2)
                            Button(tried.contains(index) ? LifecycleText.pick("Tried ✓", "试过了 ✓") : LifecycleText.pick("Try It", "试一下")) { tried.insert(index); action() }.controlSize(.small)
                        }
                    }
                    Group { if features { card.padding(.horizontal, 8).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top) } else { card.frame(width: 104) } }.padding(.vertical, 10)
                        .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.04)))
                        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.primary.opacity(0.08)))
                    if !features, index < content.steps.count - 1 { Image(systemName: "arrow.right").foregroundStyle(.tertiary).padding(.top, 34) }
                }
            }.fixedSize(horizontal: false, vertical: true)
            if let shortcuts = content.shortcuts { Text(shortcuts).font(.system(size: 11)).foregroundStyle(.secondary) }
            HStack {
                if content.manual() != nil { Button(LifecycleText.pick("Open User Guide", "打开使用说明")) { AppGuide.openManual() } }
                Spacer()
                Button(LifecycleText.pick("Get Started", "开始使用"), action: done).keyboardShortcut(.defaultAction)
            }
        }.padding(24).frame(width: max(640, CGFloat(content.steps.count) * 130 + 24))
            .onAppear { for p in content.permissions { states[p.id] = p.state() } }
            .onReceive(clock) { _ in if !content.permissions.isEmpty { look() } }
    }
}
#endif
