import Foundation

@main
@MainActor
struct LoginCommandTests {
    final class Fixture {
        var state: AppCommandMode.LoginStatus
        var reads = 0, registrations = 0, removals = 0
        var registrationResult: AppCommandMode.LoginStatus = .enabled
        var removalResult: AppCommandMode.LoginStatus = .notRegistered
        var registrationError: Error?
        var removalError: Error?

        init(_ state: AppCommandMode.LoginStatus) { self.state = state }
        var service: AppCommandMode.LoginService {
            .init(status: { self.reads += 1; return self.state }, register: {
                self.registrations += 1
                self.state = self.registrationResult
                if let error = self.registrationError { throw error }
            }, unregister: {
                self.removals += 1
                self.state = self.removalResult
                if let error = self.removalError { throw error }
            })
        }
    }

    static var checked = 0
    static func expect(_ value: Bool, _ name: String) {
        guard value else { fatalError("FAIL: \(name)") }
        checked += 1
    }
    static func invoke(_ fixture: Fixture, _ args: [String]) -> (Int32?, [String: Any]) {
        var lines: [String] = []
        let code = AppCommandMode.run(arguments: args, service: fixture.service, output: { lines.append($0) })
        if code == nil { expect(lines.isEmpty, "unhandled invocation has no output"); return (nil, [:]) }
        expect(lines.count == 1, "one structured result per command")
        let value = try! JSONSerialization.jsonObject(with: Data(lines[0].utf8)) as! [String: Any]
        expect(value["ok"] as? Bool == (code == 0), "JSON success agrees with exit code")
        return (code, value)
    }

    /// The object behind both "Launch at login" switches (main window and Settings).
    static func loginItemSwitch() {
        var opened = 0, announced = 0
        let observer = NotificationCenter.default.addObserver(forName: LoginItem.changed, object: nil, queue: nil) { _ in announced += 1 }
        defer { NotificationCenter.default.removeObserver(observer) }
        func item(_ f: Fixture) -> LoginItem { LoginItem(service: f.service, openSettings: { opened += 1 }) }

        for (state, on, pending) in [(AppCommandMode.LoginStatus.notRegistered, false, false), (.notFound, false, false),
                                     (.unknown, false, false), (.enabled, true, false), (.requiresApproval, true, true)] {
            let f = Fixture(state)
            let login = item(f)
            expect(login.isOn == on && login.needsApproval == pending && f.registrations + f.removals == 0,
                   "switch starts from the system state, not a stored value")
        }
        let f = Fixture(.notRegistered)
        let login = item(f)
        login.set(true)
        expect(login.isOn && !login.needsApproval && f.registrations == 1 && login.failure == nil, "on registers and reads back")
        login.set(true)
        expect(f.registrations == 1, "already on: not registered twice")
        f.state = .notRegistered            // removed in System Settings behind the app's back
        announced = 0
        login.refresh()
        expect(!login.isOn && announced == 1, "refresh picks up a change made outside the app")
        login.refresh()
        expect(announced == 1, "refresh without a change announces nothing")
        f.registrationResult = .requiresApproval
        login.set(true)
        expect(login.isOn && login.needsApproval && f.registrations == 2, "pending approval is shown, not hidden behind an on switch")
        login.set(true)
        expect(f.registrations == 2, "a pending registration is not registered again")
        login.openLoginItemsSettings()
        expect(opened == 1, "the approval note opens Login Items")
        f.state = .enabled                  // the user allowed it
        login.refresh()
        expect(login.isOn && !login.needsApproval, "approval is read back")
        login.set(false)
        expect(!login.isOn && f.removals == 1, "off unregisters")
        login.set(false)
        expect(f.removals == 1, "already off: nothing to remove")
        let pending = Fixture(.requiresApproval)
        let waiting = item(pending)
        waiting.set(false)
        expect(!waiting.isOn && pending.removals == 1, "off withdraws a registration that awaits approval")
        let refused = Fixture(.notRegistered)
        refused.registrationResult = .notRegistered
        refused.registrationError = NSError(domain: "LoginFixture", code: 44, userInfo: [NSLocalizedDescriptionKey: "refused"])
        let denied = item(refused)
        denied.set(true)
        expect(!denied.isOn && denied.failure == "refused" && refused.reads >= 2, "a refused registration falls back to the real state and says why")
        denied.refresh()
        expect(denied.failure == "refused", "a re-read that still shows it off keeps the reason")
        refused.state = .enabled            // allowed some other way (System Settings, the command line)
        announced = 0
        denied.refresh()
        expect(denied.isOn && denied.failure == nil && announced == 1, "a re-read that shows it on clears the old reason")
        refused.state = .notRegistered
        denied.refresh()
        refused.registrationError = nil
        refused.registrationResult = .enabled
        denied.set(true)
        expect(denied.isOn && denied.failure == nil, "the next successful change clears the failure")
        // Same rule for a failed "off": the reason stays while it is still on, and goes once it reads off.
        let stuck = Fixture(.enabled)
        stuck.removalResult = .enabled
        stuck.removalError = NSError(domain: "LoginFixture", code: 45, userInfo: [NSLocalizedDescriptionKey: "kept"])
        let sticky = item(stuck)
        sticky.set(false)
        sticky.refresh()
        expect(sticky.isOn && sticky.failure == "kept", "a failed off keeps its reason while still on")
        stuck.state = .notRegistered
        sticky.refresh()
        expect(!sticky.isOn && sticky.failure == nil, "a failed off clears once it reads off")
        let partial = Fixture(.notRegistered)
        partial.registrationError = NSError(domain: "LoginFixture", code: 46, userInfo: [NSLocalizedDescriptionKey: "late"])
        let partly = item(partial)          // the call threw, but the system did register it
        partly.set(true)
        expect(partly.isOn && partly.failure == nil, "an error whose read-back already shows on is not shown")
        let detached = LoginItem.detached
        detached.set(true)
        expect(!detached.isOn && detached.failure == nil, "the detached item never claims to be on")
    }

    static func main() {
        for args in [[], ["--ui-self-test"], ["--background-measure"], ["--other", "--login", "on"]] {
            let f = Fixture(.notRegistered)
            expect(invoke(f, args).0 == nil && f.reads == 0, "non-login launch leaves app flow untouched")
        }
        for args in [["--login", "--json"], ["--login", "invalid", "--json"],
                     ["--login", "on", "--json", "--force"], ["--login", "on", "--json", "--json"],
                     ["--login", "on", "off", "--json"]] {
            let f = Fixture(.notRegistered)
            let result = invoke(f, args)
            expect(result.0 == 2 && result.1["error"] as? String == "invalid_arguments" && f.reads == 0,
                   "invalid syntax never reads or mutates service")
        }
        for state in [AppCommandMode.LoginStatus.enabled, .notRegistered] {
            let f = Fixture(state)
            let result = invoke(f, ["--login", "status", "--json"])
            expect(result.0 == 0 && result.1["status"] as? String == state.rawValue && f.reads == 1,
                   "status reports registered state")
            expect(f.registrations == 0 && f.removals == 0, "status is read-only")
        }
        for action in ["on", "off"] {
            let f = Fixture(action == "on" ? .notRegistered : .enabled)
            let refused = invoke(f, ["--login", action, "--json"])
            expect(refused.0 == 3 && refused.1["confirmation_required"] as? Bool == true,
                   "write requires explicit confirmation")
            let preview = invoke(f, ["--login", action, "--json", "--dry-run", "--yes"])
            expect(preview.0 == 0 && preview.1["would_change"] as? Bool == true
                   && preview.1["changed"] as? Bool == false && f.registrations == 0 && f.removals == 0,
                   "dry-run never registers even with yes")
            let applied = invoke(f, ["--login", action, "--json", "--yes"])
            expect(applied.0 == 0 && applied.1["changed"] as? Bool == true
                   && f.state == (action == "on" ? .enabled : .notRegistered), "confirmed operation reads back requested state")
            let noop = invoke(f, ["--login", action, "--json", "--yes"])
            expect(noop.0 == 0 && noop.1["changed"] as? Bool == false
                   && f.registrations + f.removals == 1, "repeat request is idempotent")
        }
        for action in ["status", "on"] {
            let f = Fixture(.requiresApproval)
            let result = invoke(f, ["--login", action, "--json", "--yes"])
            expect(result.0 == 4 && result.1["requires_approval"] as? Bool == true
                   && result.1["next_step"] as? String != nil && f.registrations == 0,
                   "pending approval is explicit and cannot be bypassed")
        }
        let pending = Fixture(.notRegistered)
        pending.registrationResult = .requiresApproval
        let approval = invoke(pending, ["--login", "on", "--json", "--yes"])
        expect(approval.0 == 4 && pending.reads == 2 && approval.1["changed"] as? Bool == true,
               "registration returning success still checks pending approval")
        expect(invoke(pending, ["--login", "off", "--json", "--yes"]).0 == 0 && pending.removals == 1,
               "off withdraws a pending registration")
        let unknown = Fixture(.unknown)
        let unknownResult = invoke(unknown, ["--login", "on", "--json", "--yes"])
        expect(unknownResult.0 == 1 && unknownResult.1["error"] as? String == "service_unavailable"
               && unknown.registrations == 0, "unavailable service fails closed")
        // macOS answers notFound for an app that was never registered: "off", like the switches show it.
        let never = Fixture(.notFound)
        let neverStatus = invoke(never, ["--login", "status", "--json"])
        expect(neverStatus.0 == 0 && neverStatus.1["status"] as? String == "notFound"
               && neverStatus.1["enabled"] as? Bool == false && neverStatus.1["error"] == nil
               && (neverStatus.1["message"] as? String ?? "").isEmpty == false, "never registered reads as off, exit 0")
        var neverText = ""
        expect(AppCommandMode.run(arguments: ["--login", "status"], service: never.service, output: { neverText = $0 }) == 0
               && (neverText.contains("没开") || neverText.contains("is off")), "plain status says it is off")
        let neverOff = invoke(never, ["--login", "off", "--json", "--yes"])
        expect(neverOff.0 == 0 && neverOff.1["changed"] as? Bool == false && never.removals == 0,
               "off on a never-registered app is already off")
        let neverPreview = invoke(never, ["--login", "on", "--json", "--dry-run", "--yes"])
        expect(neverPreview.0 == 0 && neverPreview.1["would_change"] as? Bool == true && never.registrations == 0,
               "on previews a registration for a never-registered app")
        let neverOn = invoke(never, ["--login", "on", "--json", "--yes"])
        expect(neverOn.0 == 0 && neverOn.1["changed"] as? Bool == true && never.registrations == 1
               && never.state == .enabled, "on registers a never-registered app, like the switch does")
        let gone = Fixture(.enabled)
        gone.removalResult = .notFound   // some systems read notFound right after unregistering
        let goneResult = invoke(gone, ["--login", "off", "--json", "--yes"])
        expect(goneResult.0 == 0 && goneResult.1["changed"] as? Bool == true && gone.removals == 1,
               "off that reads back notFound is off")
        let stillMissing = Fixture(.notFound)
        stillMissing.registrationResult = .notFound
        expect(invoke(stillMissing, ["--login", "on", "--json", "--yes"]).1["error"] as? String == "state_mismatch",
               "a registration that still reads notFound does not claim enabled")
        let failure = Fixture(.notRegistered)
        failure.registrationError = NSError(domain: "LoginFixture", code: 42)
        let failed = invoke(failure, ["--login", "on", "--json", "--yes"])
        expect(failed.0 == 1 && failure.reads == 2 && failed.1["status"] as? String == "enabled"
               && failed.1["changed"] as? Bool == true && failed.1["service_error"] is [String: Any],
               "throwing write preserves error and actual partially changed state")
        let removal = Fixture(.enabled)
        removal.removalResult = .enabled
        removal.removalError = NSError(domain: "LoginFixture", code: 43)
        let removalFailure = invoke(removal, ["--login", "off", "--json", "--yes"])
        expect(removalFailure.0 == 1 && removal.reads == 2 && removalFailure.1["changed"] as? Bool == false,
               "failed removal is read back without claiming success")
        let mismatch = Fixture(.notRegistered)
        mismatch.registrationResult = .notRegistered
        let mismatchResult = invoke(mismatch, ["--login", "on", "--json", "--yes"])
        expect(mismatchResult.0 == 1 && mismatchResult.1["error"] as? String == "state_mismatch",
               "API success alone cannot claim enabled")
        var text = ""
        let human = Fixture(.enabled)
        expect(AppCommandMode.run(arguments: ["--login", "status"], service: human.service,
                                  output: { text = $0 }) == 0 && !text.isEmpty && !text.hasPrefix("{"),
               "plain status is readable without JSON")
        loginItemSwitch()
        print("Login command: \(checked) fixture assertions passed; no real login-item registration")
    }
}
