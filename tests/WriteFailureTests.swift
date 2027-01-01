import AppKit
import Foundation

/// Refuses every request: starting the checks also downloads the patch database, and a test must not.
final class NoNetwork: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() { client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet)) }
    override func stopLoading() {}
}

/// What NSWorkspace reports when WeChat quits; no such process exists.
final class QuitWeChat: NSRunningApplication {
    override var bundleIdentifier: String? { Engine.wechatBundleID }
}

// Runs the real AppModel -> Engine -> child-process path against an isolated CLI fixture.
@main
struct WriteFailureTests {
    @MainActor static func main() async throws {
        let fm = FileManager.default
        let resources = Bundle.main.resourceURL!
        let cli = resources.appendingPathComponent("wechattweak")
        let fixture = resources.appendingPathComponent("doctor.json")
        let app = resources.appendingPathComponent("WeChat.app")
        try fm.createDirectory(at: app, withIntermediateDirectories: true)
        let defaults = UserDefaults.standard
        defaults.set(app.path, forKey: "weChatPath")
        defaults.set(false, forKey: "autoRepatch")
        // The shared write lock lives in the support directory; keep it out of the real one.
        let support = resources.appendingPathComponent("support")
        defaults.set(support.path, forKey: "supportDirectory")
        defer {
            for key in ["weChatPath", "supportDirectory", "autoRepatch", "lastBuild", "everProtected", "variant"] {
                defaults.removeObject(forKey: key)
            }
        }
        func doctor(_ overall: String = "unprotected", running: Bool = false) throws {
            let object: [String: Any] = [
                "overall": overall, "build": "269136", "app_path": app.path,
                "config_known": true, "running": running, "writable": true,
                "entitlements_ok": true, "entitlement_key_count": 15
            ]
            try JSONSerialization.data(withJSONObject: object).write(to: fixture)
        }
        func engine(_ patch: String) throws {
            let script = """
            #!/bin/sh
            case "$1" in
              doctor) /bin/cat \(Engine.shellQuote(fixture.path));;
              patch|restore) \(patch);;
              *) exit 99;;
            esac
            """
            try script.write(to: cli, atomically: true, encoding: .utf8)
            try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: cli.path)
        }
        try doctor()
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let legacy = try decoder.decode(DoctorStatus.self, from: Data(contentsOf: fixture))
        precondition(legacy.fullVersion == nil && legacy.shortVersion == nil && legacy.installChannel == nil)
        precondition(legacy.hostArch == nil && legacy.archSupported && legacy.writeBlockers.isEmpty)
        precondition(legacy.availableVariants == nil && legacy.onlyVariant == nil)
        var reported = try JSONSerialization.jsonObject(with: Data(contentsOf: fixture)) as! [String: Any]
        reported["build"] = "269602"
        reported["full_version"] = "4.1.13.11"
        reported["short_version"] = "4.1.13"
        reported["install_channel"] = "appStore"
        reported["writable"] = false
        reported["update_block"] = "notApplicable"
        let appStore = try decoder.decode(DoctorStatus.self, from: JSONSerialization.data(withJSONObject: reported))
        precondition(appStore.overall == .unprotected && appStore.entitlementsOK && appStore.needsAdmin)
        precondition(appStore.fullVersion == "4.1.13.11" && appStore.shortVersion == "4.1.13"
                     && appStore.installChannel == "appStore" && appStore.build == "269602")
        let reportedError = EngineError.writeFailure(code: 1, output:
            "Anti-revoke: NOT applied — You don’t have permission to save the file “wechat.dylib” in the folder “Resources”.")
        precondition(reportedError.localizedDescription == L.err_writePermissionDenied)
        // A newer engine names the cause itself; the GUI shows that cause's fix and no other.
        reported["host_arch"] = "x86_64"
        reported["arch_supported"] = false
        reported["write_blockers"] = ["needsAdmin", "immutable"]
        let diagnosed = try decoder.decode(DoctorStatus.self, from: JSONSerialization.data(withJSONObject: reported))
        reported["available_variants"] = ["keeptip"]
        let intel = try decoder.decode(DoctorStatus.self, from: JSONSerialization.data(withJSONObject: reported))
        precondition(intel.onlyVariant == .keeptip)
        reported["available_variants"] = ["keeptip", "silent"]
        let both = try decoder.decode(DoctorStatus.self, from: JSONSerialization.data(withJSONObject: reported))
        precondition(both.onlyVariant == nil)
        precondition(legacy.multiInstance == nil && both.multiInstance == nil)
        reported["multi_instance"] = "patched"
        let twice = try decoder.decode(DoctorStatus.self, from: JSONSerialization.data(withJSONObject: reported))
        precondition(twice.multiInstance == "patched")
        // An App Store WeChat the engine replaces as a whole: no password, but not in the background either.
        precondition(!twice.leavesOriginal && twice.keptOriginals.isEmpty)
        reported["writable"] = true
        reported["write_method"] = "replace"
        reported["kept_originals"] = [["path": "/Applications/WeChat-1-before-wechattweak", "build": "1", "matches_installed": false]]
        let replaced = try decoder.decode(DoctorStatus.self, from: JSONSerialization.data(withJSONObject: reported))
        precondition(!replaced.needsAdmin && replaced.leavesOriginal && replaced.keptOriginals.first?.matchesInstalled == false)
        // Started at login, the window stays away only where the menu bar icon is there instead.
        precondition(!AppPlacement.dock.startsWithoutWindow(atLogin: true))
        precondition([AppPlacement.menuBar, .both].allSatisfy { $0.startsWithoutWindow(atLogin: true) && !$0.startsWithoutWindow(atLogin: false) })
        precondition(diagnosed.hostArch == "x86_64" && !diagnosed.archSupported
                     && diagnosed.writeBlockers == ["needsAdmin", "immutable"])
        let locked = EngineError.writeFailure(code: 1, output: """
            Anti-revoke: NOT applied — You don’t have permission to save the file “wechat.dylib” in the folder “Resources”.
            Write blocked: immutable
              Locked (immutable flag) on: /Applications/WeChat.app/Contents/Resources/wechat.dylib.
            """)
        guard case .writeBlocked(let codes, _) = locked, codes == ["immutable"] else { preconditionFailure("\(locked)") }
        precondition(locked.localizedDescription == L.err_writeBlocked(["immutable"]))
        precondition(!locked.localizedDescription.contains("App Management") && !locked.localizedDescription.contains("App 管理"))
        precondition(locked.diagnosticOutput.contains("Write blocked: immutable"))
        let tcc = EngineError.writeFailure(code: 1, output: "Write blocked: appManagement\n  Owner, permission bits ...")
        precondition(tcc.localizedDescription == L.err_writeBlocked(["appManagement"]))
        // Issue #8 as reported (1.0.12, App Store 269602): the administrator prompt was passed, the root write
        // was still refused, and the engine named App Management. The osascript prefix and the per-feature
        // summary must not hide that verdict, and the fix must cover a grant left over from an older version:
        // an ad-hoc build is identified by its code hash, so the switch can read "on" for a previous update.
        let issue8 = EngineError.writeFailure(code: 1, output: """
            0:365: execution error: Error: Nothing was patched:
              Anti-revoke: NOT applied — You don’t have permission to save the file “wechat.dylib” in the folder “Resources”.
              Update block: NOT applied — App Store install: this build has no in-app updater (the App Store updates it), so there is nothing to block. Turn off App Store automatic updates to keep the patch.
              Write blocked: appManagement
                Owner, permission bits, lock flags and ACLs all allow this write, yet macOS refused it. (1)
            """)
        guard case .writeBlocked(let issue8Codes, _) = issue8, issue8Codes == ["appManagement"] else {
            preconditionFailure("\(issue8)")
        }
        let appManagementFix = issue8.localizedDescription
        precondition(appManagementFix.contains(String(localized: "App Management")))
        precondition(appManagementFix.contains(String(localized: "remove it with −, then add this copy with +")),
                     "A stale grant from an earlier version needs its own step")
        precondition(!appManagementFix.contains("chflags") && !appManagementFix.contains("ls -le"))
        precondition(issue8.diagnosticOutput.contains("0:365: execution error"))
        // Issue #16 (1.0.18, App Store 270416, macOS 27): the same refusal of an administrator write, with
        // App Management already granted. The root process is started by launchd, not by this app, so the
        // grant does not reach it: never send that user back to the App Management list.
        let issue16 = EngineError.writeFailure(code: 1, output: issue8.diagnosticOutput, admin: true)
        guard case .writeBlocked(let issue16Codes, _) = issue16, issue16Codes == ["appManagementAsAdmin"] else {
            preconditionFailure("\(issue16)")
        }
        precondition(issue16.localizedDescription.contains("mac.weixin.qq.com"))
        precondition(!issue16.localizedDescription.contains(String(localized: "remove it with −, then add this copy with +")))
        precondition(issue16.diagnosticOutput == issue8.diagnosticOutput)
        let lockedAsAdmin = EngineError.writeFailure(code: 1, output: "Write blocked: immutable", admin: true)
        precondition(lockedAsAdmin.localizedDescription == L.err_writeBlocked(["immutable"]))
        print("PASS: issue #16 administrator write refused by macOS points to the website edition, not to a re-grant")
        print("PASS: issue #8 report maps to App Management, including the re-grant step after an update")
        print("PASS: engine-named write blockers map to their own fix; arch/blocker fields decode with legacy fallback")
        print("PASS: optional version/channel fields decode; older engines fall back; App Store write access stays separate from entitlements")
        try engine("echo 'update locator failed for 269136' >&2; exit 42")
        // Short-lived processes and concurrent exits must complete without a
        // waiter missing the exit notification; use the production Engine.
        let fastEngine = Engine()
        for _ in 0..<40 {
            let state = try await fastEngine.doctor()
            precondition(state.overall == .unprotected)
        }
        try await withThrowingTaskGroup(of: Void.self) { group in
            for _ in 0..<12 {
                group.addTask {
                    let state = try await Engine().doctor()
                    precondition(state.overall == .unprotected)
                }
            }
            try await group.waitForAll()
        }
        print("PASS: repeated and concurrent fast child exits return actual doctor results")
        let preferences = defaults.persistentDomain(forName: Bundle.main.bundleIdentifier!) ?? [:]
        let readOnly = AppModel(readOnly: true)
        await readOnly.refresh()
        precondition(readOnly.status?.overall == .unprotected)
        // The login item is no longer the model's: LoginItem reads it from the system (LoginCommandTests).
        precondition(!readOnly.autoRepatch && readOnly.primaryAction == .protect)
        precondition(NSDictionary(dictionary: preferences).isEqual(to:
            defaults.persistentDomain(forName: Bundle.main.bundleIdentifier!) ?? [:]))
        try doctor("protected")
        await readOnly.refresh()
        precondition(readOnly.status?.overall == .protected)
        precondition(NSDictionary(dictionary: preferences).isEqual(to:
            defaults.persistentDomain(forName: Bundle.main.bundleIdentifier!) ?? [:]))
        try doctor()
        print("PASS: read-only doctor loads actual status without changing product preferences")
        let model = AppModel()
        await model.refresh()
        await model.protectNow()
        precondition(model.status?.overall == .unprotected)
        precondition(model.lastLog.contains("update locator failed for 269136"))
        precondition(model.errorMessage?.contains("update locator failed for 269136") == true)
        precondition(!model.isBusy)
        await model.refresh()
        precondition(model.errorMessage?.contains("update locator failed for 269136") == true)
        print("PASS: nonzero engine output survives post-write and periodic doctor")

        // A process starting after the displayed check must prevent patch invocation.
        try doctor(running: true)
        try engine("echo 'PATCH MUST NOT RUN'; exit 0")
        await model.protectNow()
        precondition(!model.lastLog.contains("PATCH MUST NOT RUN"))
        precondition(model.errorMessage != nil)
        print("PASS: fresh preflight rejects running WeChat")

        try doctor()
        await model.refresh()
        let protected = resources.appendingPathComponent("protected.json")
        try doctor("protected")
        try fm.copyItem(at: fixture, to: protected)
        try doctor()
        try engine("/bin/cp \(Engine.shellQuote(protected.path)) \(Engine.shellQuote(fixture.path)); echo 'failed after writing' >&2; exit 42")
        await model.protectNow()
        precondition(model.status?.overall == .protected)
        precondition(model.errorMessage?.contains("failed after writing") == true)
        print("PASS: failed write still refreshes actual state and retains its error")

        try engine("/bin/cp \(Engine.shellQuote(protected.path)) \(Engine.shellQuote(fixture.path)); echo patched")
        await model.protectNow()
        precondition(model.status?.overall == .protected)
        precondition(model.errorMessage == nil)
        precondition(model.lastLog.contains("patched"))
        print("PASS: successful retry clears the prior write error")

        // Issues #1 / #3: this build's updater cannot be blocked. Anti-recall and the update
        // block are independent, so the default action still applies anti-recall — no extra
        // prompt, no error — and the fresh check reports antiRevokeOnly with the reason.
        let partial = resources.appendingPathComponent("partial.json")
        try doctor("partial")
        try fm.copyItem(at: fixture, to: partial)
        let onlyRevoke = resources.appendingPathComponent("anti-revoke-only.json")
        let object: [String: Any] = [
            "overall": "antiRevokeOnly", "build": "269602", "app_path": app.path,
            "config_known": true, "running": false, "writable": true,
            "entitlements_ok": true, "entitlement_key_count": 15,
            "anti_revoke_keeptip": "patched", "update_block": "notApplicable",
            "update_source": "App Store install"
        ]
        try JSONSerialization.data(withJSONObject: object).write(to: onlyRevoke)
        try doctor()
        try engine("""
        case " $* " in
          *" --no-block-update "*) echo 'MUST NOT PASS --no-block-update'; exit 1;;
          *) /bin/cp \(Engine.shellQuote(onlyRevoke.path)) \(Engine.shellQuote(fixture.path)); echo 'Update block: NOT applied — App Store install';;
        esac
        """)
        var confirmations = 0
        let independent = AppModel(confirmAction: { _, _, _ in confirmations += 1; return true })
        await independent.refresh()
        await independent.protectNow()
        precondition(confirmations == 0)
        precondition(independent.status?.overall == .antiRevokeOnly)
        precondition(independent.status?.updateBlock == "notApplicable")
        precondition(independent.errorMessage == nil)
        precondition(independent.lastLog.contains("Update block: NOT applied"))
        precondition(defaults.bool(forKey: "everProtected"))
        print("PASS: anti-recall applies on its own when the update block is impossible")

        // Background checks must treat antiRevokeOnly as done, not re-patch it forever.
        defaults.set(true, forKey: "autoRepatch")
        let repatchMarker = resources.appendingPathComponent("auto-repatch-ran")
        try engine("/usr/bin/touch \(Engine.shellQuote(repatchMarker.path)); exit 0")
        let background = AppModel()
        await background.refresh()
        precondition(background.status?.overall == .antiRevokeOnly)
        precondition(!fm.fileExists(atPath: repatchMarker.path))
        defaults.set(false, forKey: "autoRepatch")
        print("PASS: antiRevokeOnly does not trigger automatic re-patching")

        // Periodic doctor must not publish the transient unsigned bundle while
        // the engine is still signing; the final unconditional check must run.
        let midWrite = resources.appendingPathComponent("signing.json")
        let marker = resources.appendingPathComponent("signing-started")
        try doctor("brokenBundle")
        try fm.copyItem(at: fixture, to: midWrite)
        try doctor()
        try engine("/bin/cp \(Engine.shellQuote(midWrite.path)) \(Engine.shellQuote(fixture.path)); /usr/bin/touch \(Engine.shellQuote(marker.path)); /bin/sleep 2; /bin/cp \(Engine.shellQuote(protected.path)) \(Engine.shellQuote(fixture.path)); echo signed")
        let signing = AppModel()
        await signing.refresh()
        let writing = Task { await signing.protectNow() }
        for _ in 0..<100 {
            if fm.fileExists(atPath: marker.path) { break }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        precondition(fm.fileExists(atPath: marker.path) && signing.isBusy)
        await signing.refresh()
        precondition(signing.status?.overall == .unprotected)
        // A quit asked for now runs only after the write, its final check and everything behind it.
        var atQuit: (overall: DoctorStatus.Overall?, busy: Bool)?
        precondition(WriteActivity.shared.isRunning)
        WriteActivity.shared.quitWhenDone { atQuit = (signing.status?.overall, signing.isBusy) }
        precondition(WriteActivity.shared.quitPending && atQuit == nil)
        await writing.value
        precondition(signing.status?.overall == .protected && !signing.isBusy)
        precondition(atQuit?.overall == .protected && atQuit?.busy == false)
        precondition(!WriteActivity.shared.isRunning && !WriteActivity.shared.quitPending)
        print("PASS: periodic refresh skips intermediate signing state; final check still runs")

        // #1: exact administrator-wrapper output reported for build 269631.
        // The fixture reproduces the output, not macOS's TCC authorization dialog.
        let denied = """
        0:269: execution error: Error: You don’t have permission to save the file “wechat.dylib” in the folder “Resources”.
        ------ Version ------
        WeChat version: 269631
        ------ Config ------
        Matched config: build 269631, targets: revoke, revoke-keeptip, update
        ------ Patch ------
        Variant: keeptip
        Block auto-update: yes
        ------ Target: revoke-keeptip (Contents/Resources/wechat.dylib) ------ (1)
        """
        try doctor()
        try engine("printf '%s' \(Engine.shellQuote(denied)) >&2; exit 1")
        let permissions = AppModel(confirmAction: { _, _, _ in true })
        await permissions.refresh()
        await permissions.protectNow()
        precondition(permissions.status?.overall == .unprotected && !permissions.isBusy)
        precondition(permissions.errorMessage == L.err_writePermissionDenied)
        precondition(permissions.lastLog == denied)
        await permissions.refresh()
        precondition(permissions.errorMessage == L.err_writePermissionDenied)
        print("PASS: reported 269631 permission error gives recovery steps and retains exact diagnostics")

        // Restore has the same permission handling, including failure after a write.
        try engine("/bin/cp \(Engine.shellQuote(partial.path)) \(Engine.shellQuote(fixture.path)); printf '%s' \(Engine.shellQuote(denied)) >&2; exit 1")
        await permissions.restoreNow()
        precondition(permissions.status?.overall == .partial)
        precondition(permissions.errorMessage == L.err_writePermissionDenied)
        precondition(permissions.lastLog == denied)
        print("PASS: permission failure during restore still refreshes the actual partial state")

        // Exact output of the real engine when its pre-write backup copy is denied
        // (captured from a disposable WeChat copy whose Resources folder refused new files).
        let copyDenied = """
        ------ Version ------
        WeChat version: 269579
        ------ Config ------
        Matched config: build 269579, targets: revoke, revoke-keeptip, update
        ------ Patch ------
        Variant: keeptip
        Block auto-update: yes
        ------ Target: revoke-keeptip (Contents/Resources/wechat.dylib) ------
        ------ Target: update (Contents/Resources/wechat.dylib) ------

        Error: “wechat.dylib” couldn’t be copied because you don’t have permission to access “Resources”.

        """
        try engine("printf '%s' \(Engine.shellQuote(copyDenied)) >&2; exit 1")
        await permissions.protectNow()
        precondition(permissions.errorMessage == L.err_writePermissionDenied)
        precondition(permissions.lastLog == copyDenied)
        print("PASS: real engine backup-copy denial gives recovery steps and retains exact diagnostics")

        for output in ["Error: Permission denied", "codesign: Operation not permitted",
                       "Error: “wechat.dylib” couldn’t be moved because you don’t have permission to access “Resources”.",
                       "Error: “wechat.dylib.269579.bak” couldn’t be removed because you don’t have permission to access it.",
                       "Error: The file “wechat.dylib” couldn’t be opened because you don’t have permission to view it.",
                       "Error Domain=NSCocoaErrorDomain Code=257", "未能拷贝“wechat.dylib”，因为您没有权限访问“Resources”。",
                       "Error Domain=NSCocoaErrorDomain Code=513", "您没有权限将文件存储到文件夹中。",
                       "您没有将文件“wechat.dylib”存储到文件夹“Resources”中的权限。",
                       "您沒有將檔案儲存至檔案夾的權限。"] {
            try engine("printf '%s' \(Engine.shellQuote(output)) >&2; exit 1")
            await permissions.protectNow()
            precondition(permissions.errorMessage == L.err_writePermissionDenied)
            precondition(permissions.lastLog == output)
        }
        for output in ["Error: expected bytes mismatch", "Error: Unsupported version: 999999",
                       "Error: No space left on device", "Error Domain=NSCocoaErrorDomain Code=5130"] {
            try engine("printf '%s' \(Engine.shellQuote(output)) >&2; exit 1")
            await permissions.protectNow()
            precondition(permissions.errorMessage == output)
        }
        print("PASS: write-permission variants are recognized; unrelated errors stay unchanged")

        // Permission denial must not cause another write every 60-second refresh.
        let attempts = resources.appendingPathComponent("write-attempts")
        try doctor()
        try engine("echo attempt >> \(Engine.shellQuote(attempts.path)); printf '%s' \(Engine.shellQuote(copyDenied)) >&2; exit 1")
        defaults.set(true, forKey: "autoRepatch")
        defaults.set(true, forKey: "everProtected")
        // Never ask macOS for notification access or post a real notification from a test.
        var accessRequests = 0
        let quiet = SystemNotifications(requestAccess: { accessRequests += 1; return true },
                                        post: { _ in throw EngineError.launchFailed("fixture: notifications off") })
        let automatic = AppModel(notifications: quiet)
        await automatic.refresh()
        precondition(automatic.errorMessage == L.err_writePermissionDenied)
        await automatic.refresh()
        await automatic.refresh()
        let recordedAttempts = try String(contentsOf: attempts, encoding: .utf8)
        precondition(recordedAttempts == "attempt\n")
        try engine("/bin/cp \(Engine.shellQuote(protected.path)) \(Engine.shellQuote(fixture.path)); echo patched")
        await automatic.protectNow()
        precondition(automatic.status?.overall == .protected && automatic.errorMessage == nil)
        precondition(automatic.lastLog.contains("patched"))
        print("PASS: permission denial pauses background writes; explicit successful retry clears the error")

        // The switch is on by default, so nobody flips it: the first successful patch has to ask for access.
        for _ in 0..<100 where accessRequests == 0 { try await Task.sleep(nanoseconds: 10_000_000) }
        precondition(accessRequests == 1)
        print("PASS: a successful patch asks for notification access while automatic reapply is on")

        // The current engine names the cause ("Write blocked: …"); that is a denial too.
        try fm.removeItem(at: attempts)
        try doctor()
        let blockedOutput = "Error: Nothing was patched.\nWrite blocked: appManagement"
        try engine("echo attempt >> \(Engine.shellQuote(attempts.path)); printf '%s' \(Engine.shellQuote(blockedOutput)) >&2; exit 1")
        let blocked = AppModel(notifications: quiet)
        await blocked.refresh()
        precondition(blocked.errorMessage == L.err_writeBlocked(["appManagement"]))
        await blocked.refresh()
        await blocked.refresh()
        let blockedAttempts = try String(contentsOf: attempts, encoding: .utf8)
        precondition(blockedAttempts == "attempt\n", "A named write blocker must pause background writes")
        for _ in 0..<100 where blocked.notificationIssue == nil { try await Task.sleep(nanoseconds: 10_000_000) }
        precondition(blocked.diagnosticsReport?.contains("fixture: notifications off") == true)
        print("PASS: a named write blocker pauses background writes; an undelivered notification reaches the diagnostics")

        // While the confirmed action waits for WeChat to quit, WeChat's own quit event runs a check.
        // It must not let the automatic patch replace the restore the user asked for.
        let raced = resources.appendingPathComponent("raced-writes")
        try doctor("partial", running: true)
        try engine("echo \"$1\" >> \(Engine.shellQuote(raced.path))")
        var confirmed = false
        let racing = AppModel(confirmAction: { _, _, _ in confirmed = true; return true }, notifications: quiet)
        await racing.refresh()
        let restoring = Task { await racing.restoreNow() }
        for _ in 0..<100 where !confirmed { try await Task.sleep(nanoseconds: 10_000_000) }
        try doctor("partial")
        await racing.refresh()
        await restoring.value
        let racedWrites = try String(contentsOf: raced, encoding: .utf8)
        precondition(racedWrites == "restore\n", "Unexpected writes: \(racedWrites)")
        precondition(!racing.isBusy)
        print("PASS: the wait for WeChat to quit belongs to the confirmed action; no automatic patch slips in")

        // `unrevoke patch|restore` holds the shared lock: a click explains it, a background check stays silent.
        try fm.removeItem(at: raced)
        let cliLock = open(support.appendingPathComponent(".cli-write.lock").path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        precondition(cliLock >= 0 && flock(cliLock, LOCK_EX | LOCK_NB) == 0)
        await racing.refresh()
        precondition(racing.errorMessage == nil && !racing.isBusy)
        await racing.protectNow()
        precondition(racing.errorMessage == L.err_cliWriting && !racing.isBusy)
        precondition(!fm.fileExists(atPath: raced.path), "The app wrote while the command line held the lock")
        close(cliLock)
        await racing.protectNow()
        let unlocked = try String(contentsOf: raced, encoding: .utf8)
        precondition(unlocked == "patch\n" && racing.errorMessage == nil)
        print("PASS: the app and the command line never write at the same time")

        // Periodic checks run the engine only when the WeChat bundle changed on disk.
        defaults.set(false, forKey: "autoRepatch")
        let doctorRuns = resources.appendingPathComponent("doctor-runs")
        let counting = """
        #!/bin/sh
        case "$1" in
          doctor) echo run >> \(Engine.shellQuote(doctorRuns.path)); /bin/cat \(Engine.shellQuote(fixture.path));;
          *) exit 99;;
        esac
        """
        try counting.write(to: cli, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: cli.path)
        func runs() -> Int {
            ((try? String(contentsOf: doctorRuns, encoding: .utf8)) ?? "").split(separator: "\n").count
        }
        try doctor("protected")
        let idle = AppModel()
        await idle.refresh()
        precondition(runs() == 1)
        await idle.periodicCheck()
        await idle.periodicCheck()
        precondition(runs() == 1 && idle.status?.overall == .protected)
        let dylib = app.appendingPathComponent("Contents/Resources/wechat.dylib")
        try fm.createDirectory(at: dylib.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("replaced".utf8).write(to: dylib)
        try doctor()
        await idle.periodicCheck()
        precondition(runs() == 2 && idle.status?.overall == .unprotected)
        await idle.periodicCheck()
        precondition(runs() == 2)
        print("PASS: periodic check skips the engine until the WeChat bundle changes")

        let notificationWrites = resources.appendingPathComponent("notification-writes")
        try engine("""
        echo attempt >> \(Engine.shellQuote(notificationWrites.path))
        /bin/cp \(Engine.shellQuote(protected.path)) \(Engine.shellQuote(fixture.path))
        """)
        let notified = AppModel(confirmAction: { _, _, _ in preconditionFailure("Unexpected confirmation") })
        await notified.reapplyFromNotification(.init(build: "old-build", path: app.path))
        precondition(!fm.fileExists(atPath: notificationWrites.path))
        let current = ReapplyNotification.Target(build: "269136", path: app.path)
        await notified.reapplyFromNotification(current)
        precondition(notified.status?.overall == .protected)
        await notified.reapplyFromNotification(current)
        let notificationAttempts = try String(contentsOf: notificationWrites, encoding: .utf8)
        precondition(notificationAttempts == "attempt\n")
        print("PASS: a current reapply notification reaches the fixture write once")

        // Restore gives up "was protected" before the engine runs: if the app dies while WeChat is being
        // re-signed, or only the update block is left behind, nothing may put the patch back.
        let duringRestore = resources.appendingPathComponent("ever-during-restore")
        let domain = Bundle.main.bundleIdentifier!
        let restoreWrites = resources.appendingPathComponent("restore-writes")
        func restoreEngine(to result: URL?, exit code: Int) throws {
            try engine("""
            echo "$1" >> \(Engine.shellQuote(restoreWrites.path))
            /usr/bin/defaults read \(domain) everProtected > \(Engine.shellQuote(duringRestore.path))
            \(result.map { "/bin/cp \(Engine.shellQuote($0.path)) \(Engine.shellQuote(fixture.path))" } ?? ":"); exit \(code)
            """)
        }
        try doctor("protected")
        defaults.set(true, forKey: "autoRepatch")
        defaults.set(true, forKey: "everProtected")
        try restoreEngine(to: partial, exit: 0)
        let leaving = AppModel(confirmAction: { _, _, _ in true }, notifications: quiet)
        await leaving.refresh()
        await leaving.restoreNow()
        let seen = try String(contentsOf: duringRestore, encoding: .utf8)
        precondition(seen == "0\n", "everProtected while the engine was restoring: \(seen)")
        precondition(leaving.status?.overall == .partial && !defaults.bool(forKey: "everProtected"))
        await leaving.refresh()
        let reopened = AppModel(notifications: quiet)
        await reopened.refresh()
        let restoreCalls = try String(contentsOf: restoreWrites, encoding: .utf8)
        precondition(restoreCalls == "restore\n", "Unexpected writes after a restore: \(restoreCalls)")
        // A restore that changed nothing leaves automatic reapply as it was.
        try doctor("protected")
        try restoreEngine(to: nil, exit: 1)
        let refused = AppModel(confirmAction: { _, _, _ in true }, notifications: quiet)
        await refused.refresh()
        await refused.restoreNow()
        precondition(refused.status?.overall == .protected && defaults.bool(forKey: "everProtected"))
        print("PASS: a confirmed restore is never undone by automatic reapply; a refused one keeps it")

        // WeChat has quit, its helpers have not: the first check still says running. Keep looking, then reapply.
        let reapplied = resources.appendingPathComponent("reapplied-after-quit")
        try engine("""
        echo "$1" >> \(Engine.shellQuote(reapplied.path))
        /bin/cp \(Engine.shellQuote(protected.path)) \(Engine.shellQuote(fixture.path))
        """)
        try doctor(running: true)
        let lingering = AppModel(notifications: quiet, weChatIsOpen: { false })
        let afterQuit = Task { await lingering.checkAfterQuit(every: 0.1, limit: 20) }
        for _ in 0..<500 where lingering.status == nil { try await Task.sleep(nanoseconds: 10_000_000) }
        precondition(lingering.status?.running == true && !fm.fileExists(atPath: reapplied.path))
        try doctor()
        await afterQuit.value
        let quitWrites = try String(contentsOf: reapplied, encoding: .utf8)
        precondition(quitWrites == "patch\n" && lingering.status?.overall == .protected)

        // Helpers that outlive even that: the next periodic check looks again although the bundle is unchanged.
        try doctor(running: true)
        await lingering.checkAfterQuit(every: 0.1, limit: 0)
        precondition(lingering.status?.running == true)
        try doctor()
        await lingering.periodicCheck()
        precondition(lingering.status?.overall == .protected && lingering.status?.running == false)
        // With WeChat really open an unchanged bundle still costs no engine run.
        try doctor(running: true)
        let open = AppModel(notifications: quiet, weChatIsOpen: { true })
        await open.refresh()
        try doctor()
        await open.periodicCheck()
        precondition(open.status?.running == true, "An open WeChat must not cost an engine run every minute")
        print("PASS: automatic reapply waits out WeChat's helper processes after a quit")

        // Closing the main window stops the checks unless the menu bar icon is there. WeChat quitting is what the
        // checks react to; a stopped model does not hear it.
        URLProtocol.registerClass(NoNetwork.self)
        func weChatQuits() {
            NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.didTerminateApplicationNotification, object: nil,
                                                       userInfo: [NSWorkspace.applicationUserInfoKey: QuitWeChat()])
        }
        func patches() -> String { (try? String(contentsOf: reapplied, encoding: .utf8)) ?? "" }
        func settled(_ done: () -> Bool) async throws {
            for _ in 0..<300 where !done() { try await Task.sleep(nanoseconds: 10_000_000) }
            try await Task.sleep(nanoseconds: 300_000_000)
        }
        func watched(_ watchers: [AppModel.Watcher]) async throws -> AppModel {
            try? fm.removeItem(at: reapplied)
            try Data(contentsOf: protected).write(to: fixture)
            defaults.set(true, forKey: "everProtected")
            let model = AppModel(confirmAction: { _, _, _ in preconditionFailure("A background check asked something") },
                                 notifications: quiet, weChatIsOpen: { false })
            for watcher in watchers { model.start(for: watcher) }
            try await settled { model.status != nil && model.configRefresh != nil }
            precondition(model.status?.overall == .protected && model.isWatching)
            return model
        }
        let dockOnly = try await watched([.window])
        precondition(!dockOnly.outlivesWindow)
        dockOnly.stop()
        precondition(!dockOnly.isWatching)
        try doctor()
        weChatQuits()
        try await settled { false }
        precondition(patches() == "" && dockOnly.status?.overall == .protected, "A closed window with no menu bar icon still checked")
        dockOnly.start()   // opened again
        try await settled { patches() == "patch\n" }
        precondition(dockOnly.isWatching && patches() == "patch\n")
        dockOnly.stop()

        let resident = try await watched([.menuBar, .window])
        precondition(resident.outlivesWindow)
        resident.stop()    // the window closes
        precondition(resident.isWatching, "Closing the window stopped the checks although the menu bar icon is there")
        try doctor()
        weChatQuits()
        try await settled { resident.status?.overall == .protected && patches() != "" }
        precondition(patches() == "patch\n" && resident.status?.overall == .protected, "writes: \(patches())")

        // The three conditions hold with no window, too: no password, WeChat quit, patched here before.
        func unattended(_ change: (inout [String: Any]) -> Void) async throws {
            try? fm.removeItem(at: reapplied)
            try doctor()
            var object = try JSONSerialization.jsonObject(with: Data(contentsOf: fixture)) as! [String: Any]
            change(&object)
            try JSONSerialization.data(withJSONObject: object).write(to: fixture)
            await resident.refresh()
            precondition(patches() == "" && resident.status?.overall == .unprotected && !resident.isBusy, "writes: \(patches())")
        }
        try await unattended { $0["writable"] = false }
        try await unattended { $0["running"] = true }
        defaults.set(false, forKey: "everProtected")
        try await unattended { _ in }
        resident.stop(for: .menuBar)
        precondition(!resident.isWatching)
        print("PASS: the checks outlive the main window only while the menu bar icon is there, under the same three conditions")

        // The view cancels a toast's timer when the text changes; that must leave the new text up.
        let toasts = AppModel()
        toasts.toast = "first"
        let timer = Task { await toasts.expireToast("first") }
        try await Task.sleep(nanoseconds: 100_000_000)
        toasts.toast = "second"
        timer.cancel()
        await timer.value
        precondition(toasts.toast == "second", "a cancelled toast timer cleared the next toast")
        await toasts.expireToast("second")
        precondition(toasts.toast == nil)
        print("PASS: a toast is cleared by its own timer only")
    }
}
