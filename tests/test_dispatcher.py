"""The `unrevoke` dispatcher: parity with the GUI sources and behaviour in a throwaway bundle.

Two layers:
1. Parity pins. Engine argv, defaults keys and fallbacks, patch-library rules, write-permission
   classification and button gating are read from the GUI sources (Sources/) and
   compared with cli/main.swift, so one side cannot change without the other.
2. Behaviour. The real cli/main.swift is compiled into a fake WeChatUnrevoke.app whose
   Contents/Resources/wechattweak is a recording fake engine. Real WeChat, the GUI's defaults
   domain, the real patch-library cache and sudo are never touched: every run gets a sandbox
   defaults domain (deleted afterwards), a temporary support dir and a fake WeChat.app.
"""
from __future__ import annotations

import http.server
import itertools
import json
import os
from pathlib import Path
import plistlib
import re
import shutil
import subprocess
import sys
import tempfile
import threading
import time
import unittest

ROOT = Path(__file__).resolve().parents[1]
DISPATCHER = ROOT / "cli/main.swift"
GUI = ROOT / "Sources"
SOURCE = DISPATCHER.read_text(encoding="utf-8")
COUNTER = itertools.count()
LSREGISTER = "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"


def gui(name: str) -> str:
    return (GUI / name).read_text(encoding="utf-8")


def one(pattern: str, text: str, label: str) -> re.Match:
    match = re.search(pattern, text, re.S)
    if match is None:
        raise AssertionError(f"pattern for {label} not found; the source changed shape — re-pin it")
    return match


def swift_set(name: str) -> set[str]:
    body = one(rf"let {name}: Set<String> = \[([^\]]*)\]", SOURCE, name).group(1)
    return set(re.findall(r'"(\w+)"', body))


class GuiParityTests(unittest.TestCase):
    def test_engine_argv_matches_gui(self):
        engine = gui("Engine.swift")
        gui_patch = one(r'func patch\(.*?runWrite\(\[([^\]]*)\] \+ configArgs\(\)', engine, "Engine.patch").group(1)
        gui_restore = one(r'func restore\(.*?runWrite\(\[([^\]]*)\] \+ configArgs\(\)', engine, "Engine.restore").group(1)
        cli_patch = one(r'\? \[("patch"[^\]]*)\] \+ configArgs\(\[\]\)', SOURCE, "dispatcher patch").group(1)
        cli_restore = one(r': \[("restore"[^\]]*)\] \+ configArgs\(\[\]\)', SOURCE, "dispatcher restore").group(1)

        def tokens(text, mapping):
            return [mapping.get(t.strip(), t.strip()) for t in text.split(",")]

        self.assertEqual(tokens(gui_patch, {"app": "APP", "variant.rawValue": "VARIANT"}),
                         tokens(cli_patch, {"app": "APP", "variant": "VARIANT"}))
        self.assertEqual(tokens(gui_restore, {"app": "APP"}), tokens(cli_restore, {"app": "APP"}))

    def test_second_wechat_matches_gui(self):
        # 第二个微信：包名、位置偏好键与缺省位置、交给引擎的 clone 参数，界面与命令行必须一致。
        engine = gui("Engine.swift")
        self.assertEqual(one(r'static let secondBundleID = "([\w.]+)"', engine, "Engine.secondBundleID").group(1),
                         one(r'let secondBundleID = "([\w.]+)"', SOURCE, "cli secondBundleID").group(1))
        gui_path = one(r'string\(forKey: "(\w+)"\) \?\? NSHomeDirectory\(\) \+ "([^"]+)"', engine, "secondWeChatPath").groups()
        cli_path = one(r'savedPrefs\(\)\["(\w+)"\] as\? String \?\? home \+ "([^"]+)"', SOURCE, "cli secondPath").groups()
        self.assertEqual(gui_path, cli_path)
        gui_clone = one(r'runWrite\(\[("clone"[^\]]*)\] \+ configArgs\(\)', engine, "Engine.makeSecond").group(1)
        cli_clone = one(r'let command = \[("clone"[^\]]*)\] \+ configArgs\(\[\]\)', SOURCE, "cli second make").group(1)
        names = {"app": "MAIN", "mainPath": "MAIN", "Engine.secondWeChatPath": "TO", "path": "TO",
                 "Engine.secondBundleID": "ID", "secondBundleID": "ID"}
        self.assertEqual([names.get(t.strip(), t.strip()) for t in gui_clone.split(",")],
                         [names.get(t.strip(), t.strip()) for t in cli_clone.split(",")])

    def test_defaults_keys_and_fallbacks_match_gui(self):
        model, engine = gui("ViewModel.swift"), gui("Engine.swift")
        keys_block = one(r"private enum Keys \{(.*?)\n    \}", model, "AppModel.Keys").group(1)
        gui_keys = dict(re.findall(r'static let (\w+) = "(\w+)"', keys_block))
        gui_keys["showIn"] = one(r'static let key = "(\w+)"', gui("Models.swift"), "AppPlacement.key").group(1)
        gui_keys["weChatPath"] = one(r'string\(forKey: "(\w+)"\) \?\? defaultWeChatPath', engine, "weChatPath").group(1)
        cli_keys = dict(re.findall(r'static let (\w+) = "(\w+)"', one(r"enum Key \{(.*?)\n\}", SOURCE, "Key").group(1)))
        self.assertEqual(gui_keys, cli_keys)
        # Missing preferences resolve the same way: keeptip, auto-repatch on, everProtected false.
        one(r"PatchVariant\(rawValue: defaults\.string\(forKey: Keys\.variant\) \?\? \"\"\) \?\? \.keeptip", model, "variant fallback")
        one(r"defaults\.object\(forKey: Keys\.autoRepatch\) as\? Bool \?\? true", model, "autoRepatch fallback")
        one(r'"variant": savedVariant \?\? "keeptip"', SOURCE, "cli variant fallback")
        one(r'"auto_repatch": savedAuto \?\? true', SOURCE, "cli autoRepatch fallback")
        # Where the app shows itself: same words, same order, same default, and only on this Mac.
        place = one(r"enum AppPlacement: String, CaseIterable \{(.*?)\n\}", gui("Models.swift"), "AppPlacement").group(1)
        self.assertEqual([raw or name for name, raw in re.findall(r'(?m)^    case (\w+)(?: = "([\w-]+)")?$', place)],
                         re.findall(r'"([\w-]+)"', one(r"let placements = \[([^\]]*)\]", SOURCE, "placements").group(1)))
        one(r'AppPlacement\(rawValue: defaults\.string\(forKey: key\) \?\? ""\) \?\? \.dock', place, "placement fallback")
        one(r'"show_in": savedPlace \?\? "dock"', SOURCE, "cli placement fallback")
        self.assertNotIn('"showIn"', one(r"static let portableKeys = \[(.*?)\]", gui("ProductLifecycle.swift"), "portableKeys").group(1))
        self.assertEqual(one(r'case (\w+)\n    case (\w+)\n    var id', gui("Models.swift"), "PatchVariant").groups(),
                         tuple(re.findall(r'"(\w+)"', one(r"let variants = \[([^\]]*)\]", SOURCE, "variants").group(1))))

    def test_locations_and_identity_match_gui(self):
        engine = gui("Engine.swift")
        for label, gui_pattern, cli_pattern in (
            ("remote config", r'remoteConfigURL = URL\(string: "([^"]+)"\)', r'let remoteConfigURL = "([^"]+)"'),
            ("default WeChat", r'defaultWeChatPath = "([^"]+)"', r'let defaultWeChatPath = "([^"]+)"'),
            ("bundle id", r'wechatBundleID = "([^"]+)"', r'let wechatBundleID = "([^"]+)"'),
        ):
            self.assertEqual(one(gui_pattern, engine, label).group(1), one(cli_pattern, SOURCE, label).group(1), label)
        one(r'appendingPathComponent\("Unrevoke", isDirectory: true\)', engine, "support dir")
        one(r'/Library/Application Support/Unrevoke"', SOURCE, "cli support dir")
        one(r'cachedConfigURL: URL \{ supportDirectory\.appendingPathComponent\("config\.json"\)', engine, "cache name")
        one(r'directory\.appendingPathComponent\("\.cli-write\.lock"\)', engine, "write lock")
        one(r'open\(supportDir \+ "/\.cli-write\.lock"', SOURCE, "cli write lock")
        one(r'let bundledConfig = resources \+ "/config\.json"', SOURCE, "bundled config")

    def test_refresh_rules_match_gui(self):
        engine = gui("Engine.swift")
        refresh = one(r"func refreshConfig\(\).*?\n    \}\n", engine, "refreshConfig").group(0)
        cli = one(r"func (fetch|configRefresh)\(.*", SOURCE, "configRefresh").group(0)
        for gui_rule, cli_rule in (
            (r"request\.timeoutInterval = 15", r"request\.timeoutInterval = 15"),
            (r"\.reloadIgnoringLocalCacheData", r"\.reloadIgnoringLocalCacheData"),
            (r"http\.statusCode == 200", r"status == 200"),
            (r"as\? \[\[String: Any\]\],\s*!incoming\.isEmpty", r"as\? \[\[String: Any\]\], !incoming\.isEmpty"),
            (r"guard incoming\.count >= currentCount", r"guard incoming\.count >= currentCount"),
            (r"options: \.atomic", r"options: \.atomic"),
            # Same bytes are not rewritten: the GUI returns .unchanged, the command reports result "unchanged".
            (r"guard data != current else \{ return \.unchanged \}", r"let unchanged = fm\.contents\(atPath: cachedConfig\) == data"),
        ):
            self.assertRegex(refresh, gui_rule)
            self.assertRegex(cli, cli_rule)

    def test_active_config_rule_matches_gui(self):
        engine = gui("Engine.swift")
        one(r"guard cache\.count > 0 else \{ return bundledConfigURL \}\s*"
            r"return \(cache\.count, cache\.modified\) >= \(bundled\.count, bundled\.modified\) \? cachedConfigURL : bundledConfigURL",
            engine, "activeConfigURL")
        one(r'if age\(cache\)\.0 > 0, age\(cache\) >= age\(bundled\) \{ return \("cache", cache\) \}', SOURCE, "cli activeConfig")

    def test_permission_classification_matches_gui(self):
        engine, pattern = gui("Engine.swift"), r'\["permission denied", "operation not permitted",\s*"don\'t have permission", "do not have permission"\]'
        one(pattern, engine, "gui phrases")
        one(pattern, SOURCE, "cli phrases")
        for regex in (r'#"nscocoaerrordomain\\s\+code\\s\*=\\s\*\(\?:513\|257\)\\b"#', r'#"\(\?:没有\|沒有\)\[\^\\n\]\*\(\?:权限\|權限\)"#'):
            one(regex, engine, "gui regex")
            one(regex, SOURCE, "cli regex")

    def test_button_gating_matches_gui(self):
        view, model = gui("ContentView.swift"), gui("ViewModel.swift")
        # The blue button (and Return, its default action) is decided in one place: AppModel.primaryAction;
        # a click and the key both go through AppModel.pressPrimary.
        protect_cases = set(re.findall(r"case \.(\w+): return \.(?:protect|repair)\n", model))
        self.assertEqual(protect_cases, swift_set("patchAllowed"))
        one(r"case \.protect, \.repair: Task \{ await protectNow\(\); then\?\(\) \}", model, "blue button patches")
        one(r"Button\(primary\.title\) \{ model\.pressPrimary\(keyRepeat: Self\.currentKeyIsRepeat\) \}\s*"
            r"\.buttonStyle\(\.borderedProminent\)\.controlSize\(\.large\)\s*\.keyboardShortcut\(\.defaultAction\)",
            view, "Return presses the blue button")
        self.assertEqual(len(re.findall(r"keyboardShortcut\(\.defaultAction\)", view)), 1)
        # The menu bar item is the same action under the same name; the menu decides nothing itself.
        app = gui("UnrevokeApp.swift")
        one(r"if let primary = model\.primaryAction \{\s*all\.append\(item\(primary\.title, #selector\(pressPrimary\), enabled: model\.primaryEnabled\)\)",
            app, "menu main action")
        one(r"model\.pressPrimary \{", app, "menu presses the same button")
        for other in ("protectNow", "restoreNow", "\\.overall", "Engine"):
            self.assertIsNone(re.search(other, app), other)
        footer = one(r"if \[([^\]]*)\]\.contains\(model\.status\?\.overall\) \{\s*Button\(L\.btn_restore", view, "restore footer").group(1)
        self.assertEqual(set(re.findall(r"\.(\w+)", footer)), swift_set("restoreAllowed"))
        recheck_only = one(r"case (\.protected, \.antiRevokeOnly): return nil\n", model, "protected: no blue button").group(1)
        self.assertEqual(set(re.findall(r"\.(\w+)", recheck_only)), swift_set("patchDone"))
        one(r"\[\.protected, \.antiRevokeOnly, \.brokenBundle, \.mixed\]\.contains\(model\.status\?\.overall\)\) \{\s*"
            r"Button\(L\.btn_recheck\)", view, "protected recheck")
        one(r"defaults\.set\(false, forKey: Keys\.everProtected\)\s*let succeeded = await write\(action: \"restore\"", model, "restore clears the flag first")
        self.assertEqual(swift_set("restoreDone"), {"unprotected"})
        one(r"if succeeded && \(status\?\.overall == \.protected \|\| status\?\.overall == \.antiRevokeOnly\) \{\s*defaults\.set\(true, forKey: Keys\.everProtected\)", model, "patch success")

    def test_launch_at_login_is_one_system_backed_state(self):
        # Both switches (main window, Settings) and `unrevoke login` read and write the system's login item
        # through AppCommandMode.LoginService. Nobody keeps a copy of the value or talks to SMAppService directly.
        commands, view, basics = gui("AppCommandMode.swift"), gui("ContentView.swift"), gui("ProductBasics.swift")
        for name in ("ViewModel.swift", "ContentView.swift", "ProductBasics.swift", "UnrevokeApp.swift"):
            self.assertNotIn("SMAppService", gui(name), name)
        self.assertNotIn("launchAtLogin", gui("ViewModel.swift"))
        one(r"static let shared = LoginItem\(service: \.mainApp\)", commands, "one system-backed login item")
        one(r"Toggle\(L\.guard_launchAtLogin, isOn: Binding\(get: \{ login\.isOn \}, set: \{ login\.set\(\$0\) \}\)\)",
            view, "main window switch")
        one(r"login\.set\(launchAtLogin\.state == \.on\)", basics, "settings switch")
        one(r"AppLifecycleUI\.row\(L\.guard_launchAtLogin, detail: loginStatus, accessory: loginControls\)", basics, "settings row")
        one(r"static func install\(configuration: AppConfiguration, login: LoginItem\? = nil\) \{\s*"
            r"let settings = ProductSettings\(defaults: ProductLifecycle\.preferences\(\), login: login \?\? \.shared\)",
            basics, "settings use the shared login item")
        one(r"init\(\) \{\s*_model = StateObject\(wrappedValue: \.shared\)\s*login = \.shared", view, "main window uses the shared login item")
        # `unrevoke login on|off --yes` tells an open window to read the system again.
        one(r"LoginItem\.announceExternalChange\(\)", commands, "command announces")
        one(r"LoginItem\.shared\.follow\(\)", gui("UnrevokeApp.swift"), "window follows")
        one(r"publisher\(for: NSApplication\.didBecomeActiveNotification\)\) \{ _ in\s*login\.refresh\(\)", view, "re-read on activation")

    def test_running_window_follows_command_writes(self):
        # settings set and shortcuts announce on the shared layer's own "configuration changed" name; the window
        # listens on it (UnrevokeAppDelegate → AppLifecycleCLI.follow), re-reads its controls and reloads AppModel.
        name = one(r'Notification\.Name\("(cyou\.tianli\.lifecycle\.configuration-changed\.)" \+ \$0\)',
                   gui("AppLifecycleCLI.swift"), "shared follow name").group(1)
        self.assertEqual(one(r'let followNotificationPrefix = "([^"]+)"', SOURCE, "cli follow name").group(1), name)
        one(r"AppLifecycleCLI\.follow\(configuration\)", gui("UnrevokeApp.swift"), "app follows")
        one(r"configuration\.onChange = \{\s*settings\.refresh\(\)\s*NotificationCenter\.default\.post\(name: \.unrevokePreferencesChanged",
            gui("ProductBasics.swift"), "settings window re-reads and tells the model")
        one(r"publisher\(for: \.unrevokePreferencesChanged\)\) \{ _ in\s*if automaticallyStart \{ model\.reloadPortablePreferences\(\) \}",
            gui("ContentView.swift"), "model reloads variant and autoRepatch")
        # With no window open the menu bar icon does the same for the model the checks run on.
        one(r"forName: \.unrevokePreferencesChanged.*?self\?\.model\.reloadPortablePreferences\(\)\s*self\?\.apply\(\)",
            gui("UnrevokeApp.swift"), "menu bar follows")

    def test_shortcut_choices_match_settings_window(self):
        pattern = r'\.init\(key: "(\w)", modifiers: (\[[^\]]*\]|\.\w+)\)'

        def bindings(text):
            return [(key, frozenset(re.findall(r"\.(\w+)", mods))) for key, mods in re.findall(pattern, text)]

        window = one(r"let choices: \[AppShortcuts\.Binding\] = \[(.*?)\]\n", gui("ProductBasics.swift"), "window choices").group(1)
        cli = one(r"let shortcutChoices: \[\(id: String, title: String, binding: AppShortcuts\.Binding\)\] = \[(.*?)\n\]",
                  SOURCE, "cli choices").group(1)
        self.assertEqual(bindings(window), bindings(cli))
        self.assertEqual(len(bindings(window)), 3)
        titles = one(r"shortcutChoice\.addItems\(withTitles: \[([^\]]*)\]\)", gui("ProductBasics.swift"), "popup titles").group(1)
        self.assertEqual(re.findall(r'"([^"]+)"', titles), re.findall(r'\("[\w-]+", "([^"]+)"', cli))
        # The command stores exactly where the window's AppShortcuts reads.
        one(r'static let bindingKey = "appShortcuts\.refresh\.binding"', gui("AppShortcuts.swift"), "binding key")
        one(r"defaults\.set\(target\.dictionary, forKey: AppShortcuts\.bindingKey\)", SOURCE, "cli binding write")

    def test_second_quit_matches_gui(self):
        # 「退出第二个微信并继续」: only the copy at the selected path, by bundle id, cooperatively (never a kill).
        one(r"runningApplications\(withBundleIdentifier: Engine\.secondBundleID\)\s*\.filter \{ \$0\.bundleURL\?\.resolvingSymlinksInPath\(\)\.standardizedFileURL == target \}",
            gui("ViewModel.swift"), "gui second apps")
        one(r"secondRunningApps\(\)\.forEach \{ _ = \$0\.terminate\(\) \}", gui("ViewModel.swift"), "gui cooperative quit")
        control = (ROOT / "cli/WeChatProcessControl.swift").read_text(encoding="utf-8")
        one(r"runningApplications\(withBundleIdentifier: bundleID\)\s*\.filter \{ \$0\.bundleURL\?\.resolvingSymlinksInPath\(\)\.standardizedFileURL == selected \}",
            control, "cli selected app only")
        one(r"\$0\.terminate\(\)", control, "cli cooperative quit")
        self.assertNotIn("forceTerminate", control)
        one(r"WeChatProcessControl\.cooperative\(bundleID: secondBundleID\)\.quitAndWait\(target: path\)", SOURCE, "cli second quit")

    def test_engine_default_variant_is_not_relied_on(self):
        # The engine defaults to silent; the owner and the GUI default to keeptip, so the variant is always explicit.
        self.assertIn('var variant: PatchVariant = .silent',
                      (Path.home() / "Apps/vendor/WeChatTweak/Sources/WeChatTweak/main.swift").read_text())
        self.assertIn('"--variant", variant', SOURCE)


FAKE_ENGINE = r'''#!{python}
import json, os, sys
argv = sys.argv[1:]
with open(os.environ["FAKE_ENGINE_LOG"], "a") as log:
    log.write(json.dumps(argv) + "\n")
path = os.environ["FAKE_ENGINE_STATE"]
state = json.load(open(path))
def opt(name):
    return argv[argv.index(name) + 1] if name in argv else "/Applications/WeChat.app"
cmd = argv[0] if argv else ""
app = opt("-a")
if cmd in ("doctor", "versions") and not os.path.exists(app):
    print("Error: Invalid app path", file=sys.stderr)
    sys.exit(64)
if cmd == "doctor" and state.get("doctor_exit"):
    print("engine boom", file=sys.stderr)
    sys.exit(state["doctor_exit"])
if cmd == "doctor":
    patched = state["overall"] in ("protected", "antiRevokeOnly")
    doc = {{"overall": state["overall"], "app_path": app, "build": state.get("build", "269627"),
           "config_known": True, "config_targets": ["revoke", "revoke-keeptip", "update"],
           "running": state.get("running", False), "writable": state.get("writable", True),
           "entitlements_ok": True, "entitlement_key_count": 19, "sip": "disabled", "signature": "ad-hoc",
           "anti_revoke_keeptip": "patched" if patched else "pristine", "anti_revoke_silent": "pristine",
           "update_block": "patched" if state["overall"] == "protected" else "pristine",
           "update_source": "config.json", "verdict": []}}
    if "multi_instance" in state: doc["multi_instance"] = state["multi_instance"]
    print(json.dumps(doc) if "--json" in argv else "prose " + state["overall"])
    sys.exit(0)
if cmd in ("patch", "restore"):
    import time
    time.sleep(state.get(cmd + "_sleep", 0))
    code = state.get(cmd + "_exit", 0)
    print(state.get(cmd + "_output", "Done!"))
    if code == 0:
        state["overall"] = state.get("after_" + cmd, "protected" if cmd == "patch" else "unprotected")
        json.dump(state, open(path, "w"))
    sys.exit(code)
if cmd == "clone":
    import plistlib
    code = state.get("clone_exit", 0)
    print(state.get("clone_output", "Second WeChat ready"))
    if code == 0:
        dest = opt("--to")
        build = plistlib.load(open(os.path.join(app, "Contents/Info.plist"), "rb"))["CFBundleVersion"]
        os.makedirs(os.path.join(dest, "Contents"), exist_ok=True)
        plistlib.dump({{"CFBundleIdentifier": opt("--bundle-id"), "CFBundleVersion": build}},
                      open(os.path.join(dest, "Contents/Info.plist"), "wb"))
    sys.exit(code)
if cmd == "versions":
    print("------ Current version ------")
    sys.exit(0)
sys.exit(64)
'''

CONFIG = [{"version": v, "targets": []} for v in ("100", "269627", "300")]

# A stand-in for the running window's follower: the real AppLifecycleCLI.follow on a private channel, whose
# configuration.onChange (in the app: ProductSettings.refresh + unrevokePreferencesChanged) prints what it reads.
FOLLOWER = r'''
import AppKit
let environment = ProcessInfo.processInfo.environment
guard let domain = environment["FOLLOW_DOMAIN"], let defaults = UserDefaults(suiteName: domain) else { exit(64) }
let keys = ["variant", "autoRepatch", "appShortcuts.refresh.enabled", "appShortcuts.refresh.binding"]
let configuration = AppConfiguration(productID: "io.github.zengtianli.unrevoke", defaultsKeys: keys, defaults: defaults)
configuration.onChange = {
    var seen: [String: Any] = [:]
    for key in keys { seen[key] = defaults.object(forKey: key) ?? NSNull() }
    let data = try! JSONSerialization.data(withJSONObject: seen, options: [.sortedKeys])
    print(String(decoding: data, as: UTF8.self))
    fflush(stdout)
    exit(0)
}
AppLifecycleCLI.follow(configuration)
print("ready")
fflush(stdout)
DispatchQueue.main.asyncAfter(deadline: .now() + 10) { exit(3) }
RunLoop.main.run()
'''

# The app's own launch path and both of its windows, built offscreen in a throwaway bundle: the real
# UnrevokeAppDelegate (ProductSettings.install → AppLifecycleCLI.follow → AppLifecycleUI.install), the settings
# window the shared layer builds for ⌘, and the main window's ContentView with its AppModel. Every GUI source is
# compiled as it is; only the `@main` marker of UnrevokeApp.swift is dropped so this entry can start the same
# objects without showing anything (activation prohibited, no window ordered in). The bundle has no engine and its
# target is a path that does not exist, so nothing here can reach a WeChat bundle; the network is refused in-process.
# It writes what the controls and the model show to FOLLOW_STATE whenever that changes.
WINDOWS = r"""
import AppKit
import SwiftUI

final class Offline: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() { client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet)) }
    override func stopLoading() {}
}

@main
@MainActor
enum FollowWindows {
    static func main() {
        let environment = ProcessInfo.processInfo.environment
        guard let output = environment["FOLLOW_STATE"], let fixture = environment["FOLLOW_FIXTURE"],
              environment["APP_LIFECYCLE_SUPPORT_DIR"] != nil,
              let identifier = Bundle.main.bundleIdentifier, identifier.hasPrefix("io.github.zengtianli.unrevoke.accept."),
              Engine.weChatPath.hasPrefix(fixture + "/"), !FileManager.default.fileExists(atPath: Engine.weChatPath),
              Engine.secondWeChatPath.hasPrefix(fixture + "/"), Engine.supportDirectory.path.hasPrefix(fixture + "/"),
              (try? Engine.cliURL()) == nil else { exit(64) }
        URLProtocol.registerClass(Offline.self)
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        let root = NSMenu()
        let first = NSMenuItem(); first.submenu = NSMenu(title: "WeChatUnrevoke"); root.addItem(first)
        app.mainMenu = root
        let model = AppModel()
        let bar = MenuBarFixture()   // the real menu bar is never touched
        AppPresence.shared = AppPresence(model: model, defaults: ProductLifecycle.preferences(), surface: bar.surface)
        if environment["FOLLOW_REAL_APP"] != nil { return realApp(model, bar, output: output, fixture: fixture) }
        let delegate = UnrevokeAppDelegate()
        app.delegate = delegate   // AppKit calls it during launch: the same three lines the shipped app runs
        var windows: [NSWindow] = []
        Task { @MainActor in
            for _ in 0..<100 where ProductSettings.current == nil { try? await Task.sleep(nanoseconds: 50_000_000) }
            guard let settings = ProductSettings.current else { exit(65) }
            app.setActivationPolicy(.prohibited)   // the launch event may have restored LSUIElement's policy
            // The settings window, constructed the way ⌘, constructs it and never ordered in.
            guard (try? AppLifecycleUI.shared.offscreenSnapshot(to: URL(fileURLWithPath: output + ".png"))) != nil else { exit(66) }
            // The main window's content, as the Window scene builds it (ContentView() is this with AppModel.shared).
            let hosting = NSHostingView(rootView: AnyView(ContentView(model: model, automaticallyStart: true)))
            var open = true
            let window = NSWindow(contentRect: NSRect(x: -20000, y: -20000, width: 620, height: 720),
                                  styleMask: [.titled, .closable], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = hosting
            hosting.layoutSubtreeIfNeeded()
            windows.append(window)
            var last = Data()
            for _ in 0..<1200 {   // 60 s, then it leaves on its own
                // The test closes the main window by leaving a file: its content is torn down, and no longer listens.
                if open, FileManager.default.fileExists(atPath: fixture + "/close-main") {
                    open = false
                    hosting.rootView = AnyView(EmptyView())
                }
                let item = settings.shortcuts.menuItem
                let seen: [String: Any] = [
                    "settings_window": settings.variant.window != nil && settings.shortcutChoice.window != nil,
                    "main_window": open && hosting.window != nil,
                    "show_in_control": AppPlacement.allCases[max(0, settings.placement.indexOfSelectedItem)].rawValue,
                    "reopen_offered": !settings.reopen.isHidden,
                    "menu_bar": bar.events,
                    "watching": model.isWatching,
                    "visible_windows": app.windows.filter { $0.isVisible }.count,
                    "variant_control": settings.variant.selectedItem?.representedObject as? String ?? "",
                    "auto_repatch_control": settings.autoRepatch.state == .on,
                    "shortcut_enabled_control": settings.shortcutEnabled.state == .on,
                    "shortcut_choice_control": settings.shortcutChoice.indexOfSelectedItem,
                    "menu_key": item?.keyEquivalent ?? "",
                    "menu_modifiers": item?.keyEquivalentModifierMask.rawValue ?? 0,
                    "model_variant": model.variant.rawValue,
                    "model_auto_repatch": model.autoRepatch]
                let data = try! JSONSerialization.data(withJSONObject: seen, options: [.sortedKeys])
                if data != last { try! data.write(to: URL(fileURLWithPath: output), options: .atomic); last = data }
                try? await Task.sleep(nanoseconds: 50_000_000)
            }
            exit(3)
        }
        app.run()
        withExtendedLifetime((delegate, windows)) {}
    }

    /// The shipped SwiftUI App itself, with its own scene and delegate, in a background-only bundle: nothing reaches the
    /// screen. Files the test leaves close the main window and choose Open Main Window in the menu.
    static func realApp(_ model: AppModel, _ bar: MenuBarFixture, output: String, fixture: String) {
        func done(_ name: String) -> Bool { FileManager.default.fileExists(atPath: fixture + "/" + name) }
        func mainWindows() -> [NSWindow] { NSApp.windows.filter { MenuBarResident.isMainWindow($0) && $0.title == "WeChatUnrevoke" } }
        Task { @MainActor in
            var last = Data(), closed = false, chosen = false
            for _ in 0..<1200 {
                if done("close-main"), !closed { closed = true; mainWindows().forEach { $0.close() } }
                if done("open-main"), !chosen {
                    chosen = true
                    if let item = AppPresence.shared.items().first(where: { $0.title == L.menu_openMain }) {
                        _ = NSApp.sendAction(item.action!, to: item.target, from: item)
                    }
                }
                let seen: [String: Any] = ["main_windows": mainWindows().count, "menu_bar": bar.events,
                    "shared_model_watching": AppModel.shared.isWatching, "policy": NSApp.activationPolicy().rawValue]
                let data = try! JSONSerialization.data(withJSONObject: seen, options: [.sortedKeys])
                if data != last { try! data.write(to: URL(fileURLWithPath: output), options: .atomic); last = data }
                try? await Task.sleep(nanoseconds: 50_000_000)
            }
            exit(3)
        }
        AppPresence.shared = AppPresence(model: .shared, defaults: ProductLifecycle.preferences(), surface: bar.surface)
        UnrevokeApp.main()
    }
}
"""


def write(path: Path, text: str, mode: int = 0o644) -> Path:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(text, encoding="utf-8")
    path.chmod(mode)
    return path


def fake_app(path: Path, bundle_id: str, build: str = "269627") -> Path:
    (path / "Contents").mkdir(parents=True, exist_ok=True)
    (path / "Contents/Info.plist").write_bytes(plistlib.dumps({"CFBundleIdentifier": bundle_id, "CFBundleVersion": build}))
    return path


class Server:
    """Serves fixture responses on 127.0.0.1: {path: (status, body bytes)}."""

    def __init__(self, routes):
        routes_ = routes

        class Handler(http.server.BaseHTTPRequestHandler):
            def do_GET(self):  # noqa: N802
                status, body = routes_.get(self.path, (404, b"missing"))
                self.send_response(status)
                self.send_header("Content-Length", str(len(body)))
                self.end_headers()
                self.wfile.write(body)

            def log_message(self, *args):
                pass

        self.httpd = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
        self.url = f"http://127.0.0.1:{self.httpd.server_address[1]}"
        threading.Thread(target=self.httpd.serve_forever, daemon=True).start()

    def close(self):
        self.httpd.shutdown()
        self.httpd.server_close()


class DispatcherBehaviourTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.tmp = tempfile.TemporaryDirectory(prefix="unrevoke-cli-test-")
        root = Path(cls.tmp.name).resolve()
        contents = root / "WeChatUnrevoke.app/Contents"
        (contents / "Resources/bin").mkdir(parents=True)
        (contents / "Info.plist").write_bytes(plistlib.dumps({"CFBundleShortVersionString": "9.9.9", "CFBundleVersion": "99",
            "CFBundleIdentifier": "io.github.zengtianli.unrevoke", "CFBundleExecutable": "Unrevoke"}))
        cls.cli = contents / "Resources/bin/unrevoke"
        main = root / "main.swift"
        main.write_bytes(DISPATCHER.read_bytes())
        sources = [main, ROOT / "cli/UnrevokeLifecycle.swift", ROOT / "cli/WeChatProcessControl.swift"]
        sources += [GUI / name for name in ("ProductLifecycle.swift", "AppConfiguration.swift", "AppLifecycle.swift",
                    "AppLifecycleUI.swift", "AppLifecycleCLI.swift", "AppShortcuts.swift", "WriteHistory.swift",
                    "AppCommands.swift")]
        build = subprocess.run(["xcrun", "swiftc", "-o", str(cls.cli), *map(str, sources)], capture_output=True, text=True)
        if build.returncode != 0:
            raise RuntimeError("swiftc failed:\n" + build.stderr[-2000:])
        # A copied Apple platform binary may be rejected by AMFI on a Mac with
        # SIP enabled. Compile our own inert stand-in instead of copying /bin/sleep.
        cls.gui_fixture = root / f"UnrvkGui{os.getpid() % 10000}"
        sleeper = root / "sleeper.swift"
        sleeper.write_text("import Foundation\nThread.sleep(forTimeInterval: 30)\n")
        built = subprocess.run(["xcrun", "swiftc", str(sleeper), "-o", str(cls.gui_fixture)],
                               capture_output=True, text=True)
        if built.returncode:
            raise RuntimeError("fixture compile failed:\n" + built.stderr)
        resources = contents / "Resources"
        write(resources / "wechattweak", FAKE_ENGINE.format(python=sys.executable), 0o755)
        cls.bundled_config = resources / "config.json"
        cls.bundled_config.write_text(json.dumps(CONFIG))
        cls.wechat = fake_app(root / "Apps/WeChat.app", "com.tencent.xinWeChat")
        cls.other = fake_app(root / "Apps/WeChat2.app", "com.tencent.xinWeChat2")

    @classmethod
    def tearDownClass(cls):
        cls.tmp.cleanup()

    def setUp(self):
        n = next(COUNTER)
        self.work = Path(self.tmp.name).resolve() / f"case{n}"
        self.work.mkdir()
        self.domain = f"io.github.zengtianli.unrevoke.clitest{os.getpid()}x{n}"
        self.support = self.work / "support"
        self.state = self.work / "state.json"
        self.log = self.work / "engine.log"
        self.gui_name = f"UnrvkNo{os.getpid() % 10000}{n}"[:15]
        self.set_state(overall="unprotected")
        self.defaults("write", "weChatPath", str(self.wechat))
        # Never the real ~/Applications/WeChat2.app: every case gets its own, initially absent, copy location.
        self.second = self.work / "Second/WeChat2.app"
        self.defaults("write", "secondWeChatPath", str(self.second))
        self.addCleanup(self.drop_domain)

    # helpers -----------------------------------------------------------------
    def drop_domain(self):
        # `defaults delete` empties the domain but cfprefsd leaves an empty plist behind; remove that too.
        subprocess.run(["defaults", "delete", self.domain], capture_output=True)
        (Path.home() / "Library/Preferences" / f"{self.domain}.plist").unlink(missing_ok=True)

    def defaults(self, *args):
        return subprocess.run(["defaults", args[0], self.domain, *args[1:]], capture_output=True, text=True)

    def set_state(self, **state):
        self.state.write_text(json.dumps(state))

    def cli_run(self, *args, env=None):
        environment = {**os.environ, "UNREVOKE_DEFAULTS_DOMAIN": self.domain, "UNREVOKE_SUPPORT_DIR": str(self.support),
                       "UNREVOKE_GUI_PROCESS": self.gui_name, "FAKE_ENGINE_STATE": str(self.state),
                       "FAKE_ENGINE_LOG": str(self.log), "LC_ALL": "en_US.UTF-8"}
        environment.update(env or {})
        return subprocess.run([str(self.cli), *args], capture_output=True, text=True, env=environment, timeout=60)

    def cli_json(self, *args, env=None):
        result = self.cli_run(*args, "--json", env=env)
        try:
            payload = json.loads(result.stdout)
        except ValueError:
            self.fail(f"not JSON (exit {result.returncode}): {result.stdout!r} {result.stderr!r}")
        self.assertEqual(payload.get("ok"), result.returncode == 0, payload)
        return result.returncode, payload

    def engine_calls(self):
        if not self.log.exists():
            return []
        return [json.loads(line) for line in self.log.read_text().splitlines()]

    def writes(self):
        return [c for c in self.engine_calls() if c and c[0] in ("patch", "restore")]

    def pref(self, key):
        result = self.defaults("read", key)
        return result.stdout.strip() if result.returncode == 0 else None

    def gui_process(self):
        name = self.gui_fixture.name
        proc = subprocess.Popen([str(self.gui_fixture)])
        self.addCleanup(proc.wait)
        self.addCleanup(proc.kill)
        for _ in range(50):
            if subprocess.run(["pgrep", "-x", name], capture_output=True).returncode == 0:
                return name
            time.sleep(0.05)
        self.fail("stand-in GUI process did not appear")

    def follower_binary(self):
        cls = type(self)
        if getattr(cls, "follower", None) is None:
            folder = Path(cls.tmp.name).resolve() / "follower"
            folder.mkdir(exist_ok=True)
            (folder / "main.swift").write_text(FOLLOWER)
            sources = [folder / "main.swift"] + [GUI / name for name in ("AppConfiguration.swift", "AppLifecycle.swift",
                                                                         "AppLifecycleUI.swift", "AppLifecycleCLI.swift")]
            built = subprocess.run(["xcrun", "swiftc", "-o", str(folder / "follower"), *map(str, sources)],
                                   capture_output=True, text=True)
            if built.returncode:
                raise RuntimeError("follower compile failed:\n" + built.stderr[-2000:])
            cls.follower = folder / "follower"
        return cls.follower

    def watch_window(self):
        """A running stand-in window on a private channel; returns (process, env that makes the command announce there)."""
        channel = f"io.github.zengtianli.unrevoke.clitest.follow{os.getpid()}x{next(COUNTER)}"
        environment = {**os.environ, "FOLLOW_DOMAIN": self.domain, "APP_LIFECYCLE_FOLLOW_CHANNEL": channel,
                       "APP_LIFECYCLE_SUPPORT_DIR": str(self.work / "follower-support")}
        proc = subprocess.Popen([str(self.follower_binary())], stdout=subprocess.PIPE, text=True, env=environment)
        self.addCleanup(proc.wait)
        self.addCleanup(lambda: proc.poll() is None and proc.kill())
        self.assertEqual(proc.stdout.readline().strip(), "ready")
        return proc, {"APP_LIFECYCLE_FOLLOW_CHANNEL": channel}

    def followed(self, proc):
        out, _ = proc.communicate(timeout=20)
        self.assertEqual(proc.returncode, 0, "the running window was not told about the change")
        return json.loads(out)

    def open_windows(self, real_app=None):
        """The app's launch path, settings window and main window on a private channel and an isolated domain.

        Returns (read, env): read() is what the windows show right now, env makes the command write that domain and
        announce on that channel. `real_app` names a placement and starts the shipped SwiftUI App with it instead."""
        cls = type(self)
        if getattr(cls, "windows", None) is None:
            folder = Path(cls.tmp.name).resolve() / "windows"
            folder.mkdir(exist_ok=True)
            entry = gui("UnrevokeApp.swift")
            self.assertEqual(entry.count("\n@main\n"), 1, "the app entry changed shape — re-pin it")
            (folder / "UnrevokeApp.swift").write_text(entry.replace("\n@main\n", "\n", 1))
            (folder / "FollowWindows.swift").write_text(WINDOWS)
            sources = sorted(p for p in GUI.glob("*.swift") if p.name != "UnrevokeApp.swift")
            built = subprocess.run(["xcrun", "swiftc", "-parse-as-library", "-o", str(folder / "FollowWindows"),
                                    *map(str, sources), str(folder / "UnrevokeApp.swift"), str(folder / "FollowWindows.swift")],
                                   capture_output=True, text=True)
            if built.returncode:
                raise RuntimeError("windows compile failed:\n" + built.stderr[-3000:])
            cls.windows = folder / "FollowWindows"
        suite = f"io.github.zengtianli.unrevoke.accept.follow{os.getpid()}x{next(COUNTER)}"
        fixture = self.work / f"windows{next(COUNTER)}"
        contents = fixture / "FollowWindows.app/Contents"
        (contents / "MacOS").mkdir(parents=True)
        (contents / "Info.plist").write_bytes(plistlib.dumps({"CFBundleIdentifier": suite, "CFBundleExecutable": "FollowWindows",
            "CFBundlePackageType": "APPL", "LSBackgroundOnly" if real_app else "LSUIElement": True}))
        shutil.copy2(cls.windows, contents / "MacOS/FollowWindows")
        # Starting an AppKit process from a bundle registers that bundle with LaunchServices; take the entry out again.
        self.addCleanup(subprocess.run, [LSREGISTER, "-u", str(contents.parent)], capture_output=True)

        def drop():
            subprocess.run(["defaults", "delete", suite], capture_output=True)
            (Path.home() / "Library/Preferences" / f"{suite}.plist").unlink(missing_ok=True)
        self.addCleanup(drop)
        # The window's target, second copy and patch-library cache: all under this case's folder, none existing.
        for key, value in (("weChatPath", fixture / "absent/WeChat.app"), ("secondWeChatPath", fixture / "absent/WeChat2.app"),
                           ("supportDirectory", fixture / "support")):
            subprocess.run(["defaults", "write", suite, key, str(value)], check=True, capture_output=True)
        if real_app:
            subprocess.run(["defaults", "write", suite, "showIn", real_app], check=True, capture_output=True)
        state = fixture / "state.json"
        environment = {k: v for k, v in os.environ.items() if not k.startswith(("APP_LIFECYCLE_", "UNREVOKE_"))}
        environment.update(APP_LIFECYCLE_SUPPORT_DIR=str(fixture / "lifecycle"), APP_LIFECYCLE_CLOUD_DIR=str(fixture / "cloud"),
                           UNREVOKE_LIFECYCLE_SUITE=suite, APP_LIFECYCLE_FOLLOW_CHANNEL=suite,
                           FOLLOW_STATE=str(state), FOLLOW_FIXTURE=str(fixture), **({"FOLLOW_REAL_APP": "1"} if real_app else {}))
        proc = subprocess.Popen([str(contents / "MacOS/FollowWindows")], env=environment,
                                stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
        self.addCleanup(proc.wait)
        self.addCleanup(lambda: proc.poll() is None and proc.kill())

        def read(**expected):
            """What the windows show; with keywords, waits until they show exactly that."""
            deadline, seen = time.monotonic() + 20, None
            while time.monotonic() < deadline:
                if proc.poll() is not None:
                    self.fail(f"the windows process left with {proc.returncode}: {proc.stdout.read()[-2000:]}")
                try:
                    seen = json.loads(state.read_text())
                except (OSError, ValueError):
                    seen = None
                if seen is not None and all(seen[key] == value for key, value in expected.items()):
                    return seen
                time.sleep(0.05)
            self.fail(f"the open windows never showed {expected}; they show {seen}")
        self.close_main_window, self.choose_open_main = (fixture / "close-main").touch, (fixture / "open-main").touch
        return read, {"UNREVOKE_DEFAULTS_DOMAIN": suite, "APP_LIFECYCLE_FOLLOW_CHANNEL": suite}

    def running_second(self):
        """A disposable second copy whose Contents/MacOS/ has a live process — never real WeChat, and not left behind as
        a registered app: starting a process from inside a bundle makes LaunchServices register that bundle
        (com.tencent.xinWeChat2 at a path that is deleted afterwards), so the entry is taken out once the process is gone."""
        fake_app(self.second, "com.tencent.xinWeChat2", build="100")
        binary = self.second / "Contents/MacOS/WeChat"
        binary.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(self.gui_fixture, binary)
        proc = subprocess.Popen([str(binary)])
        self.addCleanup(subprocess.run, [LSREGISTER, "-u", str(self.second)], capture_output=True)  # runs last: after kill and wait
        self.addCleanup(proc.wait)
        self.addCleanup(lambda: proc.poll() is None and proc.kill())
        for _ in range(100):
            if self.cli_json("second")[1]["running"]:
                return proc
            time.sleep(0.05)
        self.fail("stand-in second WeChat did not appear")

    def test_second_another_needs_the_engine_to_say_so(self):
        """Only the plan is run here: a real `open -n` would start the stand-in."""
        for state in ({}, {"multi_instance": "pristine"}):
            self.set_state(overall="protected", **state)
            code, out = self.cli_json("second", "another", "--yes")
            self.assertEqual((code, out["result"]), (65, "refused"), state)
        self.set_state(overall="protected", multi_instance="patched")
        code, out = self.cli_json("second", "another", "--dry-run")
        self.assertEqual((code, out["result"]), (0, "would_open"))
        self.assertIn("open -n -g " + str(self.wechat), out["message"])
        self.assertEqual(self.cli_run("second", "another").returncode, 2)  # both share one chat folder: needs --yes
        one(r'var canOpenAnother: Bool \{ status\?\.multiInstance == "patched" \}', gui("ViewModel.swift"), "gui gate")
        one(r"configuration\.createsNewApplicationInstance = true\s*NSWorkspace\.shared\.openApplication\(at: URL\(fileURLWithPath: Engine\.weChatPath\)", gui("ViewModel.swift"), "gui second instance")

    # help and contract ---------------------------------------------------------
    def test_every_help_exits_zero_with_trailing_newline(self):
        for args in ([], ["--help"], ["patch", "--help"], ["restore", "--help"], ["settings", "--help"],
                     ["settings", "set", "--help"], ["config", "--help"], ["config", "refresh", "--help"],
                     ["versions", "--help"], ["version", "--help"],
                     ["doctor", "--help"], ["versions", "-h"], ["settings", "--json", "--help"],
                     ["second", "--help"], ["second", "make", "--help"], ["shortcuts", "--help"],
                     ["shortcuts", "set", "--help"], ["config", "language", "--help"], ["update", "options", "--help"]):
            result = self.cli_run(*args)
            self.assertEqual(result.returncode, 0, (args, result.stderr))
            self.assertTrue(result.stdout.endswith("\n") and len(result.stdout) > 40, args)
        self.assertIn("用法", self.cli_run("version", "--help").stdout)  # help, not the version line
        self.assertIn("is_main_wechat", self.cli_run("doctor", "--help").stdout)  # our help, not the engine's
        top = self.cli_run("--help").stdout
        for word in ("doctor", "versions", "settings", "config", "patch", "restore", "second", "shortcuts",
                     "update options", "second make --quit-second"):
            self.assertIn(f"unrevoke {word}", top)
        # The shared layer's own lines for the window's 界面语言 row.
        self.assertRegex(top, r"(?m)^  config language +「界面语言」")
        self.assertRegex(top, r"(?m)^  config language set system\|zh-Hans\|en --yes")
        self.assertEqual(self.engine_calls(), [])

    def help_block(self, top, start, end):
        return one(re.escape(start) + r"[^\n]*\n(.*?)\n" + re.escape(end), top, start).group(1)

    def test_shared_manifest_mounts_keep_legacy_entry_points(self):
        code, body = self.cli_json("manifest")
        self.assertEqual((code, body["ok"], body["manifest"]), (0, True, 1))
        mounts = {item["command"]: item for item in body["commands"] if item.get("mounted")}
        self.assertEqual(set(mounts), {"doctor", "versions", "patch", "restore", "settings", "login",
                                       "logs", "config", "second", "shortcuts", "update", "guide", "version"})
        self.assertEqual(mounts["patch"]["kind"], "write")
        self.assertIn({"name": "补齐", "command": "unrevoke patch"}, body["features"])
        self.assertEqual(self.cli_json("--version"), self.cli_json("version"))
        self.assertEqual(self.engine_calls(), [])

    def test_top_help_carries_the_agent_contract(self):
        # Read and write commands, --json shapes, the exit-code table and the window-only list all sit in the top help.
        top = self.cli_run("--help").stdout
        for heading in ("只读（", "写入（", "--json 输出：", "退出码：", "仅在窗口中（", "界面有、命令暂缺："):
            self.assertIn("\n" + heading, top)
        codes = re.findall(r"static let \w+: Int32 = (\d+)", one(r"enum Code \{(.*?)\n\}", SOURCE, "Code").group(1))
        table = self.help_block(top, "退出码：", "\n仅在窗口中")
        self.assertEqual(sorted(int(c) for c in codes), sorted(int(n) for n in re.findall(r"(?m)^  (\d+) ", table)))

        shapes = self.help_block(top, "--json 输出：", "\n退出码：")
        labels = ["doctor", "versions", "settings", "settings set", "config", "config refresh", "patch / restore",
                  "second", "shortcuts", "shortcuts set", "version"]
        starts = {label: one(rf"(?m)^  {re.escape(label)} +(?=[{{引])", shapes, label).start() for label in labels}

        def documented(label):
            later = [s for s in starts.values() if s > starts[label]]
            return set(re.findall(r"[a-z_]+", shapes[starts[label]:min(later, default=len(shapes))]))

        def keys(*args, env=None):
            return set(self.cli_json(*args, env=env)[1]) - {"ok"}

        # Flat objects are pinned exactly; nested ones must not carry a key the help does not name.
        self.assertEqual(keys("settings"), documented("settings") - {"settings"})
        self.assertEqual(keys("version"), documented("version"))
        self.assertEqual(keys("settings", "set", "variant", "silent"), documented("settings set") - {"settings", "set"})
        self.assertLessEqual(keys("doctor"), documented("doctor"))
        self.assertLessEqual(keys("versions"), documented("versions"))
        self.assertLessEqual(keys("config"), documented("config"))
        self.assertLessEqual(keys("patch", "--dry-run"), documented("patch / restore"))
        self.assertLessEqual(keys("restore", "--dry-run"), documented("patch / restore"))
        self.assertEqual(keys("second"), documented("second") - {"second", "dry_run", "result", "message", "exit_code",
                                                                 "command", "engine_exit_code", "engine_output",
                                                                 "quit_second", "quit_requested"})
        self.assertLessEqual(keys("second", "make", "--dry-run"), documented("second"))
        self.assertLessEqual(keys("second", "make", "--quit-second", "--dry-run"), documented("second"))
        self.assertLessEqual(keys("shortcuts"), documented("shortcuts"))
        self.assertLessEqual(keys("shortcuts", "off", "--yes"), documented("shortcuts") | documented("shortcuts set"))
        self.assertLessEqual(keys("shortcuts", "set", "option-cmd-r", "--yes"), documented("shortcuts") | documented("shortcuts set"))
        self.set_state(overall="protected")
        self.assertLessEqual(keys("restore", "--dry-run"), documented("patch / restore"))
        self.assertEqual(self.writes(), [])

    def test_top_help_matches_the_registered_feature_table(self):
        # sop.agent_cli in the product's project.yaml lists every UI feature; the top help has to agree with it:
        # each command's subcommand is listed as a command, each human item is under 仅在窗口中, each missing
        # item is named under 界面有、命令暂缺, and the readback is read-only JSON.
        registry_path = Path(os.environ.get("UNREVOKE_REGISTRY_PATH", str(ROOT / "project.yaml")))
        try:
            import yaml
            registry = (yaml.safe_load(registry_path.read_text(encoding="utf-8")).get("sop") or {}).get("agent_cli")
        except (ImportError, OSError):
            registry = None
        if not registry:
            self.skipTest("sop.agent_cli is not registered on this machine")
        features = registry["features"]
        for feature in features:
            self.assertEqual(len([k for k in ("command", "human", "missing") if feature.get(k)]), 1, feature)
        self.assertEqual(len({f["name"] for f in features}), len(features))
        top = self.cli_run("--help").stdout
        for feature in features:
            if feature.get("command"):
                main, sub = feature["command"].split()[:2]
                self.assertEqual(main, "unrevoke", feature)
                self.assertRegex(top, rf"(?m)^[ \t]*unrevoke {re.escape(sub)}(?![\w-])", feature)
        window = self.help_block(top, "仅在窗口中（", "界面有、命令暂缺：")
        self.assertEqual(sorted(line.split()[0] for line in window.splitlines()),
                         sorted(f["name"] for f in features if f.get("human")))
        pending = self.help_block(top, "界面有、命令暂缺：", "各命令 --help")
        for feature in features:
            if feature.get("missing"):
                self.assertIn(feature["name"].split("（")[0], pending, feature)
        # The readback only reads: JSON on stdout, no engine write, no preference or support-dir change.
        before = self.defaults("export", "-").stdout
        code, payload = self.cli_json(*registry["readback"].split()[1:])
        self.assertEqual((code, payload["ok"]), (0, True))
        self.assertEqual(self.writes(), [])
        self.assertEqual(self.defaults("export", "-").stdout, before)
        self.assertFalse(self.support.exists(), "the readback wrote into the support dir")

    def test_login_calls_only_the_same_bundle_main_program(self):
        program = self.cli.parents[2] / "MacOS/Unrevoke"
        program.parent.mkdir(exist_ok=True)
        write(program, f"#!{sys.executable}\nimport json,sys\nprint(json.dumps({{'ok':True,'argv':sys.argv[1:]}}))\n", 0o755)
        code, value = self.cli_json("login", "on", "--yes", "--dry-run")
        self.assertEqual((code, value["argv"]), (0, ["--login", "on", "--json", "--dry-run", "--yes"]))
        self.assertEqual(self.engine_calls(), [])

    def test_guide_is_answered_by_the_same_bundle_main_program(self):
        program = self.cli.parents[2] / "MacOS/Unrevoke"
        program.parent.mkdir(exist_ok=True)
        write(program, f"#!{sys.executable}\nimport json,sys\nprint(json.dumps({{'ok':True,'argv':sys.argv[1:]}}))\nsys.exit(2 if 'bad' in sys.argv else 0)\n", 0o755)
        self.assertEqual(self.cli_json("guide")[1]["argv"], ["guide", "--json"])
        self.assertEqual(self.cli_json("guide", "status")[1]["argv"], ["guide", "status", "--json"])
        self.assertEqual(self.cli_run("guide", "bad").returncode, 2)   # the program's own exit code comes back
        self.assertIn("帮助菜单", self.cli_run("guide", "--help").stdout)
        self.assertEqual(self.engine_calls(), [])

    def test_main_dispatcher_routes_portable_config_and_update_to_shared_layer(self):
        isolated = {"APP_LIFECYCLE_SUPPORT_DIR": str(self.work / "lifecycle-support")}
        self.defaults("write", "variant", "silent")
        code, value = self.cli_json("config", "status", env=isolated)
        self.assertEqual((code, value["command"], value["has_settings"]), (0, "config status", True))
        # The old patch-library interface retains its own shape and engine-free read.
        self.assertEqual(self.cli_json("config")[1]["source"], "bundled")
        output = self.work / "portable.json"
        code, value = self.cli_json("config", "export", "-o", str(output), env=isolated)
        self.assertEqual((code, value["command"]), (0, "config export"))
        portable = output.read_text()
        self.assertIn("silent", portable)
        self.assertNotIn("weChatPath", portable)
        self.assertNotIn(str(self.wechat), portable)
        # Never read a public feed in a fixture test. A local newer personal
        # release exercises the actual confirmation branch without downloading.
        plist = self.cli.parents[2] / "Info.plist"
        original = plist.read_bytes()
        info = plistlib.loads(original)
        info["AppLifecycleUpdateChannel"] = "personal"
        cloud = self.work / "cloud"
        feed = cloud / "TianliApps/Updates/io.github.zengtianli.unrevoke/personal"
        feed.mkdir(parents=True)
        (feed / "release.json").write_text(json.dumps({"bundle_id": "io.github.zengtianli.unrevoke",
            "channel": "personal", "version": "99.0.0", "build": "999", "filename": "fixture.zip",
            "sha256": "a" * 64, "size_bytes": 123}))
        plist.write_bytes(plistlib.dumps(info))
        isolated["APP_LIFECYCLE_CLOUD_DIR"] = str(cloud)
        try:
            code, value = self.cli_json("update", "install", env=isolated)
            self.assertEqual((code, value.get("error", {}).get("code")), (2, "confirmation_required"), value)
            self.assertEqual(self.cli_run("update", "--help", env=isolated).returncode, 0)
        finally:
            plist.write_bytes(original)
        self.assertEqual(self.engine_calls(), [])

    def test_logs_are_read_only_and_distinguish_missing_and_invalid_records(self):
        code, value = self.cli_json("logs")
        self.assertEqual((code, value["exists"], value["record"]), (0, False, None))
        self.assertFalse(self.support.exists())
        path = self.support / "Logs/last-write.json"
        path.parent.mkdir(parents=True)
        path.write_text(json.dumps({"schemaVersion": 1, "completedAt": "2026-10-08T00:00:00Z", "action": "write",
                                   "succeeded": False, "lastEngineLog": "fixture log", "lastWriteError": "fixture error", "overall": "partial"}))
        path.chmod(0o600)
        before = path.read_bytes(), path.stat().st_mtime_ns
        code, value = self.cli_json("logs")
        self.assertEqual((code, value["record"]["lastEngineLog"]), (0, "fixture log"))
        self.assertEqual((path.read_bytes(), path.stat().st_mtime_ns), before)
        path.write_text("invalid")
        self.assertNotEqual(self.cli_json("logs")[0], 0)
        self.assertEqual(self.engine_calls(), [])

    def test_explicit_quit_dry_run_never_quits_or_writes(self):
        self.set_state(overall="partial", running=True)
        code, value = self.cli_json("patch", "--quit-wechat", "--dry-run")
        self.assertEqual((code, value["result"], value["quit_requested"]), (0, "would_patch", False))
        self.assertEqual(self.writes(), [])
        # A running report without an actual app at the disposable target fails
        # closed; it must not fall back to the user's real WeChat process.
        code, value = self.cli_json("patch", "--quit-wechat")
        self.assertEqual((code, value["reason"]), (75, "wechat_still_running"))
        self.assertEqual(self.writes(), [])

    def test_unknown_input_is_a_usage_error(self):
        for args in (["bogus"], ["patch", "--bogus"], ["settings", "--bogus"], ["config", "extra"],
                     ["patch", "--variant", "loud"], ["settings", "set", "variant", "loud"],
                     ["settings", "set", "auto-repatch", "maybe"], ["settings", "set", "sound", "on"],
                     ["version", "--bogus"], ["version", "extra"], ["doctor", "--bogus"], ["doctor", "extra"],
                     ["versions", "--bogus"], ["patch", "-a"], ["patch", "--app="], ["restore", "-a", "--yes"],
                     ["doctor", "-a", "--json"], ["--json"],
                     ["settings", "--json", "bogus"], ["config", "--dry-run"]):
            self.assertEqual(self.cli_run(*args).returncode, 2, args)
        code, payload = self.cli_json("patch", "--bogus")
        self.assertEqual((code, payload["error"]), (2, "usage"))
        # A value option never swallows the next flag; --json anywhere still gives JSON.
        for args in (("patch", "-a"), ("doctor", "-a"), ("versions", "-c"), ("bogus",)):
            code, payload = self.cli_json(*args)
            self.assertEqual((code, payload["error"]), (2, "usage"), args)
        self.assertEqual(self.engine_calls(), [])
        self.assertEqual(self.writes(), [])

    def test_version_json(self):
        code, payload = self.cli_json("version")
        self.assertEqual((code, payload["version"], payload["build"]), (0, "9.9.9", "99"))
        self.assertEqual(self.cli_run("--version").stdout, "unrevoke 9.9.9 (99)\n")
        self.assertEqual(self.cli_json("--version")[1]["build"], "99")

    # doctor / versions / config / settings reads ------------------------------------
    def test_doctor_json_targets_gui_path_with_active_config(self):
        code, payload = self.cli_json("doctor")
        self.assertEqual((code, payload["overall"], payload["app_path"]), (0, "unprotected", str(self.wechat)))
        self.assertEqual(self.engine_calls()[-1], ["doctor", "--json", "-a", str(self.wechat), "-c", str(self.bundled_config)])
        self.assertEqual((payload["bundle_id"], payload["is_main_wechat"]), ("com.tencent.xinWeChat", True))
        self.assertIn("prose unprotected", self.cli_run("doctor").stdout)
        self.assertEqual(self.engine_calls()[-1], ["doctor", "-a", str(self.wechat), "-c", str(self.bundled_config)])
        custom = self.work / "custom.json"
        custom.write_text(json.dumps(CONFIG))
        self.cli_json("doctor", "-c", str(custom))
        self.assertEqual(self.engine_calls()[-1][-2:], ["-c", str(custom)])

    def test_doctor_json_failure_is_ok_false_with_engine_code(self):
        code, payload = self.cli_json("doctor", "-a", str(self.work / "Missing.app"))
        self.assertEqual((code, payload["error"]), (64, "no_app"))
        self.assertEqual(self.cli_run("doctor", "-a", str(self.work / "Missing.app")).returncode, 64)
        self.set_state(overall="unprotected", doctor_exit=3)
        code, payload = self.cli_json("doctor")
        self.assertEqual((code, payload["error"]), (3, "engine"))
        self.assertIn("engine boom", payload["message"])

    def test_doctor_and_versions_only_look_at_wechat_bundles(self):
        stranger = fake_app(self.work / "Other.app", "io.example.other")
        for command in ("doctor", "versions"):
            code, payload = self.cli_json(command, "-a", str(stranger))
            self.assertEqual((code, payload["error"], payload["bundle_id"]), (65, "not_wechat", "io.example.other"), command)
            self.assertEqual(self.cli_run(command, "-a", str(stranger)).returncode, 65, command)
        self.assertEqual(self.engine_calls(), [])
        # The dual-open copy is still WeChat: checked, but flagged as not the main bundle.
        code, payload = self.cli_json("doctor", "-a", str(self.other))
        self.assertEqual((code, payload["bundle_id"], payload["is_main_wechat"]), (0, "com.tencent.xinWeChat2", False))
        self.assertEqual(self.cli_json("versions", "-a", str(self.other))[1]["bundle_id"], "com.tencent.xinWeChat2")

    def test_versions_json_reads_active_config(self):
        code, payload = self.cli_json("versions")
        self.assertEqual((code, payload["current_build"], payload["known"], payload["supported_count"]), (0, "269627", True, 3))
        self.assertEqual(payload["config"], {"source": "bundled", "path": str(self.bundled_config)})
        code, payload = self.cli_json("versions", "-a", str(self.work / "Missing.app"))
        self.assertEqual((code, payload["error"]), (64, "no_app"))

    def test_config_prefers_parsable_cache_like_gui(self):
        code, payload = self.cli_json("config")
        self.assertEqual((code, payload["source"], payload["entries"]), (0, "bundled", 3))
        self.support.mkdir()
        (self.support / "config.json").write_text("{broken")
        self.assertEqual(self.cli_json("config")[1]["source"], "bundled")
        (self.support / "config.json").write_text(json.dumps(CONFIG + [{"version": "400"}]))
        code, payload = self.cli_json("config")
        self.assertEqual((payload["source"], payload["entries"]), ("cache", 4))
        self.cli_run("doctor", "--json")
        self.assertEqual(self.engine_calls()[-1][-2:], ["-c", str(self.support / "config.json")])

    def test_config_never_lets_an_older_cache_hide_the_bundled_list(self):
        # A list downloaded long ago, then an upgrade that ships more builds, on a Mac that cannot reach the server.
        self.support.mkdir()
        cache, shipped = self.support / "config.json", self.bundled_config.stat().st_mtime
        cache.write_text(json.dumps(CONFIG[:2]))
        self.assertEqual(self.cli_json("config")[1]["source"], "bundled")
        # As many builds: the later file is the corrected one.
        cache.write_text(json.dumps(CONFIG))
        for age, source in ((-60, "bundled"), (60, "cache")):
            os.utime(cache, (shipped + age, shipped + age))
            self.assertEqual(self.cli_json("config")[1]["source"], source)
        # Parsable but not a patch list, or an empty one.
        for text in ("{}", "[]"):
            cache.write_text(text)
            self.assertEqual(self.cli_json("config")[1]["source"], "bundled")

    def test_settings_read_defaults_like_gui(self):
        code, payload = self.cli_json("settings")
        self.assertEqual((payload["variant"], payload["variant_saved"], payload["auto_repatch"],
                          payload["ever_protected"], payload["wechat_path"], payload["gui_running"]),
                         ("keeptip", False, True, False, str(self.wechat), False))
        self.defaults("write", "variant", "bogus")  # the GUI falls back to keeptip for an unknown raw value
        self.assertEqual(self.cli_json("settings")[1]["variant"], "keeptip")

    # settings writes ----------------------------------------------------------------
    def test_settings_set_writes_gui_keys_idempotently(self):
        code, payload = self.cli_json("settings", "set", "variant", "silent")
        self.assertEqual((code, payload["previous"], payload["value"], payload["changed"]), (0, "keeptip", "silent", True))
        self.assertEqual(self.pref("variant"), "silent")
        self.assertFalse(self.cli_json("settings", "set", "variant", "silent")[1]["changed"])
        code, payload = self.cli_json("settings", "set", "auto-repatch", "off")
        self.assertEqual((code, payload["changed"]), (0, True))
        self.assertEqual(self.pref("autoRepatch"), "0")
        self.assertEqual(self.cli_json("settings")[1]["auto_repatch"], False)
        gui = self.gui_process()
        code, payload = self.cli_json("settings", "set", "variant", "keeptip", env={"UNREVOKE_GUI_PROCESS": gui})
        self.assertTrue(payload["gui_running"] and payload["note"])

    def test_settings_set_reaches_the_running_window(self):
        # Before: the value only reached the window on its next launch, and the window's in-memory autoRepatch kept
        # re-patching after `settings set auto-repatch off`. Now the command announces the change like config import.
        proc, channel = self.watch_window()
        code, payload = self.cli_json("settings", "set", "auto-repatch", "off", env=channel)
        self.assertEqual((code, payload["changed"]), (0, True))
        self.assertIs(self.followed(proc)["autoRepatch"], False)
        self.assertIs(payload["notified"], True)
        proc, channel = self.watch_window()
        code, payload = self.cli_json("settings", "set", "variant", "silent", env=channel)
        self.assertEqual(self.followed(proc)["variant"], "silent")
        self.assertEqual((code, payload["notified"]), (0, True))
        # Nothing changed: nothing to announce. A sandbox domain never reaches the real window's channel.
        self.assertIs(self.cli_json("settings", "set", "variant", "silent", env=channel)[1]["notified"], False)
        self.assertIs(self.cli_json("settings", "set", "variant", "keeptip")[1]["notified"], False)
        self.assertNotIn("重开界面", self.cli_run("settings", "--help").stdout)

    def test_shortcuts_read_and_change_the_window_switch_and_binding(self):
        code, value = self.cli_json("shortcuts")
        self.assertEqual((code, value["enabled"], value["choice"], value["binding"], value["key"], value["modifiers"]),
                         (0, True, "cmd-r", "⌘R", "r", ["command"]))
        self.assertEqual([c["id"] for c in value["choices"]], ["cmd-r", "shift-cmd-r", "option-cmd-r"])
        before = self.defaults("export", "-").stdout
        code, value = self.cli_json("shortcuts", "off")
        self.assertEqual((code, value["error"]["code"]), (2, "confirmation_required"))
        self.assertEqual(self.defaults("export", "-").stdout, before)
        # The window's popup choice, stored where AppShortcuts keeps it; the running window is told.
        proc, channel = self.watch_window()
        code, value = self.cli_json("shortcuts", "set", "shift-cmd-r", "--yes", env=channel)
        self.assertEqual((code, value["changed"], value["choice"], value["binding"], value["notified"]),
                         (0, True, "shift-cmd-r", "⇧⌘R", True))
        self.assertEqual(self.followed(proc)["appShortcuts.refresh.binding"], {"key": "r", "modifiers": 1048576 | 131072})
        # Off keeps the binding (as the window does); on brings it back.
        code, value = self.cli_json("shortcuts", "off", "--yes")
        self.assertEqual((code, value["enabled"], value["changed"], value["choice"], value["previous"]["enabled"]),
                         (0, False, True, "shift-cmd-r", True))
        self.assertEqual(self.pref("appShortcuts.refresh.enabled"), "0")
        self.assertFalse(self.cli_json("shortcuts", "off", "--yes")[1]["changed"])
        code, value = self.cli_json("shortcuts", "on", "--yes")
        self.assertEqual((code, value["enabled"], value["binding"]), (0, True, "⇧⌘R"))
        self.assertEqual(self.cli_json("shortcuts", "set", "⌥⌘R", "--yes")[1]["choice"], "option-cmd-r")
        self.assertEqual(self.cli_json("shortcuts", "status")[1]["binding"], "⌥⌘R")
        # A binding the window does not offer, or a bad word, is a usage error with the structured envelope.
        for bad in (["set", "cmd-q", "--yes"], ["set", "--yes"], ["bogus"], ["on", "--bogus", "--yes"], ["status", "extra"]):
            code, value = self.cli_json("shortcuts", *bad)
            self.assertEqual((code, value["error"]["code"]), (2, "usage"), bad)
        self.assertEqual(self.cli_json("shortcuts")[1]["choice"], "option-cmd-r")
        self.assertEqual(self.engine_calls(), [])

    def test_open_windows_change_with_the_command(self):
        # The stand-in follower above proves the notification arrives. This is the rest of the path on the app's own
        # objects: launch delegate → follow → ProductSettings.refresh (the settings window's controls and the ⌘R menu
        # item) → unrevokePreferencesChanged → ContentView → AppModel (what the next patch and auto-repatch use).
        read, env = self.open_windows()
        command, shift = 1048576, 131072
        first = read(settings_window=True, main_window=True)
        self.assertEqual({k: first[k] for k in ("variant_control", "model_variant", "auto_repatch_control", "model_auto_repatch",
                                                "shortcut_enabled_control", "shortcut_choice_control", "menu_key", "menu_modifiers")},
                         {"variant_control": "keeptip", "model_variant": "keeptip", "auto_repatch_control": True,
                          "model_auto_repatch": True, "shortcut_enabled_control": True, "shortcut_choice_control": 0,
                          "menu_key": "r", "menu_modifiers": command})
        self.assertEqual(first["visible_windows"], 0)

        self.assertEqual(self.cli_json("settings", "set", "variant", "silent", env=env)[1]["notified"], True)
        read(variant_control="silent", model_variant="silent")
        self.assertEqual(self.cli_json("settings", "set", "auto-repatch", "off", env=env)[1]["notified"], True)
        read(auto_repatch_control=False, model_auto_repatch=False, variant_control="silent", model_variant="silent")
        self.assertEqual(self.cli_json("shortcuts", "set", "shift-cmd-r", "--yes", env=env)[1]["notified"], True)
        read(shortcut_choice_control=1, menu_key="r", menu_modifiers=command | shift)
        self.assertEqual(self.cli_json("shortcuts", "off", "--yes", env=env)[1]["notified"], True)
        read(shortcut_enabled_control=False, menu_key="")
        # And back: the same windows, still open, take the next round of commands too.
        self.cli_json("shortcuts", "on", "--yes", env=env)
        self.cli_json("settings", "set", "auto-repatch", "on", env=env)
        self.cli_json("settings", "set", "variant", "keeptip", env=env)
        last = read(shortcut_enabled_control=True, menu_key="r", menu_modifiers=command | shift, auto_repatch_control=True,
                    model_auto_repatch=True, variant_control="keeptip", model_variant="keeptip")
        self.assertEqual(last["visible_windows"], 0)
        self.assertEqual(self.engine_calls(), [])

    def test_show_in_reads_and_writes_the_settings_choice(self):
        code, value = self.cli_json("settings")
        self.assertEqual((value["show_in"], value["show_in_saved"]), ("dock", False))   # nobody is moved out of the Dock
        code, value = self.cli_json("settings", "set", "show-in", "menu-bar")
        self.assertEqual((code, value["previous"], value["value"], value["changed"]), (0, "dock", "menu-bar", True))
        self.assertEqual(self.pref("showIn"), "menu-bar")
        self.assertIs(self.cli_json("settings", "set", "show-in", "menu-bar")[1]["changed"], False)
        value = self.cli_json("settings")[1]
        self.assertEqual((value["show_in"], value["show_in_saved"]), ("menu-bar", True))
        for bad in ("menuBar", "nowhere"):
            self.assertEqual(self.cli_json("settings", "set", "show-in", bad)[0], 2, bad)
        self.assertEqual(self.pref("showIn"), "menu-bar")
        self.defaults("write", "showIn", "bogus")
        self.assertEqual(self.cli_json("settings")[1]["show_in"], "dock")

    def test_menu_bar_choice_reaches_the_running_app_and_outlives_its_window(self):
        read, env = self.open_windows()
        read(main_window=True, show_in_control="dock", menu_bar=[], watching=True, reopen_offered=False)
        self.assertIs(self.cli_json("settings", "set", "show-in", "both", env=env)[1]["notified"], True)
        read(show_in_control="both", menu_bar=["insert"], watching=True, reopen_offered=False)
        # The window closes: the checks go on, and they still do what the command line says.
        self.close_main_window()
        read(main_window=False, watching=True)
        self.cli_json("settings", "set", "auto-repatch", "off", env=env)
        read(model_auto_repatch=False, watching=True)
        # Back to the Dock with no window: the icon goes and so do the checks, as before the choice existed.
        self.cli_json("settings", "set", "show-in", "dock", env=env)
        read(show_in_control="dock", menu_bar=["insert", "remove"], watching=False)
        # Menu bar only: the icon is in before the app may leave the Dock. Leaving that mode needs a reopen; until then
        # the icon and the checks stay, so the app is never out of sight.
        self.cli_json("settings", "set", "show-in", "menu-bar", env=env)
        read(show_in_control="menu-bar", menu_bar=["insert", "remove", "insert", "reside"], watching=True, reopen_offered=False)
        self.cli_json("settings", "set", "show-in", "dock", env=env)
        last = read(show_in_control="dock", reopen_offered=True)
        self.assertEqual((last["menu_bar"], last["watching"], last["visible_windows"]), (["insert", "remove", "insert", "reside"], True, 0))
        self.assertEqual(self.engine_calls(), [])

    def test_menu_opens_the_closed_main_window_of_the_shipped_app(self):
        # The SwiftUI scene, its delegate and the one shared model: closing the window leaves the checks running while the
        # icon is there, and the menu brings the same window back. In the Dock only, closing it stops them, as before.
        read, _ = self.open_windows(real_app="menu-bar")
        first = read(main_windows=1, shared_model_watching=True)
        self.assertEqual((first["menu_bar"], first["policy"]), (["insert", "reside"], 2))
        self.close_main_window()
        read(main_windows=0, shared_model_watching=True)
        self.choose_open_main()
        read(main_windows=1, shared_model_watching=True)
        read, _ = self.open_windows(real_app="dock")
        self.assertEqual(read(main_windows=1, shared_model_watching=True)["menu_bar"], [])
        self.close_main_window()
        read(main_windows=0, shared_model_watching=False)

    def test_interface_language_reads_and_sets_the_window_choice(self):
        # Always isolated: a fixture never writes AppleLanguages into the real app's domain.
        isolated = {"APP_LIFECYCLE_SUPPORT_DIR": str(self.work / "lifecycle-support")}
        code, value = self.cli_json("config", "language", env=isolated)
        self.assertEqual((code, value["command"], value["language"], value["app_running"]), (0, "config language", "system", False))
        self.assertEqual([c["id"] for c in value["choices"]], ["system", "zh-Hans", "en"])
        code, value = self.cli_json("config", "language", "set", "en", env=isolated)
        self.assertEqual((code, value["error"]["code"]), (2, "confirmation_required"))
        code, value = self.cli_json("config", "language", "set", "en", "--dry-run", env=isolated)
        self.assertEqual((code, value["would_change"], value["language"]), (0, True, "system"))
        code, value = self.cli_json("config", "language", "set", "en", "--yes", env=isolated)
        self.assertEqual((code, value["changed"], value["language"], value["previous"]), (0, True, "en", "system"))
        self.assertEqual(self.cli_json("config", "language", env=isolated)[1]["language"], "en")
        self.assertEqual(self.cli_json("config", "language", "set", "klingon", "--yes", env=isolated)[0], 2)
        # The patch-library interface keeps its own routes.
        self.assertEqual(self.cli_json("config")[1]["source"], "bundled")
        self.assertEqual(self.engine_calls(), [])

    def test_subcommand_word_may_follow_json_and_dry_run(self):
        code, payload = self.cli_json("settings", "--json", "set", "variant", "silent")
        self.assertEqual((code, payload["changed"]), (0, True))
        self.assertEqual(self.pref("variant"), "silent")
        result = self.cli_run("--json", "settings")
        self.assertEqual((result.returncode, json.loads(result.stdout)["variant"]), (0, "silent"))
        server = Server({"/c": (200, json.dumps(CONFIG).encode())})
        self.addCleanup(server.close)
        code, payload = self.cli_json("config", "--dry-run", "refresh", env={"UNREVOKE_CONFIG_URL": server.url + "/c"})
        self.assertEqual((code, payload["dry_run"], payload["result"]), (0, True, "would_refresh"))
        self.assertFalse((self.support / "config.json").exists())
        self.assertEqual(self.cli_json("--json", "patch", "--dry-run")[1]["result"], "would_patch")
        self.assertEqual(self.writes(), [])

    # patch / restore -------------------------------------------------------------------
    def test_patch_uses_gui_argv_and_records_ever_protected(self):
        code, payload = self.cli_json("patch")
        self.assertEqual((code, payload["result"], payload["variant"], payload["variant_source"]), (0, "patched", "keeptip", "default"))
        self.assertEqual(self.writes(), [["patch", "-a", str(self.wechat), "--variant", "keeptip", "--auto-locate",
                                          "-c", str(self.bundled_config)]])
        self.assertEqual((payload["before"]["overall"], payload["after"]["overall"]), ("unprotected", "protected"))
        self.assertEqual((self.pref("everProtected"), self.pref("lastBuild")), ("1", "269627"))

    def test_patch_variant_comes_from_gui_preference_or_flag(self):
        self.defaults("write", "variant", "silent")
        self.assertEqual(self.cli_json("patch", "--dry-run")[1]["variant_source"], "saved")
        self.assertEqual(self.cli_json("patch", "--dry-run")[1]["command"][5], "silent")
        self.assertEqual(self.cli_json("patch", "--dry-run", "--variant", "keeptip")[1]["command"][5], "keeptip")
        self.assertEqual(self.writes(), [])

    def test_patch_is_idempotent_when_already_protected(self):
        for overall in ("protected", "antiRevokeOnly"):
            self.set_state(overall=overall)
            code, payload = self.cli_json("patch")
            self.assertEqual((code, payload["result"]), (0, "already_protected"))
        self.assertEqual(self.writes(), [])

    def test_patch_refuses_what_the_gui_does_not_offer(self):
        for overall in ("brokenBundle", "mixed", "unsupportedBuild"):
            self.set_state(overall=overall)
            code, payload = self.cli_json("patch")
            self.assertEqual((code, payload["reason"]), (65, "verdict"), overall)
        code, payload = self.cli_json("patch", "-a", str(self.other))
        self.assertEqual((code, payload["reason"]), (65, "not_main_wechat"))
        code, payload = self.cli_json("patch", "-a", str(self.work / "Missing.app"))
        self.assertEqual((code, payload["reason"]), (64, "no_app"))
        self.assertEqual(self.writes(), [])

    def test_patch_never_writes_while_wechat_or_gui_runs(self):
        self.set_state(overall="partial", running=True)
        code, payload = self.cli_json("patch")
        self.assertEqual((code, payload["reason"]), (75, "wechat_running"))
        self.set_state(overall="partial")
        gui = self.gui_process()
        code, payload = self.cli_json("patch", env={"UNREVOKE_GUI_PROCESS": gui})
        self.assertEqual((code, payload["reason"]), (75, "gui_running"))
        # A copy that is not the GUI's target is not the GUI's business.
        copy = fake_app(self.work / "Copy/WeChat.app", "com.tencent.xinWeChat")
        code, payload = self.cli_json("patch", "-a", str(copy), env={"UNREVOKE_GUI_PROCESS": gui})
        self.assertEqual((code, payload["result"], payload["gui_target"]), (0, "patched", False))
        self.assertIsNone(self.pref("everProtected"), "a non-GUI target must not touch the GUI flag")
        self.assertEqual(len(self.writes()), 1)

    def test_admin_path_needs_explicit_sudo_and_is_only_planned_here(self):
        self.set_state(overall="unprotected", writable=False)
        code, payload = self.cli_json("patch")
        self.assertEqual((code, payload["reason"]), (77, "needs_admin"))
        code, payload = self.cli_json("patch", "--sudo", "--dry-run")
        self.assertEqual((code, payload["result"], payload["via"]), (0, "would_patch", "sudo -n"))
        self.assertEqual(payload["command"][:3], ["/usr/bin/sudo", "-n", str(self.cli.parent.parent / "wechattweak")])
        self.assertEqual(self.writes(), [])

    def test_write_lock_is_exclusive(self):
        self.support.mkdir()
        holder = subprocess.Popen([sys.executable, "-c",
                                   "import fcntl,sys,time;f=open(sys.argv[1],'w');fcntl.flock(f,fcntl.LOCK_EX);print('x',flush=True);time.sleep(30)",
                                   str(self.support / ".cli-write.lock")], stdout=subprocess.PIPE, text=True)
        self.addCleanup(holder.stdout.close)
        self.addCleanup(holder.wait)
        self.addCleanup(holder.kill)
        holder.stdout.readline()
        code, payload = self.cli_json("patch")
        self.assertEqual((code, payload["reason"]), (75, "busy"))
        # Copying WeChat while something else is changing it would copy half a write.
        self.assertEqual(self.cli_json("second", "make")[0], 75)
        fake_app(self.second, "com.tencent.xinWeChat2")
        self.assertEqual(self.cli_json("second", "remove", "--yes")[0], 75)
        self.assertTrue(self.second.exists())
        # The gating check is read while holding the lock, so a busy run never even ran doctor.
        self.assertEqual(self.engine_calls(), [])
        # --dry-run writes nothing and does not need the lock.
        self.assertEqual(self.cli_json("patch", "--dry-run")[1]["result"], "would_patch")
        self.assertEqual(self.writes(), [])

    def test_concurrent_writes_do_not_both_pass_the_gate(self):
        self.set_state(overall="unprotected", patch_sleep=3)
        first = subprocess.Popen([str(self.cli), "patch", "--json"], stdout=subprocess.PIPE, text=True,
                                 env={**os.environ, "UNREVOKE_DEFAULTS_DOMAIN": self.domain,
                                      "UNREVOKE_SUPPORT_DIR": str(self.support), "UNREVOKE_GUI_PROCESS": self.gui_name,
                                      "FAKE_ENGINE_STATE": str(self.state), "FAKE_ENGINE_LOG": str(self.log)})
        self.addCleanup(first.stdout.close)
        self.addCleanup(first.wait)
        for _ in range(200):
            if self.writes():
                break
            time.sleep(0.02)
        self.assertEqual(len(self.writes()), 1, "first patch did not start")
        doctors_before = sum(1 for c in self.engine_calls() if c[0] == "doctor")
        code, payload = self.cli_json("patch")
        self.assertEqual((code, payload["reason"]), (75, "busy"))
        self.assertEqual(sum(1 for c in self.engine_calls() if c[0] == "doctor"), doctors_before)
        self.assertEqual(json.loads(first.communicate(timeout=30)[0])["result"], "patched")
        # After the first write the gate sees the new verdict: nothing left to do.
        self.assertEqual(self.cli_json("patch")[1]["result"], "already_protected")
        self.assertEqual(len(self.writes()), 1)

    def test_patch_failure_classification(self):
        self.set_state(overall="unprotected", patch_exit=1,
                       patch_output='Error: "wechat.dylib" couldn’t be saved because you don’t have permission.')
        code, payload = self.cli_json("patch")
        self.assertEqual((code, payload["reason"]), (77, "permission_denied"))
        self.assertIsNone(self.pref("everProtected"))
        self.set_state(overall="unprotected", patch_exit=1, patch_output="boom")
        self.assertEqual(self.cli_json("patch")[1]["reason"], "engine_failed")
        self.set_state(overall="unprotected", after_patch="partial")
        code, payload = self.cli_json("patch")
        self.assertEqual((code, payload["reason"]), (1, "not_protected_after_write"))

    def test_second_wechat_status_make_update_remove(self):
        code, payload = self.cli_json("second")
        self.assertEqual((code, payload["exists"], payload["path"], payload["bundle_id"]),
                         (0, False, str(self.second), "com.tencent.xinWeChat2"))
        clone = ["clone", "-a", str(self.wechat), "--to", str(self.second), "--bundle-id", "com.tencent.xinWeChat2",
                 "-c", str(self.bundled_config)]
        code, payload = self.cli_json("second", "make", "--dry-run")
        self.assertEqual((code, payload["result"], payload["command"][1:]), (0, "would_create", clone))
        self.assertFalse(self.second.exists())
        code, payload = self.cli_json("second", "make")
        self.assertEqual((code, payload["result"], payload["exists"], payload["outdated"]), (0, "created", True, False))
        self.assertEqual([c for c in self.engine_calls() if c[0] == "clone"], [clone])
        # WeChat was updated: the copy is reported as outdated and `make` rebuilds it.
        fake_app(self.second, "com.tencent.xinWeChat2", build="100")
        self.assertTrue(self.cli_json("second", "status")[1]["outdated"])
        code, payload = self.cli_json("second", "make")
        self.assertEqual((code, payload["result"], payload["build"], payload["outdated"]), (0, "updated", "269627", False))
        # remove needs --yes; the copy goes to the Trash, not away for good.
        self.assertEqual(self.cli_run("second", "remove", "--json").returncode, 2)
        self.assertTrue(self.second.exists())
        code, payload = self.cli_json("second", "remove", "--yes")
        self.assertEqual((code, payload["result"], payload["exists"]), (0, "removed", False))
        self.assertFalse(self.second.exists())
        self.assertEqual(self.cli_json("second", "remove", "--yes")[1]["result"], "absent")

    def test_second_wechat_refusals_leave_things_alone(self):
        # The engine refuses (unsupported build, foreign bundle in the way): failure is reported, nothing is created.
        self.set_state(overall="unsupportedBuild", clone_exit=1, clone_output="Cannot make a copy that would last")
        code, payload = self.cli_json("second", "make")
        self.assertEqual((code, payload["result"], payload["exists"]), (1, "failed", False))
        self.assertIn("would last", payload["message"])
        # Something else at that path is not "our copy": status says absent and remove does not touch it.
        fake_app(self.second, "com.example.other")
        self.assertFalse(self.cli_json("second")[1]["exists"])
        self.assertEqual(self.cli_json("second", "remove", "--yes")[1]["result"], "absent")
        self.assertTrue(self.second.exists())
        self.assertEqual(self.cli_json("second", "open")[0], 65)
        self.assertEqual(self.cli_run("second", "bogus", "--json").returncode, 2)

    def test_second_quit_needs_the_flag_and_yes_and_never_kills(self):
        proc = self.running_second()
        code, payload = self.cli_json("second", "make")
        self.assertEqual((code, payload["result"]), (75, "refused"))
        self.assertIn("--quit-second", payload["message"])
        self.assertEqual(self.cli_json("second", "make", "--quit-second")[0], 2)  # quitting needs --yes as well
        code, payload = self.cli_json("second", "make", "--quit-second", "--dry-run")
        self.assertEqual((code, payload["result"], payload["quit_second"], payload["quit_requested"]),
                         (0, "would_update", True, False))
        # The fixture is a process under that Contents/MacOS/, not an app there: the request finds nothing to ask,
        # so the command fails closed — it never kills a process and never writes.
        code, payload = self.cli_json("second", "make", "--quit-second", "--yes")
        self.assertEqual((code, payload["result"], payload["quit_requested"], payload["running"]), (75, "refused", True, True))
        self.assertIsNone(proc.poll())
        code, payload = self.cli_json("second", "remove", "--yes", "--quit-second", "--dry-run")
        self.assertEqual((code, payload["result"], payload["quit_requested"]), (0, "would_remove", False))
        self.assertEqual(self.cli_json("second", "remove", "--yes")[0], 75)
        self.assertEqual(self.cli_json("second", "remove", "--yes", "--quit-second")[0], 75)
        self.assertTrue(self.second.exists())
        self.assertIsNone(proc.poll())
        self.assertEqual(self.cli_run("second", "open", "--quit-second", "--json").returncode, 2)
        self.assertEqual([c for c in self.engine_calls() if c[0] == "clone"], [])

    def test_restore_needs_yes_and_flips_the_gui_flag(self):
        self.set_state(overall="protected")
        self.defaults("write", "everProtected", "-bool", "true")
        code, payload = self.cli_json("restore")
        self.assertEqual((code, payload["reason"]), (2, "confirmation_required"))
        self.assertEqual(self.cli_json("restore", "--dry-run")[1]["result"], "would_restore")
        self.assertEqual(self.writes(), [])
        code, payload = self.cli_json("restore", "--yes")
        self.assertEqual((code, payload["result"]), (0, "restored"))
        self.assertEqual(self.writes(), [["restore", "-a", str(self.wechat), "-c", str(self.bundled_config)]])
        self.assertEqual(self.pref("everProtected"), "0")
        code, payload = self.cli_json("restore", "--yes")
        self.assertEqual((code, payload["result"]), (0, "already_stock"))
        self.set_state(overall="mixed")
        self.assertEqual(self.cli_json("restore", "--yes")[0], 65)

    def test_failed_restore_puts_the_gui_flag_back(self):
        self.set_state(overall="protected", restore_exit=1, restore_output="Operation not permitted")
        self.defaults("write", "everProtected", "-bool", "true")
        code, payload = self.cli_json("restore", "--yes")
        self.assertEqual((code, payload["reason"]), (77, "permission_denied"))
        self.assertEqual(self.pref("everProtected"), "1")

    def test_partial_restore_does_not_put_the_gui_flag_back(self):
        # The anti-revoke bytes are gone, only the update block is left: automatic reapply must stay off.
        self.set_state(overall="protected", after_restore="partial")
        self.defaults("write", "everProtected", "-bool", "true")
        code, payload = self.cli_json("restore", "--yes")
        self.assertEqual((code, payload["reason"]), (1, "not_restored_after_write"))
        self.assertEqual(self.pref("everProtected"), "0")

    # config refresh ---------------------------------------------------------------------
    def test_config_refresh_is_fail_closed_like_gui(self):
        bigger = json.dumps(CONFIG + [{"version": "400"}]).encode()
        server = Server({"/more": (200, bigger), "/fewer": (200, json.dumps(CONFIG[:1]).encode()),
                         "/broken": (200, b"<html>login</html>"), "/empty": (200, b"[]"), "/gone": (404, b"x")})
        self.addCleanup(server.close)
        cache = self.support / "config.json"
        for route, reason in (("/fewer", "rejected"), ("/broken", "rejected"), ("/empty", "rejected"), ("/gone", "rejected")):
            code, payload = self.cli_json("config", "refresh", env={"UNREVOKE_CONFIG_URL": server.url + route})
            self.assertEqual((code, payload["result"]), (1, reason), route)
            self.assertFalse(cache.exists(), route)
        code, payload = self.cli_json("config", "refresh", "--dry-run", env={"UNREVOKE_CONFIG_URL": server.url + "/more"})
        self.assertEqual((code, payload["result"]), (0, "would_update"))
        self.assertFalse(cache.exists())
        code, payload = self.cli_json("config", "refresh", env={"UNREVOKE_CONFIG_URL": server.url + "/more"})
        self.assertEqual((code, payload["result"], payload["previous_entries"], payload["incoming_entries"]), (0, "updated", 3, 4))
        self.assertEqual(cache.read_bytes(), bigger)
        self.assertEqual(payload["doctor"]["config_known"], True)
        self.assertEqual(self.cli_json("config", "refresh", env={"UNREVOKE_CONFIG_URL": server.url + "/more"})[1]["result"], "unchanged")
        code, payload = self.cli_json("config", "refresh", env={"UNREVOKE_CONFIG_URL": "http://127.0.0.1:9/none"})
        self.assertEqual((code, payload["result"]), (1, "failed"))
        # The bundled list is in use (as long, but newer) and differs: the server's copy, which the older cache happens
        # to equal, still has to become the one in use.
        self.addCleanup(self.bundled_config.write_text, self.bundled_config.read_text())
        self.bundled_config.write_text(json.dumps(CONFIG + [{"version": "401"}]))
        os.utime(cache, (1, 1))
        self.assertEqual(self.cli_json("config")[1]["source"], "bundled")
        self.assertEqual(self.cli_json("config", "refresh", env={"UNREVOKE_CONFIG_URL": server.url + "/more"})[1]["result"], "refreshed")
        self.assertEqual(self.cli_json("config")[1]["source"], "cache")


if __name__ == "__main__":
    unittest.main()
