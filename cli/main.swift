// unrevoke — WeChatUnrevoke.app 内的命令行（Contents/Resources/bin/unrevoke）。界面给人用，命令行给 Agent 用。
//
// 与界面共用同一个引擎、同一份补丁库、同一个偏好域；判决只由引擎算，这里不重算：
//   unrevoke doctor|versions   → Contents/Resources/wechattweak（GUI 用的同一个引擎）
//   unrevoke patch|restore     → 同一个引擎、与 GUI Engine.patch/restore 相同的参数；前提（按判决给按钮、
//                                微信没在跑、要不要管理员）照 GUI 的规则把门，写完照 GUI 重新体检、记偏好
//   unrevoke settings|config   → GUI 的偏好域与补丁库缓存（同键名、同缺省值、同 fail-closed 规则）
// 与 GUI 源码（~/Apps/unrevoke/Sources/Engine.swift、ViewModel.swift、ContentView.swift）的对应由
// tests/test_dispatcher.py 钉住：参数、键名、补丁库规则或按钮门槛一边改了另一边没跟，测试就失败。
// 由 build.sh 编译进包（与 GUI 共用 Sources/ 里的生命周期与写入记录源码）。
import AppKit
import Darwin
import Foundation

let fm = FileManager.default
let env = ProcessInfo.processInfo.environment

/// 退出码（README「命令行」一节同表）。
enum Code {
    static let ok: Int32 = 0
    static let failed: Int32 = 1
    static let usage: Int32 = 2
    static let noApp: Int32 = 64        // -a 路径不存在（与引擎同码）
    static let refused: Int32 = 65      // 当前判决或目标不允许（界面此时也不给这个按钮）
    static let unavailable: Int32 = 69  // 包内缺件
    static let busy: Int32 = 75         // 微信或界面正在运行、另一个写入在进行
    static let permission: Int32 = 77   // 需要管理员，或 macOS 拒绝修改
}

func nonEmpty(_ value: String?) -> String? {
    guard let value, !value.isEmpty else { return nil }
    return value
}

func warn(_ message: String) {
    FileHandle.standardError.write((message + "\n").data(using: .utf8)!)
}

func die(_ message: String, _ code: Int32 = Code.usage) -> Never {
    warn(message)
    exit(code)
}

/// 真实可执行路径（跟随 ~/.local/bin 的软链），据此找同包资源。
func executablePath() -> String {
    var size: UInt32 = 0
    _NSGetExecutablePath(nil, &size)
    var buffer = [CChar](repeating: 0, count: Int(size))
    guard _NSGetExecutablePath(&buffer, &size) == 0, let real = realpath(buffer, nil) else {
        die("unrevoke: 无法确定自身位置")
    }
    defer { free(real) }
    return String(cString: real)
}

let resources = ((executablePath() as NSString).deletingLastPathComponent as NSString).deletingLastPathComponent
let contents = (resources as NSString).deletingLastPathComponent
let engine = resources + "/wechattweak"
let home = NSHomeDirectory()

func isExecutable(_ path: String) -> Bool { fm.isExecutableFile(atPath: path) }

// MARK: - 子进程

final class Box<T>: @unchecked Sendable {
    var value: T
    init(_ value: T) { self.value = value }
}

struct RunResult {
    var code: Int32
    var out: String
    var err: String
    var timedOut = false
    var combined: String { [out, err].filter { !$0.isEmpty }.joined(separator: "\n") }
}

/// 起子进程并同时读 stdout/stderr（任一边超过管道缓冲都不会卡死）；stdin 接空，`sudo -n` 永远不会等输入。
func run(_ launch: String, _ args: [String], timeout: TimeInterval? = nil,
         environment: [String: String]? = nil) -> RunResult {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: launch)
    process.arguments = args
    if let environment { process.environment = environment }
    let outPipe = Pipe(), errPipe = Pipe()
    process.standardOutput = outPipe
    process.standardError = errPipe
    process.standardInput = FileHandle.nullDevice
    do { try process.run() } catch {
        return RunResult(code: 127, out: "", err: error.localizedDescription)
    }
    let out = Box(Data()), err = Box(Data()), timedOut = Box(false)
    let group = DispatchGroup()
    group.enter()
    DispatchQueue.global().async { out.value = outPipe.fileHandleForReading.readDataToEndOfFile(); group.leave() }
    group.enter()
    DispatchQueue.global().async { err.value = errPipe.fileHandleForReading.readDataToEndOfFile(); group.leave() }
    if let timeout {
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
            if process.isRunning { timedOut.value = true; process.terminate() }
        }
    }
    process.waitUntilExit()
    group.wait()
    return RunResult(code: process.terminationStatus, out: String(decoding: out.value, as: UTF8.self),
                     err: String(decoding: err.value, as: UTF8.self), timedOut: timedOut.value)
}

/// 运行并取 stdout（只读探测用）。
func capture(_ launch: String, _ args: [String]) -> (Int32, String) {
    let result = run(launch, args)
    return (result.code, result.out)
}

func tail(_ text: String, lines: Int) -> String {
    let all = text.split(separator: "\n", omittingEmptySubsequences: false)
    return all.suffix(lines).joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
}

/// 用 argv 替换本进程（doctor、versions 的非 JSON 输出原样交给引擎）。
func replace(with program: String, _ args: [String]) -> Never {
    let argv = ([program] + args).map { strdup($0) } + [nil]
    execv(program, argv)
    die("unrevoke: 无法执行 \(program)：\(String(cString: strerror(errno)))", 126)
}

// MARK: - 输出与参数

func jsonText(_ object: Any) -> String {
    let options: JSONSerialization.WritingOptions = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    guard JSONSerialization.isValidJSONObject(object),
          let data = try? JSONSerialization.data(withJSONObject: object, options: options) else {
        return #"{"ok" : false, "error" : "json_encoding"}"#
    }
    return String(decoding: data, as: UTF8.self)
}

func emit(_ object: [String: Any]) { print(jsonText(object)) }

func iso(_ date: Date?) -> Any {
    guard let date else { return NSNull() }
    let formatter = ISO8601DateFormatter()
    formatter.timeZone = .current
    return formatter.string(from: date)
}

/// structured：新命令（shortcuts）按约定给 {"ok": false, "error": {"code", "message"}}；老命令保持原有的扁平形状。
func usageError(_ message: String, json: Bool, help: String, structured: Bool = false) -> Never {
    if json {
        emit(structured ? ["ok": false, "error": ["code": "usage", "message": message], "exit_code": Int(Code.usage)]
                        : ["ok": false, "error": "usage", "message": message, "exit_code": Int(Code.usage)])
    } else {
        warn("unrevoke: " + message + "\n\n" + help)
    }
    exit(Code.usage)
}

struct Parsed {
    var flags: Set<String> = []
    var values: [String: String] = [:]
    var positionals: [String] = []
    var json: Bool { flags.contains("--json") }
}

/// 只认列出的开关（flags）与带值选项（options：写法 → 规范名），`--` 之后都算位置参数；其余一律按
/// 用法错误退出 2。以前未知参数会被悄悄忽略，Agent 会以为拼错的开关已经生效。
func parse(_ args: [String], flags known: Set<String>, options: [String: String] = [:],
           positionals limit: Int = 0, help: String, structured: Bool = false) -> Parsed {
    let json = args.contains("--json")
    var parsed = Parsed()
    var index = 0
    var onlyPositionals = false
    while index < args.count {
        let arg = args[index]
        index += 1
        if onlyPositionals || !arg.hasPrefix("-") || arg == "-" {
            parsed.positionals.append(arg)
            continue
        }
        if arg == "--" { onlyPositionals = true; continue }
        if arg == "-h" || arg == "--help" { print(help); exit(Code.ok) }
        if known.contains(arg) { parsed.flags.insert(arg); continue }
        var name = arg
        var inline: String?
        if arg.hasPrefix("--"), let equals = arg.firstIndex(of: "=") {
            name = String(arg[..<equals])
            inline = String(arg[arg.index(after: equals)...])
        }
        guard let canonical = options[name] else { usageError("未知参数 \(arg)", json: json, help: help, structured: structured) }
        // 取值不能空，也不能是下一个开关：`patch -a --json` 以前把 "--json" 当成了路径（以 64 退出、不出 JSON）。
        // 真要以 - 开头的取值写成 --app=<值>。
        let value = inline ?? (index < args.count ? args[index] : nil)
        guard let value, !value.isEmpty, inline != nil || !value.hasPrefix("-") || value == "-" else {
            usageError("\(name) 缺少取值", json: json, help: help, structured: structured)
        }
        if inline == nil { index += 1 }
        parsed.values[canonical] = value
    }
    if parsed.positionals.count > limit {
        let extra = parsed.positionals.dropFirst(limit).joined(separator: " ")
        usageError("多余的参数：\(extra)", json: json, help: help, structured: structured)
    }
    return parsed
}

/// 子命令词可以跟在 --json / --dry-run 之后（`settings --json set …`、`config --json refresh`、
/// `unrevoke --json doctor`）：跳过开头这两个开关找第一个词，找到就把它从参数里拿出、其余参数保持原顺序；
/// 先碰到别的开关（-a、--help、--）就不找，交给各命令自己的 parse。
let hoistable: Set<String> = ["--json", "--dry-run"]

func subcommand(_ args: [String]) -> (word: String, rest: [String])? {
    for (index, arg) in args.enumerated() {
        if hoistable.contains(arg) { continue }
        guard !arg.hasPrefix("-") else { return nil }
        var rest = args
        rest.remove(at: index)
        return (arg, rest)
    }
    return nil
}

func canonical(_ path: String) -> String {
    let expanded = (path as NSString).expandingTildeInPath
    let absolute = expanded.hasPrefix("/") ? expanded : fm.currentDirectoryPath + "/" + expanded
    let standardized = (absolute as NSString).standardizingPath
    guard let real = realpath(standardized, nil) else { return standardized }
    defer { free(real) }
    return String(cString: real)
}

// MARK: - 与界面共用的偏好、目标与补丁库

let guiDomain = "io.github.zengtianli.unrevoke"
/// 测试用沙盒偏好域；生产不设，读写的就是界面那一份。
let prefsDomain = nonEmpty(env["UNREVOKE_DEFAULTS_DOMAIN"]) ?? guiDomain
let wechatBundleID = "com.tencent.xinWeChat"
let defaultWeChatPath = "/Applications/WeChat.app"
let remoteConfigURL = "https://raw.githubusercontent.com/zengtianli/WeChatTweak/refs/heads/master/config.json"
/// 补丁库缓存目录（与 GUI Engine.supportDirectory 同为 Application Support/Unrevoke）；测试用 UNREVOKE_SUPPORT_DIR 换到沙盒。
let supportDir = nonEmpty(env["UNREVOKE_SUPPORT_DIR"]) ?? home + "/Library/Application Support/Unrevoke"
let cachedConfig = supportDir + "/config.json"
let bundledConfig = resources + "/config.json"
/// 界面主程序的进程名（Contents/MacOS/Unrevoke）；测试用 UNREVOKE_GUI_PROCESS 换成替身进程名。
let guiProcessName = nonEmpty(env["UNREVOKE_GUI_PROCESS"]) ?? "Unrevoke"

/// 与 AppModel.Keys、Engine.weChatPath 同名。
enum Key {
    static let variant = "variant"
    static let autoRepatch = "autoRepatch"
    static let everProtected = "everProtected"
    static let lastBuild = "lastBuild"
    static let weChatPath = "weChatPath"
    static let showIn = "showIn"
}

/// 与 AppPlacement 的 rawValue 同名同序；dock 是缺省。
let placements = ["dock", "menu-bar", "both"]

/// PatchVariant 的 rawValue；keeptip 是界面缺省（引擎自己的缺省是 silent，所以调用引擎时总是显式传）。
let variants = ["keeptip", "silent"]

/// 只读已存的偏好（同 `defaults read`），不混入命令行参数域。
func savedPrefs() -> [String: Any] {
    UserDefaults.standard.persistentDomain(forName: prefsDomain) ?? [:]
}

var suite: UserDefaults?
func setPref(_ value: Any?, _ key: String) {
    if suite == nil { suite = UserDefaults(suiteName: prefsDomain) }
    guard let defaults = suite else { die("unrevoke: 写不了偏好域 \(prefsDomain)", Code.failed) }
    if let value { defaults.set(value, forKey: key) } else { defaults.removeObject(forKey: key) }
    defaults.synchronize()
}

func preferences() -> UserDefaults {
    if suite == nil { suite = UserDefaults(suiteName: prefsDomain) }
    guard let defaults = suite else { die("unrevoke: 写不了偏好域 \(prefsDomain)", Code.failed) }
    return defaults
}

/// 共享层 config import 用的同一条「配置变了」分布式通知（AppLifecycleCLI.notify 的名字；tests/test_dispatcher.py 钉住）。
/// 开着的界面由 AppLifecycleCLI.follow 收到后跑 configuration.onChange：ProductSettings.refresh 重读设置窗的开关与快捷键菜单，
/// 再发 unrevokePreferencesChanged 让 AppModel.reloadPortablePreferences 改用新的防撤回方式与自动重打。
let followNotificationPrefix = "cyou.tianli.lifecycle.configuration-changed."

/// 告诉开着的界面偏好变了；返回是否发出。只在写的是界面那一份偏好域时发到界面的频道（包名）；测试的沙盒偏好域
/// 只在显式给了 APP_LIFECYCLE_FOLLOW_CHANNEL 时发到那个私有频道，绝不打扰本机真在运行的界面。
func announceToGUI() -> Bool {
    let channel: String
    if let explicit = nonEmpty(env["APP_LIFECYCLE_FOLLOW_CHANNEL"]) {
        channel = explicit
    } else if prefsDomain == guiDomain, env["APP_LIFECYCLE_SUPPORT_DIR"] == nil {
        channel = guiDomain
    } else {
        return false
    }
    DistributedNotificationCenter.default().postNotificationName(Notification.Name(followNotificationPrefix + channel),
                                                                 object: nil, userInfo: nil, deliverImmediately: true)
    return true
}

/// 界面管理的那份微信：偏好 weChatPath（界面的测试接缝），否则 /Applications/WeChat.app。
func guiTarget() -> String { savedPrefs()[Key.weChatPath] as? String ?? defaultWeChatPath }

func guiRunning() -> Bool { run("/usr/bin/pgrep", ["-x", guiProcessName]).code == 0 }

struct ConfigFile {
    let path: String
    let exists: Bool
    let parses: Bool
    let entries: [[String: Any]]?
    let modified: Date?
}

func inspectConfig(_ path: String) -> ConfigFile {
    guard let data = fm.contents(atPath: path) else {
        return ConfigFile(path: path, exists: fm.fileExists(atPath: path), parses: false, entries: nil, modified: nil)
    }
    let object = try? JSONSerialization.jsonObject(with: data)
    let modified = (try? fm.attributesOfItem(atPath: path))?[.modificationDate] as? Date
    return ConfigFile(path: path, exists: true, parses: object != nil, entries: object as? [[String: Any]],
                      modified: modified)
}

/// 与 GUI Engine.activeConfigURL 相同：缓存是补丁库、而且不比随包那份旧（先比条目数，一样多再比修改时间）
/// 就用缓存，否则用随包的那份。
func activeConfig() -> (source: String, file: ConfigFile)? {
    let cache = inspectConfig(cachedConfig), bundled = inspectConfig(bundledConfig)
    func age(_ file: ConfigFile) -> (Int, Date) { (file.entries?.count ?? 0, file.modified ?? .distantPast) }
    if age(cache).0 > 0, age(cache) >= age(bundled) { return ("cache", cache) }
    return bundled.exists ? ("bundled", bundled) : nil
}

func configArgs(_ args: [String]) -> [String] {
    if args.contains(where: { $0 == "-c" || $0 == "--config" || $0.hasPrefix("--config=") }) { return [] }
    guard let active = activeConfig() else { return [] }
    return ["-c", active.file.path]
}

// MARK: - 引擎（与 GUI 同一份）

func engineEnvironment() -> [String: String] {
    var copy = env
    copy["PATH"] = "/usr/bin:/bin:/usr/sbin:/sbin:" + (env["PATH"] ?? "")
    return copy
}

func requireEngine(json: Bool) {
    guard !isExecutable(engine) else { return }
    let message = "包内缺少引擎 wechattweak，请重新安装 WeChatUnrevoke"
    if json { emit(["ok": false, "error": "engine_missing", "message": message, "exit_code": Int(Code.unavailable)]) }
    die("unrevoke: " + message, Code.unavailable)
}

/// 引擎 `doctor --json`（GUI 解码的同一份契约）；判决只在引擎里算。
func doctorStatus(_ app: String) -> (status: [String: Any]?, code: Int32, error: String) {
    let result = run(engine, ["doctor", "-a", app, "--json"] + configArgs([]), timeout: 60,
                     environment: engineEnvironment())
    if result.timedOut { return (nil, Code.failed, "引擎体检 60 秒没跑完") }
    guard result.code == 0 else {
        return (nil, result.code, result.combined.trimmingCharacters(in: .whitespacesAndNewlines))
    }
    guard let object = try? JSONSerialization.jsonObject(with: Data(result.out.utf8)) as? [String: Any],
          object["overall"] is String else {
        return (nil, Code.failed, "读不懂引擎输出：" + String(result.out.prefix(300)))
    }
    return (object, Code.ok, "")
}

let targetOptions = ["-a": "--app", "--app": "--app", "-c": "--config", "--config": "--config"]

/// doctor / versions 的目标：先核存在，再读 Info.plist 的包名。引擎对任何 .app 都照判（别的 App 多半判成
/// brokenBundle），那个判决对 Agent 是误导，所以包名存在且不以 com.tencent.xinWeChat 开头时以 65 拒绝；
/// 主微信与双开副本（com.tencent.xinWeChat2 等）照常体检，读不到包名（坏包）也照常交给引擎诊断。
func readTarget(_ given: String?, command: String, json: Bool) -> (path: String, bundleID: String?) {
    let app = canonical(given ?? guiTarget())
    func refuse(_ code: Int32, _ error: String, _ message: String, _ extra: [String: Any] = [:]) -> Never {
        if json {
            emit(["ok": false, "error": error, "app_path": app, "message": message, "exit_code": Int(code)]
                .merging(extra) { $1 })
        } else {
            warn("unrevoke \(command)：" + message)
        }
        exit(code)
    }
    guard fm.fileExists(atPath: app) else { refuse(Code.noApp, "no_app", "找不到 \(app)") }
    let bundleID = NSDictionary(contentsOfFile: app + "/Contents/Info.plist")?["CFBundleIdentifier"] as? String
    if let bundleID, !bundleID.hasPrefix(wechatBundleID) {
        refuse(Code.refused, "not_wechat",
               "\(app) 的包名是 \(bundleID)，不是微信（\(wechatBundleID)*）：引擎会照判，但结论没有意义",
               ["bundle_id": bundleID])
    }
    return (app, bundleID)
}

func engineConfig(_ parsed: Parsed) -> [String] {
    parsed.values["--config"].map { ["-c", $0] } ?? configArgs([])
}

let doctorHelp = """
unrevoke doctor — 体检微信（只读，= 界面的状态卡与详情；「重新检查」还会下载补丁库，要一样就先跑 unrevoke config refresh）

用法：unrevoke doctor [-a <WeChat.app>] [-c <config.json>] [--json]

  -a, --app <路径>      目标微信；缺省与界面相同（偏好 weChatPath，否则 /Applications/WeChat.app）
  -c, --config <文件>   换一份补丁库（本地路径或 URL）；缺省与界面相同（联网缓存不比随包旧就用它，否则随包）
  --json               输出引擎的体检对象（overall 是唯一判决），另加 ok、bundle_id、is_main_wechat
只体检包名以 com.tencent.xinWeChat 开头的包（主微信与双开副本），别的 App 以 65 拒绝；路径不存在以 64 退出。
不加 --json 时原样输出引擎的文字报告。
"""

/// doctor：不写 -a 时与界面看同一份微信。--json 时在引擎的对象上加 ok、bundle_id、is_main_wechat；
/// 引擎失败给 {"ok": false} 并沿用它的退出码。
func doctorCommand(_ args: [String]) -> Never {
    let parsed = parse(args, flags: ["--json"], options: targetOptions, help: doctorHelp)
    let json = parsed.json
    requireEngine(json: json)
    let target = readTarget(parsed.values["--app"], command: "doctor", json: json)
    let engineArgs = ["doctor"] + (json ? ["--json"] : []) + ["-a", target.path] + engineConfig(parsed)
    guard json else { replace(with: engine, engineArgs) }
    let result = run(engine, engineArgs, timeout: 60, environment: engineEnvironment())
    if result.code == 0, !result.timedOut,
       var object = try? JSONSerialization.jsonObject(with: Data(result.out.utf8)) as? [String: Any],
       object["overall"] is String {
        object["ok"] = true
        object["bundle_id"] = target.bundleID ?? NSNull()
        object["is_main_wechat"] = target.bundleID == wechatBundleID
        emit(object)
        exit(Code.ok)
    }
    let code = result.timedOut || result.code == 0 ? Code.failed : result.code
    emit(["ok": false, "error": result.timedOut ? "timeout" : "engine", "app_path": target.path,
          "message": result.combined.trimmingCharacters(in: .whitespacesAndNewlines), "exit_code": Int(code)])
    exit(code)
}

let versionsHelp = """
unrevoke versions — 微信当前版本与补丁库支持的版本

用法：unrevoke versions [-a <WeChat.app>] [-c <config.json>] [--json]

  -a, --app <路径>      目标微信；缺省与界面相同
  -c, --config <文件>   换一份补丁库；缺省与界面相同（联网缓存不比随包旧就用它，否则随包）
  --json               输出 {ok, app_path, bundle_id, current_build, known, supported_builds, supported_count, config}
不加 --json 时原样交给引擎输出文字。路径不存在以 64、不是微信包以 65 退出（同 doctor）。
"""

func versionsCommand(_ args: [String]) -> Never {
    let parsed = parse(args, flags: ["--json"], options: targetOptions, help: versionsHelp)
    let target = readTarget(parsed.values["--app"], command: "versions", json: parsed.json)
    let app = target.path
    guard parsed.json else {
        requireEngine(json: false)
        replace(with: engine, ["versions", "-a", app] + engineConfig(parsed))
    }
    let build = NSDictionary(contentsOfFile: app + "/Contents/Info.plist")?["CFBundleVersion"] as? String
    let source: String
    let file: ConfigFile
    if let custom = parsed.values["--config"] {
        source = "flag"
        file = inspectConfig(canonical(custom))
    } else if let active = activeConfig() {
        source = active.source
        file = active.file
    } else {
        emit(["ok": false, "error": "no_config", "message": "没有可用的补丁库", "exit_code": Int(Code.unavailable)])
        exit(Code.unavailable)
    }
    guard let entries = file.entries else {
        emit(["ok": false, "error": "invalid_config", "message": "\(file.path) 不是补丁库（--json 只读本地文件）",
              "exit_code": Int(Code.failed)])
        exit(Code.failed)
    }
    let builds = entries.compactMap { $0["version"] as? String }
    emit(["ok": true, "app_path": app, "bundle_id": target.bundleID ?? NSNull(), "current_build": build ?? NSNull(),
          "known": build.map { builds.contains($0) } ?? false,
          "supported_builds": builds, "supported_count": builds.count,
          "config": ["source": source, "path": file.path]])
    exit(Code.ok)
}

// MARK: - settings（界面的偏好）

let settingsHelp = """
unrevoke settings — 界面偏好（与界面同一个偏好域、同键名、同缺省值）

用法：
  unrevoke settings [--json]                               只读：防撤回方式、自动重打、显示位置、曾经保护过、上次看到的版本、目标微信
  unrevoke settings set variant <keeptip|silent> [--json]  =「防撤回方式」选择器
  unrevoke settings set auto-repatch <on|off> [--json]     =「微信更新后自动打回补丁」开关
  unrevoke settings set show-in <dock|menu-bar|both> [--json]  =「设置」里的「显示在」：只在 Dock、只在菜单栏、两处都有

show-in 缺省 dock：关掉主窗口就停止检查。menu-bar、both 有菜单栏图标，关掉主窗口后自动重打照常检查；menu-bar 在
窗口全关后离开 Dock。开着的界面从 menu-bar 改成 dock 或 both，要重新打开一次才完全生效，在那之前菜单栏图标一直在。
这一项只存本机，不随导出配置和 iCloud 走。
写入后通知开着的界面（与 config import 同一条通知）：主窗口与「设置」窗口随即改用新值，自动重打也按新值走；
--json 的 notified 表示通知发出没有（值没变时不发）。
「开机自动运行」用 unrevoke login，由同包主程序登记（SMAppService）；应用快捷键用 unrevoke shortcuts。
"""

func settingsSnapshot() -> [String: Any] {
    let saved = savedPrefs()
    let savedVariant = (saved[Key.variant] as? String).flatMap { variants.contains($0) ? $0 : nil }
    let savedAuto = saved[Key.autoRepatch] as? Bool
    let savedPlace = (saved[Key.showIn] as? String).flatMap { placements.contains($0) ? $0 : nil }
    let path = saved[Key.weChatPath] as? String
    return [
        "ok": true, "domain": prefsDomain,
        "variant": savedVariant ?? "keeptip", "variant_saved": savedVariant != nil,
        "auto_repatch": savedAuto ?? true, "auto_repatch_saved": savedAuto != nil,
        "show_in": savedPlace ?? "dock", "show_in_saved": savedPlace != nil,
        "ever_protected": saved[Key.everProtected] as? Bool ?? false,
        "last_build": saved[Key.lastBuild] as? String ?? NSNull(),
        "wechat_path": path ?? defaultWeChatPath, "wechat_path_overridden": path != nil,
        "gui_running": guiRunning(),
    ]
}

func settingsCommand(_ args: [String]) -> Never {
    if let sub = subcommand(args), sub.word == "set" { settingsSet(sub.rest) }
    let parsed = parse(args, flags: ["--json"], help: settingsHelp)
    let snapshot = settingsSnapshot()
    if parsed.json { emit(snapshot); exit(Code.ok) }
    func mark(_ saved: Any?) -> String { (saved as? Bool) == true ? "" : "（缺省）" }
    print("防撤回方式 variant          \(snapshot["variant"]!)\(mark(snapshot["variant_saved"]))")
    print("自动重打 autoRepatch         \((snapshot["auto_repatch"] as? Bool) == true ? "开" : "关")\(mark(snapshot["auto_repatch_saved"]))")
    print("显示位置 showIn              \(snapshot["show_in"]!)\(mark(snapshot["show_in_saved"]))")
    print("曾经保护过 everProtected      \((snapshot["ever_protected"] as? Bool) == true ? "是" : "否")")
    print("上次看到的版本 lastBuild      \(snapshot["last_build"] as? String ?? "—")")
    print("目标微信 weChatPath          \(snapshot["wechat_path"]!)\((snapshot["wechat_path_overridden"] as? Bool) == true ? "（偏好改过）" : "（缺省）")")
    print("界面进程                     \((snapshot["gui_running"] as? Bool) == true ? "运行中" : "未运行")")
    print("开机自动运行                 unrevoke login status 读取；login on|off --yes 修改")
    exit(Code.ok)
}

func settingsSet(_ args: [String]) -> Never {
    let parsed = parse(args, flags: ["--json"], positionals: 2, help: settingsHelp)
    let json = parsed.json
    guard parsed.positionals.count == 2 else {
        usageError("用法：settings set variant <keeptip|silent>、settings set auto-repatch <on|off> 或 settings set show-in <dock|menu-bar|both>",
                   json: json, help: settingsHelp)
    }
    let key = parsed.positionals[0], raw = parsed.positionals[1]
    let before = settingsSnapshot()
    var result: [String: Any] = ["domain": prefsDomain, "key": key]
    let previous: Any, value: Any
    let changed: Bool
    switch key {
    case "variant":
        guard variants.contains(raw) else { usageError("variant 只能是 keeptip 或 silent", json: json, help: settingsHelp) }
        let old = before["variant"] as? String ?? "keeptip"
        previous = old; value = raw; changed = old != raw
        if changed { setPref(raw, Key.variant) }
    case "auto-repatch":
        guard let flag = ["on": true, "off": false][raw] else {
            usageError("auto-repatch 只能是 on 或 off", json: json, help: settingsHelp)
        }
        let old = before["auto_repatch"] as? Bool ?? true
        previous = old; value = flag; changed = old != flag
        if changed { setPref(flag, Key.autoRepatch) }
    case "show-in":
        guard placements.contains(raw) else { usageError("show-in 只能是 dock、menu-bar 或 both", json: json, help: settingsHelp) }
        let old = before["show_in"] as? String ?? "dock"
        previous = old; value = raw; changed = old != raw
        if changed { setPref(raw, Key.showIn) }
    default:
        usageError("可设置的只有 variant、auto-repatch 与 show-in", json: json, help: settingsHelp)
    }
    let after = settingsSnapshot()
    let readBack: Any? = after[["auto-repatch": "auto_repatch", "show-in": "show_in"][key] ?? key]
    let verified = (readBack as? NSObject)?.isEqual(value) ?? false
    let gui = after["gui_running"] as? Bool ?? false
    let notified = verified && changed && announceToGUI()
    result["ok"] = verified
    result["previous"] = previous
    result["value"] = value
    result["changed"] = changed
    result["gui_running"] = gui
    result["notified"] = notified
    result["note"] = gui && changed
        ? (notified ? (key == "show-in" && previous as? String == "menu-bar"
                       ? "界面开着：已通知它；重新打开 App 后完全生效，在那之前菜单栏图标还在" : "界面开着：已通知它改用新值") : "界面开着，但没有发出通知（测试用的沙盒偏好域）") : NSNull()
    if json { emit(result) } else if verified {
        print("\(key)：\(previous) → \(value)\(changed ? "（已写入 \(prefsDomain)）" : "（未变）")")
        if let note = result["note"] as? String { print(note) }
    } else {
        warn("unrevoke settings set：写入后读回不一致（\(key)=\(readBack ?? "nil")）")
    }
    exit(verified ? Code.ok : Code.failed)
}

// MARK: - shortcuts（「设置」窗口的「应用快捷键」）

let shortcutsHelp = """
unrevoke shortcuts — 「设置」窗口的「应用快捷键」（同一个偏好域、同一套 AppShortcuts 键与校验）

用法：
  unrevoke shortcuts [status] [--json]                                  只读：开关、当前组合、可选组合
  unrevoke shortcuts on|off --yes [--json]                              =「启用重新检查快捷键」开关；关掉保留组合
  unrevoke shortcuts set cmd-r|shift-cmd-r|option-cmd-r --yes [--json]  =「按键组合」（⌘R / ⇧⌘R / ⌥⌘R，也可直接写这三个符号）

只给窗口里能选的三种组合。值没变时不用 --yes、不写。写入后通知开着的界面（与 config import 同一条通知），
菜单「操作 › 重新检查」的快捷键随即改用新值。
--json：{ok, domain, enabled, choice, binding, key, modifiers, choices, description, gui_running}；
on、off、set 另有 {action, previous: {enabled, choice}, changed, notified}。
失败给 {"ok": false, "error": {"code", "message"}}：usage（参数不对、组合不在这三种里）与 confirmation_required（缺 --yes）
以 2 退出；write_failed（写后读回不一致）以 1 退出。
"""

/// 与 ProductBasics.swift 的 choices、弹出菜单的三个标题同序（tests/test_dispatcher.py 钉住）。
let shortcutChoices: [(id: String, title: String, binding: AppShortcuts.Binding)] = [
    ("cmd-r", "⌘R", .init(key: "r", modifiers: .command)),
    ("shift-cmd-r", "⇧⌘R", .init(key: "r", modifiers: [.command, .shift])),
    ("option-cmd-r", "⌥⌘R", .init(key: "r", modifiers: [.command, .option])),
]

func shortcutChoice(_ binding: AppShortcuts.Binding) -> String? {
    shortcutChoices.first { $0.binding.key == binding.key && $0.binding.modifiers == binding.modifiers }?.id
}

func shortcutsSnapshot(_ shortcuts: AppShortcuts) -> [String: Any] {
    let binding = shortcuts.binding
    let names: [(NSEvent.ModifierFlags, String)] = [(.control, "control"), (.option, "option"), (.shift, "shift"), (.command, "command")]
    return ["domain": prefsDomain, "enabled": shortcuts.enabled, "choice": shortcutChoice(binding) ?? NSNull(),
            "binding": shortcuts.comboText, "key": binding.key,
            "modifiers": names.filter { binding.modifiers.contains($0.0) }.map(\.1),
            "choices": shortcutChoices.map { ["id": $0.id, "title": $0.title] },
            "description": shortcuts.descriptionText, "gui_running": guiRunning()]
}

func shortcutsCommand(_ args: [String]) -> Never {
    let sub = subcommand(args)
    let action = sub?.word ?? "status"
    let json = args.contains("--json")
    guard ["status", "on", "off", "set"].contains(action) else {
        usageError("未知动作 \(action)：只有 status、on、off、set", json: json, help: shortcutsHelp, structured: true)
    }
    let parsed = parse(sub?.rest ?? args, flags: action == "status" ? ["--json"] : ["--json", "--yes"],
                       positionals: action == "set" ? 1 : 0, help: shortcutsHelp, structured: true)
    func fail(_ code: String, _ message: String, _ status: Int32) -> Never {
        if json {
            emit(["ok": false, "action": action, "error": ["code": code, "message": message], "exit_code": Int(status)])
        } else {
            warn("unrevoke shortcuts \(action)：" + message)
        }
        exit(status)
    }
    let defaults = preferences()
    let shortcuts = AppShortcuts(defaults: defaults, action: {})
    let before = shortcutsSnapshot(shortcuts)
    if action == "status" {
        if json { emit(before.merging(["ok": true]) { $1 }) } else {
            print("重新检查快捷键：\(shortcuts.descriptionText)")
            print("可选组合：" + shortcutChoices.map { "\($0.id)（\($0.title)）" }.joined(separator: "、"))
        }
        exit(Code.ok)
    }
    var target: AppShortcuts.Binding?
    if action == "set" {
        guard let word = parsed.positionals.first,
              let choice = shortcutChoices.first(where: { $0.id == word || $0.title == word }) else {
            usageError("按键组合只能是 cmd-r、shift-cmd-r、option-cmd-r（⌘R、⇧⌘R、⌥⌘R），与「设置」窗口里的三种相同",
                       json: json, help: shortcutsHelp, structured: true)
        }
        target = choice.binding
    }
    let current = shortcuts.binding
    let changed = target.map { $0.key != current.key || $0.modifiers != current.modifiers } ?? (shortcuts.enabled != (action == "on"))
    guard !changed || parsed.flags.contains("--yes") else {
        fail("confirmation_required", "会改「设置」窗口的应用快捷键（\(shortcuts.descriptionText)）：确认请加 --yes", Code.usage)
    }
    if changed {
        if let target {
            // = AppShortcuts.setBinding 去掉只在界面进程里才有的菜单冲突检查与全局注册（命令没有菜单；这三种组合窗口里本来就给）。
            do { try AppShortcuts.validate(target) } catch { fail("usage", error.localizedDescription, Code.usage) }
            defaults.set(target.dictionary, forKey: AppShortcuts.bindingKey)
            defaults.synchronize()
        } else {
            shortcuts.setEnabled(action == "on")
        }
    }
    let after = shortcutsSnapshot(shortcuts)
    let verified = target.map { shortcutChoice($0) == after["choice"] as? String } ?? (after["enabled"] as? Bool == (action == "on"))
    guard verified else { fail("write_failed", "写入后读回不一致：\(shortcuts.descriptionText)", Code.failed) }
    let notified = changed && announceToGUI()
    var result = after.merging(["ok": true, "action": action, "changed": changed, "notified": notified]) { $1 }
    result["previous"] = ["enabled": before["enabled"] ?? NSNull(), "choice": before["choice"] ?? NSNull()]
    if json { emit(result) } else {
        print((changed ? "已改：" : "未变：") + shortcuts.descriptionText)
    }
    exit(Code.ok)
}

// MARK: - config（补丁库）

let configHelp = """
unrevoke config — 正在用的补丁库（与界面同一份）

用法：
  unrevoke config [--json]                     只读：用的是联网缓存还是随包、路径、条目数、修改时间
  unrevoke config refresh [--dry-run] [--json] 联网拉最新补丁库写进缓存（= 界面每次启动做的那一步）

refresh 与界面同一套 fail-closed 规则：HTTP 200、非空 JSON 数组、条目数不少于现有的才写（原子写入）；
条目数变多时再体检一次界面那份微信，报告新版本是否已被认识。网络或内容不合格时不动缓存，以 1 退出。
"""

func describe(_ file: ConfigFile) -> [String: Any] {
    ["path": file.path, "exists": file.exists, "valid": file.parses,
     "entries": file.entries.map { $0.count as Any } ?? NSNull(), "modified": iso(file.modified)]
}

func configCommand(_ args: [String]) -> Never {
    if let sub = subcommand(args), sub.word == "refresh" { configRefresh(sub.rest) }
    let parsed = parse(args, flags: ["--json"], help: configHelp)
    let active = activeConfig()
    let object: [String: Any] = [
        "ok": active != nil, "source": active?.source ?? NSNull(), "path": active?.file.path ?? NSNull(),
        "entries": active?.file.entries.map { $0.count as Any } ?? NSNull(),
        "modified": iso(active?.file.modified),
        "cache": describe(inspectConfig(cachedConfig)), "bundled": describe(inspectConfig(bundledConfig)),
        "remote_url": remoteConfigURL,
    ]
    if parsed.json { emit(object) } else if let active {
        let label = active.source == "cache" ? "联网缓存" : "随包"
        print("补丁库：\(label) \(active.file.path)")
        print("条目：\(active.file.entries?.count ?? 0)；修改时间：\(iso(active.file.modified))")
        print("远端：\(remoteConfigURL)（unrevoke config refresh 拉新）")
    } else {
        warn("unrevoke config：没有可用的补丁库（缓存与随包都没有）")
    }
    exit(active != nil ? Code.ok : Code.unavailable)
}

final class Fetched: @unchecked Sendable {
    var data: Data?
    var response: URLResponse?
    var error: Error?
}

func fetch(_ url: URL) -> Fetched {
    // 与 GUI Engine.refreshConfig 相同：15 秒超时、绕过本地缓存。
    var request = URLRequest(url: url)
    request.timeoutInterval = 15
    request.cachePolicy = .reloadIgnoringLocalCacheData
    let box = Fetched()
    let done = DispatchSemaphore(value: 0)
    URLSession.shared.dataTask(with: request) { data, response, error in
        box.data = data
        box.response = response
        box.error = error
        done.signal()
    }.resume()
    done.wait()
    return box
}

func configRefresh(_ args: [String]) -> Never {
    let parsed = parse(args, flags: ["--json", "--dry-run"], help: configHelp)
    let json = parsed.json, dryRun = parsed.flags.contains("--dry-run")
    // 测试用 UNREVOKE_CONFIG_URL 指向本地夹具服务；生产不设。
    let urlText = nonEmpty(env["UNREVOKE_CONFIG_URL"]) ?? remoteConfigURL
    var object: [String: Any] = ["action": "config refresh", "url": urlText, "path": cachedConfig, "dry_run": dryRun]
    func finish(_ ok: Bool, _ result: String, _ message: String, _ code: Int32) -> Never {
        object["ok"] = ok
        object["result"] = result
        object["message"] = message
        object["exit_code"] = Int(code)
        if json { emit(object) } else if ok { print(message) } else { warn("unrevoke config refresh：" + message) }
        exit(code)
    }
    guard let url = URL(string: urlText) else { finish(false, "failed", "地址无效：\(urlText)", Code.failed) }
    let current = activeConfig()
    let currentCount = current?.file.entries?.count ?? 0
    object["previous_entries"] = currentCount
    let fetched = fetch(url)
    if let error = fetched.error { finish(false, "failed", "联网失败：\(error.localizedDescription)", Code.failed) }
    let status = (fetched.response as? HTTPURLResponse)?.statusCode
    object["http_status"] = status ?? NSNull()
    guard status == 200, let data = fetched.data else {
        finish(false, "rejected", "HTTP \(status.map(String.init) ?? "?")，缓存未动", Code.failed)
    }
    guard let incoming = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]], !incoming.isEmpty else {
        finish(false, "rejected", "响应不是非空的补丁库 JSON 数组，缓存未动", Code.failed)
    }
    object["incoming_entries"] = incoming.count
    guard incoming.count >= currentCount else {
        finish(false, "rejected", "远端 \(incoming.count) 条少于现有 \(currentCount) 条（多半是半截响应），缓存未动", Code.failed)
    }
    let unchanged = fm.contents(atPath: cachedConfig) == data && current?.source == "cache"   // 缓存没在用时重写一遍，让它用上
    let grew = incoming.count > currentCount
    if unchanged { finish(true, "unchanged", "补丁库已是最新（\(incoming.count) 条）", Code.ok) }
    if dryRun {
        finish(true, grew ? "would_update" : "would_refresh",
               "会写入 \(incoming.count) 条（现有 \(currentCount) 条；--dry-run，未写）", Code.ok)
    }
    do {
        try fm.createDirectory(atPath: supportDir, withIntermediateDirectories: true)
        try data.write(to: URL(fileURLWithPath: cachedConfig), options: .atomic)
    } catch {
        finish(false, "failed", "写缓存失败：\(error.localizedDescription)", Code.failed)
    }
    // 界面在补丁库变多后会提示并再体检一次；这里同样报告界面那份微信现在是否被认识。
    let target = guiTarget()
    if grew, isExecutable(engine), fm.fileExists(atPath: target) {
        let check = doctorStatus(target)
        if let status = check.status {
            object["doctor"] = ["app_path": target, "overall": status["overall"] ?? NSNull(),
                                "build": status["build"] ?? NSNull(), "config_known": status["config_known"] ?? NSNull()]
        }
    }
    finish(true, grew ? "updated" : "refreshed",
           grew ? "补丁库已更新：\(currentCount) → \(incoming.count) 条" : "补丁库已刷新（\(incoming.count) 条）", Code.ok)
}

// MARK: - patch / restore（界面的两个写按钮）

let patchHelp = """
unrevoke patch — 开启防撤回 / 补齐（= 界面的「开启防撤回」「补齐」按钮，同一个引擎、同一套参数）

用法：unrevoke patch [-a <WeChat.app>] [--variant keeptip|silent] [--sudo] [--quit-wechat] [--dry-run] [--json]

  -a, --app <路径>     目标微信；缺省与界面相同（偏好 weChatPath，否则 /Applications/WeChat.app）
  --variant <方式>     keeptip（保留撤回提示）或 silent；缺省取界面里选的方式（未选过为 keeptip）
  --quit-wechat       显式确认退出所选微信，等体检确认退出后继续；成功后后台重新打开同一份微信
  --sudo              包需要管理员（writable=false）时经 sudo -n 用已有的免密规则；不加则以 77 退出
  --dry-run           只体检并给出将要执行的引擎命令，不写
  --json              输出 {ok, result, reason, message, before, after, command, via, variant, engine_output}

前提与界面一致：判决为 unprotected 或 partial 才写；protected / antiRevokeOnly 视为已完成（result
already_protected，退出 0）；brokenBundle、mixed、unsupportedBuild 拒绝（65）。微信正在运行时拒绝（75）——
不带 --quit-wechat 不会退出微信；带参数只请求所选 App 正常退出，不强退，--dry-run 不退出。
界面开着且目标就是界面那份微信时也拒绝（75），避免与界面的自动重打同时写一个包；界面或另一条 unrevoke
正在写时同样拒绝（75，reason busy）。
只处理 CFBundleIdentifier 为 com.tencent.xinWeChat 的包。写完总会重新体检：判决为 protected 或
antiRevokeOnly 才以 0 退出。重签要几十秒，命令会等到结束；过程中的状态随时可用 unrevoke doctor --json 查。
"""

let restoreHelp = """
unrevoke restore — 还原微信（= 界面的「还原微信」按钮，--yes 代替确认对话框）

用法：unrevoke restore --yes [-a <WeChat.app>] [--sudo] [--quit-wechat] [--dry-run] [--json]

  --yes               确认还原：补丁点写回原始字节并重签，防撤回失效、微信自动更新恢复；不加则以 2 退出
  --quit-wechat       另行确认退出所选微信并在成功后后台重开；不带时微信运行仍以 75 拒绝
  -a, --app <路径>     目标微信；缺省与界面相同
  --sudo              包需要管理员（writable=false）时经 sudo -n 用已有的免密规则；不加则以 77 退出
  --dry-run           只体检并给出将要执行的引擎命令，不写（不需要 --yes）
  --json              输出 {ok, result, reason, message, before, after, command, via, engine_output}

前提与界面一致：判决为 protected、antiRevokeOnly 或 partial 才写；unprotected 视为已完成（退出 0）；
其余拒绝（65）。微信运行且未带 --quit-wechat、界面正在运行、或另一个写入正在进行时拒绝（75）。目标是界面那份微信时，先把「曾经保护过」置否（界面的
自动重打因此不会跟还原抢着写），没还原成则放回原值。写完重新体检，判决为 unprotected 才以 0 退出。
"""

let patchAllowed: Set<String> = ["unprotected", "partial"]                   // ContentView：开启防撤回 / 补齐
let patchDone: Set<String> = ["protected", "antiRevokeOnly"]                  // 已生效：界面只给「重新检查」
let restoreAllowed: Set<String> = ["protected", "antiRevokeOnly", "partial"]  // ContentView 页脚「还原微信」
let restoreDone: Set<String> = ["unprotected"]

/// 与 GUI Engine.writeFailure 相同的「被拒绝写入」判断（错误码优先，措辞兜底）。
func permissionDenied(_ output: String) -> Bool {
    let text = output.lowercased().replacingOccurrences(of: "’", with: "'")
    if text.range(of: #"nscocoaerrordomain\s+code\s*=\s*(?:513|257)\b"#, options: .regularExpression) != nil {
        return true
    }
    if ["permission denied", "operation not permitted",
        "don't have permission", "do not have permission"].contains(where: { text.contains($0) }) {
        return true
    }
    return text.range(of: #"(?:没有|沒有)[^\n]*(?:权限|權限)"#, options: .regularExpression) != nil
}

func verdictAdvice(_ overall: String, action: String) -> String {
    switch overall {
    case "brokenBundle":
        return "微信的签名权限已丢失（brokenBundle），界面此时只给「去下载微信」：从 mac.weixin.qq.com 重装后再来"
    case "mixed":
        return "补丁点的字节既不是原始的也不是本工具写的（mixed），多半被别的工具改过；重装微信后再来"
    case "unsupportedBuild":
        return "补丁库还没收录这个微信版本（unsupportedBuild）：先 unrevoke config refresh，再 unrevoke doctor 看是否已支持"
    default:
        return "当前判决 \(overall) 不允许 \(action)（界面此时也不给这个按钮）"
    }
}

var lockDescriptor: Int32 = -1

/// 同一时间只允许一个写入（flock，进程退出自动释放）。界面写入时拿的是同一把锁（Sources/Engine.swift 的 WriteLock），
/// 所以持锁期间界面才被打开也不会同时写。
func lockWrites() -> String? {
    do {
        try fm.createDirectory(atPath: supportDir, withIntermediateDirectories: true)
    } catch {
        return "建不了 \(supportDir)：\(error.localizedDescription)"
    }
    let fd = open(supportDir + "/.cli-write.lock", O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
    guard fd >= 0 else { return "打不开写入锁：\(String(cString: strerror(errno)))" }
    guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
        close(fd)
        return "busy"
    }
    lockDescriptor = fd
    return nil
}

func writeCommand(_ action: String, _ args: [String]) -> Never {
    let isPatch = action == "patch"
    let help = isPatch ? patchHelp : restoreHelp
    var flags: Set<String> = ["--json", "--dry-run", "--sudo", "--quit-wechat"]
    var options = ["-a": "--app", "--app": "--app"]
    if isPatch { options["--variant"] = "--variant" } else { flags.insert("--yes") }
    let parsed = parse(args, flags: flags, options: options, help: help)
    let json = parsed.json, dryRun = parsed.flags.contains("--dry-run")
    var report: [String: Any] = ["action": action, "dry_run": dryRun]
    var quitTarget: String?

    func finish(_ ok: Bool, _ code: Int32, _ result: String, _ reason: String?, _ message: String) -> Never {
        var ok = ok, code = code, reason = reason, message = message
        if ok, let target = quitTarget {
            let reopened = WeChatProcessControl.live.reopen(target)
            report["reopened"] = reopened
            if !reopened {
                ok = false; code = Code.failed; reason = "reopen_failed"
                message += "；所选微信未重新打开，请核对 after 中的实际写入结果"
            }
        }
        report["ok"] = ok
        report["exit_code"] = Int(code)
        report["result"] = result
        report["reason"] = reason ?? NSNull()
        report["message"] = message
        if json {
            emit(report)
        } else {
            if let output = report["engine_output"] as? String, !output.isEmpty { warn(output) }
            let latest = (report["after"] as? [String: Any]) ?? (report["before"] as? [String: Any])
            let state = latest.map { "（\($0["app_path"] ?? "?")：\($0["overall"] ?? "?")，build \($0["build"] ?? "?")）" } ?? ""
            if ok { print(message + state) } else { warn("unrevoke \(action)：" + message + state) }
        }
        exit(code)
    }

    if !isPatch && !dryRun && !parsed.flags.contains("--yes") {
        finish(false, Code.usage, "refused", "confirmation_required",
               "还原会把补丁点写回原始字节并重签，防撤回失效、微信自动更新恢复。确认请加 --yes（界面里是确认对话框），或先用 --dry-run 看计划")
    }
    let variantFlag = parsed.values["--variant"]
    if let variantFlag, !variants.contains(variantFlag) {
        usageError("--variant 只能是 keeptip 或 silent", json: json, help: help)
    }
    let guiPath = canonical(guiTarget())
    let app = canonical(parsed.values["--app"] ?? guiTarget())
    let isGuiTarget = app == guiPath
    report["app_path"] = app
    report["gui_target"] = isGuiTarget
    guard fm.fileExists(atPath: app) else { finish(false, Code.noApp, "refused", "no_app", "找不到 \(app)") }
    let bundleID = NSDictionary(contentsOfFile: app + "/Contents/Info.plist")?["CFBundleIdentifier"] as? String
    report["bundle_id"] = bundleID ?? NSNull()
    guard bundleID == wechatBundleID else {
        finish(false, Code.refused, "refused", "not_main_wechat",
               "只处理主微信包（CFBundleIdentifier 为 \(wechatBundleID)，界面管理的也是它）。双开副本 WeChat2 打补丁后还要用 WeChat3 的权限集重签，按 ~/Apps/wechat/README.md 的步骤做，这里不代做")
    }
    guard isExecutable(engine) else {
        finish(false, Code.unavailable, "failed", "engine_missing", "包内缺少引擎 wechattweak，请重新安装 WeChatUnrevoke")
    }

    var variant = "keeptip"
    if isPatch {
        let saved = (savedPrefs()[Key.variant] as? String).flatMap { variants.contains($0) ? $0 : nil }
        variant = variantFlag ?? saved ?? "keeptip"
        report["variant"] = variant
        report["variant_source"] = variantFlag != nil ? "flag" : (saved != nil ? "saved" : "default")
    }

    // 真写入先拿锁、再体检：把门的判决必须是持锁时读到的（同界面 AppModel.write 先置 isBusy 再体检）。
    // 以前先体检后拿锁，两条并发的 patch/restore 会都过门，后一条拿着过期判决去写。--dry-run 不写，不拿锁。
    if !dryRun, let problem = lockWrites() {
        if problem == "busy" {
            finish(false, Code.busy, "refused", "busy", "另一个写入（unrevoke 命令或界面）正在进行，等它结束再试")
        }
        finish(false, Code.failed, "failed", "lock", problem)
    }

    // 前提由「这一次」体检决定（与界面 AppModel 铁律 2 相同），不用缓存。
    let first = doctorStatus(app)
    guard var before = first.status else {
        finish(false, first.code == Code.ok ? Code.failed : first.code, "failed", "doctor_failed", "体检失败：" + first.error)
    }
    report["before"] = before
    let overall = before["overall"] as? String ?? "?"
    if isPatch {
        if patchDone.contains(overall) {
            finish(true, Code.ok, "already_protected", nil, "防撤回已生效（\(overall)），不重复打补丁")
        }
        guard patchAllowed.contains(overall) else {
            finish(false, Code.refused, "refused", "verdict", verdictAdvice(overall, action: action))
        }
    } else {
        if restoreDone.contains(overall) {
            finish(true, Code.ok, "already_stock", nil, "微信已是原样（unprotected），无需还原")
        }
        guard restoreAllowed.contains(overall) else {
            finish(false, Code.refused, "refused", "verdict", verdictAdvice(overall, action: action))
        }
    }
    if before["running"] as? Bool == true && !parsed.flags.contains("--quit-wechat") {
        finish(false, Code.busy, "refused", "wechat_running",
               "微信正在运行。先自行退出，或显式加 --quit-wechat 确认退出所选微信并在成功后重新打开；不带该参数不会代为退出")
    }
    if isGuiTarget && guiRunning() {
        finish(false, Code.busy, "refused", "gui_running",
               "WeChatUnrevoke 界面开着，而目标就是界面管理的那份微信：界面发现补丁不在时会自动重打，和命令行同时写一个包会冲突。先退出界面再重跑，或直接用界面上的按钮")
    }
    var needsAdmin = !(before["writable"] as? Bool ?? false)
    report["needs_admin"] = needsAdmin
    if needsAdmin && !parsed.flags.contains("--sudo") {
        finish(false, Code.permission, "refused", "needs_admin",
               "这个微信包需要管理员权限才能修改（writable=false）。加 --sudo 经 sudo -n 使用 /etc/sudoers.d 里钉住随包引擎摘要的免密规则（不弹密码、不新增规则）；没有免密规则时请用界面，它会弹系统授权框")
    }

    if parsed.flags.contains("--quit-wechat") {
        report["quit_wechat"] = true
        if before["running"] as? Bool == true {
            if dryRun {
                report["quit_requested"] = false
            } else {
                report["quit_requested"] = true
                var freshStatus: [String: Any]?
                let stopped = WeChatProcessControl.live.quitAndWait(target: app) {
                    let readback = doctorStatus(app)
                    freshStatus = readback.status
                    return readback.status?["running"] as? Bool
                }
                guard stopped, let fresh = freshStatus else {
                    finish(false, Code.busy, "refused", "wechat_still_running",
                           "所选微信未完全退出或退出后体检失败；没有写入，也不会强退进程")
                }
                quitTarget = app
                before = fresh
                report["before_write"] = fresh
                let freshOverall = fresh["overall"] as? String ?? "?"
                if isPatch ? patchDone.contains(freshOverall) : restoreDone.contains(freshOverall) {
                    finish(true, Code.ok, isPatch ? "already_protected" : "already_stock", nil,
                           "退出后体检已是目标状态，无需写入")
                }
                guard isPatch ? patchAllowed.contains(freshOverall) : restoreAllowed.contains(freshOverall) else {
                    finish(false, Code.refused, "refused", "verdict", verdictAdvice(freshOverall, action: action))
                }
                needsAdmin = !(fresh["writable"] as? Bool ?? false)
                report["needs_admin"] = needsAdmin
                if needsAdmin && !parsed.flags.contains("--sudo") {
                    finish(false, Code.permission, "refused", "needs_admin", "退出后体检需要管理员；没有写入，请核对权限后重试")
                }
            }
        }
    }

    // 与 GUI Engine.patch / Engine.restore 相同的参数（tests/test_dispatcher.py 钉住）。
    let engineArgs = isPatch
        ? ["patch", "-a", app, "--variant", variant, "--auto-locate"] + configArgs([])
        : ["restore", "-a", app] + configArgs([])
    let argv = needsAdmin ? ["/usr/bin/sudo", "-n", engine] + engineArgs : [engine] + engineArgs
    report["via"] = needsAdmin ? "sudo -n" : "direct"
    report["command"] = argv
    if dryRun {
        finish(true, Code.ok, isPatch ? "would_patch" : "would_restore", nil,
               "计划：" + argv.joined(separator: " ") + "（--dry-run，未写入）")
    }

    let savedEver = savedPrefs()[Key.everProtected]
    if !isPatch && isGuiTarget { setPref(false, Key.everProtected) }
    let result = run(argv[0], Array(argv.dropFirst()), timeout: 600, environment: engineEnvironment())
    // 无论成败都重新体检一次：失败也可能已经写了一半（同界面 AppModel.write）。
    let second = doctorStatus(app)
    report["after"] = second.status ?? NSNull()
    report["engine_exit_code"] = Int(result.code)
    report["engine_output"] = tail(result.combined, lines: 60)
    let afterOverall = second.status?["overall"] as? String ?? ""
    let succeeded = !result.timedOut && result.code == 0
        && (isPatch ? patchDone.contains(afterOverall) : restoreDone.contains(afterOverall))
    if isGuiTarget {
        if let build = second.status?["build"] as? String { setPref(build, Key.lastBuild) }
        if isPatch && succeeded { setPref(true, Key.everProtected) }
        // 确实没还原（仍在保护）才放回；partial 等说明已经动过字节，放回会让界面把补丁重打回去（同界面 AppModel.restoreNow）。
        if !isPatch && patchDone.contains(afterOverall) { setPref(savedEver, Key.everProtected) }
    }
    if succeeded {
        finish(true, Code.ok, isPatch ? "patched" : "restored", nil,
               isPatch ? "已开启防撤回（\(variant)）" : "已还原成原样，微信的自动更新也恢复了")
    }
    if result.timedOut {
        finish(false, Code.failed, "failed", "timeout", "引擎 600 秒没跑完，已终止；实际状态见体检")
    }
    let output = result.combined
    if needsAdmin && result.code != 0 && output.contains("sudo:") && output.lowercased().contains("password") {
        finish(false, Code.permission, "failed", "sudo_password_required",
               "sudo -n 需要密码：免密规则不在或引擎摘要变了（见 ~/Apps/unrevoke/CLAUDE.md「刷新 sudo 免密摘要」，需本人以管理员执行）；也可以用界面，它会弹系统授权框")
    }
    if result.code != 0 && permissionDenied(output) {
        finish(false, Code.permission, "failed", "permission_denied",
               "macOS 拒绝修改微信文件：到「系统设置 → 隐私与安全性 → App 管理」允许运行这条命令的终端 App 修改其他 App 后重跑，管理员密码不能代替这项授权；仍失败时检查微信文件的所有者、权限与锁定状态")
    }
    if result.code != 0 && second.status?["running"] as? Bool == true {
        finish(false, Code.busy, "failed", "wechat_running", "微信在写入前又被打开了，引擎拒绝写入；退出微信后重跑")
    }
    if result.code != 0 {
        finish(false, Code.failed, "failed", "engine_failed", "引擎失败（退出码 \(result.code)），实际状态见体检")
    }
    finish(false, Code.failed, "failed", isPatch ? "not_protected_after_write" : "not_restored_after_write",
           "引擎退出 0，但体检判决是 \(afterOverall.isEmpty ? "未知" : afterOverall)")
}

// MARK: - 帮助与分派

func versionInfo() -> (short: String, build: String) {
    let info = NSDictionary(contentsOfFile: contents + "/Info.plist")
    return (info?["CFBundleShortVersionString"] as? String ?? "?", info?["CFBundleVersion"] as? String ?? "?")
}

let usage = """
unrevoke — WeChatUnrevoke 命令行。界面给人用，命令行给 Agent 用：同一个引擎、补丁库与偏好。

只读（不写任何文件；读回当前状态用 doctor）：
  unrevoke doctor [--json] [-a <WeChat.app>]     体检：补丁状态、签名、SIP；缺省目标与界面相同
  unrevoke versions [--json] [-a <WeChat.app>]   当前微信版本与补丁库支持的版本
  unrevoke settings [--json]                      界面偏好：防撤回方式、自动重打、显示位置、目标微信
  unrevoke config [--json]                        正在用的补丁库（联网缓存或随包）
  unrevoke shortcuts [status] [--json]            「设置」窗口的应用快捷键：开关、当前组合、可选组合
\(AppLifecycleCLI.helpLanguage)
写入（与界面按钮同一套前提；先用 --dry-run 看计划）：
  unrevoke patch [-a <app>] [--variant keeptip|silent] [--sudo] [--dry-run] [--json]   开启防撤回 / 补齐
  unrevoke restore --yes [-a <app>] [--sudo] [--dry-run] [--json]                     还原微信
  unrevoke settings set variant <keeptip|silent> | auto-repatch <on|off> | show-in <dock|menu-bar|both> [--json]
  unrevoke config refresh [--dry-run] [--json]    联网更新补丁库（与界面启动时同一规则）
  unrevoke second [status|make|open|another --yes|remove --yes] [--dry-run] [--json]   第二个微信：查看、创建/更新副本、打开、同一个微信再开一个、移除
  unrevoke second make --quit-second --yes | remove --yes --quit-second   副本正在运行时先请求它退出再继续（= 「退出第二个微信并继续」）
  unrevoke shortcuts on|off --yes | set cmd-r|shift-cmd-r|option-cmd-r --yes [--json]   「启用重新检查快捷键」与「按键组合」
\(AppLifecycleCLI.helpLanguageSet("unrevoke"))
其他：
  unrevoke version [--json] | --version | --help
  unrevoke manifest --json                       共享命令登记与界面功能对照

--json 输出：成功 {"ok": true, …}；失败 {"ok": false, …, "message": 原因, "exit_code": N}，同时退出码非 0。
失败的短码：用法错误与只读命令在 "error"（usage、no_app、not_wechat、engine、timeout、engine_missing、
no_config、invalid_config）；patch、restore 在 "result"（refused / failed）与 "reason"；config refresh 在 "result"。
shortcuts 与共享层（config status|export|import|sync|language、update）失败给 {"ok": false, "error": {"code", "message"}}。
  doctor          引擎的体检对象 {overall, build, app_path, config_known, config_targets, running, writable, write_method, kept_originals, multi_instance, sip,
                  signature, entitlements_ok, entitlement_key_count, anti_revoke_keeptip, anti_revoke_silent,
                  update_block, update_source, verdict[, sparkle, next_command, is_copy]} 加 {bundle_id, is_main_wechat}；
                  overall 是唯一判决
  versions        {app_path, bundle_id, current_build, known, supported_builds, supported_count, config: {source, path}}
  settings        {domain, variant, variant_saved, auto_repatch, auto_repatch_saved, show_in, show_in_saved,
                  ever_protected, last_build, wechat_path, wechat_path_overridden, gui_running}
  settings set    {domain, key, previous, value, changed, gui_running, notified, note}
  config          {source, path, entries, modified, cache: {path, exists, valid, entries, modified}, bundled: {同 cache},
                  remote_url}
  config refresh  {action, url, path, dry_run, result, message, exit_code, previous_entries, http_status,
                  incoming_entries[, doctor]}
  patch / restore {action, dry_run, result, reason, message, exit_code, app_path, gui_target, bundle_id, before, after,
                  needs_admin, via, command, engine_exit_code, engine_output[, variant, variant_source,
                  quit_wechat, quit_requested, before_write, reopened]}
  second          {action, path, bundle_id, data_path, exists, build, version, running, main_path, main_build, outdated
                  [, dry_run, result, message, exit_code, command, engine_exit_code, engine_output, quit_second, quit_requested]}
  shortcuts       {domain, enabled, choice, binding, key, modifiers, choices, description, gui_running}
  shortcuts set   {同 shortcuts，另有 action, previous, changed, notified}；on、off 同形
  version         {version, build}

退出码：
  0   成功，或已是目标状态无需操作
  1   失败：引擎失败、写后判决不对、联网或补丁库不合格
  2   用法错误：未知命令或参数、取值不对或缺取值、restore 没带 --yes
  64  -a 路径不存在
  65  当前判决或目标不允许（界面此时也不给这个按钮；patch、restore 只处理主微信包）
  69  包内缺件（引擎或补丁库）
  75  微信或界面正在运行，或另一个写入在进行
  77  需要管理员（没加 --sudo 或免密规则失效），或 macOS 拒绝修改
  不加 --json 的 doctor、versions 把引擎自己的退出码原样交回；126 为包内程序无法执行。

仅在窗口中（真人操作，或只在窗口里有意义）：
  去下载微信                在浏览器打开 mac.weixin.qq.com；下载并重装微信要本人做
  安装教程与使用帮助        在浏览器打开 https://unrevoke.tianli.cyou/
  管理员密码授权框          系统弹窗要真人输入密码；已有免密规则时用 patch、restore 的 --sudo
  通知授权                  首次引导里点「允许」、或打开「微信更新后自动打回补丁」时系统询问是否允许通知，要真人点
  设置…                     打开「设置」窗口（⌘,）；窗口里的当前版本用 unrevoke version 读
  界面语言改后「立即重新打开」  只是把开着的界面退出再打开让新语言生效；语言本身用 config language set 改，下次打开就生效
  显示位置改后「立即重新打开」  只是把开着的界面退出再打开；显示位置本身用 settings set show-in 改，下次打开就生效
  打开主窗口                菜单栏图标的菜单项：把主窗口调出来
  退出                      菜单栏图标的菜单项（只在菜单栏时 ⌘Q 只关窗口）；正在写微信时等写完再退
  打开登录项设置…          开机自动运行已登记、系统还没放行时才出现；在系统设置「登录项」里允许要本人点，是否待放行用 login status 读
界面有、命令暂缺：
  本构建提供以下入口；装机验收以 Chapter 当前登记和固定脚本为准：
  开机自动运行：unrevoke login；退出微信并继续（完成后重新打开微信）：patch/restore --quit-wechat；
  界面上一次写入的引擎日志与错误：unrevoke logs；使用 iCloud 记住配置：unrevoke config sync；
  导出配置：unrevoke config export；导入配置：unrevoke config import；检查更新：unrevoke update check；升级到新版：unrevoke update install。
命令入口：
  unrevoke login [status|on|off] [--json] [--dry-run] [--yes]
  unrevoke logs [--json]
  unrevoke guide [status|reset|seen] [--json] | picture --out <图.png>   首次引导：看过没有、下次打开再弹一次
  unrevoke config status [--json]
  unrevoke config export -o <file> [--json]
  unrevoke config import <配置文件、文件夹或 ZIP/RAR/7z> --yes|--dry-run [--json]
  unrevoke config sync on|off --yes [--dry-run] [--json]
  unrevoke config language [set system|zh-Hans|en --yes] [--dry-run] [--json]
  unrevoke update check [--json]
  unrevoke update install --yes [--dry-run] [--json]
  unrevoke update options [--auto-check on|off] [--auto-download on|off] [--auto-install on|off] [--interval 1..720]
                          [--skip <版本/build|clear>] [--remind 0..720] [--yes|--dry-run] [--json]
                  「软件更新」里的自动检查更新、检查间隔、自动下载新版、空闲时自动安装、跳过此版、明天提醒：不带选项只读
  config status/export/import/sync/language 与 update 由同包共享生命周期层处理；裸 config 与 config refresh 仍操作补丁库。
各命令 --help 看细节。
"""

let versionHelp = """
unrevoke version — 本命令行与所在 WeChatUnrevoke.app 的版本

用法：unrevoke version [--json]      也可写 unrevoke --version 或 -V
  --json   输出 {ok, version, build}
"""

let loginHelp = """
unrevoke login — 与界面同一个开机登录项
用法：unrevoke login [status|on|off] [--json] [--dry-run] [--yes]
status 只读；on/off 要 --yes，由同包主程序登记并回读。
系统里从没登记过（status 为 notFound）和界面一样算没开，on 照常登记。
--dry-run 不登记。系统要求批准时只报告，不打开设置或弹窗。
"""

/// 同包主程序：登录项和首次引导都要由它自己读写。
func mainProgram(missing: String) -> String {
    let executable = NSDictionary(contentsOfFile: contents + "/Info.plist")?["CFBundleExecutable"] as? String ?? "Unrevoke"
    let program = contents + "/MacOS/" + executable
    guard isExecutable(program) else { die("包内主程序不存在，\(missing)", Code.unavailable) }
    return program
}

func forward(_ result: RunResult) -> Never {
    if !result.out.isEmpty { FileHandle.standardOutput.write(Data(result.out.utf8)) }
    if !result.err.isEmpty { FileHandle.standardError.write(Data(result.err.utf8)) }
    exit(result.timedOut ? Code.busy : result.code)
}

func loginCommand(_ args: [String]) -> Never {
    let parsed = parse(args, flags: ["--json", "--dry-run", "--yes"], positionals: 1, help: loginHelp)
    let verb = parsed.positionals.first ?? "status"
    guard ["status", "on", "off"].contains(verb) else {
        usageError("login 只接受 status、on 或 off", json: parsed.json, help: loginHelp)
    }
    let forwarded = ["--login", verb] + ["--json", "--dry-run", "--yes"].filter(parsed.flags.contains)
    forward(run(mainProgram(missing: "无法读取或登记登录项"), forwarded, timeout: 30))
}

let logsHelp = """
unrevoke logs — 界面上一次写入的引擎日志与错误（只读）
用法：unrevoke logs [--json]
只读取本地记录，不启动界面、不查询微信、不导出或同步该记录。
没有记录时成功返回 exists=false；损坏或不可读时非 0 退出。
"""

func logsCommand(_ args: [String]) -> Never {
    let parsed = parse(args, flags: ["--json"], help: logsHelp)
    let url = URL(fileURLWithPath: supportDir).appendingPathComponent("Logs/last-write.json")
    do {
        let record = try WriteHistoryStore(recordURL: url).load()
        if parsed.json {
            let value: Any = try record.map { try JSONSerialization.jsonObject(with: JSONEncoder().encode($0)) } ?? NSNull()
            emit(["ok": true, "exists": record != nil, "record": value])
        } else if let record {
            print("上次写入：\(record.action) · \(record.completedAt)\n\(record.lastEngineLog)")
            print("错误：\(record.lastWriteError ?? "(none)")")
        } else { print("界面尚未留下写入记录") }
        exit(Code.ok)
    } catch {
        if parsed.json { emit(["ok": false, "error": "history_unreadable", "message": error.localizedDescription]) }
        else { warn(error.localizedDescription) }
        exit(Code.failed)
    }
}

// MARK: - second（界面的「第二个微信」一栏）

/// 与 GUI Engine.secondBundleID / secondWeChatPath 同值（tests/test_dispatcher.py 钉住）。
let secondBundleID = "com.tencent.xinWeChat2"
func secondPath() -> String {
    canonical(savedPrefs()["secondWeChatPath"] as? String ?? home + "/Applications/WeChat2.app")
}

let secondHelp = """
unrevoke second — 第二个微信（多开副本；= 界面的「第二个微信」一栏）

用法：unrevoke second [status] [--json]
      unrevoke second make [--quit-second --yes] [--dry-run] [--json]
      unrevoke second open [--json]
      unrevoke second another --yes [--dry-run] [--json]
      unrevoke second remove --yes [--quit-second] [--dry-run] [--json]

  status   只读：副本在不在、版本、是否在运行、是否落后于主微信（缺省动作）
  make     创建，或按主微信当前版本重做（= 「创建第二个微信」「更新副本」）。只读主微信（可以开着），
           不需要管理员；整包克隆后关掉副本的内置更新器、换成自己的包名并重签，约半分钟。
           --dry-run 只给出将要执行的引擎命令
  open     在后台打开副本
  another  同一个主微信再开一个（= 界面的「再开一个微信」），两边共用数据文件夹，不用迁移聊天记录；新窗口要登另一个账号，
           同一账号不要两边都登（需 --yes）。引擎没报告 multi_instance = patched 时以 65 拒绝
  remove   把副本移到废纸篓（需 --yes）；聊天记录在 ~/Library/Containers/com.tencent.xinWeChat2，不动。
           --dry-run 只说会做什么
  --quit-second  副本正在运行时，先请求它正常退出、等它连同辅助进程退净再继续（= 界面的「退出第二个微信并继续」）。
           只对 make、remove 有效，要同时带 --yes（--dry-run 不退出）；只请求所选位置上的那份副本退出，不强退，
           退不掉以 75 拒绝、不写；完成后不替你重新打开它（界面也不重开）

副本固定在 ~/Applications/WeChat2.app（偏好 secondWeChatPath 可改）、包名 com.tencent.xinWeChat2，有自己的登录和
聊天记录。副本正在运行、或界面与另一条 unrevoke 正在写时 make、remove 以 75 拒绝；不带 --quit-second 不会替你退出它。主微信的版本尚未收录（关不掉副本的更新器）
时引擎拒绝并以 1 退出，不留半成品；那个位置上放着别的东西时同样拒绝。
"""

/// 副本的任何进程（主进程与辅助进程）还在不在：与引擎一样按整个 Contents/MacOS/ 判断。nil = 查不了。
func secondProcessesRunning(_ path: String) -> Bool? {
    switch run("/usr/bin/pgrep", ["-f", path + "/Contents/MacOS/"]).code {
    case 0: return true
    case 1: return false
    default: return nil
    }
}

func secondState() -> [String: Any] {
    let path = secondPath()
    let info = NSDictionary(contentsOfFile: path + "/Contents/Info.plist")
    let ours = (info?["CFBundleIdentifier"] as? String) == secondBundleID
    let mainPath = canonical(guiTarget())
    let mainBuild = NSDictionary(contentsOfFile: mainPath + "/Contents/Info.plist")?["CFBundleVersion"] as? String
    let build = ours ? info?["CFBundleVersion"] as? String : nil
    let running = ours && secondProcessesRunning(path) == true
    return [
        "path": path, "bundle_id": secondBundleID, "data_path": home + "/Library/Containers/" + secondBundleID,
        "exists": ours, "build": build ?? NSNull(),
        "version": (ours ? (info?["WeChatBundleVersion"] as? String ?? info?["CFBundleShortVersionString"] as? String) : nil) ?? NSNull(),
        "running": running, "main_path": mainPath, "main_build": mainBuild ?? NSNull(),
        "outdated": ours && build != nil && mainBuild != nil && build != mainBuild,
    ]
}

func secondCommand(_ args: [String]) -> Never {
    let sub = subcommand(args)
    let action = sub?.word ?? "status"
    let parsed = parse(sub?.rest ?? args, flags: ["--json", "--dry-run", "--yes", "--quit-second"], help: secondHelp)
    let json = parsed.json
    let dryRun = parsed.flags.contains("--dry-run")
    let quitSecond = parsed.flags.contains("--quit-second")
    if quitSecond && !["make", "remove"].contains(action) {
        usageError("--quit-second 只用于 make、remove（= 界面的「退出第二个微信并继续」）", json: json, help: secondHelp)
    }
    if quitSecond && !dryRun && !parsed.flags.contains("--yes") {
        usageError("--quit-second 会请求正在运行的第二个微信退出：确认请同时加 --yes（界面里是确认对话框），或先用 --dry-run 看计划",
                   json: json, help: secondHelp)
    }
    var state = secondState()
    state["action"] = action
    func finish(_ ok: Bool, _ code: Int32, _ result: String, _ message: String, _ extra: [String: Any] = [:]) -> Never {
        if json {
            emit(state.merging(["ok": ok, "result": result, "message": message, "exit_code": Int(code)]) { $1 }
                .merging(extra) { $1 })
        } else if ok { print(message) } else { warn("unrevoke second \(action)：" + message) }
        exit(code)
    }
    let path = state["path"] as! String
    let exists = state["exists"] as! Bool
    let running = state["running"] as! Bool
    /// --dry-run 时报告要不要退出；真跑时由 stopSecondIfRunning 改成实际请求过没有。
    var quitReport: [String: Any] = quitSecond ? ["quit_second": true, "quit_requested": false] : [:]
    /// 副本在跑：不带 --quit-second 以 75 拒绝；带了就只请求所选位置上的那份副本正常退出（界面同样 terminate，
    /// 不强退），等 Contents/MacOS/ 下的进程全部退净再继续；退不掉或查不了以 75 拒绝，不写。
    func stopSecondIfRunning() {
        guard running else { return }
        guard quitSecond else {
            finish(false, Code.busy, "refused",
                   "第二个微信正在运行。先完全退出它，或加 --quit-second --yes 让命令请求它退出后继续（= 界面的「退出第二个微信并继续」）；不带该参数不会代为退出")
        }
        quitReport["quit_requested"] = true
        let stopped = WeChatProcessControl.cooperative(bundleID: secondBundleID).quitAndWait(target: path) {
            secondProcessesRunning(path)
        }
        guard stopped else {
            finish(false, Code.busy, "refused", "第二个微信没有退出（只请求它正常退出，不强退）；没有写入。自己退出它后再试", quitReport)
        }
    }
    /// make 与 remove 真动手前都拿写锁，和界面一致：不复制写到一半的微信，也不删正在重做的副本。
    func lockOrFinish() {
        guard let problem = lockWrites() else { return }
        let busy = problem == "busy"
        finish(false, busy ? Code.busy : Code.failed, busy ? "refused" : "failed",
               busy ? "另一个写入（unrevoke 命令或界面）正在进行，等它结束再试" : problem, quitReport)
    }
    switch action {
    case "status":
        if json { state["ok"] = true; emit(state); exit(Code.ok) }
        if exists {
            print("第二个微信：\(path)")
            print("版本 \(state["version"] as? String ?? "?")（build \(state["build"] as? String ?? "?")）" +
                  ((state["outdated"] as! Bool) ? "，落后于主微信 build \(state["main_build"] as? String ?? "?")：unrevoke second make 更新" : "") +
                  (running ? "，运行中" : "，未运行"))
        } else {
            print("还没有第二个微信：unrevoke second make 创建到 \(path)")
        }
        exit(Code.ok)
    case "make":
        requireEngine(json: json)
        let mainPath = state["main_path"] as! String
        guard fm.fileExists(atPath: mainPath) else { finish(false, Code.noApp, "refused", "找不到主微信 \(mainPath)") }
        let command = ["clone", "-a", mainPath, "--to", path, "--bundle-id", secondBundleID] + configArgs([])
        if dryRun {
            finish(true, Code.ok, exists ? "would_update" : "would_create", "将执行：wechattweak " + command.joined(separator: " "),
                   ["dry_run": true, "command": [engine] + command].merging(quitReport) { $1 })
        }
        lockOrFinish()
        stopSecondIfRunning()
        let result = run(engine, command, timeout: 600, environment: engineEnvironment())
        state = secondState().merging(["action": action]) { $1 }
        let extra: [String: Any] = ["command": [engine] + command, "engine_exit_code": Int(result.code),
                                    "engine_output": tail(result.combined, lines: 40)].merging(quitReport) { $1 }
        guard result.code == 0, !result.timedOut, state["exists"] as? Bool == true else {
            finish(false, Code.failed, "failed", result.timedOut ? "引擎 600 秒没跑完" : tail(result.combined, lines: 12), extra)
        }
        finish(true, Code.ok, exists ? "updated" : "created", "第二个微信已就绪：\(path)", extra)
    case "open":
        guard exists else { finish(false, Code.refused, "refused", "还没有第二个微信：先 unrevoke second make") }
        var clean = env
        clean["TZ"] = nil   // 终端里的 TZ 会被微信继承，时间显示会错
        let opened = run("/usr/bin/open", ["-g", path], environment: clean)
        guard opened.code == 0 else { finish(false, Code.failed, "failed", opened.combined) }
        finish(true, Code.ok, "opened", "已在后台打开 \(path)")
    case "another":
        requireEngine(json: json)
        let mainPath = state["main_path"] as! String
        guard fm.fileExists(atPath: mainPath) else { finish(false, Code.noApp, "refused", "找不到主微信 \(mainPath)") }
        guard doctorStatus(mainPath).status?["multi_instance"] as? String == "patched" else {
            finish(false, Code.refused, "refused", "这个微信现在不能直接再开一个：补丁库没有这个版本的点，或还没打补丁。可用 unrevoke second make 做副本")
        }
        let arguments = ["-n", "-g", mainPath]
        if dryRun { finish(true, Code.ok, "would_open", "将执行：open " + arguments.joined(separator: " "), ["dry_run": true]) }
        guard parsed.flags.contains("--yes") else {
            usageError("两边共用同一份数据：新窗口要登另一个账号，同一账号不要两边都登。确认请加 --yes（界面里是确认对话框）", json: json, help: secondHelp)
        }
        var clean = env
        clean["TZ"] = nil
        let opened = run("/usr/bin/open", arguments, environment: clean)
        guard opened.code == 0 else { finish(false, Code.failed, "failed", opened.combined) }
        finish(true, Code.ok, "opened", "已在后台再开一个 \(mainPath)，新窗口登另一个账号")
    case "remove":
        guard parsed.flags.contains("--yes") else { usageError("remove 需要 --yes 确认", json: json, help: secondHelp) }
        guard exists else { finish(true, Code.ok, "absent", "没有第二个微信，无需移除") }
        if dryRun {
            let plan = running ? (quitSecond ? "，先请求运行中的副本退出" : "；副本正在运行，实跑会以 75 拒绝（加 --quit-second 先请求它退出）") : ""
            finish(true, Code.ok, "would_remove", "会把 \(path) 移到废纸篓\(plan)（--dry-run，未动）",
                   ["dry_run": true].merging(quitReport) { $1 })
        }
        lockOrFinish()
        stopSecondIfRunning()
        do {
            try fm.trashItem(at: URL(fileURLWithPath: path), resultingItemURL: nil)
        } catch {
            finish(false, Code.failed, "failed", error.localizedDescription)
        }
        state = secondState().merging(["action": action]) { $1 }
        finish(true, Code.ok, "removed", "已移到废纸篓；聊天记录保留在 \(state["data_path"] as! String)", quitReport)
    default:
        usageError("未知动作 \(action)", json: json, help: secondHelp)
    }
}

func versionCommand(_ args: [String]) -> Never {
    let parsed = parse(args, flags: ["--json"], help: versionHelp)
    let info = versionInfo()
    if parsed.json {
        emit(["ok": true, "version": info.short, "build": info.build])
    } else {
        print("unrevoke \(info.short) (\(info.build))")
    }
    exit(Code.ok)
}

let guideHelp = """
unrevoke guide — 首次引导：第一次打开界面自己弹出，帮助菜单 → 首次引导随时再看
用法：unrevoke guide [status|reset|seen] [--json]
      unrevoke guide picture --out <图.png> [--json]
  status   看过没有、有哪几张功能卡、要的权限（只读）
  reset    下次打开界面时再弹一次
  seen     记成看过，不再自己弹
  picture  画成图，不上屏；APP_LIFECYCLE_LANGUAGE=en 画英文的
由同包主程序读写，界面和命令看的是同一份记录。
"""

func guideCommand(_ args: [String]) -> Never {
    if args.contains("--help") || args.contains("-h") { print(guideHelp); exit(Code.ok) }
    let result = run(mainProgram(missing: "无法读取首次引导"), ["guide"] + args, timeout: 30)
    forward(result)
}

func lifecycleCommand(_ verb: String, _ args: [String]) -> Int32 {
    UnrevokeLifecycle.run([verb] + args, executableURL: URL(fileURLWithPath: executablePath()), defaultsDomain: prefsDomain)
}

var registry = AppCommands(name: "unrevoke", title: "WeChatUnrevoke") {
    let info = versionInfo()
    return "\(info.short) (\(info.build))"
}
registry.mounts = [
    .init("doctor", .read, "查看微信保护状态与诊断", features: ["": [
        "状态卡（防撤回已生效、还没打补丁、部分保护、版本未收录、签名权限掉了、字节对不上）",
        "详情（微信版本、防撤回、拦截自动更新、签名权限、签名、系统完整性保护、需要管理员密码）",
        "重新检查", "出错提示（找不到微信、引擎体检报错）", "复制诊断报告",
        "微信更新后的系统通知（已自动打回或需要处理）"]], run: { doctorCommand($0) }),
    .init("versions", .read, "查看支持版本", run: { versionsCommand($0) }),
    .init("patch", .write, "开启或补齐防撤回", features: [
        "": ["开启防撤回", "补齐"],
        "--quit-wechat": ["退出微信并继续（完成后重新打开微信）"]
    ], run: { writeCommand("patch", $0) }),
    .init("restore", .write, "还原微信", features: ["": ["还原微信"]], run: { writeCommand("restore", $0) }),
    .init("settings", .read, "微信保护偏好", features: ["": ["防撤回方式", "微信更新后自动打回补丁"],
                                                      "set show-in": ["显示位置（只在 Dock、只在菜单栏、两处都有）"]],
          subs: [.init("set", .write)], run: { settingsCommand($0) }),
    .init("login", .read, "开机自动运行", features: ["": ["开机自动运行"]],
          subs: [.init("on", .write), .init("off", .write)], run: { loginCommand($0) }),
    .init("logs", .read, "上一次写入的日志", features: [
        "": ["界面上一次写入的引擎日志与错误（出错提示里的写入失败、诊断报告末两段）"]
    ], run: { logsCommand($0) }),
    .init("config", .read, "补丁库、界面语言和配置", features: [
        "": ["补丁库联网更新（启动时自动，更新后提示「补丁库已更新」）"],
        "sync": ["使用 iCloud 记住配置"], "export": ["导出配置"], "import": ["导入配置"],
        "language": ["界面语言（当前选择、可选值、要不要重新打开才生效）"],
        "language set": ["界面语言（改成跟随系统 / 简体中文 / English）"]
    ], subs: [.init("refresh", .write), .init("sync", .write), .init("export", .write),
              .init("import", .write), .init("language set", .write)], run: { args in
        if UnrevokeLifecycle.handles(["config"] + args) { return lifecycleCommand("config", args) }
        configCommand(args)
    }),
    .init("second", .read, "查看或管理第二个微信", features: [
        "": ["第二个微信（创建、更新副本、打开、移除；多开副本的现状）"],
        "make --quit-second": ["第二个微信正在运行时「退出第二个微信并继续」（更新副本、移除前）"]
    ], subs: [.init("make", .write), .init("open", .write), .init("remove", .write)], run: { secondCommand($0) }),
    .init("shortcuts", .read, "查看或设置应用快捷键", features: [
        "": ["应用快捷键：启用重新检查快捷键"],
        "set": ["应用快捷键：按键组合（⌘R / ⇧⌘R / ⌥⌘R）"]
    ], subs: [.init("on", .write), .init("off", .write), .init("set", .write)], run: { shortcutsCommand($0) }),
    .init("update", .read, "检查更新与软件更新选项", features: [
        "check": ["检查更新"], "install": ["升级到新版"],
        "options": ["软件更新：自动检查更新", "软件更新：检查间隔", "软件更新：自动下载新版",
                    "软件更新：空闲时自动安装", "软件更新：跳过此版", "软件更新：明天提醒"]
    ], subs: [.init("install", .write)], run: { lifecycleCommand("update", $0) }),
    .init("guide", .read, "首次引导", features: [
        "": ["首次引导（第一次打开自己弹出，帮助菜单随时再看）"],
        "reset": ["首次引导下次打开再弹一次"]
    ], subs: [.init("reset", .write), .init("seen", .write), .init("picture", .write)], run: { guideCommand($0) }),
    .init("version", .read, "查看版本", features: ["": ["当前版本（「设置」窗口标题行）"]],
          aliases: ["--version", "-V"], run: { versionCommand($0) })
]
registry.reserved = [
    .init("去下载微信", .human, "在 mac.weixin.qq.com 下载微信"),
    .init("安装教程与使用帮助", .human, "在浏览器打开帮助页"),
    .init("管理员密码授权框", .human, "系统授权弹窗需人工输入密码"),
    .init("通知授权", .human, "macOS 的通知授权需人工确认"),
    .init("设置…", .human, "打开应用的设置窗口（⌘,）"),
    .init("打开登录项设置…", .human, "打开系统设置并确认是否允许登录项"),
    .init("界面语言改后「立即重新打开」", .human, "重新打开界面以应用新语言"),
    .init("显示位置改后「立即重新打开」", .human, "重新打开界面以应用新的显示位置"),
    .init("打开主窗口", .human, "菜单栏图标的菜单项：调出主窗口"),
    .init("退出", .human, "菜单栏图标的菜单项：退出应用")
]

let arguments = Array(CommandLine.arguments.dropFirst())
// `unrevoke --json doctor` 与 `unrevoke doctor --json` 等价；-h/--version 等开头的照旧按第一个参数分派。
let (command, rest): (String?, [String]) = subcommand(arguments).map { ($0.word, $0.rest) }
    ?? (arguments.first, Array(arguments.dropFirst()))
if let command, command == "manifest" ||
    registry.mounts.contains(where: { $0.verb == command || $0.aliases.contains(command) }) {
    exit(registry.run([command] + rest))
}
switch command {
case nil, "-h", "--help", "help":
    print(usage)
    exit(Code.ok)
default: usageError("未知命令 \(command!)", json: arguments.contains("--json"), help: usage)
}
