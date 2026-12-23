import SwiftUI
import AppKit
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
        if let code = ProductLifecycle.commandMode(words) {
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
        let configuration = ProductLifecycle.makeConfiguration()
        ProductSettings.install(configuration: configuration)
        AppLifecycleCLI.follow(configuration)
        LoginItem.shared.follow()
        AppLifecycleUI.install(name: ProductLifecycle.name, configuration: configuration,
                               updateSource: ProductLifecycle.updateSource())
        AppLifecycleUI.shared.canInstallUpdate = { !WriteActivity.shared.isRunning }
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
                MainWindow(delegate: delegate)
            }
        }
        .defaultSize(width: 620, height: 720)
        .windowResizability(.contentMinSize)
        .commands {
            CommandGroup(replacing: .newItem) {}
        }
    }
}

private struct MainWindow: View {
    let delegate: UnrevokeAppDelegate
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        ContentView().onAppear {
            let action = openWindow
            delegate.showMainWindow = { action(id: "main") }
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
