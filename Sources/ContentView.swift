import SwiftUI

// =============================================================================
// ContentView — 一屏说清三件事：现在什么状态、点哪、出事了怎么自救。
//
// 刻意不做的：没有向导、没有多页签、没有把引擎日志当主界面。命令行版本的问题
// 从来不是功能少，是「要自己看 build 号、自己判断该跑哪条命令」。所以这里主按钮
// 永远只有一个，且它的文字就是接下来会发生的事。
// =============================================================================

struct ContentView: View {
    @StateObject private var model: AppModel
    /// The system's login item, shared with the copy of this switch in Settings.
    @ObservedObject private var login: LoginItem
    /// The write in progress, wherever it was started; a quit asked for meanwhile waits for it.
    @ObservedObject private var activity = WriteActivity.shared
    @Environment(\.colorScheme) private var colorScheme
    @State private var detailsOverride: Bool?
    private let automaticallyStart: Bool

    init() {
        _model = StateObject(wrappedValue: .shared)
        login = .shared
        automaticallyStart = true
    }

    /// Use the same native view in the isolated, offscreen acceptance app.
    /// Unless one is passed in, the login item is a detached one that never touches the system.
    init(model: AppModel, automaticallyStart: Bool, showDetails: Bool = false, login: LoginItem? = nil) {
        _model = StateObject(wrappedValue: model)
        self.login = login ?? .detached
        self.automaticallyStart = automaticallyStart
        _detailsOverride = State(initialValue: showDetails ? true : nil)
    }

    func refresh() async { await model.refresh() }
    /// The recheck button and ⌘R: check, then download the patch database and check again if it changed.
    func recheck() async { await model.recheck() }
    func close() { model.stop() }

    private var showDetails: Binding<Bool> {
        Binding(get: { detailsOverride ?? model.detailsNeedAttention },
                set: { detailsOverride = $0 })
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    HStack(spacing: 10) {
                        Image(nsImage: NSImage(named: NSImage.applicationIconName) ?? NSImage())
                            .resizable().frame(width: 44, height: 44)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("WeChatUnrevoke").font(.headline)
                            Text(String(localized: "Keep the message. Even after recall."))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Link(destination: URL(string: "https://unrevoke.tianli.cyou/")!) {
                            Image(systemName: "arrow.up.right.square")
                        }
                        .help(String(localized: "Installation tutorials and help"))
                        .accessibilityLabel(String(localized: "Installation tutorials and help"))
                    }
                    statusCard.id(MainWindowPlace.status)
                    if let error = model.errorMessage { errorBox(error) }
                    if model.status?.overall == .unsupportedBuild, case .failed(let reason)? = model.configRefresh {
                        errorBox(L.err_configRefresh(reason))
                    }
                    if showsVariantPicker { variantPicker }
                    detailsSection.id(MainWindowPlace.details)
                    secondSection.id(MainWindowPlace.second)
                    guardSection.id(MainWindowPlace.guarding)
                }
                .padding(24)
            }
            .topScrollAnchorIfAvailable()
            .onAppear { if automaticallyStart { goToPlace(proxy) } }
            .onReceive(NotificationCenter.default.publisher(for: MainWindowPlace.requested)) { _ in
                if automaticallyStart { goToPlace(proxy) }
            } }
            Divider()
            footer
        }
        .frame(minWidth: 560, minHeight: 520)
        .task {
            guard automaticallyStart else { return }
            model.start(); login.refresh()
            // The model outlives the window: reopened, its status may already be here and not change.
            if let status = model.status { ProductSettings.current?.showActiveVariant(status.activeVariant) }
        }
        .onDisappear {
            close() // The checks go on while the menu bar icon is there.
            if automaticallyStart, !model.isWatching { ProductSettings.current?.showActiveVariant(nil) }
        }
        .onChange(of: model.status) { status in
            if automaticallyStart { ProductSettings.current?.showActiveVariant(status?.activeVariant) }
        }
        .onReceive(NotificationCenter.default.publisher(for: ReapplyNotification.requested)) { _ in
            if automaticallyStart { handleReapplyNotification() }
        }
        .onAppear { if automaticallyStart { handleReapplyNotification() } }
        .onReceive(NotificationCenter.default.publisher(for: .consoleRefresh)) { _ in
            Task { await recheck() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .unrevokePreferencesChanged)) { _ in
            if automaticallyStart { model.reloadPortablePreferences() }
        }
        // Back from System Settings (or anywhere else): show what the system says now.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            login.refresh()
        }
        .overlay(alignment: .bottom) { toastView }
        .animation(.easeInOut(duration: 0.18), value: model.status)
    }

    /// Where the guide's "Try It" leads: details open, the part asked for at the top.
    private func goToPlace(_ proxy: ScrollViewProxy) {
        guard let place = MainWindowPlace.take() else { return }
        if place == .details { detailsOverride = true }
        DispatchQueue.main.async { withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo(place, anchor: place == .status ? .bottom : .top) } }
    }

    private func handleReapplyNotification() {
        guard let target = ReapplyNotification.pending else { return }
        ReapplyNotification.pending = nil
        Task { await model.reapplyFromNotification(target) }
    }

    // MARK: - 状态卡

    private var statusCard: some View {
        HStack(alignment: .top, spacing: 16) {
            Image(systemName: look.symbol)
                .font(.system(size: 38, weight: .regular))
                .foregroundStyle(look.tint)
                .frame(width: 46)
            VStack(alignment: .leading, spacing: 6) {
                Text(look.title).font(.title2.weight(.semibold)).foregroundStyle(statusTitleColor)
                if !look.subtitle.isEmpty {
                    Text(look.subtitle).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                if let status = model.status {
                    Text("\(L.det_build) \(status.fullVersion ?? status.shortVersion ?? status.build ?? "?")")
                        .font(.caption).foregroundStyle(.tertiary).padding(.top, 2)
                }
                actionRow.padding(.top, 10)
            }
            Spacer(minLength: 0)
        }
        .padding(20)
        .background(look.tint.opacity(0.08), in: RoundedRectangle(cornerRadius: 14))
    }

    private var actionRow: some View {
        HStack(spacing: 10) {
            if model.isBusy || activity.quitPending {
                ProgressView().controlSize(.small)
                Text(activity.quitPending ? L.flow_quitPending
                     : model.busyMessage.isEmpty ? L.flow_working : model.busyMessage)
                    .font(.callout).foregroundStyle(.secondary)
            } else {
                // The blue button is the default button: Return presses it, like a click.
                // Both go through AppModel.pressPrimary. "Restore WeChat" never takes Return.
                if let primary = model.primaryAction {
                    Button(primary.title) { model.pressPrimary(keyRepeat: Self.currentKeyIsRepeat) }
                        .buttonStyle(.borderedProminent).controlSize(.large)
                        .keyboardShortcut(.defaultAction)
                        .disabled(!model.primaryEnabled)
                }
                if model.checkIssue == .missingWeChat ||
                    (model.checkIssue == nil && [.protected, .antiRevokeOnly, .brokenBundle, .mixed].contains(model.status?.overall)) {
                    Button(L.btn_recheck) { Task { await recheck() } }.controlSize(.large)
                } else if model.updatingConfig {
                    ProgressView().controlSize(.small)
                    Text(L.flow_updatingConfig).font(.callout).foregroundStyle(.secondary)
                }
                if model.status?.needsAdmin == true {
                    Label(L.det_admin, systemImage: "lock")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    /// Return held down: the system repeats the key. Only the first press counts.
    private static var currentKeyIsRepeat: Bool {
        guard let event = NSApp.currentEvent, event.type == .keyDown else { return false }
        return event.isARepeat
    }

    private var statusTitleColor: Color {
        switch (look.tint, colorScheme) {
        case (.green, .light): return Color(red: 0.10, green: 0.37, blue: 0.21)
        case (.orange, .light): return Color(red: 0.47, green: 0.27, blue: 0.06)
        case (.red, .light): return Color(red: 0.60, green: 0.16, blue: 0.16)
        case (.secondary, _): return .primary
        default: return look.tint
        }
    }

    private var look: StatusLook { model.look }

    private func errorBox(_ text: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.red)
            Text(text).font(.callout).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(12)
        .background(Color.red.opacity(0.10), in: RoundedRectangle(cornerRadius: 10))
    }

    // MARK: - 变体

    private var showsVariantPicker: Bool {
        switch model.status?.overall {
        case .unprotected, .partial, .protected, .antiRevokeOnly: return true
        default: return false
        }
    }

    private var variantPicker: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(L.variant_title).font(.headline)
            if let only = model.status?.onlyVariant {
                // The engine has patch points for one style only on this architecture: show it, offer no choice.
                Text(only == .keeptip ? L.variant_keeptip : L.variant_silent).font(.callout.weight(.medium))
                Text((only == .keeptip ? L.variant_keeptipNote : L.variant_silentNote) + " "
                     + L.variant_onlyNote(model.status?.hostArch ?? "?"))
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else {
                Picker(L.variant_title, selection: $model.variant) {
                    Text(L.variant_keeptip).tag(PatchVariant.keeptip)
                    Text(L.variant_silent).tag(PatchVariant.silent)
                }
                .pickerStyle(.segmented).labelsHidden()
                .accessibilityIdentifier("protection.variant")
                Text(model.variant == .keeptip ? L.variant_keeptipNote : L.variant_silentNote)
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if let active = model.status?.activeVariant {
                    Text(L.variant_active(L.variant_name(active))).font(.caption.weight(.medium))
                    if active != model.variant {
                        Text(L.variant_preferenceNote)
                            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
    }

    // MARK: - 详情

    private var detailsSection: some View {
        DisclosureGroup(isExpanded: showDetails) {
            VStack(spacing: 0) {
                ForEach(detailRows, id: \.0) { row in
                    HStack {
                        Text(row.0).foregroundStyle(.secondary)
                        Spacer()
                        Text(row.1).monospacedDigit().textSelection(.enabled)
                    }
                    .font(.callout)
                    .padding(.vertical, 6)
                    Divider()
                }
                ForEach(model.status?.keptOriginals ?? [], id: \.path) { old in
                    HStack {
                        Text(L.det_kept).foregroundStyle(.secondary)
                        Spacer()
                        Text((old.build ?? "?") + (old.matchesInstalled ? "" : " · " + L.det_keptStale)).monospacedDigit()
                        Button(L.btn_reveal) { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: old.path)]) }
                            .controlSize(.small)
                    }
                    .font(.callout)
                    .padding(.vertical, 6)
                    Divider()
                }
            }
            .padding(.top, 6)
        } label: {
            Text(L.btn_details).font(.headline)
        }
        .accessibilityIdentifier("doctor.details")
    }

    private var detailRows: [(String, String)] {
        guard let s = model.status else {
            return [(L.det_path, Engine.weChatPath)]
        }
        func patchState(_ raw: String?) -> String {
            switch raw {
            case "patched": return L.det_on
            case "pristine": return L.det_off
            case "unknown": return L.det_weird
            case "unavailable": return L.det_unavailable
            default: return L.det_na
            }
        }
        let revoke: String = {
            if s.antiRevokeKeeptip == "patched" { return "\(L.det_on) · \(L.variant_keeptip)" }
            if s.antiRevokeSilent == "patched" { return "\(L.det_on) · \(L.variant_silent)" }
            return patchState(s.antiRevokeSilent ?? s.antiRevokeKeeptip)
        }()
        return [
            (L.det_build, s.fullVersion ?? s.shortVersion ?? s.build ?? "?"),
            ("Build", s.build ?? "?"),
            (L.det_channel, s.installChannel ?? L.det_unknown),
            (L.det_arch, s.hostArch ?? L.det_unknown),
            (L.det_writeAccess, s.writeBlockers.isEmpty ? L.det_none : s.writeBlockers.map(L.blockerName).joined(separator: "、")),
            (L.det_antiRevoke, revoke),
            (L.det_updateBlock, patchState(s.updateBlock)),
            (L.det_entitlements, s.entitlementsOK ? "\(L.det_intact) (\(s.entitlementKeyCount))" : L.det_lost),
            (L.det_signature, s.signature),
            (L.det_sip, s.sip),
            (L.det_admin, s.needsAdmin ? L.det_yes : L.det_no),
        ]
    }

    // MARK: - 第二个微信

    private var secondSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(L.second_title).font(.headline)
            Text(L.second_note).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if model.second.exists {
                Text(model.secondOutdated
                     ? L.second_outdated(model.second.version ?? model.second.build ?? "?",
                                         model.status?.fullVersion ?? model.status?.shortVersion ?? model.status?.build ?? "?")
                     : L.second_ready(model.second.version ?? model.second.build ?? "?"))
                    .font(.callout)
                    .foregroundStyle(model.secondOutdated ? Color.orange : Color.primary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 10) {
                    if model.secondOutdated && model.canMakeSecond {
                        Button(L.btn_secondUpdate) { Task { await model.makeSecondWeChat() } }
                            .buttonStyle(.borderedProminent)
                    }
                    Button(L.btn_secondOpen) { model.openSecondWeChat() }
                    Button(L.btn_secondRemove, role: .destructive) { Task { await model.removeSecondWeChat() } }
                }
            } else if model.canMakeSecond {
                Button(L.btn_secondCreate) { Task { await model.makeSecondWeChat() } }
            } else if model.status != nil {
                Text(L.second_unavailable).font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
            if model.canOpenAnother {
                Text(L.second_sharedNote).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Button(L.btn_openAnother) { model.openAnotherWeChat() }
            }
        }
        .disabled(model.isBusy)
    }

    // MARK: - 守护

    private var guardSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle(L.guard_title, isOn: $model.autoRepatch)
            Text(model.outlivesWindow ? L.guard_noteMenuBar : L.guard_note).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            // Reads the system's login item every time; the same one as the switch in Settings.
            Toggle(L.guard_launchAtLogin, isOn: Binding(get: { login.isOn }, set: { login.set($0) }))
                .padding(.top, 4)
            if login.needsApproval {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(L.guard_loginNeedsApproval).font(.caption).foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                    Button(L.btn_openLoginItems) { login.openLoginItemsSettings() }.controlSize(.small)
                }
            }
            if let failure = login.failure {
                Text(L.guard_loginFailed(failure)).font(.caption).foregroundStyle(.orange)
                    .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: - 页脚

    private var footer: some View {
        HStack(spacing: 12) {
            Button(L.btn_copyReport) { model.copyReport() }
            Spacer()
            if [.protected, .antiRevokeOnly, .partial].contains(model.status?.overall) {
                Button(L.btn_restore, role: .destructive) { Task { await model.restoreNow() } }
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .disabled(model.isBusy)
    }

    @ViewBuilder private var toastView: some View {
        if let toast = model.toast {
            Text(toast)
                .font(.callout)
                .padding(.horizontal, 14).padding(.vertical, 8)
                .background(.regularMaterial, in: Capsule())
                .shadow(radius: 6, y: 2)
                .padding(.bottom, 64)
                .transition(.opacity)
                .task(id: toast) {
                    await model.expireToast(toast)
                }
        }
    }
}

/// How one check result looks, in the main window's card and in the menu bar. Mapped from the engine's verdict only.
struct StatusLook {
    /// What the menu bar icon tells apart at a glance; it is a template image, so the shape carries it, not a colour.
    enum Mark: String, CaseIterable {
        case active, attention, notCovered, checking

        var symbol: String {
            switch self {
            case .active: return "checkmark.shield.fill"
            case .attention: return "exclamationmark.shield.fill"
            case .notCovered: return "questionmark.circle"
            case .checking: return "shield"
            }
        }
    }
    let mark: Mark
    let symbol: String
    let tint: Color
    let title: String
    let subtitle: String
}

extension AppModel {
    var look: StatusLook {
        if checkIssue == .missingWeChat {
            return StatusLook(mark: .attention, symbol: "exclamationmark.circle", tint: .orange, title: L.st_missing, subtitle: "")
        }
        if checkIssue == .failed {
            return StatusLook(mark: .attention, symbol: "xmark.octagon.fill", tint: .red, title: L.st_checkFailed, subtitle: "")
        }
        switch status?.overall {
        case .protected:
            return StatusLook(mark: .active, symbol: "checkmark.shield.fill", tint: .green, title: L.st_protected, subtitle: L.st_protectedSub)
        case .antiRevokeOnly:
            let sub = status?.updateBlock == "notApplicable" ? L.st_antiRevokeOnlySubAppStore
                : outlivesWindow ? L.st_antiRevokeOnlySubMenuBar : L.st_antiRevokeOnlySubUnavailable
            return StatusLook(mark: .active, symbol: "checkmark.shield", tint: .green, title: L.st_protected, subtitle: sub)
        case .partial:
            return StatusLook(mark: .attention, symbol: "exclamationmark.shield.fill", tint: .orange, title: L.st_partial, subtitle: L.st_partialSub)
        case .unprotected:
            return StatusLook(mark: .attention, symbol: "shield", tint: .orange, title: L.st_unprotected, subtitle: L.st_unprotectedSub)
        case .unsupportedBuild:
            let build = status?.build ?? "?"
            let sub = status?.archSupported == false
                ? L.st_unsupportedArchSub(build, status?.hostArch ?? "?")
                : L.st_unsupportedSub(build)
            return StatusLook(mark: .notCovered, symbol: "questionmark.circle", tint: .orange, title: L.st_unsupported, subtitle: sub)
        case .brokenBundle:
            return StatusLook(mark: .attention, symbol: "xmark.octagon.fill", tint: .red, title: L.st_broken, subtitle: L.st_brokenSub)
        case .mixed:
            return StatusLook(mark: .attention, symbol: "questionmark.diamond.fill", tint: .orange, title: L.st_mixed, subtitle: L.st_mixedSub)
        case .none:
            return StatusLook(mark: .checking, symbol: "hourglass", tint: .secondary, title: L.st_checking, subtitle: "")
        }
    }
}

private extension View {
    @ViewBuilder func topScrollAnchorIfAvailable() -> some View {
        if #available(macOS 14.0, *) {
            defaultScrollAnchor(.top)
        } else {
            // macOS 13 ScrollView starts at the top without this newer API.
            self
        }
    }
}

/// A stand-in for the system's login item: self-tests flip it without touching the real one.
@MainActor
final class LoginItemFixture {
    var state = AppCommandMode.LoginStatus.notRegistered
    /// What the system answers to a registration (`.requiresApproval`: the user has to allow it).
    var grant = AppCommandMode.LoginStatus.enabled
    var refusal: Error?
    var registrations = 0, removals = 0, settingsOpened = 0
    lazy var item = LoginItem(service: .init(status: { self.state }, register: {
        self.registrations += 1
        if let refusal = self.refusal { throw refusal }
        self.state = self.grant
    }, unregister: {
        self.removals += 1
        self.state = .notRegistered
    }), openSettings: { self.settingsOpened += 1 })
}

/// A stand-in for the menu bar: records what AppPresence asks of the system, shows nothing.
@MainActor
final class MenuBarFixture {
    private(set) var events: [String] = []
    private(set) var icon: NSImage?, text = ""
    private(set) var activations = 0
    lazy var surface = MenuBarSurface(insert: { _ in self.events.append("insert") },
        paint: { self.icon = $0; self.text = $1 },
        remove: { self.events.append("remove"); self.icon = nil },
        reside: { self.events.append("reside") },
        activate: { self.activations += 1 })
}

/// The menu bar icon above its menu, drawn from the real NSMenuItems for review. macOS draws the real menu itself and
/// gives no way to render it offscreen, so fonts and spacing here are an approximation; words, order and states are not.
struct MenuBarPreview: View {
    struct Shot: Identifiable { let id: String; let icon: NSImage; let items: [NSMenuItem] }
    let shots: [Shot]

    var body: some View {
        HStack(alignment: .top, spacing: 18) {
            ForEach(shots) { shot in
                VStack(alignment: .leading, spacing: 4) {
                    Image(nsImage: shot.icon).renderingMode(.template).foregroundStyle(.primary)
                        .frame(width: 30, height: 24)
                        .background(Color.primary.opacity(0.12), in: RoundedRectangle(cornerRadius: 5))
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(shot.items.enumerated()), id: \.offset) { _, item in
                            if item.isSeparatorItem { Divider().padding(.vertical, 5) } else {
                                HStack {
                                    Text(item.title).foregroundStyle(item.isEnabled ? .primary : .tertiary)
                                    Spacer(minLength: 16)
                                    if !item.keyEquivalent.isEmpty { Text("⌘" + item.keyEquivalent.uppercased()).foregroundStyle(.tertiary) }
                                }
                                .font(.system(size: 13)).frame(height: 22)
                            }
                        }
                    }
                    .padding(.horizontal, 12).padding(.vertical, 6).frame(minWidth: 230).fixedSize()
                    .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.primary.opacity(0.18)))
                }
            }
        }
        .padding(20)
        .background(Color(nsColor: .windowBackgroundColor))
    }
}

/// In-process native UI acceptance. The runner provides a disposable app bundle
/// and a doctor-only fixture executable; this never operates on installed WeChat.
@MainActor
enum NativeUISelfTest {
    private final class NoNetwork: URLProtocol {
        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func startLoading() { client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet)) }
        override func stopLoading() {}
    }

    static func launch() {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        Task { @MainActor in
            do {
                try await run()
                exit(0)
            } catch {
                fputs("native_ui failed: \(error)\n", stderr)
                exit(1)
            }
        }
        app.run()
    }

    private static func require(_ condition: Bool, _ message: String) throws {
        if !condition { throw NSError(domain: "NativeUISelfTest", code: 1,
                                      userInfo: [NSLocalizedDescriptionKey: message]) }
    }

    private static func run() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let bundleID = Bundle.main.bundleIdentifier,
              bundleID.hasPrefix("io.github.zengtianli.unrevoke.accept.nativeui."),
              let root = env["UNREVOKE_UI_FIXTURE"], let output = env["UNREVOKE_UI_OUTPUT"] else {
            throw NSError(domain: "NativeUISelfTest", code: 2,
                          userInfo: [NSLocalizedDescriptionKey: "Run scripts/accept/native_ui.py with an isolated bundle."])
        }
        let fixture = URL(fileURLWithPath: root)
        let expectedPath = fixture.appendingPathComponent("WeChat.app").path
        try require(Engine.weChatPath == expectedPath, "The test target must be the disposable fixture")
        try require(Engine.secondWeChatPath.hasPrefix(fixture.path + "/"), "The second WeChat must be a disposable location too")
        try require(!UserDefaults.standard.bool(forKey: "autoRepatch"), "Automatic writes must be disabled")
        defer { UserDefaults.standard.removePersistentDomain(forName: bundleID) }
        // "Check again" also downloads the patch database; a real one would change the states and captures below.
        URLProtocol.registerClass(NoNetwork.self)
        // Every confirmation is declined and recorded; "Download WeChat" is recorded, not opened.
        var confirms: [String] = [], opened: [URL] = []
        let model = AppModel(confirmAction: { _, _, ok in confirms.append(ok); return false },
                             openURL: { opened.append($0) })
        model.autoRepatch = false
        let loginFixture = LoginItemFixture()
        let login = loginFixture.item
        let view = ContentView(model: model, automaticallyStart: false, showDetails: true, login: login)
        let hosting = NSHostingView(rootView: view
            .transaction { $0.animation = nil; $0.disablesAnimations = true }
            .background(Color(nsColor: .windowBackgroundColor)))
        let window = NSWindow(contentRect: NSRect(x: -20000, y: -20000, width: 620, height: 820),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .aqua)
        window.contentView = hosting
        defer { model.stop(); window.close() }
        var checks: [String: Bool] = [:]
        if let language = env["UNREVOKE_UI_LANGUAGE"] {
            checks["localized_title"] = L.st_protected == (language == "en" ? "Anti-recall is on" : "防撤回已生效")
            checks["localized_integer_interpolation"] = L.err_timeout(7).contains(language == "en" ? "within 7s" : "7 秒")
            checks["localized_string_interpolation"] = L.err_decode("parse-marker", "raw-marker").contains("parse-marker")
                && L.err_decode("parse-marker", "raw-marker").contains("raw-marker")
        }
        checks["automatic_writes_disabled"] = !model.autoRepatch
        var captures: [[String: Any]] = []

        func state(_ name: String) throws {
            try name.write(to: fixture.appendingPathComponent("state"), atomically: true, encoding: .utf8)
        }
        func capture(_ name: String, width: CGFloat = 620, height: CGFloat = 820) throws {
            window.setContentSize(NSSize(width: width, height: height))
            hosting.layoutSubtreeIfNeeded()
            hosting.displayIfNeeded()
            guard let bitmap = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else {
                throw NSError(domain: "NativeUISelfTest", code: 3)
            }
            hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
            guard let png = bitmap.representation(using: .png, properties: [:]) else {
                throw NSError(domain: "NativeUISelfTest", code: 4)
            }
            try require(bitmap.pixelsWide >= Int(width) && bitmap.pixelsHigh >= Int(height), "Incorrect native render dimensions")
            try require(png.count > 12000, "Native view rendered an empty image")
            let path = URL(fileURLWithPath: output).appendingPathComponent(name + ".png")
            try png.write(to: path)
            captures.append(["file": name + ".png", "width": bitmap.pixelsWide,
                             "height": bitmap.pixelsHigh, "bytes": png.count])
        }

        try state("protected")
        await view.refresh() // The check the recheck button starts with.
        try await Task.sleep(for: .milliseconds(250))
        checks["refresh_decodes_build_and_entitlements"] = model.status?.overall == .protected
            && model.status?.build == "90001" && model.status?.entitlementKeyCount == 3
            && model.status?.entitlementsOK == true && model.errorMessage == nil
        // No copy at the disposable location: the section offers to create one (and nothing was created).
        checks["second_wechat_offered_when_absent"] = !model.second.exists && model.canMakeSecond && !model.secondOutdated
            && !FileManager.default.fileExists(atPath: Engine.secondWeChatPath)
        try capture("protected")

        try state("antiRevokeOnly")
        // Exercise the real menu/notification refresh handler without keyboard events.
        NotificationCenter.default.post(name: .consoleRefresh, object: nil)
        for _ in 0..<40 {
            if model.status?.overall == .antiRevokeOnly { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        checks["refresh_action_accepts_independent_update_result"] = model.status?.overall == .antiRevokeOnly
            && model.status?.updateBlock == "notApplicable" && model.errorMessage == nil
        try await Task.sleep(for: .milliseconds(200))
        try capture("anti-revoke-only")

        model.variant = .silent
        checks["variant_binding_persists_in_isolated_domain"] = UserDefaults.standard.string(forKey: "variant") == "silent"
        try state("failure")
        await view.refresh()
        try await Task.sleep(for: .milliseconds(100))
        checks["engine_error_visible_without_losing_previous_state"] = model.errorMessage?.contains("UI fixture read failed") == true
            && model.status?.overall == .antiRevokeOnly && !model.isBusy
        try capture("error")

        try state("unprotected")
        await view.refresh()
        try await Task.sleep(for: .milliseconds(200))
        checks["refresh_recovers_error_and_shows_unprotected"] = model.status?.overall == .unprotected
            && model.errorMessage == nil && !model.isBusy
        try capture("unprotected")
        try capture("minimum-size", width: 560, height: 520)
        checks["native_view_minimum_size"] = hosting.bounds.width >= 560 && hosting.bounds.height >= 520
        checks["no_visible_or_key_windows"] = !window.isVisible && !window.isKeyWindow
            && NSApplication.shared.windows.allSatisfy { !$0.isVisible && !$0.isKeyWindow }

        // ── Return presses the blue button ────────────────────────────────────────────
        // A real key-down event goes to the hosted production view (never to the system's
        // event queue); the button's action and the key share AppModel.pressPrimary.
        func pressReturn(in target: NSWindow, repeating: Bool = false) -> Bool {
            target.contentView?.layoutSubtreeIfNeeded()
            guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: target.windowNumber, context: nil,
                characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: repeating, keyCode: 36) else { return false }
            return target.performKeyEquivalent(with: event)
        }
        func settle(_ done: () -> Bool) async throws {
            for _ in 0..<80 where !done() { try await Task.sleep(for: .milliseconds(25)) }
            try await Task.sleep(for: .milliseconds(100))
        }
        func show(_ name: String) async throws {
            try state(name)
            await view.refresh()
            try await Task.sleep(for: .milliseconds(150))
            hosting.layoutSubtreeIfNeeded()
        }

        // WeChat is running: Return asks before quitting it, exactly like a click. Declined → nothing written.
        try await show("unprotectedRunning")
        let handledProtect = pressReturn(in: window)
        try await settle { confirms.count == 1 }
        checks["return_presses_turn_on_and_asks_before_quitting_wechat"] = handledProtect
            && model.primaryAction == .protect && confirms == [L.btn_quitWeChatAndGo]
            && model.status?.overall == .unprotected && model.errorMessage == nil && !model.isBusy
        // Holding Return down repeats the key; only the first press counts.
        checks["held_return_presses_nothing"] = model.pressPrimary(keyRepeat: true) == nil
        try await Task.sleep(for: .milliseconds(150))
        checks["held_return_presses_nothing"] = checks["held_return_presses_nothing"] == true && confirms.count == 1
        // ...and the repeats that keep coming once "WeChat is running" is up never press its
        // default button. The real dialog and its key filter; `present` stands in for runModal
        // (no window is shown) and dispatches the held keys the way the modal loop does.
        func key(repeating: Bool, code: UInt16 = 36, characters: String = "\r") -> NSEvent? {
            NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: 0, context: nil,
                characters: characters, charactersIgnoringModifiers: characters, isARepeat: repeating, keyCode: code)
        }
        let dialog = ConfirmDialog.make(title: L.flow_wechatRunning, body: L.flow_wechatRunningBody, ok: L.btn_quitWeChatAndGo)
        let droppedBefore = ConfirmDialog.dropped
        var guardedWhileUp = false, droppedWhileUp = 0
        let confirmed = ConfirmDialog.ask(dialog) { _ in
            guardedWhileUp = ConfirmDialog.guarding
            // Held Return, held keypad Enter.
            for event in [key(repeating: true), key(repeating: true, code: 76, characters: "\u{3}")].compactMap({ $0 }) {
                NSApp.sendEvent(event)
            }
            droppedWhileUp = ConfirmDialog.dropped - droppedBefore
            return .alertSecondButtonReturn
        }
        checks["held_return_never_confirms_the_dialog"] = guardedWhileUp && droppedWhileUp == 2 && !confirmed
            && !ConfirmDialog.guarding && dialog.buttons.first?.title == L.btn_quitWeChatAndGo
            && dialog.buttons.first?.keyEquivalent == "\r"
        // A fresh press still reaches the dialog (its default button stays Return).
        checks["fresh_return_still_reaches_the_dialog"] = key(repeating: false).map(ConfirmDialog.admits) == true
            && key(repeating: true).map(ConfirmDialog.admits) == false

        try await show("partialRunning")
        let handledRepair = pressReturn(in: window)
        try await settle { confirms.count == 2 }
        checks["return_presses_complete_the_patch"] = handledRepair && model.primaryAction == .repair
            && confirms.count == 2 && model.status?.overall == .partial

        try await show("brokenBundle")
        let handledDownload = pressReturn(in: window)
        try await settle { opened.count == 1 }
        checks["return_presses_download_wechat"] = handledDownload && model.primaryAction == .downloadWeChat
            && opened == [AppModel.weChatDownload] && confirms.count == 2

        // Already on: "Check again" is not blue, "Restore WeChat" never takes Return.
        try await show("protected")
        let handledProtected = pressReturn(in: window)
        try await Task.sleep(for: .milliseconds(200))
        checks["return_does_nothing_when_already_on"] = !handledProtected && model.primaryAction == nil
            && confirms.count == 2 && opened.count == 1 && model.status?.overall == .protected

        // Not covered yet: the blue button is "Check again". Pressing it downloads the patch
        // database, so only the mapping is checked here (no network in this run).
        try await show("unsupportedBuild")
        checks["return_is_check_again_when_not_covered"] = model.primaryAction == .recheck && model.primaryEnabled

        // Nothing checked yet (a second, fresh window): Return is "Check again" and runs the check.
        try state("protected")
        let fresh = AppModel(confirmAction: { _, _, _ in false }, openURL: { _ in })
        fresh.autoRepatch = false
        let freshHosting = NSHostingView(rootView: ContentView(model: fresh, automaticallyStart: false))
        let freshWindow = NSWindow(contentRect: NSRect(x: -20000, y: -20000, width: 620, height: 720),
                                   styleMask: [.titled, .closable], backing: .buffered, defer: false)
        freshWindow.isReleasedWhenClosed = false
        freshWindow.contentView = freshHosting
        defer { fresh.stop(); freshWindow.close() }
        freshHosting.layoutSubtreeIfNeeded()
        let uncheckedAction = fresh.primaryAction
        let handledUnchecked = pressReturn(in: freshWindow)
        try await settle { fresh.status != nil }
        checks["return_checks_again_before_the_first_result"] = handledUnchecked && uncheckedAction == .recheck
            && fresh.status?.overall == .protected

        let unchecked = AppModel(readOnly: true)
        try state("failure")
        await unchecked.refresh()
        checks["first_check_failure_can_retry_and_report"] = unchecked.checkIssue == .failed
            && unchecked.primaryAction == .recheck && unchecked.detailsNeedAttention
            && unchecked.diagnosticsReport?.contains("UI fixture read failed") == true
            && unchecked.diagnosticsReport?.contains(expectedPath) == true
        let missing = fixture.appendingPathComponent("WeChat.app")
        let moved = fixture.appendingPathComponent("WeChat-hidden.app")
        try FileManager.default.moveItem(at: missing, to: moved)
        await unchecked.refresh()
        checks["missing_wechat_offers_download_and_diagnostics"] = unchecked.checkIssue == .missingWeChat
            && unchecked.primaryAction == .downloadWeChat && unchecked.detailsNeedAttention
            && unchecked.diagnosticsReport?.contains("overall        : unavailable") == true
        try FileManager.default.moveItem(at: moved, to: missing)
        let home = URL(fileURLWithPath: "/Users/x/Applications/WeChat.app"), usual = Engine.defaultWeChatPath
        checks["wechat_in_another_folder_is_not_missing"] = Engine.weChatElsewhere(at: usual, found: home) == home.path
            && Engine.weChatElsewhere(at: usual, found: nil) == nil && Engine.weChatElsewhere(at: expectedPath, found: home) == nil
            && Engine.weChatElsewhere(at: usual, found: URL(fileURLWithPath: "/Users/x/.Trash/WeChat.app")) == nil
        let target = ReapplyNotification.Target(build: "90001", path: expectedPath)
        checks["notification_reapply_requires_explicit_action_and_matching_category"] =
            ReapplyNotification.Target(action: ReapplyNotification.actionID, category: ReapplyNotification.categoryID,
                                       userInfo: target.userInfo) == target
            && ReapplyNotification.Target(action: "default", category: ReapplyNotification.categoryID,
                                          userInfo: target.userInfo) == nil
        try await show("unprotectedRunning")
        let beforeRestore = confirms.count
        await model.restoreNow()
        checks["running_restore_asks_once_with_quit_and_restore"] = confirms.count == beforeRestore + 1
            && confirms.last == L.btn_quitAndRestore
        await model.reapplyFromNotification(.init(build: "older-build", path: expectedPath))
        checks["stale_notification_cannot_start_a_write"] = confirms.count == beforeRestore + 1 && model.lastLog.isEmpty

        // ── "Launch at login" shows what the system reports ───────────────────────────
        try await show("protected")
        checks["login_switch_starts_from_system_state"] = !login.isOn && !login.needsApproval
        // The system registers it but wants the user's approval: on, with the note and its button.
        loginFixture.grant = .requiresApproval
        login.set(true)
        checks["login_switch_reads_back_pending_approval"] = login.isOn && login.needsApproval
            && loginFixture.registrations == 1 && login.failure == nil
        try await Task.sleep(for: .milliseconds(150))
        try capture("login-needs-approval", height: 1100) // tall enough to show the switch at the bottom
        // The user allows it in System Settings and comes back: the note goes away without a click.
        loginFixture.state = .enabled
        NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: NSApp)
        try await settle { !login.needsApproval }
        checks["login_switch_rereads_when_app_becomes_active"] = login.isOn && !login.needsApproval
            && loginFixture.registrations == 1
        login.set(false)
        checks["login_switch_off_unregisters"] = !login.isOn && loginFixture.removals == 1
        // The system refuses: the switch falls back to off and says why.
        loginFixture.refusal = NSError(domain: "LoginFixture", code: 1,
                                       userInfo: [NSLocalizedDescriptionKey: "fixture refusal"])
        login.set(true)
        checks["login_switch_falls_back_when_refused"] = !login.isOn && login.failure == "fixture refusal"
            && loginFixture.registrations == 2
        // Turned on in System Settings afterwards: back in the app, the old reason goes away.
        loginFixture.refusal = nil
        loginFixture.state = .enabled
        NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: NSApp)
        try await settle { login.failure == nil }
        checks["login_failure_clears_once_the_system_reads_on"] = login.isOn && login.failure == nil
            && loginFixture.registrations == 2
        login.set(false)
        checks["login_never_touched_the_real_login_item"] = loginFixture.settingsOpened == 0
        // ── The menu bar icon and its menu ────────────────────────────────────────────
        // The same model as the window; the fixture stands in for the system's menu bar.
        let bar = MenuBarFixture()
        var watching: [Bool] = [], openedMain = 0
        let presence = AppPresence(model: model, defaults: .standard, surface: bar.surface, watch: { watching.append($0) })
        presence.openMainWindow = { openedMain += 1 }
        presence.follow()
        checks["menu_bar_is_off_by_default"] = bar.events.isEmpty && !presence.iconShown && watching.isEmpty
        func place(_ value: AppPlacement) {
            UserDefaults.standard.set(value.rawValue, forKey: AppPlacement.key)
            NotificationCenter.default.post(name: .unrevokePreferencesChanged, object: nil)
        }
        place(.both)
        let bothEvents = bar.events
        place(.dock)
        checks["menu_bar_icon_comes_and_goes_with_the_choice"] = bothEvents == ["insert"] && bar.events == ["insert", "remove"]
            && watching == [true, false] && !presence.iconShown && !presence.needsReopen
        // The icon is in before the app may leave the Dock, and stays until the app reopens: never neither.
        place(.menuBar)
        let only = bar.events.suffix(2) == ["insert", "reside"] && !presence.needsReopen
        place(.dock)
        checks["never_without_icon_and_dock"] = only && presence.iconShown && presence.needsReopen && bar.events.last == "reside"
            && watching == [true, false, true]
        place(.both)
        checks["reopen_is_offered_until_it_happens"] = presence.iconShown && presence.needsReopen && bar.events.last == "reside"

        var shots: [MenuBarPreview.Shot] = [], marks: [String: StatusLook.Mark] = [:]
        func titles() -> [String] { presence.items().map { $0.isSeparatorItem ? "-" : $0.title } }
        func choose(_ title: String) -> Bool {
            guard let item = presence.items().first(where: { $0.title == title }), item.isEnabled, let action = item.action else { return false }
            return NSApp.sendAction(action, to: item.target, from: item)
        }
        let tail = ["-", L.menu_openMain] + AppLifecycleUI.statusMenuItems().map(\.title) + ["-", L.menu_quit]
        var menus = true
        for (name, middle) in [("protected", [L.btn_recheck]), ("unprotectedRunning", [L.btn_protect, L.btn_recheck]),
                               ("unsupportedBuild", [L.btn_recheck]), ("partialRunning", [L.btn_repair, L.btn_recheck]),
                               ("brokenBundle", [L.btn_reinstall, L.btn_recheck])] {
            try await show(name)
            try await settle { bar.text.contains(model.look.title) }
            let items = presence.items()
            let line = model.look.title + " · " + L.menu_weChatVersion("90001")
            menus = menus && titles() == [line] + middle + tail && !items[0].isEnabled
                && items.dropFirst().allSatisfy { $0.isSeparatorItem || $0.isEnabled } && bar.text == "WeChatUnrevoke · " + line
            marks[name] = model.look.mark
            if let icon = bar.icon { shots.append(.init(id: name, icon: icon, items: items)) }
            menus = menus && bar.icon?.isTemplate == true
        }
        checks["menu_shows_the_status_the_main_action_and_the_way_out"] = menus && shots.count == 5
        checks["menu_bar_icon_tells_the_three_states_apart"] = marks["protected"] == .active && marks["unprotectedRunning"] == .attention
            && marks["partialRunning"] == .attention && marks["brokenBundle"] == .attention && marks["unsupportedBuild"] == .notCovered
            && Set(StatusLook.Mark.allCases.map(\.symbol)).count == StatusLook.Mark.allCases.count
            && StatusLook.Mark.allCases.allSatisfy { AppPresence.icon($0.symbol) != nil }

        // A click on the menu's main action is the window's blue button: it asks before quitting WeChat, in front.
        try await show("unprotectedRunning")
        let askedBefore = confirms.count
        let chosen = choose(L.btn_protect)
        try await settle { confirms.count == askedBefore + 1 }
        checks["menu_main_action_asks_before_quitting_wechat"] = chosen && confirms.count == askedBefore + 1
            && confirms.last == L.btn_quitWeChatAndGo && bar.activations == 1 && openedMain == 0 && model.errorMessage == nil
        try state("protected")
        let checkedAgain = choose(L.btn_recheck)
        try await settle { model.status?.overall == .protected }
        checks["menu_check_again_reads_the_state"] = checkedAgain && model.status?.overall == .protected
            && bar.activations == 1 && confirms.count == askedBefore + 1
        checks["menu_opens_the_main_window"] = choose(L.menu_openMain) && openedMain == 1 && bar.activations == 2
        // The fixture engine refuses every write: a failed action brings up the window that explains it.
        try await show("unprotected")
        let failing = choose(L.btn_protect)
        try await settle { openedMain == 2 }
        checks["menu_failure_opens_the_main_window"] = failing && openedMain == 2 && model.errorMessage != nil && !model.isBusy
            && model.status?.overall == .unprotected && confirms.count == askedBefore + 1

        let preview = NSHostingView(rootView: MenuBarPreview(shots: shots))
        let previewWindow = NSWindow(contentRect: NSRect(origin: NSPoint(x: -20000, y: -20000), size: preview.fittingSize),
                                     styleMask: [.borderless], backing: .buffered, defer: false)
        previewWindow.isReleasedWhenClosed = false
        previewWindow.contentView = preview
        defer { previewWindow.close() }
        for (name, appearance) in [("menu-bar-light", NSAppearance.Name.aqua), ("menu-bar-dark", .darkAqua)] {
            previewWindow.appearance = NSAppearance(named: appearance)
            preview.layoutSubtreeIfNeeded()
            guard let bitmap = preview.bitmapImageRepForCachingDisplay(in: preview.bounds) else { continue }
            preview.cacheDisplay(in: preview.bounds, to: bitmap)
            guard let png = bitmap.representation(using: .png, properties: [:]) else { continue }
            try png.write(to: URL(fileURLWithPath: output).appendingPathComponent(name + ".png"))
            captures.append(["file": name + ".png", "width": bitmap.pixelsWide, "height": bitmap.pixelsHigh, "bytes": png.count])
        }

        // The first-run guide: the shared checks, and every card leads to the part of the window it names.
        AppGuide.content = FirstRun.guide
        AppGuide.offscreen = true
        checks.merge(AppGuide.selfTest()) { $1 }
        checks["guide_every_step_can_be_tried"] = FirstRun.guide.steps.allSatisfy { $0.action != nil }
        checks["guide_asks_for_notifications_only"] = FirstRun.guide.permissions.map(\.id) == ["notifications"] && !FirstRun.guide.permissions.contains(where: \.needed)
        let realPresence = AppPresence.shared
        AppPresence.shared = presence
        let opens = openedMain
        checks["guide_steps_reach_their_place"] = FirstRun.guide.steps.map { step -> MainWindowPlace? in step.action?(); return MainWindowPlace.take() }
            == [.status, .details, .guarding, .second] && openedMain == opens + 4
        AppPresence.shared = realPresence
        for _ in 0..<100 where model.isBusy { try await Task.sleep(nanoseconds: 10_000_000) }

        checks["no_visible_or_key_windows_after_keys"] = !window.isVisible && !window.isKeyWindow
            && NSApplication.shared.windows.allSatisfy { !$0.isVisible && !$0.isKeyWindow }

        view.close() // The same cleanup path used by ContentView.onDisappear.
        window.close()
        checks["close_action"] = !window.isVisible && !model.isBusy
        let result: [String: Any] = ["checks": checks, "captures": captures,
            "scope": "real ContentView and AppModel; isolated doctor subprocess fixtures; no installed app, input, clipboard or network actions"]
        let json = try JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys])
        try json.write(to: URL(fileURLWithPath: output).appendingPathComponent("result.json"))
        let failed = checks.filter { !$0.value }.map(\.key).sorted()
        try require(failed.isEmpty, "Failed checks: \(failed.joined(separator: ", "))")
        print("native_ui: \(checks.count) checks passed; \(captures.count) offscreen native renders")
    }
}
