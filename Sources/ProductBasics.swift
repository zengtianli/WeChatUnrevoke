import AppKit
import Foundation

@MainActor
private final class SettingsDropView: NSView {
    var receive: ((URL) -> Void)?

    private func file(_ board: NSPasteboard) -> URL? {
        let urls = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]
        return urls?.count == 1 ? urls?.first : nil
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        file(sender.draggingPasteboard) == nil ? [] : .copy
    }

    func drop(_ board: NSPasteboard) -> Bool {
        guard let url = file(board), let receive else { return false }
        receive(url)
        return true
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool { drop(sender.draggingPasteboard) }
}

// App entry only; the shared product configuration factory also compiles into
// the companion CLI without requiring GUI controls or the app entry point.
extension ProductLifecycle {
    @MainActor
    static func commandMode(_ words: [String]) -> Int32? {
        if AppLifecycleCLI.handles(words.first) {
            return run(words, product: .init(command: "WeChatUnrevoke", name: name,
                configuration: makeConfiguration(), updateSource: updateSource()))
        }
        return ProductSettings.commandMode(words)
    }
}

/// Product controls use the same preference domain and allowlist as the window,
/// configuration transfer and command readback. No patch is performed here.
@MainActor
final class ProductSettings: NSObject {
    static private(set) var current: ProductSettings?
    let defaults: UserDefaults
    let shortcuts: AppShortcuts
    /// The system's login item: the same object the main window's switch reads and writes.
    let login: LoginItem
    let variant = NSPopUpButton()
    let variantStatus = AppLifecycleUI.detailLabel(L.variant_preferenceNote)
    let autoRepatch = NSSwitch()
    let autoRepatchNote = AppLifecycleUI.detailLabel(L.guard_note)
    let placement = NSPopUpButton()
    let placementNote = AppLifecycleUI.detailLabel()
    let reopen = NSButton(title: L.btn_reopenNow, target: nil, action: nil)
    let launchAtLogin = NSSwitch()
    let loginStatus = AppLifecycleUI.detailLabel()
    let openLoginItems = NSButton(title: L.btn_openLoginItems, target: nil, action: nil)
    let shortcutEnabled = NSSwitch()
    let shortcutChoice = NSPopUpButton()
    let shortcutStatus = AppLifecycleUI.detailLabel()
    private weak var importConfiguration: AppConfiguration?
    private var previewTask: Task<Void, Never>?
    fileprivate var askImport: (NSAlert, NSWindow) -> Bool = { alert, window in window.isVisible && ConfirmDialog.ask(alert) }
    let choices: [AppShortcuts.Binding] = [
        .init(key: "r", modifiers: .command),
        .init(key: "r", modifiers: [.command, .shift]),
        .init(key: "r", modifiers: [.command, .option])]

    init(defaults: UserDefaults, login: LoginItem) {
        self.defaults = defaults
        self.login = login
        shortcuts = AppShortcuts(defaults: defaults) {
            NotificationCenter.default.post(name: .consoleRefresh, object: nil)
        }
        super.init()
        variant.setAccessibilityLabel(String(localized: "Recall notice"))
        autoRepatch.setAccessibilityLabel(String(localized: "Reapply after updates"))
        launchAtLogin.setAccessibilityLabel(L.guard_launchAtLogin)
        shortcutEnabled.setAccessibilityLabel(String(localized: "Enable refresh shortcut"))
        shortcutChoice.setAccessibilityLabel(String(localized: "Key binding"))
        variant.addItems(withTitles: [String(localized: "Keep recall notice"), String(localized: "Silent")])
        variant.itemArray[0].representedObject = "keeptip"
        variant.itemArray[1].representedObject = "silent"
        shortcutChoice.addItems(withTitles: ["⌘R", "⇧⌘R", "⌥⌘R"])
        placement.setAccessibilityLabel(L.place_title)
        placement.addItems(withTitles: AppPlacement.allCases.map(L.place_name))
        reopen.target = self; reopen.action = #selector(reopenNow)
        for control in [variant, autoRepatch, placement, launchAtLogin, shortcutEnabled, shortcutChoice] as [NSControl] {
            control.target = self; control.action = #selector(changed(_:))
        }
        openLoginItems.target = self; openLoginItems.action = #selector(openLoginItemsSettings)
        openLoginItems.controlSize = .small; openLoginItems.bezelStyle = .rounded
        // The main window (or `unrevoke login`) changed it: this switch follows.
        NotificationCenter.default.addObserver(self, selector: #selector(loginChanged), name: LoginItem.changed, object: login)
        // Back from System Settings with only this window open: show what the system says now.
        NotificationCenter.default.addObserver(self, selector: #selector(appBecameActive),
                                               name: NSApplication.didBecomeActiveNotification, object: nil)
        refresh()
    }

    static func install(configuration: AppConfiguration, login: LoginItem? = nil) {
        let settings = ProductSettings(defaults: ProductLifecycle.preferences(), login: login ?? .shared)
        current = settings
        settings.importConfiguration = configuration
        configuration.onChange = {
            settings.refresh()
            NotificationCenter.default.post(name: .unrevokePreferencesChanged, object: nil)
        }
        AppLifecycleUI.shared.productGroups = { settings.groups() }
        AppLifecycleUI.shared.willShow = {
            settings.shortcuts.installMenu(); settings.login.refresh(); settings.refresh()
            settings.connectImport()
        }
        settings.shortcuts.installMenu()
        settings.refresh()
    }

    func refresh() {
        let value = defaults.string(forKey: "variant") ?? "keeptip"
        variant.selectItem(at: value == "silent" ? 1 : 0)
        autoRepatch.state = defaults.object(forKey: "autoRepatch") as? Bool ?? true ? .on : .off
        refreshPlacement()
        refreshLogin()
        shortcuts.refresh()
        shortcuts.menuItem?.title = L.btn_recheck
        shortcutEnabled.state = shortcuts.enabled ? .on : .off
        if let index = choices.firstIndex(where: { $0.key == shortcuts.binding.key && $0.modifiers == shortcuts.binding.modifiers }) {
            shortcutChoice.selectItem(at: index)
        } else { shortcutChoice.select(nil) }
        shortcutStatus.stringValue = shortcuts.displayText
    }

    /// What is chosen, and what this run of the app really does: until it reopens, the menu bar icon may still be there.
    func refreshPlacement() {
        let place = AppPlacement.read(defaults), presence = AppPresence.shared
        placement.selectItem(at: AppPlacement.allCases.firstIndex(of: place) ?? 0)
        placementNote.stringValue = presence.needsReopen ? L.place_reopenNote : L.place_note(place)
        reopen.isHidden = !presence.needsReopen
        autoRepatchNote.stringValue = presence.iconShown ? L.guard_noteMenuBar : L.guard_note
    }

    @objc func reopenNow() { LifecycleLanguage.relaunch() }

    func showActiveVariant(_ active: PatchVariant?) {
        variantStatus.stringValue = active.map { L.variant_active(L.variant_name($0)) + "\n" } ?? ""
        variantStatus.stringValue += L.variant_preferenceNote
    }

    /// The shared settings window owns layout and export. Attach this product's importer to
    /// its existing target/action button once the window has been constructed.
    private func connectImport() {
        guard let window = variant.window, let content = window.contentView, !(content is SettingsDropView) else { return }
        func findImport(in view: NSView) -> NSButton? {
            if let button = view as? NSButton, button.target === AppLifecycleUI.shared,
               button.action == NSSelectorFromString("importConfiguration") { return button }
            for child in view.subviews { if let button = findImport(in: child) { return button } }
            return nil
        }
        guard let button = findImport(in: content) else { return }
        button.target = self
        button.action = #selector(chooseImport)
        button.toolTip = LifecycleText.pick("Choose a backup, folder or archive, or drop it into this window.",
                                            "选择配置备份、文件夹或压缩包，也可直接拖入此窗口。")
        let drop = SettingsDropView(frame: content.bounds)
        drop.registerForDraggedTypes([.fileURL])
        drop.receive = { [weak self] url in self?.preview(url) }
        window.contentView = drop
        content.frame = drop.bounds
        content.autoresizingMask = [.width, .height]
        drop.addSubview(content)
    }

    @objc fileprivate func chooseImport() {
        guard let window = variant.window else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.beginSheetModal(for: window) { [weak self] response in
            if response == .OK, let url = panel.url { self?.preview(url) }
        }
    }

    private func preview(_ url: URL) {
        guard let config = importConfiguration else { return }
        previewTask?.cancel()
        previewTask = Task {
            do {
                let plan = try await Task.detached(priority: .userInitiated) { try SettingsImport(url: url) }.value
                guard !Task.isCancelled, let window = variant.window else { return }
                try confirmImport(plan, configuration: config) { askImport($0, window) }
            } catch {
                guard !Task.isCancelled, let window = variant.window, window.isVisible else { return }
                let alert = NSAlert(error: error)
                _ = await alert.beginSheetModal(for: window)
            }
        }
    }

    fileprivate func confirmImport(_ plan: SettingsImport, configuration: AppConfiguration, ask: (NSAlert) -> Bool) throws {
        let confirm = LifecycleText.pick("Import", "导入")
        let alert = ConfirmDialog.make(title: LifecycleText.pick("Import these settings?", "导入这份配置？"),
            body: plan.summary + "\n\n" + LifecycleText.pick("Your current settings will be backed up.", "当前配置将自动备份。"), ok: confirm)
        if ask(alert) { try configuration.importData(plan.prepared(for: configuration)); refresh() }
    }

    /// The switch shows what the system reports, never a remembered value.
    func refreshLogin() {
        launchAtLogin.state = login.isOn ? .on : .off
        openLoginItems.isHidden = !login.needsApproval
        loginStatus.stringValue = login.failure.map(L.guard_loginFailed)
            ?? (login.needsApproval ? L.guard_loginNeedsApproval : "")
        loginStatus.isHidden = loginStatus.stringValue.isEmpty
    }

    @objc func loginChanged() { refreshLogin() }
    @objc func appBecameActive() { login.refresh(); refreshLogin() }
    @objc func openLoginItemsSettings() { login.openLoginItemsSettings() }

    @objc func changed(_ sender: NSControl) {
        if sender === launchAtLogin {
            // Not a stored preference: write the system's login item and read it back.
            login.set(launchAtLogin.state == .on)
            refreshLogin()
            return
        }
        do {
            switch sender {
            case variant: defaults.set(variant.selectedItem?.representedObject as? String, forKey: "variant")
            case autoRepatch: defaults.set(autoRepatch.state == .on, forKey: "autoRepatch")
            case placement:
                guard AppPlacement.allCases.indices.contains(placement.indexOfSelectedItem) else { return }
                defaults.set(AppPlacement.allCases[placement.indexOfSelectedItem].rawValue, forKey: AppPlacement.key)
            case shortcutEnabled: shortcuts.setEnabled(shortcutEnabled.state == .on)
            case shortcutChoice:
                guard choices.indices.contains(shortcutChoice.indexOfSelectedItem) else { return }
                try shortcuts.setBinding(choices[shortcutChoice.indexOfSelectedItem])
            default: return
            }
            defaults.synchronize(); refresh()
            NotificationCenter.default.post(name: .unrevokePreferencesChanged, object: nil)
        } catch { refresh(); shortcutStatus.stringValue = error.localizedDescription }
    }

    /// "Open Login Items…" appears only while the registration awaits the user's approval.
    private lazy var loginControls: NSStackView = {
        let stack = NSStackView(views: [openLoginItems, launchAtLogin])
        stack.spacing = 8
        return stack
    }()

    private lazy var placementControls: NSStackView = {
        let stack = NSStackView(views: [placement, reopen])
        stack.spacing = 8
        return stack
    }()

    func groups() -> [NSView] {
        [AppLifecycleUI.group(String(localized: "Protection preferences"), rows: [
            AppLifecycleUI.row(String(localized: "Recall notice"), detail: variantStatus, accessory: variant),
            AppLifecycleUI.row(String(localized: "Reapply after updates"),
                detail: autoRepatchNote, accessory: autoRepatch),
            AppLifecycleUI.row(L.guard_launchAtLogin, detail: loginStatus, accessory: loginControls)]),
         AppLifecycleUI.group(L.place_group, rows: [
            AppLifecycleUI.row(L.place_title, detail: placementNote, accessory: placementControls)]),
         AppLifecycleUI.group(String(localized: "Application shortcuts"), rows: [
            AppLifecycleUI.row(String(localized: "Enable refresh shortcut"), detail: shortcutStatus, accessory: shortcutEnabled),
            AppLifecycleUI.row(String(localized: "Key binding"),
                detail: AppLifecycleUI.detailLabel(String(localized: "Applies within this app. Reserved and conflicting menu bindings are rejected; disabling retains the binding.")), accessory: shortcutChoice)])]
    }

    static func commandMode(_ words: [String]) -> Int32? {
        guard let verb = words.first, ["settings", "shortcuts"].contains(verb) else { return nil }
        let defaults = ProductLifecycle.preferences()
        let shortcuts = AppShortcuts(defaults: defaults, action: {})
        var code: Int32 = 0
        var body: [String: Any]
        var tail = Array(words.dropFirst())
        let action = tail.first.map { !$0.hasPrefix("--") } == true ? tail.removeFirst() : "status"
        let validFlags = tail.allSatisfy { ["--yes", "--json"].contains($0) } && Set(tail).count == tail.count
        let validAction = verb == "settings" ? action == "status" : ["status", "on", "off"].contains(action)
        if !validFlags || !validAction { code = 2 }
        else if verb == "shortcuts" && ["on", "off"].contains(action) && tail.contains("--yes") {
            shortcuts.setEnabled(action == "on")
        } else if action != "status" {
            code = 2
        }
        if verb == "settings" {
            body = ["variant": defaults.string(forKey: "variant") ?? "keeptip",
                    "auto_repatch": defaults.object(forKey: "autoRepatch") as? Bool ?? true,
                    "show_in": AppPlacement.read(defaults).rawValue]
        } else {
            body = ["enabled": shortcuts.enabled, "key": shortcuts.binding.key,
                    "modifiers": shortcuts.binding.modifiers.rawValue, "scope": "application_menu"]
        }
        body["ok"] = code == 0
        if code != 0 { body["error"] = "Usage: settings status | shortcuts status|on|off [--yes] [--json]" }
        if let data = try? JSONSerialization.data(withJSONObject: body, options: [.sortedKeys]) {
            print(String(decoding: data, as: UTF8.self))
        }
        return code
    }
}

/// Runs inside the real compiled app. Controls invoke production selectors;
/// the renderer constructs the ordinary settings window without ordering it in.
@MainActor
enum ProductBasicsSelfTest {
    static func launch() {
        guard ProcessInfo.processInfo.environment["APP_LIFECYCLE_SUPPORT_DIR"] != nil,
              let output = ProcessInfo.processInfo.environment["UNREVOKE_BASICS_OUT"] else { exit(78) }
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        // Finish AppKit's deferred launch before constructing the hidden test
        // windows: the launch event can otherwise restore LSUIElement's policy
        // when the update check first pumps the run loop.
        app.finishLaunching()
        app.setActivationPolicy(.prohibited)
        let root = NSMenu()
        let item = NSMenuItem(); item.submenu = NSMenu(title: "WeChatUnrevoke"); root.addItem(item)
        app.mainMenu = root
        let config = ProductLifecycle.makeConfiguration()
        // A stand-in for the system's login item: this run never registers a real one.
        let loginFixture = LoginItemFixture()
        // And for the menu bar: no icon appears and no checks start.
        let bar = MenuBarFixture()
        var watching: [Bool] = []
        AppPresence.shared = AppPresence(model: AppModel(readOnly: true), defaults: ProductLifecycle.preferences(),
                                         surface: bar.surface, watch: { watching.append($0) })
        ProductSettings.install(configuration: config, login: loginFixture.item)
        AppLifecycleUI.install(name: ProductLifecycle.name, configuration: config,
                               updateSource: ProductLifecycle.updateSource(), startConfiguration: false)
        var checks: [String: Bool] = [:]
        do {
            let directory = URL(fileURLWithPath: output, isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let settings = ProductSettings.current!
            checks["settings.shortcut_migration_schema"] = Set(AppShortcuts.portableKeys).isSubset(of: Set(ProductLifecycle.portableKeys))
            func act(_ control: NSControl) { _ = app.sendAction(control.action!, to: control.target, from: control) }
            settings.variant.selectItem(at: 1); act(settings.variant)
            settings.autoRepatch.state = .off; act(settings.autoRepatch)
            checks["settings.real_control_actions"] = settings.defaults.string(forKey: "variant") == "silent" && !settings.defaults.bool(forKey: "autoRepatch")
            // "Show in": the popup writes the key `unrevoke settings set show-in` writes, and the icon follows at once.
            AppPresence.shared.follow()
            func choose(_ place: AppPlacement) {
                settings.placement.selectItem(at: AppPlacement.allCases.firstIndex(of: place)!); act(settings.placement)
            }
            checks["settings.show_in_starts_in_the_dock"] = settings.placement.indexOfSelectedItem == 0 && bar.events.isEmpty
                && settings.reopen.isHidden && settings.placementNote.stringValue == L.place_note(.dock)
                && settings.autoRepatchNote.stringValue == L.guard_note
            choose(.menuBar)
            checks["settings.show_in_menu_bar_only"] = settings.defaults.string(forKey: AppPlacement.key) == "menu-bar"
                && bar.events == ["insert", "reside"] && watching == [true] && settings.reopen.isHidden
                && settings.placementNote.stringValue == L.place_note(.menuBar)
                && settings.autoRepatchNote.stringValue == L.guard_noteMenuBar
            _ = try AppLifecycleUI.shared.offscreenSnapshot(to: directory.appendingPathComponent("settings-menu-bar.png"), appearance: .aqua)
            choose(.dock)
            checks["settings.show_in_offers_reopen_and_keeps_the_icon"] = settings.defaults.string(forKey: AppPlacement.key) == "dock"
                && bar.events == ["insert", "reside"] && watching == [true] && !settings.reopen.isHidden
                && settings.reopen.action == #selector(ProductSettings.reopenNow)
                && settings.placementNote.stringValue == L.place_reopenNote
                && settings.autoRepatchNote.stringValue == L.guard_noteMenuBar
            // "Launch at login" in Settings is the same system login item as the main window's switch.
            let login = loginFixture.item
            loginFixture.state = .enabled          // enabled elsewhere while Settings was closed
            AppLifecycleUI.shared.willShow?()      // opening Settings reads the system again
            checks["settings.login_switch_reads_system_state"] = settings.launchAtLogin.state == .on
                && settings.openLoginItems.isHidden && settings.loginStatus.isHidden
            settings.launchAtLogin.state = .off; act(settings.launchAtLogin)
            let turnedOff = loginFixture.removals == 1 && !login.isOn && settings.launchAtLogin.state == .off
            loginFixture.grant = .requiresApproval  // macOS registers it but waits for the user
            settings.launchAtLogin.state = .on; act(settings.launchAtLogin)
            checks["settings.login_switch_real_action_and_readback"] = turnedOff && loginFixture.registrations == 1
                && settings.launchAtLogin.state == .on && login.needsApproval && !settings.openLoginItems.isHidden
                && settings.loginStatus.stringValue == L.guard_loginNeedsApproval && !settings.loginStatus.isHidden
            act(settings.openLoginItems)
            checks["settings.login_open_login_items_button"] = loginFixture.settingsOpened == 1
            // Only Settings is open (no main window here): the user allows it in System Settings
            // and switches back. The note goes away on its own.
            loginFixture.state = .enabled
            NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: app)
            checks["settings.login_rereads_when_app_becomes_active"] = settings.launchAtLogin.state == .on
                && settings.openLoginItems.isHidden && settings.loginStatus.isHidden && loginFixture.registrations == 1
            login.set(false)                        // what the main window's switch does
            let followedOff = settings.launchAtLogin.state == .off && settings.openLoginItems.isHidden
            loginFixture.grant = .enabled
            login.set(true)
            checks["settings.login_switch_follows_main_window"] = followedOff && settings.launchAtLogin.state == .on
                && settings.loginStatus.isHidden
            login.set(false)
            loginFixture.refusal = NSError(domain: "LoginFixture", code: 1,
                                           userInfo: [NSLocalizedDescriptionKey: "fixture refusal"])
            settings.launchAtLogin.state = .on; act(settings.launchAtLogin)
            checks["settings.login_switch_falls_back_when_refused"] = settings.launchAtLogin.state == .off
                && settings.loginStatus.stringValue.contains("fixture refusal") && !login.isOn
            // Turned on elsewhere afterwards: once the system reads back on, the old reason is gone.
            loginFixture.refusal = nil; loginFixture.state = .enabled
            NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: app)
            checks["settings.login_failure_clears_once_the_system_reads_on"] = settings.launchAtLogin.state == .on
                && settings.loginStatus.isHidden && login.failure == nil
            loginFixture.state = .notRegistered; login.refresh()
            // Leave the row in its fullest state for the offscreen renders below.
            loginFixture.grant = .requiresApproval
            settings.launchAtLogin.state = .on; act(settings.launchAtLogin)
            settings.shortcutChoice.selectItem(at: 1); act(settings.shortcutChoice)
            var refreshes = 0
            let observer = NotificationCenter.default.addObserver(forName: .consoleRefresh, object: nil, queue: nil) { _ in refreshes += 1 }
            defer { NotificationCenter.default.removeObserver(observer) }
            let shortcutItem = settings.shortcuts.menuItem!
            _ = app.sendAction(shortcutItem.action!, to: shortcutItem.target, from: shortcutItem)
            checks["shortcuts.real_refresh_action"] = refreshes == 1 && shortcutItem.keyEquivalent == "r" && shortcutItem.keyEquivalentModifierMask.contains(.shift)
            settings.shortcutEnabled.state = .off; act(settings.shortcutEnabled)
            let retained = settings.defaults.dictionary(forKey: AppShortcuts.bindingKey)
            let disabled = shortcutItem.keyEquivalent.isEmpty
            settings.shortcutEnabled.state = .on; act(settings.shortcutEnabled)
            checks["shortcuts.disable_restore"] = disabled && shortcutItem.keyEquivalent == "r" && NSDictionary(dictionary: retained ?? [:]).isEqual(to: settings.defaults.dictionary(forKey: AppShortcuts.bindingKey) ?? [:])
            let before = settings.shortcuts.binding.dictionary
            var reserved = false, conflict = false
            do { try settings.shortcuts.setBinding(.init(key: "q", modifiers: .command)) } catch { reserved = true }
            let foreign = NSMenuItem(title: "Existing action", action: nil, keyEquivalent: "p")
            foreign.keyEquivalentModifierMask = .command; root.addItem(foreign)
            do { try settings.shortcuts.setBinding(.init(key: "p", modifiers: .command)) } catch { conflict = true }
            checks["shortcuts.conflict_or_reserved_keys"] = reserved && conflict && NSDictionary(dictionary: before).isEqual(to: settings.shortcuts.binding.dictionary)
            for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
                let result = try AppLifecycleUI.shared.offscreenSnapshot(to: directory.appendingPathComponent("settings-\(name).png"), appearance: appearance)
                for (key, passed) in result { checks["settings.\(name).\(key)"] = passed }
            }
            func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
            let views = app.windows.compactMap(\.contentView).flatMap(descendants)
            let drop = settings.variant.window?.contentView as? SettingsDropView
            checks["import.window_and_button"] = drop?.registeredDraggedTypes.contains(.fileURL) == true
                && views.compactMap { $0 as? NSButton }.contains { $0.target === settings && $0.action == #selector(ProductSettings.chooseImport) }
            let prior = try config.exportData()
            let folder = directory.appendingPathComponent("drop-fixture")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let material = try PropertyListSerialization.data(fromPropertyList: ["variant": "keeptip"], format: .binary, options: 0)
            try material.write(to: folder.appendingPathComponent(ProductLifecycle.productID + ".plist"))
            try Data().write(to: folder.appendingPathComponent("readme.txt"))
            let board = NSPasteboard.withUniqueName()
            defer { board.releaseGlobally() }
            board.writeObjects([folder as NSURL])
            for confirmed in [false, true] {
                var preview: String?
                settings.askImport = { alert, _ in preview = alert.informativeText; return confirmed }
                let accepted = drop?.drop(board) == true
                let end = Date().addingTimeInterval(5)
                while accepted && preview == nil && Date() < end { RunLoop.current.run(until: Date().addingTimeInterval(0.01)) }
                checks[confirmed ? "import.drop_confirm" : "import.drop_cancel"] = accepted
                    && preview?.contains(ProductLifecycle.productID + ".plist") == true && preview?.contains("readme.txt") == true
                    && settings.defaults.string(forKey: "variant") == (confirmed ? "keeptip" : "silent")
            }
            try config.importData(prior)
            let options = views.compactMap { $0 as? NSSwitch }.filter { NSStringFromSelector($0.action ?? #selector(ProductSettings.changed(_:))).contains("changedUpdateOption") }
            if let toggle = options.first {
                toggle.state = .on; act(toggle)
                checks["updates.real_options_control"] = AppUpdatePreferences.options(Bundle.main.bundleIdentifier!).automaticCheck
            } else { checks["updates.real_options_control"] = false }
            AppLifecycleUI.shared.checkForUpdates(present: false)
            let deadline = Date().addingTimeInterval(15)
            var resultVisible = false
            while Date() < deadline && !resultVisible {
                RunLoop.current.run(until: Date().addingTimeInterval(0.05))
                resultVisible = views.compactMap { $0 as? NSTextField }.contains { $0.stringValue.contains("999.0.1") && $0.stringValue.contains(LifecycleText.pick("you have", "当前")) }
            }
            checks["updates.real_check_result_in_window"] = resultVisible
            checks["settings.no_visible_windows_or_dock"] = app.activationPolicy() == .prohibited && app.windows.allSatisfy { !$0.isVisible && !$0.isKeyWindow }
            let observed: [String: Any] = ["checks": checks,
                "activation_policy": app.activationPolicy().rawValue,
                "windows": app.windows.map { ["class": String(describing: type(of: $0)),
                    "visible": $0.isVisible, "key": $0.isKeyWindow] as [String: Any] },
                "visible_status_labels": views.compactMap { ($0 as? NSTextField)?.stringValue },
                "update_status": AppUpdatePreferences.status(Bundle.main.bundleIdentifier!, source: ProductLifecycle.updateSource())]
            try JSONSerialization.data(withJSONObject: observed, options: [.prettyPrinted, .sortedKeys]).write(to: directory.appendingPathComponent("ui.json"), options: .atomic)
            exit(checks.values.allSatisfy { $0 } ? 0 : 1)
        } catch {
            fputs("Product basics self-test: \(error)\n", stderr); exit(1)
        }
    }
}
