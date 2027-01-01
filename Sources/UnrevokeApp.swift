import SwiftUI
import AppKit
import Combine
import UserNotifications

// =============================================================================
// Unrevoke — 给 macOS 微信打防撤回补丁的图形界面
//
// 引擎是 https://github.com/zengtianli/WeChatTweak（AGPL-3.0），构建期整个拷进
// Contents/Resources/。这一层只做界面：状态渲染、流程编排、出错时的人话。
// =============================================================================

extension Notification.Name {
    static let consoleRefresh = Notification.Name("consoleRefresh")
    static let unrevokePreferencesChanged = Notification.Name("UnrevokePreferencesChanged")
}

@main
@MainActor
enum UnrevokeEntry {
    static func main() {
        let words = Array(CommandLine.arguments.dropFirst())
        if AppGuide.handles(words.first) { // `unrevoke guide …`, forwarded by the command inside the bundle
            AppGuide.content = FirstRun.guide
            exit(AppGuide.run(words, command: "unrevoke"))
        } else if let code = ProductLifecycle.commandMode(words) {
            exit(code)
        } else if let code = AppCommandMode.run(arguments: words) {
            exit(code)
        } else if words.contains("--product-basics-self-test") {
            ProductBasicsSelfTest.launch()
        } else if CommandLine.arguments.contains("--ui-self-test") {
            NativeUISelfTest.launch()
        } else if CommandLine.arguments.contains("--background-measure") && LaneSignal.quiet {
            UnrevokeQuietMeasure.launch()
        } else {
            UnrevokeApp.main()
        }
    }
}

/// Real doctor status in the production view, rendered offscreen without starting
/// periodic checks, config updates, automatic patching or preference synchronization.
@MainActor
enum UnrevokeQuietMeasure {
    static func launch() {
        let application = NSApplication.shared
        LaneSignal.enterQuietIfAsked()
        let model = AppModel(readOnly: true)
        let window = NSWindow(contentRect: NSRect(x: -10000, y: -10000, width: 620, height: 720),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let view = NSHostingView(rootView: ContentView(model: model, automaticallyStart: false))
        window.contentView = view
        let timeout = Timer.scheduledTimer(withTimeInterval: 30, repeats: false) { _ in NSApp.terminate(nil) }
        Task { @MainActor in
            await model.refresh()
            guard model.status != nil, model.errorMessage == nil else {
                NSApp.terminate(nil)
                return
            }
            DispatchQueue.main.async {
                view.layoutSubtreeIfNeeded()
                guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
                    NSApp.terminate(nil)
                    return
                }
                view.cacheDisplay(in: view.bounds, to: bitmap)
                timeout.invalidate()
                LaneSignal.ready("doctor")
            }
        }
        application.run()
        withExtendedLifetime(window) {}
    }
}

/// What the menu bar icon asks of the system. Self-tests pass their own and never touch the real menu bar.
@MainActor
struct MenuBarSurface {
    var insert: (NSMenu) -> Void
    var paint: (NSImage?, String) -> Void
    var remove: () -> Void
    /// The shared resident module: leaves the Dock and ⌘Tab once the last window closes. It cannot be taken out again
    /// while the app runs.
    var reside: () -> Void
    var activate: () -> Void

    static func live() -> MenuBarSurface {
        var item: NSStatusItem?
        return MenuBarSurface(insert: { menu in
            item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
            item?.menu = menu
        }, paint: { image, text in
            item?.button?.image = image
            item?.button?.toolTip = text
            item?.button?.setAccessibilityLabel(text)
        }, remove: {
            if let old = item { NSStatusBar.system.removeStatusItem(old) }
            item = nil
        }, reside: { MenuBarResident.install() },
           activate: { NSApp.activate(ignoringOtherApps: true) })
    }
}

/// Where the app shows itself (Settings, `unrevoke settings set show-in`), and the menu bar icon with its menu.
/// The menu decides nothing: the line, the icon and the main action are AppModel's, the same as the main window's.
@MainActor
final class AppPresence: NSObject, NSMenuDelegate {
    static var shared = AppPresence(model: .shared, defaults: ProductLifecycle.preferences(), surface: .live())

    let menu = NSMenu()
    private(set) var iconShown = false
    /// The resident module is in and the choice no longer wants it. Until the app reopens the icon stays: without it
    /// the app would have no window, no Dock icon and no way to quit.
    var needsReopen: Bool { resident && AppPlacement.read(defaults) != .menuBar }
    var openMainWindow: () -> Void = {}
    private let model: AppModel
    private let defaults: UserDefaults
    private let surface: MenuBarSurface
    private let watch: (Bool) -> Void
    private var resident = false
    private var painted: String?
    private var following: NSObjectProtocol?
    private var changes: AnyCancellable?

    /// `watch` keeps the background checks going while the icon is there; self-tests without an engine pass their own.
    init(model: AppModel, defaults: UserDefaults, surface: MenuBarSurface, watch: ((Bool) -> Void)? = nil) {
        self.model = model
        self.defaults = defaults
        self.surface = surface
        self.watch = watch ?? { $0 ? model.start(for: .menuBar) : model.stop(for: .menuBar) }
        super.init()
        menu.autoenablesItems = false
        menu.delegate = self
    }

    /// Show what is chosen now, and follow every later change from Settings or the command line, window or no window.
    func follow() {
        guard following == nil else { return }
        following = NotificationCenter.default.addObserver(forName: .unrevokePreferencesChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.model.reloadPortablePreferences()
                self?.apply()
            }
        }
        changes = model.objectWillChange.merge(with: WriteActivity.shared.objectWillChange)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in MainActor.assumeIsolated { self?.repaint() } }
        apply()
    }

    func apply() {
        let place = AppPlacement.read(defaults)
        let wantsIcon = place != .dock || resident
        if wantsIcon != iconShown {
            iconShown = wantsIcon
            painted = nil
            wantsIcon ? surface.insert(menu) : surface.remove()
            watch(wantsIcon)
        }
        // Only once the icon is there: this is what takes the app out of the Dock.
        if place == .menuBar, !resident {
            resident = true
            surface.reside()
        }
        repaint()
        ProductSettings.current?.refreshPlacement()
    }

    // MARK: The icon

    var symbol: String { model.isBusy ? "arrow.triangle.2.circlepath" : model.look.mark.symbol }

    static func icon(_ symbol: String) -> NSImage? {
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 15, weight: .regular))
        image?.isTemplate = true
        return image
    }

    var statusLine: String {
        if WriteActivity.shared.quitPending { return L.flow_quitPending }
        if model.isBusy { return model.busyMessage.isEmpty ? L.flow_working : model.busyMessage }
        guard model.checkIssue == nil, let status = model.status,
              let version = status.fullVersion ?? status.shortVersion ?? status.build else { return model.look.title }
        return model.look.title + " · " + L.menu_weChatVersion(version)
    }

    private func repaint() {
        guard iconShown else { return }
        ProductSettings.current?.showActiveVariant(model.status?.activeVariant)
        let text = "WeChatUnrevoke · " + statusLine
        guard painted != symbol + text else { return }
        painted = symbol + text
        surface.paint(Self.icon(symbol), text)
    }

    // MARK: The menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        items().forEach(menu.addItem)
    }

    func items() -> [NSMenuItem] {
        func item(_ title: String, _ action: Selector?, enabled: Bool = true) -> NSMenuItem {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = self
            item.isEnabled = enabled && action != nil
            return item
        }
        var all = [item(statusLine, nil)]
        if let primary = model.primaryAction {
            all.append(item(primary.title, #selector(pressPrimary), enabled: model.primaryEnabled))
        }
        // "Check again" is already the main action while nothing else can be done.
        if model.primaryAction != .recheck { all.append(item(L.btn_recheck, #selector(recheck), enabled: !model.isBusy)) }
        all += [.separator(), item(L.menu_openMain, #selector(openMain))]
        all += AppLifecycleUI.statusMenuItems()
        // No ⌘Q on it: with the resident module that key only closes windows.
        return all + [.separator(), item(L.menu_quit, #selector(quit))]
    }

    @objc func pressPrimary() {
        let writes = model.primaryAction == .protect || model.primaryAction == .repair
        // "WeChat is running" has to come up in front; this is a click, not a background check.
        if writes { surface.activate() }
        model.pressPrimary { [weak self] in
            // One line cannot explain a failed write; the main window can.
            guard writes, let self, self.model.errorMessage != nil else { return }
            self.openMain()
        }
    }

    @objc func recheck() { Task { await model.recheck() } }
    @objc func openMain() { openMainWindow(); surface.activate() }
    @objc private func quit() { NSApp.terminate(nil) }
}

/// SwiftUI constructs App before NSApp exists on macOS 15. Install AppKit UI
/// only after launch; App.init must remain safe with NSApp == nil.
@MainActor
final class UnrevokeAppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    var showMainWindow: (() -> Void)?
    private var owesTerminateReply = false

    func applicationWillFinishLaunching(_ notification: Notification) {
        LaneSignal.enterQuietIfAsked()
        guard !LaneSignal.quiet else { return }
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        let action = UNNotificationAction(identifier: ReapplyNotification.actionID,
                                          title: L.notif_reapply, options: [.foreground])
        center.setNotificationCategories([
            UNNotificationCategory(identifier: ReapplyNotification.categoryID, actions: [action],
                                   intentIdentifiers: [], options: [])
        ])
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        AppGuide.content = FirstRun.guide
        AppGuide.offscreen = LaneSignal.quiet
        let configuration = ProductLifecycle.makeConfiguration()
        ProductSettings.install(configuration: configuration)
        AppLifecycleCLI.follow(configuration)
        LoginItem.shared.follow()
        AppLifecycleUI.install(name: ProductLifecycle.name, configuration: configuration,
                               updateSource: ProductLifecycle.updateSource())
        AppLifecycleUI.shared.canInstallUpdate = { !WriteActivity.shared.isRunning }
        guard !LaneSignal.quiet else { return }
        AppPresence.shared.openMainWindow = { [weak self] in self?.showMainWindow?() }
        AppPresence.shared.follow()
        // Opened at login or in the background, the guide waits until its owner comes to the app.
        AppGuide.showOnFirstLaunch(over: nil)
        guard Self.launchedAtLogin else { return }
        // No window comes up at login, so nothing else would start the checks "Start at login" is there for.
        AppModel.shared.start(for: .login)
        if AppPlacement.read(ProductLifecycle.preferences()).startsWithoutWindow(atLogin: true) { closeFirstWindow() }
    }

    private static var launchedAtLogin: Bool {
        guard let event = NSAppleEventManager.shared().currentAppleEvent, event.eventID == AEEventID(kAEOpenApplication) else { return false }
        return event.paramDescriptor(forKeyword: AEKeyword(keyAEPropData))?.enumCodeValue == OSType(keyAELaunchedAsLogInItem)
    }

    /// SwiftUI opens its window around the end of launching, sometimes a little later. Close that one window, then stop
    /// looking: any later one was asked for.
    private func closeFirstWindow(attempts: Int = 20) {
        let windows = NSApp.windows.filter(MenuBarResident.isMainWindow)
        windows.forEach { $0.close() }
        guard windows.isEmpty, attempts > 0 else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in self?.closeFirstWindow(attempts: attempts - 1) }
    }

    /// Opened again from Finder, Spotlight or the Dock with no window up: the way back in even when the menu bar icon
    /// is hidden behind the notch or switched off in System Settings.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        guard !hasVisibleWindows, let showMainWindow else { return true }
        showMainWindow()
        return false
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    /// A write in progress finishes first: its engine would go on alone, with no check, record or reopened WeChat after it.
    /// A quit sent by the system (log out, the Dock) is held open so that a log out waits instead of being cancelled. ⌘Q is
    /// declined and asked again afterwards: holding it open blocks the main queue when `terminate` was called from there,
    /// and the write needs that queue to finish.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard WriteActivity.shared.isRunning else { return .terminateNow }
        if NSAppleEventManager.shared().currentAppleEvent != nil { owesTerminateReply = true }
        let owesReply = owesTerminateReply
        WriteActivity.shared.quitWhenDone {
            if owesReply { sender.reply(toApplicationShouldTerminate: true) } else { sender.terminate(nil) }
        }
        return owesReply ? .terminateLater : .terminateCancel
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            didReceive response: UNNotificationResponse) async {
        let content = response.notification.request.content
        let target = ReapplyNotification.Target(action: response.actionIdentifier, category: content.categoryIdentifier,
                                                userInfo: content.userInfo)
        guard target != nil || response.actionIdentifier == UNNotificationDefaultActionIdentifier else { return }
        await MainActor.run {
            ReapplyNotification.pending = target
            showMainWindow?()
            if #available(macOS 14.0, *) { NSApp.activate() }
            else { NSApp.activate(ignoringOtherApps: true) }
            NotificationCenter.default.post(name: ReapplyNotification.requested, object: nil)
        }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .list]
    }
}

struct UnrevokeApp: App {
    @NSApplicationDelegateAdaptor(UnrevokeAppDelegate.self) private var delegate

    var body: some Scene {
        Window("WeChatUnrevoke", id: "main") {
            if LaneSignal.quiet {
                QuietDoctorScreen()
            } else {
                ContentView()
            }
        }
        .defaultSize(width: 620, height: 720)
        .windowResizability(.contentMinSize)
        .commands { MainWindowCommands(delegate: delegate) }
    }
}

/// The commands exist from launch on, with or without a window, so the menu bar icon can always open the main one.
private struct MainWindowCommands: Commands {
    let delegate: UnrevokeAppDelegate
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        let action = openWindow
        let _ = delegate.showMainWindow = { action(id: "main") }
        CommandGroup(replacing: .newItem) {}
        CommandGroup(replacing: .help) { // the system's own item opens nothing
            ForEach(AppGuide.helpMenuItems(), id: \.title) { item in
                Button(item.title) { NSApp.sendAction(item.action!, to: item.target, from: item) }
            }
        }
    }
}

/// Show the real first screen for a hidden launch, without starting automatic patching.
private struct QuietDoctorScreen: View {
    @StateObject private var model = AppModel(readOnly: true)

    var body: some View {
        ContentView(model: model, automaticallyStart: false, login: .shared)
            .background(Color(nsColor: .windowBackgroundColor))
            .task {
                LaneSignal.applyWindowFrame()
                LoginItem.shared.refresh()
                await model.refresh()
                LaneSignal.ready("doctor")
            }
    }
}
