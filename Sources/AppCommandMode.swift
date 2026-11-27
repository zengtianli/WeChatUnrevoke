import Combine
import Foundation
import ServiceManagement

/// Commands that must execute inside the real main app bundle, before SwiftUI
/// starts. No NSApplication, window, dialog or System Settings is opened here.
@MainActor
enum AppCommandMode {
    enum LoginStatus: String {
        case notRegistered, enabled, requiresApproval, notFound, unknown
    }

    /// A closure seam keeps fixture tests away from the user's login items.
    struct LoginService {
        var status: () -> LoginStatus
        var register: () throws -> Void
        var unregister: () throws -> Void

        static var mainApp: LoginService {
            LoginService(status: {
                switch SMAppService.mainApp.status {
                case .notRegistered: return .notRegistered
                case .enabled: return .enabled
                case .requiresApproval: return .requiresApproval
                case .notFound: return .notFound
                @unknown default: return .unknown
                }
            }, register: { try SMAppService.mainApp.register() },
               unregister: { try SMAppService.mainApp.unregister() })
        }
    }

    /// `arguments` excludes argv[0]. nil means this is not a command-mode launch.
    static func run(arguments: [String]) -> Int32? {
        guard arguments.first == "--login" else { return nil }
        let code = run(arguments: arguments, service: .mainApp, output: { print($0) })
        // A window that is open in another process re-reads the system state (LoginItem.follow).
        if ["on", "off"].contains(arguments.dropFirst().first ?? ""), arguments.contains("--yes"),
           !arguments.contains("--dry-run") {
            LoginItem.announceExternalChange()
        }
        return code
    }

    /// Exit codes: 0 success, 1 service/readback failure, 2 usage,
    /// 3 explicit confirmation missing, 4 System Settings approval required.
    static func run(arguments: [String], service: LoginService, output: (String) -> Void) -> Int32? {
        guard arguments.first == "--login" else { return nil }
        let json = arguments.contains("--json")
        let zh = (Locale.preferredLanguages.first ?? "en").hasPrefix("zh")
        func text(_ chinese: String, _ english: String) -> String { zh ? chinese : english }
        var result: [String: Any] = ["command": "login", "changed": false,
                                     "dry_run": arguments.contains("--dry-run")]
        func finish(_ code: Int32, _ message: String, error: String? = nil) -> Int32 {
            result["ok"] = code == 0
            result["message"] = message
            if let error { result["error"] = error }
            if json {
                // The payload contains only JSON primitives owned by this command.
                let data = try! JSONSerialization.data(withJSONObject: result, options: [.sortedKeys])
                output(String(decoding: data, as: UTF8.self))
            } else {
                output(message)
            }
            return code
        }
        func observe(_ status: LoginStatus) {
            result["status"] = status.rawValue
            result["enabled"] = status == .enabled
            result["requires_approval"] = status == .requiresApproval
        }
        func unavailable(_ status: LoginStatus) -> Int32? {
            if status == .requiresApproval {
                result["next_step"] = text("请在系统设置 → 通用 → 登录项中允许 WeChatUnrevoke。",
                    "Allow WeChatUnrevoke in System Settings → General → Login Items.")
                return finish(4, text("登录项已登记，但仍需你在系统设置中允许。",
                    "The login item is registered but still requires your approval in System Settings."),
                    error: "requires_approval")
            }
            // `.notFound` is what macOS reports for an app that was never registered: that is
            // "off", the same as the switches in the window show it. Only an unknown answer fails.
            if status == .unknown {
                return finish(1, text("无法确认本应用的登录项状态，请从完整的 App 包运行命令。",
                    "The app's login-item state is unavailable. Run this command from the complete app bundle."),
                    error: "service_unavailable")
            }
            return nil
        }

        let actions = ["status", "on", "off"]
        let flags = Array(arguments.dropFirst(2))
        guard arguments.count >= 2, actions.contains(arguments[1]),
              flags.allSatisfy({ ["--json", "--dry-run", "--yes"].contains($0) }),
              Set(flags).count == flags.count else {
            return finish(2, "Usage: --login status|on|off [--json] [--dry-run] [--yes]", error: "invalid_arguments")
        }
        let action = arguments[1]
        result["action"] = action
        let before = service.status()
        observe(before)
        // "Off" is either removed (notRegistered) or never registered (notFound).
        func matches(_ status: LoginStatus) -> Bool {
            action == "on" ? status == .enabled : status == .notRegistered || status == .notFound
        }
        let changeNeeded = action != "status" && !matches(before)
        result["would_change"] = changeNeeded

        if action == "status" {
            if let code = unavailable(before) { return code }
            if before == .notFound {
                return finish(0, text("开机自动运行没开（系统里还没有登记过本应用）。",
                    "Launch at login is off (this app has never been registered with the system)."))
            }
            return finish(0, before == .enabled
                ? text("开机自动运行已开启。", "Launch at login is enabled.")
                : text("开机自动运行已关闭。", "Launch at login is disabled."))
        }
        if arguments.contains("--dry-run") {
            if let code = unavailable(before) { return code }
            return finish(0, changeNeeded
                ? text("预览完成；将修改登录项，当前未作更改。", "Preview complete; the login item would change. Nothing was changed.")
                : text("预览完成；登录项已经符合请求，当前未作更改。", "Preview complete; the login item already matches. Nothing was changed."))
        }
        guard arguments.contains("--yes") else {
            result["confirmation_required"] = true
            return finish(3, text("修改登录项需要显式确认；加 --yes 执行，或用 --dry-run 预览。",
                "Changing login items requires explicit confirmation. Add --yes to apply or --dry-run to preview."),
                error: "confirmation_required")
        }
        // Disabling can withdraw a pending registration. Enabling a registration
        // that awaits approval cannot substitute for the user's Settings choice.
        if before == .unknown || (action == "on" && before == .requiresApproval) {
            return unavailable(before)
        }
        if !changeNeeded {
            return finish(0, text("登录项已经符合请求，无需更改。", "The login item already matches; no change is needed."))
        }

        result["previous_status"] = before.rawValue
        do {
            if action == "on" { try service.register() } else { try service.unregister() }
        } catch {
            // Even an API error may follow a partial change. Always read back.
            let after = service.status()
            observe(after)
            result["changed"] = after != before
            let failure = error as NSError
            result["service_error"] = ["domain": failure.domain, "code": failure.code,
                                       "message": failure.localizedDescription]
            if after == .requiresApproval { return unavailable(after) }
            return finish(1, text("登录项操作失败；结果已重新读取，请检查错误详情。",
                "The login-item operation failed; its state was read back. Check the error details."), error: "operation_failed")
        }
        let after = service.status()
        observe(after)
        result["changed"] = after != before
        if let code = unavailable(after) { return code }
        guard matches(after) else {
            return finish(1, text("操作已返回，但登录项尚未达到请求状态；请重新查询。",
                "The operation returned, but the login item does not yet match the request. Check its status again."),
                error: "state_mismatch")
        }
        return finish(0, action == "on"
            ? text("开机自动运行已开启。", "Launch at login is enabled.")
            : text("开机自动运行已关闭。", "Launch at login is disabled."))
    }
}

/// "Launch at login" as the system reports it. The switch in the main window, the one in
/// Settings and `--login` all read and write through the same `LoginService`; nothing is
/// remembered here, so a registration that macOS has not approved never shows as working.
@MainActor
final class LoginItem: ObservableObject {
    static let shared = LoginItem(service: .mainApp)
    /// Reads "not registered" and changes nothing: offscreen renders, measurements and guides.
    static var detached: LoginItem {
        LoginItem(service: .init(status: { .notRegistered }, register: {}, unregister: {}), openSettings: {})
    }
    /// Posted in this process after every read that changed the state and after every write.
    static let changed = Notification.Name("UnrevokeLoginItemChanged")
    private static let externalChange = Notification.Name("io.github.zengtianli.unrevoke.loginItemChanged")

    @Published private(set) var status: AppCommandMode.LoginStatus
    /// Why the last change did not go through (the system's own words); nil once a change
    /// succeeds, or once a read-back shows the switch where that change wanted it.
    @Published private(set) var failure: String?
    /// What the failed change asked for (on or off), so a later read can tell it is settled.
    private var failedWish: Bool?
    private let service: AppCommandMode.LoginService
    private let openSettings: () -> Void
    private var following: NSObjectProtocol?

    init(service: AppCommandMode.LoginService,
         openSettings: @escaping () -> Void = { SMAppService.openSystemSettingsLoginItems() }) {
        self.service = service
        self.openSettings = openSettings
        status = service.status()
    }

    /// What the switch shows: registered with the system, approved or not.
    var isOn: Bool { status == .enabled || status == .requiresApproval }
    /// Registered, but it will not launch until the user allows it in System Settings → Login Items.
    var needsApproval: Bool { status == .requiresApproval }

    /// Read the system state again (the app became active, a window appeared, a command changed it).
    func refresh() {
        let now = service.status()
        let moved = now != status
        if moved { status = now }
        // e.g. refused here, then allowed in System Settings: the old reason no longer applies.
        let settled = clearSettledFailure()
        guard moved || settled else { return }
        NotificationCenter.default.post(name: LoginItem.changed, object: self)
    }

    /// The one write path for both switches. Whatever the call returns, the state is read back.
    func set(_ on: Bool) {
        failure = nil
        failedWish = nil
        let before = service.status()
        let registered = before == .enabled || before == .requiresApproval
        do {
            // A registration that awaits approval is not registered twice: only the user can allow it.
            if on, !registered { try service.register() }
            if !on, registered { try service.unregister() }
        } catch {
            failure = error.localizedDescription
            failedWish = on
        }
        // Assign even when unchanged: a switch that was flipped must fall back to the real state.
        status = service.status()
        _ = clearSettledFailure()
        NotificationCenter.default.post(name: LoginItem.changed, object: self)
    }

    /// A failure stays only while the system's state is still not what that change asked for.
    private func clearSettledFailure() -> Bool {
        guard failure != nil, let wish = failedWish, isOn == wish else { return false }
        failure = nil
        failedWish = nil
        return true
    }

    func openLoginItemsSettings() { openSettings() }

    /// Follow changes made by `unrevoke login on|off` while a window is open.
    func follow() {
        guard following == nil else { return }
        following = DistributedNotificationCenter.default().addObserver(
            forName: LoginItem.externalChange, object: Bundle.main.bundleIdentifier, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
    }

    static func announceExternalChange() {
        DistributedNotificationCenter.default().postNotificationName(
            externalChange, object: Bundle.main.bundleIdentifier, userInfo: nil, deliverImmediately: true)
    }
}
