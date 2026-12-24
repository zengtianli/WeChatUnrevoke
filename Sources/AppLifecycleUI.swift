// Shared macOS settings migration and version UI. Edit the shared source, then vendor.
#if os(macOS)
import AppKit
import SwiftUI
import Carbon.HIToolbox
import CryptoKit

final class AppLifecycleUI: NSObject {
    private final class Document:NSView { override var isFlipped:Bool { true } }
    static let shared = AppLifecycleUI()
    static let formWidth: CGFloat = 520
    /// A product's own settings groups (built with `group` and `row`), shown above the update group. Set before the
    /// window is first opened. `willShow` runs each time it opens, so the product can refresh its controls.
    var productGroups: (() -> [NSView])?
    var willShow: (() -> Void)?
    /// An address field for the release source, on the 软件更新 › 发行来源与检查记录 row, only when the product sets this
    /// (before the window is first opened). One window says where updates come from in one place (本人 2026-12-01
    /// 「同一项在一个窗口里只出现一次」): a product that lets the user type an HTTPS manifest address passes it here
    /// and keeps no 发行源 group of its own. The field reads and writes the product's own preference key, so an address
    /// saved by an earlier build stays exactly as it was; blank is the product's built-in source (what its
    /// `updateSource` falls back to), and the channel pop-up beside it keeps working for a private iCloud source.
    struct FeedAddress {
        let defaults: UserDefaults
        let key: String
        let placeholder: String
        /// Throws for an address the product does not take: its message is shown on this row, nothing is saved.
        let validate: (String) throws -> Void
        /// Runs after an address (or blank) is saved: the product installs its update source again.
        let changed: () -> Void
    }
    var feedAddress: FeedAddress?
    /// Finds the address field in the window's view tree (self-tests read what the window shows).
    static let feedAddressID = NSUserInterfaceItemIdentifier("appLifecycle.feedAddress")
    /// What the address field shows now; nil when the product passed no `feedAddress`.
    var feedAddressText: String? { feedAddress == nil ? nil : feedField.stringValue }
    private var productName = "App"
    private var configuration: AppConfiguration?
    private var source: AppUpdateSource = .privateCloud(channel: "private")
    private var controller: NSWindowController?
    private var status = AppLifecycleUI.detailLabel()
    private var syncStatus = AppLifecycleUI.detailLabel()
    private var cloudToggle = NSSwitch()
    private var updateButton = NSButton(title: LifecycleText.pick("Check for Updates", "检查更新"), target: nil, action: nil)
    private var installButton = NSButton(title: LifecycleText.pick("Update to New Version…", "升级到新版…"), target: nil, action: nil)
    private var spinner = NSProgressIndicator()
    private var release: AppRelease?
    /// What the last successful check found. Unlike `release` it outlasts a check that is running or failed.
    private var found: AppRelease?
    private var observers: [NSObjectProtocol] = []
    private var menuObservers: [NSObjectProtocol] = []
    private var mainMenuWatch: NSKeyValueObservation?
    private var working = false
    /// Set at launch when the update this app last quit for did not go in; the update row says so.
    private var unfinishedUpgrade: String?
    var canInstallUpdate: (() -> Bool)?
    /// What the user has to do before `canInstallUpdate` says yes, e.g. close a window. nil: a task is in progress.
    var installBusyReason: (() -> String?)?
    private let upgradeWait = AppUpgradeWait()
    private var automaticTimer: Timer?
    private var automaticDisabled = false
    private var transfer: AppUpgradeInstaller.Transfer?
    private var transferAutomatic = false
    private var prepared: AppUpgradeInstaller.Prepared?
    private var effectiveSourceDescription:String?
    private var preparedKey: String?
    private let checkToggle = NSSwitch()
    private let downloadToggle = NSSwitch()
    private let installToggle = NSSwitch()
    private let intervalPopup = NSPopUpButton()
    private let channelPopup = NSPopUpButton()
    private let updateDetails = AppLifecycleUI.detailLabel()
    private let feedField = NSTextField()
    private var feedStored: String?
    private let language = LifecycleLanguageRow()
    private let cancelButton = NSButton(title:LifecycleText.pick("Cancel Download/Verification", "取消下载/验证"),target:nil,action:nil)
    private let notesButton = NSButton(title:LifecycleText.pick("What's New…", "更新内容…"),target:nil,action:nil)
    private let skipButton = NSButton(title:LifecycleText.pick("Skip Version", "跳过此版"),target:nil,action:nil)
    private let remindButton = NSButton(title:LifecycleText.pick("Remind Tomorrow", "明天提醒"),target:nil,action:nil)
    private var bundleID:String { Bundle.main.bundleIdentifier ?? "" }
    private var currentVersion: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0" }
    private var currentBuild: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "0" }

    static func install(name: String, configuration: AppConfiguration?, updateSource: AppUpdateSource, startConfiguration: Bool = true) {
        let instance = shared
        instance.productName = name
        instance.configuration = configuration
        instance.source = updateSource
        // The product installs again when its release source address changed (typed here, a command, an import).
        if instance.feedAddress != nil { if instance.controller != nil { instance.refreshUpdateOptions() } else { instance.refreshFeedAddress() } }
        instance.automaticDisabled = !startConfiguration || ProcessInfo.processInfo.environment["APP_LIFECYCLE_SUPPORT_DIR"] != nil || NSApp.activationPolicy() == .prohibited
        if !instance.automaticDisabled, instance.unfinishedUpgrade == nil {
            instance.unfinishedUpgrade = AppUpgradeInstaller.unfinishedReplacement(instance.bundleID, version: instance.currentVersion, build: instance.currentBuild)
        }
        if startConfiguration { configuration?.start() }
        if instance.observers.isEmpty {
            instance.observers.append(NotificationCenter.default.addObserver(forName: NSApplication.didFinishLaunchingNotification, object: nil, queue: .main) { _ in
                DispatchQueue.main.async { AppLifecycleUI.shared.attachMenu() }
            })
            instance.observers.append(NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in shared.attachMenu() })
            instance.observers.append(NotificationCenter.default.addObserver(forName: NSNotification.Name("AppConfigurationStatusChanged"), object: configuration, queue: .main) { _ in shared.refreshConfiguration() })
        }
        instance.attachMenu()
        instance.keepMenuAttached()
        instance.scheduleAutomaticChecks()
        LifecycleLanguage.follow()
        if instance.observers.count < 4 {
            instance.observers.append(DistributedNotificationCenter.default().addObserver(forName:Notification.Name("cyou.tianli.update-options." + instance.bundleID),object:nil,queue:.main) { _ in shared.refreshUpdateOptions();shared.scheduleAutomaticChecks() })
        }
    }

    // MARK: Standard settings entry — one module for every Mac app (本人 2026-11-08「cmd , 得是 设置」「搞成一个模块，可以复用」)
    //
    // ⌘, always opens 设置… / Settings…, placed in the app menu by this shared layer and re-attached whenever SwiftUI
    // rebuilds the menu. A product never hand-writes that item:
    //   · no settings page of its own → nothing to call; ⌘, opens this shared window (language row first).
    //   · its own settings page → `AppLifecycleUI.useSettings { open it }` once at launch; ⌘, opens that page, and this
    //     window stays reachable as 配置与更新… (no shortcut). One window holds one language row (本人 2026-12-01, Sift
    //     showed two): a page in a window of its own puts the row first (`LifecycleLanguageRow.group()` in AppKit,
    //     `LifecycleLanguagePicker()` in SwiftUI); a page shown inside this window (`productGroups`, opened with
    //     `shared.show()`) adds none, because this window's first group already is that row.
    //   · a menu bar panel or status menu → `AppLifecycleUI.statusMenuItems()` (设置… ⌘,, 检查更新…; 配置与更新… too when
    //     the product has its own page), or just `settingsMenuItem()` for a single 设置… button.
    //   · never add `menuItems()` to the app menu by hand: the shared layer then sees its items and does not bind ⌘,.
    // Checked on the real running app by menu_settings_check.py (Chapter settings-menu).

    /// The product's own settings page, when it has one (`useSettings`). nil: ⌘, opens this shared window.
    private var productSettings: (() -> Void)?
    private static let menuID = NSUserInterfaceItemIdentifier("appLifecycle.menu")

    /// Call once at launch when the product has its own settings page: ⌘, 设置… then opens it.
    static func useSettings(_ open: @escaping () -> Void) {
        shared.productSettings = open
        shared.detachMenu()
        shared.attachMenu()
    }

    /// 设置… (⌘,) for a menu bar panel or any extra menu: opens the same page as ⌘, in the app menu.
    static func settingsMenuItem() -> NSMenuItem {
        let item = NSMenuItem(title: LifecycleText.pick("Settings…", "设置…"), action: #selector(AppLifecycleUI.openSettingsPage), keyEquivalent: ",")
        item.keyEquivalentModifierMask = .command
        item.target = shared
        return item
    }

    /// The standard block for a menu bar panel / status menu: 设置… (⌘,), then 配置与更新… only when the product has its
    /// own settings page, then 检查更新…, which names a new version once a check found one: a menu bar app has no Dock icon
    /// for the badge. Build the items each time the menu opens. Products add these and nothing hand-written.
    static func statusMenuItems() -> [NSMenuItem] {
        let title = updateMenuTitle(shared.found, AppUpdatePreferences.options(shared.bundleID), version: shared.currentVersion, build: shared.currentBuild)
        let update = NSMenuItem(title: title, action: #selector(checkUpdates), keyEquivalent: "")
        update.target = shared
        guard shared.productSettings != nil else { return [settingsMenuItem(), update] }
        return [settingsMenuItem(), menuItems(ownsSettings: false)[0], update]
    }

    /// 有新版 x.y.z… while that version's reminder is on (not skipped, not put off until tomorrow), else 检查更新….
    static func updateMenuTitle(_ release: AppRelease?, _ options: AppUpdateOptions, version: String, build: String, at: Date = Date()) -> String {
        guard let release, release.isNewer(than: version, build: build), options.skippedBuild != release.version + "/" + release.build,
              (options.remindAfter ?? 0) <= at.timeIntervalSince1970 else { return LifecycleText.pick("Check for Updates…", "检查更新…") }
        return LifecycleText.pick("New Version \(release.label)…", "有新版 \(release.label)…")
    }

    /// Opens what ⌘, opens: the product's own settings page, or this shared window.
    static func openStandardSettings() { shared.openSettingsPage() }
    @objc private func openSettingsPage() {
        guard let productSettings else { show(); return }
        if !NSApp.isActive { NSApp.activate(ignoringOtherApps: true) }
        productSettings()
    }

    /// The shared window's own two items, for products that still build their menu by hand. `ownsSettings: true` names
    /// the window 设置… (it is the settings page); false keeps 配置与更新… beside a product's own 设置….
    static func menuItems(ownsSettings: Bool = false) -> [NSMenuItem] {
        let title = ownsSettings ? LifecycleText.pick("Settings…", "设置…") : LifecycleText.pick("Settings & Updates…", "配置与更新…")
        let settings = NSMenuItem(title: title, action: #selector(openSettings), keyEquivalent: "")
        settings.target = shared
        let update = NSMenuItem(title: LifecycleText.pick("Check for Updates…", "检查更新…"), action: #selector(checkUpdates), keyEquivalent: "")
        update.target = shared
        return [settings, update]
    }

    private func attachMenu() {
        // Ours already there, or a product that still adds `menuItems()` by hand (legacy): leave the menu alone.
        guard let appMenu = NSApp.mainMenu?.items.first?.submenu,
              !appMenu.items.contains(where: { $0.identifier == Self.menuID || ($0.target === self && $0.action == #selector(openSettings))
                  || ["配置与更新…", "Settings & Updates…"].contains($0.title) }) else { return }
        // A ⌘, the product still binds by hand keeps it (Chapter settings-menu reports that product as not migrated).
        let taken = NSApp.mainMenu?.items.compactMap(\.submenu).flatMap(\.items).contains { $0.keyEquivalent == "," && $0.keyEquivalentModifierMask.intersection([.command, .shift, .option, .control]) == .command } ?? false
        var items: [NSMenuItem]
        if productSettings != nil {
            let settings = Self.settingsMenuItem()
            if taken { settings.keyEquivalent = "" }
            items = [settings] + Self.menuItems(ownsSettings: false)
        } else {
            items = Self.menuItems(ownsSettings: !taken)
            if !taken { items[0].keyEquivalent = ","; items[0].keyEquivalentModifierMask = .command }
        }
        // After About; one separator on each side, never two in a row next to the product's own separators.
        let index = min(1, appMenu.numberOfItems)
        var block = items
        if index < appMenu.numberOfItems, !appMenu.items[index].isSeparatorItem { block.append(.separator()) }
        if index > 0, !appMenu.items[index - 1].isSeparatorItem { block.insert(.separator(), at: 0) }
        for (offset, item) in block.enumerated() { item.identifier = Self.menuID; appMenu.insertItem(item, at: index + offset) }
    }

    private func detachMenu() {
        guard let appMenu = NSApp.mainMenu?.items.first?.submenu else { return }
        appMenu.items.filter { $0.identifier == Self.menuID }.forEach(appMenu.removeItem)
    }

    /// SwiftUI rebuilds the main menu after launch and on scene updates, dropping the hand-added 设置… (⌘,) item with
    /// no later launch/activate event (unrevoke 1.0.15 2026-11-08: the app menu had only About/Services/Hide/Quit, so ⌘,
    /// did nothing). Re-check after every event and when the main menu is replaced; attachMenu is a no-op while attached.
    private func keepMenuAttached() {
        guard menuObservers.isEmpty else { return }
        menuObservers.append(NotificationCenter.default.addObserver(forName: NSApplication.didUpdateNotification, object: nil, queue: .main) { _ in
            AppLifecycleUI.shared.attachMenu()
        })
        // SwiftUI edits the main menu in place (often while the app sits in the background), so watch the main menu
        // and the app menu themselves; attachMenu's own insertions come back here once and stop at its guard.
        for name in [NSMenu.didAddItemNotification, NSMenu.didRemoveItemNotification, NSMenu.didChangeItemNotification] {
            menuObservers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { note in
                guard let menu = note.object as? NSMenu, let root = NSApp.mainMenu,
                      menu === root || menu === root.items.first?.submenu else { return }
                DispatchQueue.main.async { AppLifecycleUI.shared.attachMenu() }
            })
        }
        mainMenuWatch = NSApp.observe(\.mainMenu, options: [.new]) { _, _ in
            DispatchQueue.main.async { AppLifecycleUI.shared.attachMenu() }
        }
    }

    @objc private func openSettings() { show() }
    // An offscreen self-test (activation policy .prohibited) checks without showing the window.
    @objc private func checkUpdates() { checkForUpdates(present: NSApp.activationPolicy() != .prohibited) }

    func show() {
        makeWindow()
        language.refresh()
        refreshConfiguration()
        willShow?()
        refreshUpdateOptions()
        // A menu-bar (accessory) app is not active after its status menu closes; without this the window opens behind.
        if !NSApp.isActive { NSApp.activate(ignoringOtherApps: true) }
        controller?.showWindow(nil)
        controller?.window?.makeKeyAndOrderFront(nil)
    }

    // MARK: Grouped form — the look of System Settings: a caption, then a rounded card of rows with hairlines between.

    private final class Card: NSView {
        override func draw(_ dirtyRect: NSRect) {
            let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 8, yRadius: 8)
            NSColor.labelColor.withAlphaComponent(0.04).setFill(); path.fill()
            NSColor.labelColor.withAlphaComponent(0.09).setStroke(); path.lineWidth = 1; path.stroke()
        }
    }
    private final class Hairline: NSView {
        override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: 1) }
        override func draw(_ dirtyRect: NSRect) {
            NSColor.labelColor.withAlphaComponent(0.09).setFill()
            NSRect(x: 14, y: 0, width: max(0, bounds.width - 14), height: 1).fill()
        }
    }

    /// The small grey explanation under a row title; keep a reference to change its text later.
    static func detailLabel(_ text: String = "") -> NSTextField {
        let field = NSTextField(wrappingLabelWithString: text)
        field.font = .systemFont(ofSize: 11); field.textColor = .secondaryLabelColor
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        field.setContentHuggingPriority(NSLayoutConstraint.Priority(1), for: .horizontal)
        return field
    }

    /// One row: title and optional explanation on the left, its control (switch, pop-up, buttons) on the right.
    static func row(_ title: String, detail: NSTextField? = nil, accessory: NSView? = nil) -> NSView {
        let name = NSTextField(labelWithString: title)
        name.font = .systemFont(ofSize: 13); name.lineBreakMode = .byTruncatingTail
        name.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let text = NSStackView(views: [name] + (detail.map { [$0] } ?? []))
        text.orientation = .vertical; text.alignment = .leading; text.spacing = 2
        text.setHuggingPriority(NSLayoutConstraint.Priority(1), for: .horizontal)
        let row = NSStackView(views: [text] + (accessory.map { [$0] } ?? []))
        row.orientation = .horizontal; row.alignment = .centerY; row.spacing = 16; row.distribution = .fill
        row.edgeInsets = NSEdgeInsets(top: 10, left: 14, bottom: 12, right: 14)
        detail?.widthAnchor.constraint(equalTo: text.widthAnchor).isActive = true
        accessory?.setContentHuggingPriority(.required, for: .horizontal)
        if let controls = accessory as? NSStackView {
            controls.setHuggingPriority(.required, for: .horizontal)
            controls.arrangedSubviews.forEach { $0.setContentHuggingPriority(.required, for: .horizontal) }
        }
        accessory?.setContentCompressionResistancePriority(.required, for: .horizontal)
        return row
    }

    /// A card of rows under an optional caption.
    static func group(_ caption: String?, rows: [NSView]) -> NSView {
        let card = Card()
        var views: [NSView] = []
        for (index, row) in rows.enumerated() { views += index > 0 ? [Hairline(), row] : [row] }
        let stack = NSStackView(views: views)
        stack.orientation = .vertical; stack.alignment = .leading; stack.spacing = 0
        stack.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: card.leadingAnchor), stack.trailingAnchor.constraint(equalTo: card.trailingAnchor),
            stack.topAnchor.constraint(equalTo: card.topAnchor, constant: 2), stack.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -2)
        ] + views.map { $0.widthAnchor.constraint(equalTo: stack.widthAnchor) })
        guard let caption else { return card }
        let label = NSTextField(labelWithString: caption)
        label.font = .systemFont(ofSize: 12, weight: .semibold); label.textColor = .secondaryLabelColor
        let heading = NSStackView(views: [label]); heading.edgeInsets = NSEdgeInsets(top: 0, left: 14, bottom: 0, right: 0)
        let outer = NSStackView(views: [heading, card])
        outer.orientation = .vertical; outer.alignment = .leading; outer.spacing = 6
        card.widthAnchor.constraint(equalTo: outer.widthAnchor).isActive = true
        return outer
    }

    func checkForUpdates(present:Bool = true) {
        if present { show() } else { makeWindow() }
        guard !working else { return }
        working = true
        release = nil
        installButton.isHidden = true
        updateButton.isEnabled = false
        spinner.startAnimation(nil)
        status.stringValue = LifecycleText.pick("Checking for releases…", "正在检查发行版本…")
        let requestedSource = AppUpdatePreferences.describe(AppUpdatePreferences.source(source,bundleID))
        AppUpdateChecker.check(source: source, bundleID: bundleID, version: currentVersion, build: currentBuild) { [weak self] result in
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.working = false
                self.updateButton.isEnabled = true
                self.spinner.stopAnimation(nil)
                self.refreshUpdateOptions()
                guard requestedSource == AppUpdatePreferences.describe(AppUpdatePreferences.source(self.source,self.bundleID)) else { self.status.stringValue = LifecycleText.pick("The channel changed; check the selected channel.", "渠道已改变，请检查所选渠道。");return }
                switch result {
                case .failure(let error): self.status.stringValue = LifecycleText.pick("Check did not finish: ", "检查未完成：") + LifecycleText.display(error.localizedDescription)
                case .success(let release):
                    self.release = release;self.found = release
                    self.notesButton.isEnabled = true
                    self.skipButton.isEnabled = release.isNewer(than:self.currentVersion,build:self.currentBuild)
                    if release.isNewer(than: self.currentVersion, build: self.currentBuild) {
                        self.status.stringValue = LifecycleText.pick("Version \(release.label) is available; you have \(self.currentVersion) (\(self.currentBuild)). Updating keeps this Mac's settings.", "有新版 \(release.label)，当前 \(self.currentVersion) (\(self.currentBuild))。升级会保留本机配置。")
                        if let unfinished = self.unfinishedUpgrade { self.status.stringValue = unfinished + "\n" + self.status.stringValue }
                        self.installButton.isHidden = release.downloadURL == nil
                        self.installButton.title = AppUpgradeInstaller.supportsReplacement(release: release, currentBundle: Bundle.main.bundleURL) ? LifecycleText.pick("Update to New Version…", "升级到新版…") : LifecycleText.pick("Download New Version…", "下载新版…")
                    } else if release.isOlder(than: self.currentVersion, build: self.currentBuild) {
                        self.status.stringValue = LifecycleText.pick("You have \(self.currentVersion) (\(self.currentBuild)); this channel's release is \(release.label).", "当前 \(self.currentVersion) (\(self.currentBuild))；此渠道正式发行版本为 \(release.label)。")
                    } else { self.status.stringValue = LifecycleText.pick("You have the latest version on this channel: \(self.currentVersion) (\(self.currentBuild)).", "当前已是此渠道最新版：\(self.currentVersion) (\(self.currentBuild))。") }
                    if !release.isNewer(than:self.currentVersion,build:self.currentBuild) { NSApp.dockTile.badgeLabel = nil }
                    if !present,release.isNewer(than:self.currentVersion,build:self.currentBuild) {
                        let options = AppUpdatePreferences.options(self.bundleID)
                        if options.skippedBuild != self.releaseKey(release) {
                            NSApp.dockTile.badgeLabel = "↑"
                            if options.automaticDownload { self.prepareRelease(release,automatic:true) }
                        }
                    }
                }
            }
        }
    }

    private func releaseKey(_ release:AppRelease) -> String { release.version + "/" + release.build }
    private func cacheKey(_ release:AppRelease) -> String { releaseKey(release) + "/" + (release.sha256 ?? "") }
    private func scheduleAutomaticChecks() {
        automaticTimer?.invalidate();automaticTimer = nil
        guard !automaticDisabled,AppUpdatePreferences.options(bundleID).automaticCheck else {
            if transferAutomatic { transfer?.cancel() };return
        }
        let timer = Timer(timeInterval:60,repeats:true) { [weak self] _ in self?.automaticTick() };timer.tolerance = 10
        RunLoop.main.add(timer,forMode:.common);automaticTimer = timer
        DispatchQueue.main.asyncAfter(deadline:.now()+15) { [weak self] in self?.automaticTick() }
    }
    private func automaticTick() {
        guard !automaticDisabled,!working else { return }
        let options = AppUpdatePreferences.options(bundleID)
        guard options.automaticCheck else { return }
        if let release,let prepared,preparedKey == cacheKey(release),options.automaticInstall,
           options.skippedBuild != releaseKey(release),(options.remindAfter ?? 0) <= Date().timeIntervalSince1970,
           !NSApp.isActive,canInstallUpdate?() ?? true { replacePrepared(prepared);return }
        if AppUpdatePreferences.due(bundleID) { checkForUpdates(present:false) }
    }
    /// The field shows the saved address. While the user is typing in it, only an address saved meanwhile replaces the text.
    private func refreshFeedAddress() {
        guard let feedAddress else { return }
        let stored = feedAddress.defaults.string(forKey: feedAddress.key) ?? ""
        if stored != feedStored || feedField.currentEditor() == nil { feedField.stringValue = stored }
        feedStored = stored
    }
    @objc private func changedFeedAddress() {
        guard let feedAddress else { return }
        let value = feedField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            try feedAddress.validate(value)
            feedAddress.defaults.set(value, forKey: feedAddress.key); feedAddress.defaults.synchronize()
            feedField.stringValue = value; feedStored = value
            feedAddress.changed()
            refreshUpdateOptions()
        } catch { updateDetails.stringValue = LifecycleText.display(error.localizedDescription) }
    }
    private func refreshUpdateOptions() {
        refreshFeedAddress()
        let options = AppUpdatePreferences.options(bundleID)
        let currentSource = AppUpdatePreferences.describe(AppUpdatePreferences.source(source,bundleID))
        if let old = effectiveSourceDescription,old != currentSource {
            stopWaiting();found = nil
            transfer?.cancel();release = nil;installButton.isHidden = true;notesButton.isEnabled = false;skipButton.isEnabled = false;NSApp.dockTile.badgeLabel = nil
            if let prepared { try? FileManager.default.removeItem(at:prepared.directory);self.prepared = nil;preparedKey = nil }
        }
        effectiveSourceDescription = currentSource
        if transferAutomatic && (!options.automaticCheck || !options.automaticDownload) { transfer?.cancel() }
        checkToggle.state = options.automaticCheck ? .on : .off;downloadToggle.state = options.automaticDownload ? .on : .off;installToggle.state = options.automaticInstall ? .on : .off
        downloadToggle.isEnabled = options.automaticCheck && !options.automaticInstall;installToggle.isEnabled = options.automaticCheck
        intervalPopup.removeAllItems();for hours in Set([1,6,24,168,720,options.intervalHours]).sorted() { intervalPopup.addItem(withTitle:LifecycleText.pick(hours == 1 ? "1 hour" : "\(hours) hours", "\(hours) 小时"));intervalPopup.lastItem?.representedObject = hours };intervalPopup.selectItem(at:intervalPopup.itemArray.firstIndex(where:{$0.representedObject as? Int == options.intervalHours}) ?? 0)
        channelPopup.removeAllItems()
        if case .privateCloud(let base) = source {
            var channels:Set<String> = [base,options.channel ?? base]
            if let directory = try? AppUpdateChecker.privateDirectory(bundleID:bundleID,channel:base).deletingLastPathComponent(),
               let entries = try? FileManager.default.contentsOfDirectory(at:directory,includingPropertiesForKeys:nil) { entries.filter{AppUpdatePreferences.validChannel($0.lastPathComponent)}.forEach{channels.insert($0.lastPathComponent)} }
            channelPopup.addItems(withTitles:channels.sorted());channelPopup.selectItem(withTitle:options.channel ?? base);channelPopup.isEnabled = true
        } else { channelPopup.addItem(withTitle:LifecycleText.pick("Set by release source", "由发行源决定"));channelPopup.isEnabled = false }
        let state = AppUpdatePreferences.value("appUpdateState",bundleID) as? [String:Any] ?? [:]
        let time = (state["last_success_at"] as? Double).map{DateFormatter.localizedString(from:Date(timeIntervalSince1970:$0),dateStyle:.short,timeStyle:.short)} ?? LifecycleText.pick("No successful check yet", "尚未成功检查")
        updateDetails.stringValue = LifecycleText.display(AppUpdatePreferences.describe(AppUpdatePreferences.source(source,bundleID))) + LifecycleText.pick(" · Last success: ", " · 上次成功：") + time + ((state["last_error"] as? String).flatMap{$0.isEmpty ? nil : " · " + LifecycleText.display($0)} ?? "")
        if let release { skipButton.title = options.skippedBuild == releaseKey(release) ? LifecycleText.pick("Stop Skipping", "不再跳过") : LifecycleText.pick("Skip Version", "跳过此版") }
    }
    @objc private func changedUpdateOption(_ sender:NSControl) {
        var options = AppUpdatePreferences.options(bundleID)
        switch sender {
        case checkToggle:options.automaticCheck = checkToggle.state == .on
        case downloadToggle:options.automaticDownload = downloadToggle.state == .on
        case installToggle:options.automaticInstall = installToggle.state == .on;if options.automaticInstall { options.automaticDownload = true }
        case intervalPopup:options.intervalHours = intervalPopup.selectedItem?.representedObject as? Int ?? 24
        case channelPopup:options.channel = channelPopup.titleOfSelectedItem;release = nil;installButton.isHidden = true
        default:return
        }
        do { try AppUpdatePreferences.save(options,bundleID);status.stringValue = LifecycleText.pick("Update options saved.", "更新选项已保存。") } catch { status.stringValue = LifecycleText.display(error.localizedDescription) }
        refreshUpdateOptions();scheduleAutomaticChecks()
    }
    @objc private func skipRelease() {
        guard let release else { return };var options = AppUpdatePreferences.options(bundleID)
        options.skippedBuild = options.skippedBuild == releaseKey(release) ? nil : releaseKey(release)
        do { try AppUpdatePreferences.save(options,bundleID);status.stringValue = options.skippedBuild == nil ? LifecycleText.pick("Reminders for this version are back on.", "已恢复此版本提醒。") : LifecycleText.pick("Automatic reminders skip this version; you can still update manually.", "已跳过此版自动提醒，手动升级仍可用。");if options.skippedBuild != nil { putOff() } } catch { status.stringValue = LifecycleText.display(error.localizedDescription) };refreshUpdateOptions()
    }
    @objc private func remindLater() { var options = AppUpdatePreferences.options(bundleID);options.remindAfter = Date().timeIntervalSince1970 + 86400;do { try AppUpdatePreferences.save(options,bundleID);status.stringValue = LifecycleText.pick("You'll be reminded tomorrow.", "已延后到明天提醒。");putOff() } catch { status.stringValue = LifecycleText.display(error.localizedDescription) } }
    /// Skipped or put off: no badge, and an update still waiting for the product to be free is not installed.
    private func putOff() { NSApp.dockTile.badgeLabel = nil;stopWaiting() }
    @objc private func showReleaseNotes() {
        guard let release else { return };let alert = NSAlert();alert.messageText = "\(productName) \(release.version) (\(release.build))";alert.informativeText = LifecycleText.pick("Published: ", "发布：") + (release.publishedAt ?? LifecycleText.pick("No date from this channel", "此渠道未提供日期"))
        let view = NSTextView();view.isEditable = false;view.isRichText = false;view.font = .systemFont(ofSize:12);view.string = release.notes ?? LifecycleText.pick("This channel provided no release notes.", "此渠道没有提供更新内容。")
        let scroll = NSScrollView(frame:NSRect(x:0,y:0,width:440,height:220));scroll.hasVerticalScroller = true;scroll.documentView = view;view.autoresizingMask = [.width];view.textContainer?.widthTracksTextView = true;alert.accessoryView = scroll
        if let window = controller?.window { alert.beginSheetModal(for:window,completionHandler:nil) }
    }
    @objc private func cancelUpgrade() {
        if upgradeWait.waiting { stopWaiting();status.stringValue = LifecycleText.pick("Canceled; the current app is kept.", "已取消，当前 App 保留。");return }
        transfer?.cancel();cancelButton.isEnabled = false;status.stringValue = LifecycleText.pick("Canceling; the current app is kept…", "正在取消，当前 App 保留…")
    }
    private func prepareRelease(_ release:AppRelease,automatic:Bool) {
        guard !working else { return }
        if preparedKey == cacheKey(release),let prepared {
            if !automatic || AppUpdatePreferences.options(bundleID).automaticInstall && !NSApp.isActive && (canInstallUpdate?() ?? true) { replacePrepared(prepared) };return
        }
        upgradeWait.stop();cancelButton.title = LifecycleText.pick("Cancel Download/Verification", "取消下载/验证")
        if let prepared { try? FileManager.default.removeItem(at:prepared.directory);self.prepared = nil;preparedKey = nil }
        working = true;transferAutomatic = automatic;updateButton.isEnabled = false;installButton.isEnabled = false;cancelButton.isHidden = false;cancelButton.isEnabled = true;spinner.startAnimation(nil)
        let transfer = AppUpgradeInstaller.Transfer();self.transfer = transfer
        transfer.progress = { [weak self,weak transfer] stage,done,total in DispatchQueue.main.async { guard let self,let transfer,self.transfer === transfer else { return };self.status.stringValue = total > 0 ? "\(LifecycleText.display(stage)) · \(Int(Double(done)/Double(total)*100))% (\(done)/\(total) " + LifecycleText.pick("bytes)", "字节)") : LifecycleText.display(stage) } }
        let cache = configuration?.updateDownloadDirectory
        AppUpgradeInstaller.prepare(release:release,currentBundle:Bundle.main.bundleURL,transfer:transfer,cacheRoot:cache) { [weak self] result in
            DispatchQueue.main.async {
                guard let self,self.transfer === transfer else { return }
                self.working = false;self.transfer = nil;self.cancelButton.isHidden = true;self.updateButton.isEnabled = true;self.installButton.isEnabled = true;self.spinner.stopAnimation(nil)
                switch result {
                case .failure(let error):self.status.stringValue = LifecycleText.pick("Update did not finish; the current app is kept: ", "升级未完成，当前 App 保留：") + LifecycleText.display(error.localizedDescription)
                case .success(let prepared):
                    if transfer.canceled { try? FileManager.default.removeItem(at:prepared.directory);self.status.stringValue = LifecycleText.pick("Canceled; the current app is kept.", "已取消，当前 App 保留。");return }
                    self.prepared = prepared;self.preparedKey = self.cacheKey(release);self.status.stringValue = LifecycleText.pick("The new version is downloaded and verified; settings and the current app are kept.", "新版已下载并验证；配置和当前 App 保留。")
                    if !automatic || AppUpdatePreferences.options(self.bundleID).automaticInstall && !NSApp.isActive && (self.canInstallUpdate?() ?? true) { self.replacePrepared(prepared) }
                }
            }
        }
    }
    private func replacePrepared(_ prepared:AppUpgradeInstaller.Prepared) {
        // Only an update the user confirmed gets here while the product is busy (automatic ones ask first): it is
        // installed as soon as the product is free.
        guard canInstallUpdate?() ?? true else {
            let reason = installBusyReason?() ?? LifecycleText.pick("a task is in progress", "正在处理任务")
            status.stringValue = LifecycleText.pick("Installing is postponed: \(reason). It then installs by itself; the current app is kept until then.", "安装已延后：\(reason)。之后自动安装，当前 App 先保留。")
            cancelButton.title = LifecycleText.pick("Cancel Installation", "取消安装");cancelButton.isHidden = false;cancelButton.isEnabled = true
            upgradeWait.start(ready:{ [weak self] in
                guard let self else { return false }
                return !self.working && (self.canInstallUpdate?() ?? true)
            }) { [weak self] in self?.replacePrepared(prepared) }
            return
        }
        do { working = true;cancelButton.isHidden = true;status.stringValue = LifecycleText.pick("Replacing and reopening…", "正在替换并重新打开…");try AppUpgradeInstaller.launchReplacement(prepared,currentBundle:Bundle.main.bundleURL,pid:ProcessInfo.processInfo.processIdentifier);NSApp.terminate(nil) }
        catch { working = false;status.stringValue = LifecycleText.pick("Replacement did not finish; the current app is kept: ", "替换未完成，当前 App 保留：") + LifecycleText.display(error.localizedDescription) }
    }

    private func stopWaiting() {
        guard upgradeWait.waiting else { return }
        upgradeWait.stop();cancelButton.isHidden = true
    }
    private func makeWindow() {
        guard controller == nil else { return }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: Self.formWidth + 40, height: 240),
                              styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: true)
        window.title = LifecycleText.pick("\(productName) Settings", "\(productName) 设置")
        window.isReleasedWhenClosed = false
        let icon = NSImageView(image: NSApp.applicationIconImage)
        icon.imageScaling = .scaleProportionallyUpOrDown
        let name = NSTextField(labelWithString: productName)
        name.font = .systemFont(ofSize: 17, weight: .semibold)
        let version = NSTextField(labelWithString: LifecycleText.pick("Version ", "版本 ") + "\(currentVersion) (\(currentBuild))")
        version.font = .systemFont(ofSize: 12); version.textColor = .secondaryLabelColor
        let titles = NSStackView(views: [name, version])
        titles.orientation = .vertical; titles.alignment = .leading; titles.spacing = 2
        let header = NSStackView(views: [icon, titles])
        header.spacing = 12; header.alignment = .centerY; header.edgeInsets = NSEdgeInsets(top: 0, left: 4, bottom: 2, right: 0)
        status.stringValue = LifecycleText.pick("Check when you like, or turn on automatic checks below. Automatic actions are off by default.", "按需检查，或在下方开启自动检查。自动行为默认关闭。")
        if let unfinishedUpgrade { status.stringValue = unfinishedUpgrade }
        updateButton.target = self; updateButton.action = #selector(checkUpdates)
        installButton.target = self; installButton.action = #selector(upgrade)
        installButton.isHidden = true; installButton.keyEquivalent = "\r"
        spinner.style = .spinning; spinner.controlSize = .small; spinner.isDisplayedWhenStopped = false
        for control in [checkToggle,downloadToggle,installToggle,intervalPopup,channelPopup] as [NSControl] { control.target = self;control.action = #selector(changedUpdateOption(_:)) }
        cancelButton.target = self;cancelButton.action = #selector(cancelUpgrade);cancelButton.isHidden = true
        notesButton.target = self;notesButton.action = #selector(showReleaseNotes);notesButton.isEnabled = false
        skipButton.target = self;skipButton.action = #selector(skipRelease);skipButton.isEnabled = false
        remindButton.target = self;remindButton.action = #selector(remindLater)
        language.refresh()
        // Every app lets the user pick its language here (本人 2026-10-18: a basic requirement for all apps).
        var groups: [NSView] = [Self.group(LifecycleText.pick("Language", "语言"), rows: [language.row])]
        if let hotKey = MenuBarHotKey.shared {
            groups.append(Self.group(LifecycleText.pick("Menu Bar", "菜单栏"), rows: [
                Self.row(LifecycleText.pick("Open the menu bar panel", "弹出菜单栏面板"), detail: hotKey.statusLabel, accessory: hotKey.recorder)]))
        }
        groups += productGroups?() ?? []
        if configuration?.hasSettings == true {
            cloudToggle.target = self; cloudToggle.action = #selector(toggleCloud)
            let export = NSButton(title: LifecycleText.pick("Export Settings…", "导出配置…"), target: self, action: #selector(exportConfiguration))
            let `import` = NSButton(title: LifecycleText.pick("Import Settings…", "导入配置…"), target: self, action: #selector(importConfiguration))
            let transfers = NSStackView(views: [export, `import`]); transfers.spacing = 8
            groups.append(Self.group(LifecycleText.pick("Settings", "配置"), rows: [
                Self.row(LifecycleText.pick("Remember settings with iCloud", "使用 iCloud 记住配置"), detail: Self.detailLabel(LifecycleText.pick("Uses the system Apple ID. When on, settings are remembered and restored on a new Mac. Permissions and credentials stay on this Mac.", "沿用系统 Apple ID；开启后自动记住设置，换机时恢复。权限和凭证保留在本机。")), accessory: cloudToggle),
                Self.row(LifecycleText.pick("Import and Export", "导入与导出"), detail: syncStatus, accessory: transfers)]))
        }
        let actions = NSStackView(views: [spinner, updateButton, installButton]); actions.spacing = 8
        let extras = NSStackView(views:[notesButton,skipButton,remindButton]);extras.spacing = 6
        // Where updates come from is said once, on this row; a product's address field (`feedAddress`) sits under it, full width.
        var sourceRow = Self.row(LifecycleText.pick("Release source and check history", "发行来源与检查记录"),detail:updateDetails,accessory:channelPopup)
        if let feedAddress {
            feedField.placeholderString = feedAddress.placeholder;feedField.identifier = Self.feedAddressID
            feedField.setAccessibilityLabel(LifecycleText.pick("Release source address", "发行源地址"))
            feedField.cell?.wraps = false;feedField.cell?.isScrollable = true
            feedField.target = self;feedField.action = #selector(changedFeedAddress)
            let address = NSView();feedField.translatesAutoresizingMaskIntoConstraints = false;address.addSubview(feedField)
            (sourceRow as? NSStackView)?.edgeInsets.bottom = 8
            let block = NSStackView(views:[sourceRow,address]);block.orientation = .vertical;block.alignment = .leading;block.spacing = 0
            NSLayoutConstraint.activate([sourceRow.widthAnchor.constraint(equalTo:block.widthAnchor),address.widthAnchor.constraint(equalTo:block.widthAnchor),
                feedField.leadingAnchor.constraint(equalTo:address.leadingAnchor,constant:14),feedField.trailingAnchor.constraint(equalTo:address.trailingAnchor,constant:-14),
                feedField.topAnchor.constraint(equalTo:address.topAnchor),feedField.bottomAnchor.constraint(equalTo:address.bottomAnchor,constant:-12)])
            sourceRow = block
        }
        groups.append(Self.group(LifecycleText.pick("Software Update", "软件更新"), rows: [
            Self.row(LifecycleText.pick("Current version ", "当前版本 ") + "\(currentVersion) (\(currentBuild))", detail: status, accessory: actions),
            sourceRow,
            Self.row(LifecycleText.pick("Check for updates automatically", "自动检查更新"),detail:Self.detailLabel(LifecycleText.pick("Off means no polling; on reads this release source at the chosen interval.", "关闭时不轮询；开启后按所选间隔读取此发行源。")),accessory:checkToggle),
            Self.row(LifecycleText.pick("Check interval", "检查间隔"),accessory:intervalPopup),
            Self.row(LifecycleText.pick("Download new versions automatically", "自动下载新版"),detail:Self.detailLabel(LifecycleText.pick("Only downloads and verifies, never replaces on its own; verified downloads stay on this Mac.", "只下载并验证，不自行替换；已验证的下载留在本机。")),accessory:downloadToggle),
            Self.row(LifecycleText.pick("Install automatically when idle", "空闲时自动安装"),detail:Self.detailLabel(LifecycleText.pick("Also downloads when on; waits while you are using the app or it is busy. Turning off automatic checks pauses these and keeps your choices.", "开启后也会下载；你正在使用 App 或产品任务忙时延后。关闭自动检查会暂停这些自动行为，保留原选择。")),accessory:installToggle),
            Self.row(LifecycleText.pick("Options", "版本选项"),accessory:extras),Self.row(LifecycleText.pick("Download and verification", "下载与验证"),accessory:cancelButton)
        ]))
        let stack = NSStackView(views: [header] + groups)
        stack.orientation = .vertical; stack.alignment = .leading; stack.spacing = 18
        stack.translatesAutoresizingMaskIntoConstraints = false
        let content = window.contentView!
        content.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -20),
            stack.topAnchor.constraint(equalTo: content.topAnchor, constant: 20),
            stack.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -20),
            stack.widthAnchor.constraint(equalToConstant: Self.formWidth),
            icon.widthAnchor.constraint(equalToConstant: 48), icon.heightAnchor.constraint(equalToConstant: 48)
        ] + groups.map { $0.widthAnchor.constraint(equalTo: stack.widthAnchor) })
        content.layoutSubtreeIfNeeded()
        let natural = content.fittingSize
        let maximum = min(CGFloat(740),max(CGFloat(480),(NSScreen.main?.visibleFrame.height ?? 840)-100))
        if natural.height > maximum {
            stack.removeFromSuperview()
            let scroll = NSScrollView();scroll.translatesAutoresizingMaskIntoConstraints = false;scroll.hasVerticalScroller = true;scroll.scrollerStyle = .overlay;scroll.autohidesScrollers = true;scroll.drawsBackground = false
            let document = Document(frame:NSRect(x:0,y:0,width:Self.formWidth,height:natural.height-40))
            document.addSubview(stack);content.addSubview(scroll);scroll.documentView = document
            NSLayoutConstraint.activate([scroll.leadingAnchor.constraint(equalTo:content.leadingAnchor,constant:20),scroll.trailingAnchor.constraint(equalTo:content.trailingAnchor,constant:-20),scroll.topAnchor.constraint(equalTo:content.topAnchor,constant:20),scroll.bottomAnchor.constraint(equalTo:content.bottomAnchor,constant:-20),scroll.widthAnchor.constraint(equalToConstant:Self.formWidth),scroll.heightAnchor.constraint(equalToConstant:maximum-40),stack.leadingAnchor.constraint(equalTo:document.leadingAnchor),stack.topAnchor.constraint(equalTo:document.topAnchor),stack.bottomAnchor.constraint(equalTo:document.bottomAnchor)])
            window.setContentSize(NSSize(width:natural.width,height:maximum))
            content.layoutSubtreeIfNeeded()
            scroll.contentView.scroll(to:.zero)
        } else { window.setContentSize(natural) }
        window.center()
        controller = NSWindowController(window: window)
        refreshConfiguration()
        refreshUpdateOptions()
    }

    private func refreshConfiguration() {
        cloudToggle.state = configuration?.enabled == true ? .on : .off
        syncStatus.stringValue = LifecycleText.display(configuration?.status ?? "")
    }

    /// Same window construction as the user-facing action; never orders a window in.
    func offscreenSnapshot(to url: URL, appearance: NSAppearance.Name = .aqua, showingUpdateOptions:Bool = false) throws -> [String: Bool] {
        guard NSApp.activationPolicy() == .prohibited else { throw AppUpdateError("离屏验收必须禁止显示窗口和 Dock 图标。") }
        makeWindow()
        willShow?()
        guard let window = controller?.window, let view = window.contentView else { throw AppUpdateError("窗口构造失败。") }
        window.appearance = NSAppearance(named: appearance)
        view.layoutSubtreeIfNeeded()
        window.setContentSize(NSSize(width:Self.formWidth + 40,height:max(480,view.bounds.height)))
        view.layoutSubtreeIfNeeded()
        willShow?();view.layoutSubtreeIfNeeded()
        if let scroll = view.subviews.compactMap({$0 as? NSScrollView}).first,let document = scroll.documentView {
            let bottom = max(0,document.bounds.height-scroll.contentView.bounds.height)
            scroll.contentView.scroll(to:NSPoint(x:0,y:(showingUpdateOptions == document.isFlipped) ? bottom : 0));scroll.reflectScrolledClipView(scroll.contentView)
        }
        view.needsDisplay = true;view.displayIfNeeded()
        // Retina-sized, on the window background the real window has (the content view itself draws none).
        guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(view.bounds.width * 2), pixelsHigh: Int(view.bounds.height * 2),
                                            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { throw AppUpdateError("无法渲染设置窗口。") }
        bitmap.size = view.bounds.size
        guard let context = NSGraphicsContext(bitmapImageRep: bitmap) else { throw AppUpdateError("无法渲染设置窗口。") }
        NSGraphicsContext.saveGraphicsState(); NSGraphicsContext.current = context
        window.effectiveAppearance.performAsCurrentDrawingAppearance { NSColor.windowBackgroundColor.setFill(); view.bounds.fill() }
        NSGraphicsContext.restoreGraphicsState()
        view.cacheDisplay(in: view.bounds, to: bitmap)
        guard let data = bitmap.representation(using: .png, properties: [:]) else { throw AppUpdateError("无法导出窗口截图。") }
        try data.write(to: url, options: .atomic)
        return ["upgrade_window_offscreen": !window.isVisible && !window.isKeyWindow,
                "upgrade_native_titlebar": window.styleMask.contains(.titled) && window.styleMask.contains(.closable),
                "upgrade_actual_button_target": updateButton.target === self && updateButton.action == #selector(checkUpdates),
                "upgrade_image_rendered": data.count > 1_000 && bitmap.pixelsWide >= 400]
    }
    @objc private func toggleCloud() {
        configuration?.setEnabled(cloudToggle.state == .on)
        refreshConfiguration()
    }
    @objc private func exportConfiguration() {
        guard let configuration else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = productName + "-config.json"
        panel.beginSheetModal(for: controller!.window!) { response in
            guard response == .OK, let url = panel.url else { return }
            do { try configuration.exportData().write(to: url, options: .atomic); self.syncStatus.stringValue = LifecycleText.pick("Settings exported.", "配置已导出。") }
            catch { self.syncStatus.stringValue = LifecycleText.pick("Export did not finish: ", "导出未完成：") + LifecycleText.display(error.localizedDescription) }
        }
    }
    @objc private func importConfiguration() {
        guard let configuration else { return }
        let panel = NSOpenPanel(); panel.allowsMultipleSelection = false; panel.canChooseDirectories = false
        panel.beginSheetModal(for: controller!.window!) { response in
            guard response == .OK, let url = panel.url else { return }
            do {
                let skipped = try configuration.importData(Data(contentsOf: url))
                self.syncStatus.stringValue = LifecycleText.pick("Imported; the previous settings were backed up.", "已导入；原配置已备份。") + LifecycleText.skippedSettings(skipped)
            }
            catch { self.syncStatus.stringValue = LifecycleText.pick("Import did not finish: ", "导入未完成：") + LifecycleText.display(error.localizedDescription) }
        }
    }

    @objc private func upgrade() {
        guard !working,let release,let url = release.downloadURL,release.isNewer(than:currentVersion,build:currentBuild) else { return }
        if !AppUpgradeInstaller.supportsReplacement(release:release,currentBundle:Bundle.main.bundleURL) {
            NSWorkspace.shared.open(url);status.stringValue = LifecycleText.pick("Opened the official package download; settings are kept.", "已打开正式安装包下载；配置保留。");return
        }
        let alert = NSAlert();alert.messageText = LifecycleText.pick("Update \(productName) to \(release.version) (\(release.build))?", "升级 \(productName) 到 \(release.version) (\(release.build))？")
        alert.informativeText = LifecycleText.pick("The package and signature are verified, then the app is replaced and reopened. Settings are kept and a failure rolls back. You can cancel while downloading and verifying.", "验证发行包与签名后替换并重新打开；配置保留，失败回滚。下载和验证阶段可以取消。")
        alert.addButton(withTitle:LifecycleText.pick("Update", "升级"));alert.addButton(withTitle:LifecycleText.pick("Cancel", "取消"))
        alert.beginSheetModal(for:controller!.window!) { [weak self] result in if result == .alertFirstButtonReturn { self?.prepareRelease(release,automatic:false) } }
    }
}

/// A confirmed update waiting for the product to be free: asks once a second, then installs once.
final class AppUpgradeWait {
    private var timer: Timer?
    var waiting: Bool { timer != nil }
    func start(every seconds: TimeInterval = 1, ready: @escaping () -> Bool, install: @escaping () -> Void) {
        stop()
        // Default run loop mode: never in the middle of an open menu or a modal dialog.
        timer = Timer.scheduledTimer(withTimeInterval: seconds, repeats: true) { [weak self] _ in
            guard let self, self.waiting, ready() else { return }
            self.stop();install()
        }
    }
    func stop() { timer?.invalidate();timer = nil }
}

enum AppUpgradeInstaller {
    final class Transfer {
        private let lock = NSLock()
        private var stopped = false
        var progress: ((String,Int64,Int64) -> Void)?
        #if !APP_LIFECYCLE_LOCAL_ONLY
        private var task: URLSessionTask?
        private var observation: NSKeyValueObservation?
        func attach(_ task:URLSessionTask) {
            lock.lock();self.task = task;let stopped = self.stopped;lock.unlock()
            observation = task.progress.observe(\.fractionCompleted,options:[.new]) { [weak self] progress,_ in self?.report("正在下载",progress.completedUnitCount,progress.totalUnitCount) }
            if stopped { task.cancel() }
        }
        #endif
        var canceled:Bool { lock.lock();defer{lock.unlock()};return stopped }
        func cancel() {
            lock.lock();stopped = true
            #if !APP_LIFECYCLE_LOCAL_ONLY
            let task = self.task
            #endif
            lock.unlock()
            #if !APP_LIFECYCLE_LOCAL_ONLY
            task?.cancel()
            #endif
        }
        func report(_ stage:String,_ done:Int64 = 0,_ total:Int64 = 0) { progress?(stage,done,total) }
        func check() throws { if canceled { throw AppUpdateError("升级已取消，当前 App 保留") } }
    }
    struct Prepared { let app: URL; let directory: URL; let installation: String? }

    static func supportsReplacement(release: AppRelease, currentBundle: URL) -> Bool {
        guard release.sha256 != nil, let url = release.downloadURL, currentBundle.pathExtension == "app",
              FileManager.default.isWritableFile(atPath: currentBundle.deletingLastPathComponent().path) else { return false }
        // A publicly downloaded bundle needs the existing developer identity.
        // Ad-hoc products retain their actual download-and-install distribution flow.
        return url.isFileURL || (try? signingTeam(currentBundle)) != nil
    }

    static func prepare(release: AppRelease, currentBundle: URL, expectedTeam: String? = nil,
                        allowFirstInstall: Bool = false, strictBundle: Bool = false,
                        stagingRoot: URL? = nil,
                        transfer: Transfer? = nil,
                        cacheRoot: URL? = nil, completion: @escaping (Result<Prepared, Error>) -> Void) {
        guard let url = release.downloadURL, let expectedHash = release.sha256,
              expectedHash.count == 64, expectedHash.allSatisfy(\.isHexDigit) else {
            completion(.failure(AppUpdateError("发行包缺少完整性校验。"))); return
        }
        func verify(_ archive: URL, directory: URL) {
            DispatchQueue.global(qos: .utility).async {
                do {
                    try transfer?.check();transfer?.report("正在验证校验和")
                    let attributes = try FileManager.default.attributesOfItem(atPath: archive.path)
                    let size = (attributes[.size] as? NSNumber)?.int64Value ?? 0
                    guard size > 0, size <= 1_500_000_000, release.size == nil || release.size == size else { throw AppUpdateError("发行包大小不匹配。") }
                    let file = try FileHandle(forReadingFrom: archive); defer { try? file.close() }
                    var hasher = SHA256()
                    var checked:Int64 = 0
                    while let data = try file.read(upToCount: 1_048_576), !data.isEmpty { try transfer?.check();hasher.update(data:data);checked += Int64(data.count);transfer?.report("正在验证校验和",checked,size) }
                    let hash = hasher.finalize().map { String(format: "%02x", $0) }.joined()
                    guard hash == expectedHash.lowercased() else { throw AppUpdateError("发行包 SHA256 校验失败。") }
                    let extracted = directory.appendingPathComponent("payload", isDirectory: true)
                    try transfer?.check();transfer?.report("正在解包与验证签名")
                    try FileManager.default.createDirectory(at: extracted, withIntermediateDirectories: true)
                    if url.pathExtension.lowercased() == "zip" {
                        _ = try command("/usr/bin/ditto", ["-x", "-k", archive.path, extracted.path])
                    } else if url.pathExtension.lowercased() == "dmg" {
                        let mount = directory.appendingPathComponent("mount", isDirectory: true)
                        try FileManager.default.createDirectory(at: mount, withIntermediateDirectories: true)
                        _ = try command("/usr/bin/hdiutil", ["attach", "-nobrowse", "-readonly", "-quiet", "-mountpoint", mount.path, archive.path])
                        defer { _ = try? command("/usr/bin/hdiutil", ["detach", "-quiet", mount.path]) }
                        let apps = try FileManager.default.contentsOfDirectory(at: mount, includingPropertiesForKeys: nil).filter { $0.pathExtension == "app" }
                        guard apps.count == 1 else { throw AppUpdateError("安装包中没有唯一的 App。") }
                        _ = try command("/usr/bin/ditto", [apps[0].path, extracted.appendingPathComponent(apps[0].lastPathComponent).path])
                    } else { throw AppUpdateError("不支持此安装包格式。") }
                    let apps = try FileManager.default.contentsOfDirectory(at: extracted, includingPropertiesForKeys: nil).filter { $0.pathExtension == "app" }
                    let exists = FileManager.default.fileExists(atPath: currentBundle.path)
                    let old = exists ? Bundle(url: currentBundle) : nil
                    guard apps.count == 1, let bundle = Bundle(url: apps[0]),
                          (old != nil || allowFirstInstall),
                          bundle.bundleIdentifier == (old?.bundleIdentifier ?? release.bundleID),
                          bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String == release.version,
                          release.build == "0" || bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String == release.build else {
                        throw AppUpdateError("安装包 App 身份或版本不匹配。")
                    }
                    _ = try command("/usr/bin/codesign", ["--verify", "--deep", "--strict", apps[0].path])
                    let oldTeam = exists ? try signingTeam(currentBundle) : nil
                    let newTeam = try signingTeam(apps[0])
                    if !url.isFileURL && exists && oldTeam == nil { throw AppUpdateError("当前 App 无开发者身份，请使用正式下载渠道手动安装。") }
                    guard !exists || oldTeam == newTeam else { throw AppUpdateError("新版的签名开发者与当前 App 不同。") }
                    if let expectedTeam {
                        guard newTeam == expectedTeam else { throw AppUpdateError("发行包 Team 不匹配。") }
                    }
                    if strictBundle {
                        guard release.build != "0", release.bundleID == bundle.bundleIdentifier,
                              let executable = bundle.executableURL,
                              bundle.object(forInfoDictionaryKey: "LSMinimumSystemVersion") as? String != nil else {
                            throw AppUpdateError("同步安装缺少完整身份、build 或最低系统版本。")
                        }
                        if let oldVersion = old?.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
                           let oldBuild = old?.object(forInfoDictionaryKey: "CFBundleVersion") as? String,
                           !release.isNewer(than: oldVersion, build: oldBuild) {
                            throw AppUpdateError("同步安装拒绝相同版本和降级。")
                        }
                        #if arch(arm64)
                        let architecture = "arm64"
                        #else
                        let architecture = "x86_64"
                        #endif
                        let archs = try command("/usr/bin/lipo", ["-archs", executable.path])
                        guard archs.split(whereSeparator: { $0.isWhitespace }).contains(Substring(architecture)) else {
                            throw AppUpdateError("安装包架构不匹配。")
                        }
                    }
                    if !url.isFileURL || strictBundle || !exists {
                        #if APP_UPGRADE_ISOLATED_TEST
                        guard let root = ProcessInfo.processInfo.environment["APP_LIFECYCLE_SUPPORT_DIR"],
                              currentBundle.path.hasPrefix(URL(fileURLWithPath: root).resolvingSymlinksInPath().path + "/") else {
                            throw AppUpdateError("测试构建仅允许隔离目录。")
                        }
                        #else
                        let signed = try command("/usr/bin/codesign", ["-dv", "--verbose=4", apps[0].path])
                        guard signed.contains("Authority=Developer ID Application:") else { throw AppUpdateError("需要正式 Developer ID 签名。") }
                        let assessment = try command("/usr/sbin/spctl", ["--assess", "--type", "execute", "--verbose=4", apps[0].path])
                        guard assessment.contains("source=Notarized Developer ID") else { throw AppUpdateError("需要正式公证。") }
                        #endif
                    }
                    if let minimum = bundle.object(forInfoDictionaryKey: "LSMinimumSystemVersion") as? String {
                        let system = ProcessInfo.processInfo.operatingSystemVersion
                        let current = "\(system.majorVersion).\(system.minorVersion).\(system.patchVersion)"
                        guard AppVersion.compare(minimum, current) != .orderedDescending else { throw AppUpdateError("新版需要 macOS " + minimum + " 或更新系统。") }
                    }
                    try transfer?.check();transfer?.report("发行包验证完成",size,size)
                    if let cacheRoot {
                        try FileManager.default.createDirectory(at:cacheRoot,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
                        let cached = cacheRoot.appendingPathComponent(expectedHash.lowercased() + "." + url.pathExtension)
                        if !FileManager.default.fileExists(atPath:cached.path) {
                            let temp = cacheRoot.appendingPathComponent(UUID().uuidString + ".tmp")
                            do { try FileManager.default.copyItem(at:archive,to:temp);try FileManager.default.moveItem(at:temp,to:cached) }
                            catch { try? FileManager.default.removeItem(at:temp);throw error }
                        }
                        for old in (try? FileManager.default.contentsOfDirectory(at:cacheRoot,includingPropertiesForKeys:nil)) ?? [] where old != cached { try? FileManager.default.removeItem(at:old) }
                    }
                    completion(.success(Prepared(app: apps[0], directory: directory, installation: release.installation)))
                } catch {
                    if let cacheRoot { try? FileManager.default.removeItem(at:cacheRoot.appendingPathComponent(expectedHash.lowercased() + "." + url.pathExtension)) }
                    try? FileManager.default.removeItem(at: directory)
                    completion(.failure(error))
                }
            }
        }
        do {
            let directory = (stagingRoot ?? FileManager.default.temporaryDirectory).resolvingSymlinksInPath()
                .appendingPathComponent("app-upgrade-" + UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let archive = directory.appendingPathComponent("archive." + url.pathExtension)
            if let cacheRoot {
                let cached = cacheRoot.appendingPathComponent(expectedHash.lowercased() + "." + url.pathExtension)
                if FileManager.default.fileExists(atPath:cached.path) { try FileManager.default.copyItem(at:cached,to:archive);verify(archive,directory:directory);return }
            }
            if url.isFileURL {
                DispatchQueue.global(qos: .utility).async {
                    do {
                        try transfer?.check()
                        if FileManager.default.isUbiquitousItem(at: url) { try FileManager.default.startDownloadingUbiquitousItem(at: url) }
                        var error: NSError?, copyError: Error?
                        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &error) { coordinated in
                            do {
                                let input = try FileHandle(forReadingFrom:coordinated);defer{try? input.close()}
                                let total = ((try FileManager.default.attributesOfItem(atPath:coordinated.path))[.size] as? NSNumber)?.int64Value ?? 0
                                FileManager.default.createFile(atPath:archive.path,contents:Data())
                                let output = try FileHandle(forWritingTo:archive);defer{try? output.close()}
                                var copied:Int64 = 0
                                while let data = try input.read(upToCount:1_048_576),!data.isEmpty { try transfer?.check();try output.write(contentsOf:data);copied += Int64(data.count);transfer?.report("正在读取私有发行包",copied,total) }
                                try output.synchronize()
                            } catch { copyError = error }
                        }
                        if let error { throw error }; if let copyError { throw copyError }
                        verify(archive, directory: directory)
                    } catch { try? FileManager.default.removeItem(at: directory); completion(.failure(error)) }
                }
            } else {
                #if APP_LIFECYCLE_LOCAL_ONLY
                throw AppUpdateError("此 App 只安装 iCloud 已下载到本机的私有发行包。")
                #else
                guard url.scheme == "https" else { throw AppUpdateError("下载来源必须使用 HTTPS。") }
                let configuration = URLSessionConfiguration.ephemeral; configuration.timeoutIntervalForResource = 300
                let session = URLSession(configuration: configuration)
                var request = URLRequest(url: url); request.setValue("TianliApp-Update/1.0", forHTTPHeaderField: "User-Agent")
                let task = session.downloadTask(with: request) { temporary, response, error in
                    defer { session.finishTasksAndInvalidate() }
                    do {
                        if let error { throw error }
                        try transfer?.check()
                        guard let temporary, let http = response as? HTTPURLResponse, http.statusCode == 200, http.url?.scheme == "https" else { throw AppUpdateError("下载未完成。") }
                        try FileManager.default.moveItem(at: temporary, to: archive)
                        verify(archive, directory: directory)
                    } catch { try? FileManager.default.removeItem(at: directory); completion(.failure(error)) }
                }
                transfer?.attach(task);task.resume()
                #endif
            }
        } catch { completion(.failure(error)) }
    }

    /// The window passes its own pid and quits; the helper waits for that process, swaps the bundle and reopens the app.
    /// The command line (`update install`) quits the running app itself first, passes pid 0 (nothing to wait for), waits
    /// for the returned process and reads its exit status; `relaunch: false` leaves an app that was not running closed.
    /// `backup` is the temporary rollback location (removed to Trash after verification; retained on failure).
    /// `reopens` is whether the helper was told to open the app again (never in an isolated run).
    @discardableResult
    static func launchReplacement(_ prepared: Prepared, currentBundle: URL, pid: Int32, relaunch: Bool = true,
                                  allowFirstInstall: Bool = false, requireIdle: Bool = false,
                                  verificationTool: URL? = nil, expectedContentHash: String? = nil) throws -> (process: Process, backup: URL?, reopens: Bool) {
        guard (verificationTool == nil) == (expectedContentHash == nil) else { throw AppUpdateError("完整性回读参数不完整。") }
        guard FileManager.default.isWritableFile(atPath: currentBundle.deletingLastPathComponent().path),
              currentBundle.pathExtension == "app" else { throw AppUpdateError("当前安装目录不可写，请把 App 安装在用户可写的位置。") }
        if prepared.installation == "notifhub-collector" {
            guard let bundle = Bundle(url: prepared.app),
                  bundle.bundleIdentifier == "cyou.tianli.notifhubbar",
                  bundle.object(forInfoDictionaryKey: "NotihubCollectorUpdateAPI") as? Int == 1,
                  let executable = bundle.executableURL else { throw AppUpdateError("此 Notihub 发行包缺少安全采集器升级接口。") }
            let process = Process(); process.executableURL = executable
            process.arguments = ["--collector-update", "install", "--app", prepared.app.path,
                                 "--target", currentBundle.path, "--parent-pid", String(pid),
                                 "--task-dir", prepared.directory.path]
            let log = prepared.directory.appendingPathComponent("install.log")
            FileManager.default.createFile(atPath: log.path, contents: nil)
            let handle = try FileHandle(forWritingTo: log); process.standardOutput = handle; process.standardError = handle
            try process.run(); try handle.close(); return (process, nil, true)
        }
        if let recipe = prepared.installation, recipe != "bundle" { throw AppUpdateError("此产品需要其专用安装事务：" + recipe) }
        guard let info = NSDictionary(contentsOf: prepared.app.appendingPathComponent("Contents/Info.plist")) as? [String: Any],
              let identifier = info["CFBundleIdentifier"] as? String,
              let version = info["CFBundleShortVersionString"] as? String,
              let build = info["CFBundleVersion"] as? String,
              (identifier == Bundle(url: currentBundle)?.bundleIdentifier ||
               (allowFirstInstall && !FileManager.default.fileExists(atPath: currentBundle.path))),
              ((!FileManager.default.fileExists(atPath: currentBundle.path) && allowFirstInstall) ||
               !((try? currentBundle.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) ?? true)) else {
            throw AppUpdateError("替换前 App 身份或路径不匹配。")
        }
        // No user input, permissions, defaults or support directories are touched by this helper.
        let script = prepared.directory.appendingPathComponent("replace.sh")
        let body = """
        #!/bin/bash
        set -euo pipefail
        app_pid="$1"; source_app="$2"; target_app="$3"; task_dir="$4"; backup_app="$5"; relaunch="$6"
        expected_id="$7"; expected_version="$8"; expected_build="$9"; trash_dir="${10}"
        first_install="${11}"; require_idle="${12}"
        verification_tool="${13}"; expected_content="${14}"
        same_product() {
          [ ! -L "$1" ] && [ -d "$1" ] &&
            [ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$1/Contents/Info.plist")" = "$expected_id" ]
        }
        verified_new() {
          same_product "$target_app" &&
            /usr/bin/codesign --verify --deep --strict "$target_app" &&
            [ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$target_app/Contents/Info.plist")" = "$expected_version" ] &&
            [ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$target_app/Contents/Info.plist")" = "$expected_build" ] &&
            { [ -z "$verification_tool" ] || "$verification_tool" verify "$target_app" "$expected_id" "$expected_version" "$expected_build" "$expected_content"; }
        }
        retire_old() {
          local old="$1" name="$2"
          same_product "$old" || return 1
          /bin/mkdir -p "$trash_dir" || return 1
          [ "$(/usr/bin/stat -f %d "$old")" = "$(/usr/bin/stat -f %d "$trash_dir")" ] || return 1
          /bin/mv "$old" "$trash_dir/$name"
        }
        if [ "$app_pid" != 0 ]; then
          for ((attempt=0;attempt<120;attempt++)); do
            if ! kill -0 "$app_pid" 2>/dev/null; then break; fi
            sleep 0.5
          done
          if kill -0 "$app_pid" 2>/dev/null; then exit 1; fi
        fi
        if [ "$require_idle" = 1 ]; then
          while IFS= read -r running; do
            case "$running" in "$target_app"/*) exit 75;; esac
          done < <(/bin/ps -axo comm=)
        fi
        next_app="${target_app%.app}.upgrade-${task_dir##*/}.app"
        if [ -e "$next_app" ] || [ -L "$next_app" ]; then exit 1; fi
        # Stopping anywhere before the swap leaves no half copy beside the app and opens the app that was quit for this
        # again; after the swap the copy's path is gone.
        swapped=0
        finish() {
          local status=$?
          /bin/rm -rf "$next_app"
          if [ "$swapped" = 0 ] && [ "$relaunch" = 1 ] && [ -d "$target_app" ]; then
            /usr/bin/env -u TZ /usr/bin/open -g -j "$target_app" || true
          fi
          exit "$status"
        }
        trap finish EXIT
        /bin/mkdir -p "$(/usr/bin/dirname "$backup_app")"
        /usr/bin/ditto "$source_app" "$next_app"
        /usr/bin/codesign --verify --deep --strict "$next_app"
        if [ "$first_install" = 1 ]; then
          if [ -e "$target_app" ] || [ -L "$target_app" ]; then exit 1; fi
        else
          same_product "$target_app"
        fi
        if [ -e "$backup_app" ] || [ -L "$backup_app" ]; then
          same_product "$backup_app"
          /bin/mv "$backup_app" "$task_dir/previous-backup.app"
        fi
        if [ "$require_idle" = 1 ]; then
          while IFS= read -r running; do
            case "$running" in "$target_app"/*) exit 75;; esac
          done < <(/bin/ps -axo comm=)
        fi
        if [ "$first_install" != 1 ]; then /bin/mv "$target_app" "$backup_app"; fi
        if ! /bin/mv "$next_app" "$target_app"; then
          if [ "$first_install" != 1 ]; then /bin/mv "$backup_app" "$target_app"; fi
          exit 1
        fi
        swapped=1
        started=1
        if ! verified_new; then started=0; fi
        if [ "$started" = 1 ] && [ "$relaunch" = 1 ]; then
          if ! /usr/bin/env -u TZ /usr/bin/open -g -j "$target_app"; then started=0; else
            # Ten seconds to appear, then three to stay up. The command that asked for the upgrade is this script's
            # parent and still runs from the same path, so it does not count as the new version.
            started=0; seen=0
            for ((attempt=0;attempt<52;attempt++)); do
              found=0
              while read -r running_pid running; do
                if [ "$running_pid" = "$PPID" ]; then continue; fi
                case "$running" in "$target_app"/Contents/MacOS/*) found=1; break;; esac
              done < <(/bin/ps -axo pid=,comm=)
              if [ "$found" = 1 ]; then seen=$((seen + 1)); else seen=0; fi
              if [ "$seen" -ge 12 ]; then started=1; break; fi
              sleep 0.25
            done
          fi
        fi
        if [ "$started" != 1 ]; then
          /bin/mv "$target_app" "$task_dir/failed-new.app"
          if [ "$first_install" != 1 ]; then /bin/mv "$backup_app" "$target_app"; fi
          if [ "$relaunch" = 1 ]; then /usr/bin/env -u TZ /usr/bin/open -g -j "$target_app"; fi
          exit 1
        fi
        if [ "$first_install" != 1 ] && ! retire_old "$backup_app" "${target_app##*/}"; then
          echo "cleanup_failed: installed app verified; old app retained at $backup_app" >&2
          exit 2
        fi
        if [ -e "$task_dir/previous-backup.app" ] && ! retire_old "$task_dir/previous-backup.app" "previous-${target_app##*/}"; then
          echo "cleanup_failed: previous old app retained at $task_dir/previous-backup.app" >&2
          exit 2
        fi
        /bin/rm -rf "$task_dir"
        """
        try Data(body.utf8).write(to: script, options: .atomic)
        let process = Process(); process.executableURL = URL(fileURLWithPath: "/bin/bash")
        let backups = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("TianliApps/UpgradeBackups/" + (Bundle(url: currentBundle)?.bundleIdentifier ?? "App"), isDirectory: true)
        let environment = ProcessInfo.processInfo.environment
        let isolatedRoot = environment["APP_LIFECYCLE_SUPPORT_DIR"].map { URL(fileURLWithPath: $0).resolvingSymlinksInPath().path + "/" }
        let noRelaunch = environment["APP_LIFECYCLE_NO_RELAUNCH"] == "1" && isolatedRoot.map { currentBundle.resolvingSymlinksInPath().path.hasPrefix($0) } == true
        let actualBackups = noRelaunch ? URL(fileURLWithPath: environment["APP_LIFECYCLE_SUPPORT_DIR"]!).appendingPathComponent("backups") : backups
        let backup = actualBackups.appendingPathComponent(currentBundle.lastPathComponent)
        let trash = (noRelaunch ? URL(fileURLWithPath: environment["APP_LIFECYCLE_SUPPORT_DIR"]!).appendingPathComponent("trash")
                     : FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".Trash"))
            .appendingPathComponent(prepared.directory.lastPathComponent, isDirectory: true)
        let reopens = relaunch && !noRelaunch
        process.arguments = [script.path, String(pid), prepared.app.path, currentBundle.path, prepared.directory.path,
                             backup.path, reopens ? "1" : "0", identifier, version, build, trash.path,
                             allowFirstInstall && !FileManager.default.fileExists(atPath: currentBundle.path) ? "1" : "0", requireIdle ? "1" : "0",
                             verificationTool?.path ?? "", expectedContentHash ?? ""]
        let log = prepared.directory.appendingPathComponent("install.log")
        FileManager.default.createFile(atPath: log.path, contents: nil)
        let handle = try FileHandle(forWritingTo: log); process.standardOutput = handle; process.standardError = handle
        try process.run(); try handle.close()
        // The window quits now and reads no exit status: the next launch looks at this (`unfinishedReplacement`).
        if pid == ProcessInfo.processInfo.processIdentifier {
            let own = Bundle.main.infoDictionary ?? [:]
            AppUpdatePreferences.set(["from": (own["CFBundleShortVersionString"] as? String ?? "0") + "/" + (own["CFBundleVersion"] as? String ?? "0"), "log": log.path],
                                     replacingKey, Bundle.main.bundleIdentifier ?? "")
        }
        return (process, backup, reopens)
    }
    private static let replacingKey = "appUpdateReplacing"
    /// What to tell the user when the update the app last quit for did not go in: the same version is open again. Answers once.
    static func unfinishedReplacement(_ bundleID: String, version: String, build: String) -> String? {
        guard let record = AppUpdatePreferences.value(replacingKey, bundleID) as? [String: String] else { return nil }
        AppUpdatePreferences.set(nil, replacingKey, bundleID)
        guard record["from"] == version + "/" + build else { return nil }
        let log = record["log"].flatMap { try? String(contentsOfFile: $0, encoding: .utf8) } ?? ""
        let reason = log.split(whereSeparator: \.isNewline).last.map { " " + String($0.prefix(300)) } ?? ""
        return LifecycleText.pick("The last update was not installed; the current app is kept.", "上次升级没有装上，当前 App 保留。") + reason
    }

    private static func signingTeam(_ app: URL) throws -> String? {
        let value = try command("/usr/bin/codesign", ["-dv", "--verbose=4", app.path])
        return value.split(separator: "\n").first(where: { $0.hasPrefix("TeamIdentifier=") })
            .map { String($0.dropFirst("TeamIdentifier=".count)) }.flatMap { $0 == "not set" ? nil : $0 }
    }
    @discardableResult private static func command(_ executable: String, _ arguments: [String]) throws -> String {
        let process = Process(); process.executableURL = URL(fileURLWithPath: executable); process.arguments = arguments
        let pipe = Pipe(); process.standardOutput = pipe; process.standardError = pipe
        try process.run()
        let output = pipe.fileHandleForReading.readDataToEndOfFile(); process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw AppUpdateError("安装包验证失败：" + String(decoding: output.prefix(4096), as: UTF8.self)) }
        return String(decoding: output, as: UTF8.self)
    }
}
/// 常驻菜单栏 (本人 2026-10-20, like Raycast): closing the main window only hides it, the app keeps running in the
/// menu bar. While a main window (or the settings window) is open the app is in ⌘Tab and the Dock; once the last one
/// closes it leaves both. ⌘Q only closes the windows; the real quit is 退出 in the menu bar drop-down, which calls
/// `NSApp.terminate` directly, as do logout and `<app> app quit`. A product calls `MenuBarResident.install()` once at
/// launch; instances run with `.prohibited` (self-tests, quiet lanes) are left alone. The product's app delegate must also
/// return false from `applicationShouldTerminateAfterLastWindowClosed`: SwiftUI does not count `MenuBarExtra(isInserted:)`
/// as keeping the app alive, so closing the last window would otherwise quit it.
final class MenuBarResident: NSObject {
    private(set) static var shared: MenuBarResident?
    private var observers: [NSObjectProtocol] = []
    private var keyMonitor: Any?

    static func install() {
        guard shared == nil else { return }
        let resident = MenuBarResident()
        shared = resident
        resident.start()
    }

    /// A window that makes the app a regular one: titled, open or minimized; not a panel, the menu bar drop-down or a
    /// status bar window.
    static func isMainWindow(_ window: NSWindow) -> Bool {
        let name = String(describing: type(of: window))
        return (window.isVisible || window.isMiniaturized) && window.styleMask.contains(.titled) && !(window is NSPanel)
            && !name.contains("MenuBarExtra") && !name.contains("StatusBar")
    }
    static var hasMainWindow: Bool { NSApp.windows.contains(where: isMainWindow) }

    /// ⌘Q: close the main windows instead of quitting.
    static func closeMainWindows() {
        for window in NSApp.windows where isMainWindow(window) { window.performClose(nil) }
    }

    private func start() {
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didChangeOcclusionStateNotification, NSWindow.willCloseNotification,
                     NSWindow.didMiniaturizeNotification, NSWindow.didDeminiaturizeNotification] {
            // After the run loop turn, so a closing window is already gone from the count.
            observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                DispatchQueue.main.async { self?.update() }
            })
        }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
                  event.charactersIgnoringModifiers?.lowercased() == "q" else { return event }
            Self.closeMainWindows()
            return nil
        }
        // A normal launch opens the main window a moment after this runs; decide once it had the chance.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in self?.update() }
    }

    func update() {
        let current = NSApp.activationPolicy()
        guard current != .prohibited else { return }
        let wanted: NSApplication.ActivationPolicy = Self.hasMainWindow ? .regular : .accessory
        guard current != wanted else { return }
        NSApp.setActivationPolicy(wanted)
        // Leaving .accessory drops the app behind the others; the window that just opened should be in front.
        if wanted == .regular { NSApp.activate(ignoringOtherApps: true) }
    }
}
/// One global shortcut that opens this app's menu bar drop-down from anywhere, like Itsycal (本人 2026-10-20: the
/// drop-down had no shortcut; the main window is called up by Initials, not by this). Carbon `RegisterEventHotKey`, so no Accessibility permission. A product
/// calls `MenuBarHotKey.install(default:)` once at launch; the shared settings window then shows a "Menu Bar" row
/// where the shortcut is recorded again or cleared. Without `action` the app's own status item is clicked, which works
/// for an `NSStatusItem` (menu or popover) and for SwiftUI `MenuBarExtra` alike. Main thread only, like the settings window.
final class MenuBarHotKey: NSObject {
    struct Chord: Equatable {
        var code: UInt32
        var modifiers: UInt32
        static let allowed = UInt32(cmdKey | controlKey | optionKey | shiftKey)
        /// "⌃⌥T", "⌘⇧Space" or "ctrl+opt+t"; nil when a key or modifier is not known.
        init?(_ text: String) {
            var rest = Substring(text.trimmingCharacters(in: .whitespaces)), mods = 0
            let names: [String: Int] = ["⌘": cmdKey, "cmd": cmdKey, "command": cmdKey, "⌃": controlKey, "ctrl": controlKey, "control": controlKey,
                                        "⌥": optionKey, "opt": optionKey, "option": optionKey, "alt": optionKey, "⇧": shiftKey, "shift": shiftKey]
            while let first = rest.first, let flag = names[String(first)] { mods |= flag; rest = rest.dropFirst() }
            var parts = rest.split(separator: "+").map { String($0) }
            guard let last = parts.popLast() else { return nil }
            for part in parts { guard let flag = names[part.lowercased()] else { return nil }; mods |= flag }
            guard let code = Self.keys.first(where: { $0.value.uppercased() == last.uppercased() })?.key else { return nil }
            self.code = code; self.modifiers = UInt32(mods)
        }
        init(code: UInt32, modifiers: UInt32) { self.code = code; self.modifiers = modifiers & Self.allowed }
        init(_ event: NSEvent) {
            var mods = 0
            if event.modifierFlags.contains(.command) { mods |= cmdKey }
            if event.modifierFlags.contains(.control) { mods |= controlKey }
            if event.modifierFlags.contains(.option) { mods |= optionKey }
            if event.modifierFlags.contains(.shift) { mods |= shiftKey }
            self.init(code: UInt32(event.keyCode), modifiers: UInt32(mods))
        }
        var label: String {
            [(controlKey, "⌃"), (optionKey, "⌥"), (shiftKey, "⇧"), (cmdKey, "⌘")].filter { modifiers & UInt32($0.0) != 0 }.map(\.1).joined()
                + (Self.keys[code] ?? "?")
        }
        /// The chord as an NSMenuItem key equivalent (US-layout characters, matching `keys`).
        var keyEquivalent: String? {
            guard let name = Self.keys[code] else { return nil }
            func scalar(_ value: Int) -> String { String(Character(UnicodeScalar(UInt16(value))!)) }
            switch name {
            case "Space": return " "
            case "Return": return "\r"
            case "←": return scalar(NSLeftArrowFunctionKey)
            case "→": return scalar(NSRightArrowFunctionKey)
            case "↓": return scalar(NSDownArrowFunctionKey)
            case "↑": return scalar(NSUpArrowFunctionKey)
            default:
                if name.count > 1, name.hasPrefix("F"), let n = Int(name.dropFirst()) { return scalar(NSF1FunctionKey + n - 1) }
                return name.lowercased()
            }
        }
        var modifierFlags: NSEvent.ModifierFlags {
            var flags: NSEvent.ModifierFlags = []
            if modifiers & UInt32(cmdKey) != 0 { flags.insert(.command) }
            if modifiers & UInt32(controlKey) != 0 { flags.insert(.control) }
            if modifiers & UInt32(optionKey) != 0 { flags.insert(.option) }
            if modifiers & UInt32(shiftKey) != 0 { flags.insert(.shift) }
            return flags
        }
        /// Needs ⌘, ⌃ or ⌥ so plain typing is never taken, and a key this table can name.
        var isUsable: Bool { Self.keys[code] != nil && modifiers & UInt32(cmdKey | controlKey | optionKey) != 0 }
        /// Key codes are positions on the US layout.
        static let keys: [UInt32: String] = [
            0: "A", 1: "S", 2: "D", 3: "F", 4: "H", 5: "G", 6: "Z", 7: "X", 8: "C", 9: "V", 11: "B", 12: "Q", 13: "W", 14: "E", 15: "R",
            16: "Y", 17: "T", 18: "1", 19: "2", 20: "3", 21: "4", 22: "6", 23: "5", 24: "=", 25: "9", 26: "7", 27: "-", 28: "8", 29: "0",
            30: "]", 31: "O", 32: "U", 33: "[", 34: "I", 35: "P", 37: "L", 38: "J", 39: "'", 40: "K", 41: ";", 42: "\\", 43: ",", 44: "/",
            45: "N", 46: "M", 47: ".", 50: "`", 49: "Space", 36: "Return", 123: "←", 124: "→", 125: "↓", 126: "↑",
            122: "F1", 120: "F2", 99: "F3", 118: "F4", 96: "F5", 97: "F6", 98: "F7", 100: "F8", 101: "F9", 109: "F10", 103: "F11", 111: "F12"]
    }

    static let bindingKey = "menuBarHotKey.binding"
    static let portableKeys = [bindingKey]
    private(set) static var shared: MenuBarHotKey?
    let defaults: UserDefaults
    let fallback: Chord?
    private let action: () -> Void
    private var ref: EventHotKeyRef?
    private var handler: EventHandlerRef?
    private var monitor: Any?
    private var trackedMenu: NSMenu?
    private var closeItem: NSMenuItem?
    private var menuObservers: [NSObjectProtocol] = []
    private var windowObservers: [NSObjectProtocol] = []
    private var retries = 0
    private(set) var error: String?
    lazy var recorder: NSButton = {
        let button = NSButton(title: "", target: self, action: #selector(startRecording))
        button.bezelStyle = .rounded; button.widthAnchor.constraint(greaterThanOrEqualToConstant: 96).isActive = true
        return button
    }()
    let statusLabel = AppLifecycleUI.detailLabel()

    /// The stored chord; "" in defaults means the owner cleared it. Missing means the product default.
    var chord: Chord? {
        guard let text = defaults.string(forKey: Self.bindingKey) else { return fallback }
        return text.isEmpty ? nil : Chord(text)
    }

    /// Registers the shortcut now and adds its row to the settings window. `default` is a label such as "⌃⌥T".
    @discardableResult
    static func install(default label: String?, defaults: UserDefaults = .standard, action: (() -> Void)? = nil) -> MenuBarHotKey {
        if let shared { return shared }
        let hotKey = MenuBarHotKey(fallback: label.flatMap(Chord.init), defaults: defaults, action: action ?? { Self.openStatusItem() })
        shared = hotKey
        hotKey.register()
        hotKey.watchStatusMenu()
        return hotKey
    }

    private init(fallback: Chord?, defaults: UserDefaults, action: @escaping () -> Void) {
        self.fallback = fallback; self.defaults = defaults; self.action = action
        super.init()
    }

    /// Saves a new chord (nil clears it) and registers it; returns the reason when the system refused it.
    @discardableResult
    func set(_ chord: Chord?) -> String? {
        defaults.set(chord?.label ?? "", forKey: Self.bindingKey)
        retries = 0
        register()
        return error
    }

    func register() {
        unregister()
        error = nil
        if let chord = chord {
            if !chord.isUsable {
                error = LifecycleText.pick("Use ⌘, ⌃ or ⌥ with a letter, digit or F-key.", "请用 ⌘、⌃ 或 ⌥ 加字母、数字或 F 键。")
            } else {
                installHandler()
                var hotKey: EventHotKeyRef?
                // Exclusive: an app already holding this chord makes registration fail, so the conflict is shown here.
                let rc = RegisterEventHotKey(chord.code, chord.modifiers, EventHotKeyID(signature: Self.signature, id: 1),
                                             GetApplicationEventTarget(), OptionBits(kEventHotKeyExclusive), &hotKey)
                if rc == noErr { ref = hotKey; retries = 0 } else if rc == OSStatus(eventHotKeyExistsErr), retries < 15 {
                    // Usually this app's previous instance, still quitting after a relaunch or install: try again shortly.
                    retries += 1
                    DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in if self?.ref == nil, self?.monitor == nil { self?.register() } }
                    error = LifecycleText.pick("\(chord.label) is taken by another app or the system; record another.",
                                               "\(chord.label) 已被别的 App 或系统占用，请换一个组合。")
                } else {
                    error = LifecycleText.pick("\(chord.label) is taken by another app or the system; record another.",
                                               "\(chord.label) 已被别的 App 或系统占用，请换一个组合。")
                }
            }
        }
        refreshRow()
    }

    private func unregister() {
        if let ref { UnregisterEventHotKey(ref); self.ref = nil }
    }

    private static let signature: OSType = 0x4D42_484B // "MBHK"

    private func installHandler() {
        guard handler == nil else { return }
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: OSType(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, context in
            guard let event, let context else { return OSStatus(eventNotHandledErr) }
            var key = EventHotKeyID()
            let rc = GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
                                       MemoryLayout<EventHotKeyID>.size, nil, &key)
            guard rc == noErr, key.signature == MenuBarHotKey.signature else { return OSStatus(eventNotHandledErr) }
            let hotKey = Unmanaged<MenuBarHotKey>.fromOpaque(context).takeUnretainedValue()
            // After the Carbon dispatch returns: a menu click blocks for the whole menu session, and the begin-tracking
            // observer releases this very hot key.
            if hotKey.monitor == nil { DispatchQueue.main.async { hotKey.action() } }
            return noErr
        }, 1, &spec, Unmanaged.passUnretained(self).toOpaque(), &handler)
    }

    /// This app's own status item (each display has a replica window; only the real one owns the button).
    static func ownStatusItem() -> NSStatusItem? {
        let key = NSSelectorFromString("statusItem")
        for window in NSApp.windows where String(describing: type(of: window)).contains("StatusBarWindow") && window.responds(to: key) {
            guard let item = window.value(forKey: "statusItem") as? NSStatusItem, let button = item.button, button.window === window else { continue }
            return item
        }
        return nil
    }

    /// Opens this app's own menu bar drop-down the way a click on its icon does; a second press closes it. macOS 27 drives
    /// SwiftUI `MenuBarExtra(.window)` through the status item's expanded-interface session (its button has no
    /// target/action, so a simulated click does nothing). An `NSStatusItem` menu takes the button click, which tracks the
    /// menu modally; while it is open the chord is handled by `watchStatusMenu()`, since Carbon hot keys wait until the
    /// menu closes. The app is not activated, matching a real click.
    @discardableResult
    static func openStatusItem() -> Bool {
        guard let item = ownStatusItem(), let button = item.button, item.isVisible else { return false }
        if #available(macOS 27.0, *), item.expandedInterfaceDelegate != nil {
            if let session = item.expandedInterfaceSession {
                _ = (session as AnyObject).perform(NSSelectorFromString("cancel"))
                return true
            }
            let request = NSSelectorFromString("_requestExpandedInterfaceSession")
            guard item.responds(to: request) else { return false }
            _ = item.perform(request)
            return true
        }
        button.performClick(nil)
        return true
    }

    /// While this app's NSMenu drop-down is open, the chord is released (the window server would otherwise hold the press
    /// until the menu closes and then reopen it) and a hidden item with the same key equivalent closes the menu; the
    /// registration comes back when tracking ends. Covers a drop-down opened by mouse as well.
    private func watchStatusMenu() {
        guard menuObservers.isEmpty else { return }
        let center = NotificationCenter.default
        menuObservers.append(center.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: nil) { [weak self] note in
            guard let self, self.ref != nil, self.monitor == nil, let chord = self.chord, let menu = note.object as? NSMenu,
                  menu === Self.ownStatusItem()?.menu, let equivalent = chord.keyEquivalent else { return }
            self.trackedMenu = menu
            self.unregister()
            let item = NSMenuItem(title: "", action: #selector(self.closeFromMenu(_:)), keyEquivalent: equivalent)
            item.keyEquivalentModifierMask = chord.modifierFlags
            item.target = self; item.isHidden = true; item.allowsKeyEquivalentWhenHidden = true
            self.closeItem = item
            self.ensureCloseItem()
        })
        // A product that rebuilds its menu as it opens (menuNeedsUpdate / menuWillOpen) drops the item; put it back.
        for name in [NSMenu.didRemoveItemNotification, NSMenu.didAddItemNotification] {
            menuObservers.append(center.addObserver(forName: name, object: nil, queue: nil) { [weak self] note in
                guard let self, let menu = note.object as? NSMenu, menu === self.trackedMenu else { return }
                RunLoop.main.perform(inModes: [.common]) { [weak self] in self?.ensureCloseItem() }
            })
        }
        menuObservers.append(center.addObserver(forName: NSMenu.didEndTrackingNotification, object: nil, queue: nil) { [weak self] note in
            guard let self, let menu = note.object as? NSMenu, menu === self.trackedMenu else { return }
            if let item = self.closeItem, item.menu === menu { menu.removeItem(item) }
            self.closeItem = nil; self.trackedMenu = nil
            if self.monitor == nil { self.register() }
        })
    }

    private func ensureCloseItem() {
        guard let menu = trackedMenu, let item = closeItem, item.menu == nil else { return }
        menu.addItem(item)
    }

    /// Choosing the hidden item is what closes the menu; nothing else to do.
    @objc private func closeFromMenu(_ sender: Any?) {}

    private func refreshRow() {
        if monitor != nil {
            recorder.title = LifecycleText.pick("Press keys…", "请按组合键…")
            statusLabel.stringValue = LifecycleText.pick("Esc cancels, Delete clears.", "Esc 取消，Delete 清除。")
            return
        }
        recorder.title = chord?.label ?? LifecycleText.pick("Record", "录制")
        if let error { statusLabel.stringValue = error; statusLabel.textColor = .systemRed; return }
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.stringValue = chord == nil
            ? LifecycleText.pick("Off. Click to record a shortcut.", "未设置。点按钮录制一个组合。")
            : LifecycleText.pick("Works from any app; press again to close. Click to change.", "在任何 App 里都能按；再按一次收起。点按钮可改。")
    }

    @objc private func startRecording() {
        guard monitor == nil else { return }
        unregister()
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, event.window === self.recorder.window else { return event }
            switch event.keyCode {
            case 53: self.stopRecording(nil, keep: true)
            case 51, 117: self.stopRecording(nil, keep: false)
            default:
                let chord = Chord(event)
                guard chord.isUsable else { NSSound.beep(); return nil }
                self.stopRecording(chord, keep: false)
            }
            return nil
        }
        if let window = recorder.window {
            windowObservers = [NSWindow.willCloseNotification, NSWindow.didResignKeyNotification].map {
                NotificationCenter.default.addObserver(forName: $0, object: window, queue: .main) { [weak self] _ in self?.stopRecording(nil, keep: true) }
            }
        }
        refreshRow()
    }

    private func stopRecording(_ chord: Chord?, keep: Bool) {
        guard monitor != nil else { return }
        windowObservers.forEach(NotificationCenter.default.removeObserver); windowObservers = []
        if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
        if keep { register() } else { set(chord) }
    }
}
/// The 界面语言 row — the one implementation every settings page uses: the shared window, and a product's AppKit
/// settings page in a window of its own via `LifecycleLanguageRow.group()` (put it first). SwiftUI pages use
/// `LifecycleLanguagePicker`. A page embedded in the shared window (`productGroups`) does not add one: one window, one row.
final class LifecycleLanguageRow: NSObject {
    let popup = NSPopUpButton()
    let note = AppLifecycleUI.detailLabel()
    let reopen = NSButton(title: LifecycleText.pick("Reopen Now", "立即重新打开"), target: nil, action: nil)
    /// The finished row (title, note, picker and Reopen Now); it keeps this controller alive.
    private(set) var row: NSView = NSView()
    private var observer: NSObjectProtocol?

    override init() {
        super.init()
        popup.addItems(withTitles: LifecycleLanguage.allCases.map(\.title))
        popup.target = self; popup.action = #selector(changed)
        popup.setAccessibilityIdentifier("appLanguage")
        reopen.target = self; reopen.action = #selector(reopenNow)
        let controls = NSStackView(views: [popup, reopen]); controls.spacing = 8
        let built = AppLifecycleUI.row(LifecycleText.pick("App language", "界面语言"), detail: note, accessory: controls)
        objc_setAssociatedObject(built, Unmanaged.passUnretained(self).toOpaque(), self, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        row = built
        // Another row of this app, or `config language set` in another process, changed the choice.
        observer = NotificationCenter.default.addObserver(forName: LifecycleLanguage.changed, object: nil, queue: .main) { [weak self] _ in self?.refresh() }
        refresh()
    }
    deinit { if let observer { NotificationCenter.default.removeObserver(observer) } }
    /// The whole 语言 group (caption and card) for a product's own AppKit settings page.
    static func group() -> NSView {
        AppLifecycleUI.group(LifecycleText.pick("Language", "语言"), rows: [LifecycleLanguageRow().row])
    }
    func refresh() {
        popup.selectItem(at: LifecycleLanguage.allCases.firstIndex(of: LifecycleLanguage.current) ?? 0)
        let pending = LifecycleLanguage.needsRelaunch
        note.stringValue = pending ? LifecycleText.pick("Takes effect after the app reopens.", "重新打开 App 后生效。")
            : LifecycleText.pick("Menus, windows and system panels switch together.", "菜单、窗口和系统面板一起切换。")
        reopen.isHidden = !pending
    }
    @objc private func changed() { LifecycleLanguage.set(LifecycleLanguage.allCases[max(0, popup.indexOfSelectedItem)]); refresh() }
    @objc private func reopenNow() { LifecycleLanguage.relaunch() }
}

/// The 界面语言 row for a SwiftUI settings page in a window of its own (put it first, inside the page's own
/// Form/Section; not in a page embedded in the shared window): the same choice, note and Reopen Now as `LifecycleLanguageRow`.
@available(macOS 11.0, *)
struct LifecycleLanguagePicker: SwiftUI.View {
    @SwiftUI.State private var choice = LifecycleLanguage.current
    @SwiftUI.State private var pending = LifecycleLanguage.needsRelaunch
    var body: some SwiftUI.View {
        SwiftUI.VStack(alignment: .leading, spacing: 4) {
            SwiftUI.HStack {
                SwiftUI.Picker(LifecycleText.pick("App language", "界面语言"), selection: SwiftUI.Binding(get: { choice }, set: { value in
                    choice = value; LifecycleLanguage.set(value); pending = LifecycleLanguage.needsRelaunch
                })) {
                    SwiftUI.ForEach(LifecycleLanguage.allCases, id: \.self) { option in SwiftUI.Text(option.title).tag(option) }
                }
                .accessibilityIdentifier("appLanguage")
                if pending { SwiftUI.Button(LifecycleText.pick("Reopen Now", "立即重新打开")) { LifecycleLanguage.relaunch() } }
            }
            SwiftUI.Text(pending ? LifecycleText.pick("Takes effect after the app reopens.", "重新打开 App 后生效。")
                 : LifecycleText.pick("Menus, windows and system panels switch together.", "菜单、窗口和系统面板一起切换。"))
                .font(.caption).foregroundColor(.secondary)
        }
        .onAppear { choice = LifecycleLanguage.current; pending = LifecycleLanguage.needsRelaunch }
        // Another row of this app, or `config language set` in another process, changed the choice.
        .onReceive(NotificationCenter.default.publisher(for: LifecycleLanguage.changed).receive(on: DispatchQueue.main)) { _ in
            choice = LifecycleLanguage.current; pending = LifecycleLanguage.needsRelaunch
        }
    }
}

/// The app's own language choice: Follow System, 简体中文 or English. Stored as this app's `AppleLanguages`
/// override, which macOS applies at the next launch (the same mechanism as System Settings → Language & Region
/// → Applications), so menus, windows and system panels switch together. Follow System removes the override.
enum LifecycleLanguage: String, CaseIterable {
    case system, chinese = "zh-Hans", english = "en"
    static let key = "AppleLanguages"
    /// The app whose choice this is. A command in a separate binary names its .app (`AppLifecycleCLI.Product.bundle`).
    static var bundle = Bundle.main
    /// The defaults domain holding the override; tests point it at an isolated domain. An isolated run
    /// (APP_LIFECYCLE_SUPPORT_DIR) keeps the choice in a file of that directory and never reaches the app's preferences.
    static var domain: String {
        get {
            if let pinned { return pinned }
            if let root = ProcessInfo.processInfo.environment["APP_LIFECYCLE_SUPPORT_DIR"], !root.isEmpty {
                return URL(fileURLWithPath: root, isDirectory: true).appendingPathComponent("language").path
            }
            return bundle.bundleIdentifier ?? ""
        }
        set { pinned = newValue }
    }
    private static var pinned: String?
    /// Each option is shown in its own language, so it can be found from either interface.
    var title: String {
        switch self {
        case .system: return LifecycleText.pick("Follow System", "跟随系统")
        case .chinese: return "简体中文"
        case .english: return "English"
        }
    }
    /// Only this app's own domain counts; the global list is the system language, not a choice.
    static var current: LifecycleLanguage {
        guard let code = stored?.first?.lowercased() else { return .system }
        return code.hasPrefix("zh") ? .chinese : (code.hasPrefix("en") ? .english : .system)
    }
    /// The override as saved, nil when there is none.
    static var stored: [String]? {
        guard !domain.isEmpty else { return nil }
        return CFPreferencesCopyValue(key as CFString, domain as CFString, kCFPreferencesCurrentUser, kCFPreferencesAnyHost) as? [String]
    }
    /// The one way the choice is saved: the settings rows and `config language set` both come here. Only this key is
    /// written, so a command never puts an older copy of a running app's other preferences back.
    /// False when the choice did not reach the disk; nobody is told of a change then. `current` and `stored` cannot answer
    /// that: after a refused write this process goes on reading the value it could not save.
    @discardableResult
    static func set(_ choice: LifecycleLanguage) -> Bool {
        guard !domain.isEmpty else { return false }
        CFPreferencesSetValue(key as CFString, choice == .system ? nil : [choice.rawValue] as CFArray, domain as CFString,
                              kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        guard synchronize(), onDisk(choice) else { return false }
        NotificationCenter.default.post(name: changed, object: nil)
        return true
    }
    /// False when the preferences system could not write the domain (a directory it cannot write to, a plain file in its place).
    @discardableResult
    private static func synchronize() -> Bool {
        CFPreferencesSynchronize(domain as CFString, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
    }
    /// An isolated run's file, read back from the disk: the preferences system also accepts a write it then cannot put there
    /// (a locked file). An app's own domain has no path to read (its container or not): there `synchronize` is the answer.
    private static func onDisk(_ choice: LifecycleLanguage) -> Bool {
        guard domain.hasPrefix("/") else { return true }
        return NSDictionary(contentsOfFile: domain + ".plist")?[key] as? [String] == (choice == .system ? nil : [choice.rawValue])
    }
    /// The interface language the saved choice resolves to at the next launch: by the app's own localizations when it
    /// declares any, as `LifecycleText.language` does in the running app (an app with Chinese only opens in Chinese).
    static var resolved: LifecycleText.Language {
        let wanted = current == .system
            ? UserDefaults.standard.persistentDomain(forName: UserDefaults.globalDomain)?[key] as? [String] ?? Locale.preferredLanguages
            : [current.rawValue]
        let declared = bundle.localizations.filter { $0 != "Base" }
        return LifecycleText.resolve(declared.isEmpty ? wanted : Bundle.preferredLocalizations(from: declared, forPreferences: wanted))
    }
    static var needsRelaunch: Bool { resolved != LifecycleText.language }

    // MARK: `config language` in another process ↔ the running app

    /// Posted in this process when the choice changed, whoever changed it: the rows refresh on it.
    static let changed = Notification.Name("AppLifecycleLanguageChanged")
    /// Which channel a command and a running app share: the bundle identifier. Isolated runs (self-tests) never reach a
    /// running app; a test that starts its own app stand-in names a private one in APP_LIFECYCLE_FOLLOW_CHANNEL.
    /// `AppLifecycleCLI` uses the same rule for settings changes.
    static func channel(_ bundle: Bundle) -> String? {
        let environment = ProcessInfo.processInfo.environment
        if let channel = environment["APP_LIFECYCLE_FOLLOW_CHANNEL"], !channel.isEmpty { return channel }
        return environment["APP_LIFECYCLE_SUPPORT_DIR"] == nil ? bundle.bundleIdentifier : nil
    }
    private enum Message: String { case changed, asked, shown }
    private static func name(_ message: Message, _ suffix: String) -> Notification.Name { Notification.Name("cyou.tianli.lifecycle.language-\(message.rawValue)." + suffix) }
    private static func send(_ message: Message, _ suffix: String, _ object: String?) {
        DistributedNotificationCenter.default().postNotificationName(name(message, suffix), object: object, userInfo: nil, deliverImmediately: true)
    }
    private static var followers: [NSObjectProtocol] = []

    /// App side, called by `AppLifecycleUI.install`: the rows follow `config language set`, and a command that asks is
    /// told which language this process shows. It writes nothing: the command is the only writer of that change.
    static func follow() {
        guard followers.isEmpty, let suffix = channel(bundle) else { return }
        let center = DistributedNotificationCenter.default()
        followers = [
            center.addObserver(forName: name(.changed, suffix), object: nil, queue: .main) { note in
                adopt((note.object as? String).flatMap { LifecycleLanguage(rawValue: $0) }, attempt: 0)
            },
            center.addObserver(forName: name(.asked, suffix), object: nil, queue: .main) { _ in
                send(.shown, suffix, "\(ProcessInfo.processInfo.processIdentifier) \(LifecycleText.language.rawValue)")
            }]
    }
    /// A preference written by another process reaches this one a moment after the notification.
    private static func adopt(_ announced: LifecycleLanguage?, attempt: Int) {
        synchronize()
        if let announced, current != announced, attempt < 30 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { adopt(announced, attempt: attempt + 1) }
            return
        }
        NotificationCenter.default.post(name: changed, object: nil)
    }
    /// Command side: tells a running app that the choice was just saved.
    static func announce(_ choice: LifecycleLanguage) {
        if let suffix = channel(bundle) { send(.changed, suffix, choice.rawValue) }
    }
    /// Command side: the language the running app shows. nil when none of `pids` answers in time (a build that does not
    /// know the question, or an isolated run). Turns the main run loop while it waits; nothing is written on either side.
    static func shown(by pids: [Int32], within seconds: TimeInterval = 1) -> LifecycleText.Language? {
        guard !pids.isEmpty, let suffix = channel(bundle) else { return nil }
        var answer: LifecycleText.Language?
        let observer = DistributedNotificationCenter.default().addObserver(forName: name(.shown, suffix), object: nil, queue: .main) { note in
            let words = (note.object as? String ?? "").split(separator: " ").map(String.init)
            guard words.count == 2, let pid = Int32(words[0]), pids.contains(pid) else { return }
            answer = LifecycleText.Language(rawValue: words[1]) ?? answer
        }
        defer { DistributedNotificationCenter.default().removeObserver(observer) }
        send(.asked, suffix, nil)
        let deadline = Date().addingTimeInterval(seconds)
        while answer == nil && Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.02)) }
        return answer
    }
    /// Quits this app and opens a fresh instance of it. A product may refuse to quit (a task in progress, unsaved
    /// changes), so the new instance is opened only once this one really is quitting; refused, nothing is opened.
    static func relaunch() {
        let quitting = NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: nil) { _ in
            let config = NSWorkspace.OpenConfiguration()
            config.createsNewApplicationInstance = true
            let opened = DispatchSemaphore(value: 0)
            NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: config) { _, _ in opened.signal() }
            _ = opened.wait(timeout: .now() + 10)
        }
        NSApp.terminate(nil)
        // Still here: the product refused.
        NotificationCenter.default.removeObserver(quitting)
    }
}
#endif
