import AppKit

/// What the running app does with its own objects, in a throwaway bundle whose identifier is also its isolated
/// preference domain: no window, no activation, no engine, no network.
@main
@MainActor
struct AppSessionTests {
    static func main() {
        let env = ProcessInfo.processInfo.environment
        guard let identifier = Bundle.main.bundleIdentifier, identifier.hasPrefix(ProductLifecycle.productID + ".accept."),
              env["UNREVOKE_LIFECYCLE_SUITE"] == identifier, env["APP_LIFECYCLE_SUPPORT_DIR"] != nil,
              let cloud = env["APP_LIFECYCLE_CLOUD_DIR"] else { exit(64) }
        windowSettingReachesTheCloudCopy(URL(fileURLWithPath: cloud).appendingPathComponent(ProductLifecycle.productID + ".json"))
        quitWaitsForTheWrite()
    }

    /// The windows write UserDefaults.standard; the configuration holds another object of the same domain.
    private static func windowSettingReachesTheCloudCopy(_ copy: URL) {
        func uploaded(_ variant: String) -> Bool {
            let until = Date().addingTimeInterval(5)
            while Date() < until {
                if let data = try? Data(contentsOf: copy),
                   let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                   (object["values"] as? [String: Any])?["defaults.variant"] as? String == variant { return true }
                RunLoop.current.run(until: Date().addingTimeInterval(0.02))
            }
            return false
        }
        UserDefaults.standard.set("keeptip", forKey: "variant")
        let configuration = ProductLifecycle.makeConfiguration()
        configuration.setEnabled(true)
        precondition(uploaded("keeptip"), "turning sync on uploads the current settings")
        // The passes enabling started, and the one the system's report of the new copy starts about a second later, must
        // be over, or one of them picks the next change up by itself.
        RunLoop.current.run(until: Date().addingTimeInterval(2.5))
        UserDefaults.standard.set("silent", forKey: "variant")
        precondition(uploaded("silent"), "a setting changed in a window must be synced while the app stays open")
        configuration.setEnabled(false)
        print("PASS: a setting changed in a window is synced while the app stays open")
        fflush(stdout)
    }

    /// Ends the process: AppKit exits it once the delegate lets the quit through.
    private static func quitWaitsForTheWrite() {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        let delegate = UnrevokeAppDelegate()
        precondition(delegate.applicationShouldTerminate(app) == .terminateNow, "an idle app quits at once")
        var written = false
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: nil) { _ in
            MainActor.assumeIsolated {
                precondition(written, "the app quit in the middle of a write")
                print("PASS: a quit during a write waits for it")
                fflush(stdout)
            }
        }
        Task { @MainActor in
            app.delegate = delegate   // after launch: only its answer to the quit is under test
            WriteActivity.shared.begin()
            app.terminate(nil)        // from the main queue, where a held-open quit would never see the write end
            precondition(WriteActivity.shared.quitPending)
            try? await Task.sleep(nanoseconds: 500_000_000)
            written = true
            WriteActivity.shared.end()
        }
        app.run()
    }
}
