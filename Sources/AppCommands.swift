import Foundation

/// AppCommands — the declare-once command layer (2026-11-24).
///
/// A product declares each capability ONE time: a `Command` (its words, whether it reads or writes, the window
/// feature it stands for, its arguments, and a closure that calls the same engine the window calls) or a `Setting`
/// (one stored value the window binds to). From that single declaration this file produces everything that used to
/// be written by hand in every product:
///   · dispatch, argument parsing and unknown-argument errors
///   · top-level `--help` with the four things the agent-cli convention asks for (read and write commands,
///     the `--json` shape, the exit-code table, the window-only items), and `help <command>` / `<command> --help`
///   · `--json` envelopes: {"ok": true, "schema": n, "command": "…", …} and
///     {"ok": false, "error": {"code": "…", "message": "…"}}; exit codes 0 / 1 / 2
///   · `--yes` on writes, `settings list | get | set | reset` for every declared Setting
///   · `manifest --json`: the machine-readable list of commands, settings and window-only items that
///     ../agent_cli_manifest.py turns into the component's `sop.agent_cli` registration
///
/// Adding a capability later is one `Command(...)` or one `Setting(...)`; nothing else changes.
/// Hand-written command code that already exists is mounted with `Mount` (it keeps its exact output) so a product
/// can adopt this layer without rewriting stable commands; what no declaration claims goes to `fallback`, the old
/// dispatcher, so its unknown-command and odd-spelling answers stay byte-for-byte too
/// (../agent_cli_migrate.py writes the Mount / Reserved skeleton from an existing registration).
/// A mount says what the layer cannot see in old code: which of its sub-commands read and which write (`subs`),
/// and the exit statuses it returns besides 0 / 1 / 2 (`exits`). The help's command table and its one exit-code
/// table, and the manifest, are built from that, so a product's notes need not repeat either.
/// `version` is built in: `--json` gives JSON, extra arguments are a usage error, and `--version` means the same.
/// A product that mounted its own `version` keeps its own; one that moved over with only an old `--version` leaves
/// that spelling to its `fallback` and takes the built-in word.
/// A setting changed by a command reaches the running app: `announceSettingsChanged` posts the shared layer's
/// "configuration changed" notification (the default `settingsChanged`), `AppLifecycleCLI.follow` or `followSettings`
/// receives it. `isCommandLine` is the one rule for "were we started as a command or as the app".
/// Foundation only; no window, no permission request.
struct AppCommands {
    enum Kind: String { case read, write }

    struct Failure: Error {
        let exit: Int32
        let code: String
        let message: String
        var extra: [String: Any] = [:]
        static func usage(_ message: String) -> Failure { Failure(exit: 2, code: "usage", message: message) }
        static func failed(_ code: String, _ message: String, extra: [String: Any] = [:]) -> Failure {
            Failure(exit: 1, code: code, message: message, extra: extra)
        }
    }

    /// `--name VALUE` when `value` names the placeholder, a bare `--name` flag when it is nil.
    struct Option {
        let name: String
        let value: String?
        let help: String
        init(_ name: String, value: String? = nil, _ help: String) {
            self.name = name.hasPrefix("--") ? String(name.dropFirst(2)) : name
            self.value = value
            self.help = help
        }
    }

    struct Positional {
        let name: String
        let help: String
        var optional = false
        var variadic = false
        init(_ name: String, _ help: String, optional: Bool = false, variadic: Bool = false) {
            self.name = name; self.help = help; self.optional = optional; self.variadic = variadic
        }
    }

    struct Invocation {
        var positionals: [String] = []
        var values: [String: String] = [:]
        var flags: Set<String> = []
        var json: Bool { flags.contains("json") }
        func flag(_ name: String) -> Bool { flags.contains(name) }
        func string(_ name: String) -> String? { values[name] }
        func int(_ name: String) throws -> Int? {
            guard let raw = values[name] else { return nil }
            guard let number = Int(raw) else { throw Failure.usage("--\(name) 要一个整数，收到「\(raw)」") }
            return number
        }
        func at(_ index: Int) -> String? { positionals.indices.contains(index) ? positionals[index] : nil }
    }

    /// `body` is merged into the JSON envelope; `text` is what a person sees without `--json`.
    struct Output {
        var body: [String: Any]
        var text: String
        init(_ body: [String: Any] = [:], text: String = "") { self.body = body; self.text = text }
    }

    struct Command {
        let path: [String]
        let kind: Kind
        let summary: String
        /// The window features this command stands for, in the window's own wording (→ sop.agent_cli features).
        let features: [String]
        var positionals: [Positional] = []
        var options: [Option] = []
        /// Writes ask for `--yes` unless a product says its existing behaviour is otherwise.
        var confirm: Bool
        var exits: [Int32: String] = [:]
        let run: (Invocation) throws -> Output

        init(_ words: String, _ kind: Kind, _ summary: String, features: [String] = [],
             positionals: [Positional] = [], options: [Option] = [], confirm: Bool? = nil,
             exits: [Int32: String] = [:], run: @escaping (Invocation) throws -> Output) {
            self.path = words.split(separator: " ").map(String.init)
            self.kind = kind; self.summary = summary; self.features = features
            self.positionals = positionals; self.options = options
            self.confirm = confirm ?? (kind == .write)
            self.exits = exits; self.run = run
        }
        var words: String { path.joined(separator: " ") }
    }

    /// Existing hand-written command code, kept byte-for-byte: it receives the raw arguments after its verb and
    /// returns the exit status. It still shows up in help and in the manifest.
    struct Mount {
        /// One sub-command of the mounted code, for the help and the manifest only (the mounted code still does its
        /// own dispatch and its own `--yes`): the words after the verb, whether it reads or writes, and one line on
        /// what it does. Name the ones whose read/write differs from the verb's. With a summary on each, the generated
        /// table says what the product's old usage list said, and that list need not be kept in `notes`.
        struct Sub {
            let words: String
            let kind: Kind
            let summary: String
            init(_ words: String, _ kind: Kind, _ summary: String = "") { self.words = words; self.kind = kind; self.summary = summary }
        }
        let verb: String
        /// Read or write for the verb as a whole: it holds for every sub-command that `subs` does not name.
        let kind: Kind
        let summary: String
        /// Sub-words and the features each stands for, e.g. ["status": ["配置与更新 · 当前状态"]]; "" is the verb alone.
        let features: [String: [String]]
        /// Other first words that mean the same, e.g. `--version` for a mounted `version` (a mount named like a
        /// built-in replaces it, so the old output stays). The closure gets the arguments after the word either way.
        let aliases: [String]
        /// Sub-commands with their own read/write, in the order the help lists them. Optional.
        let subs: [Sub]
        /// Exit statuses the mounted code returns besides 0 / 1 / 2, e.g. [69: "引擎未连接"]. They join the one
        /// exit-code table of the top-level help (first declaration of a status wins). Optional.
        let exits: [Int32: String]
        let run: ([String]) -> Int32
        init(_ verb: String, _ kind: Kind, _ summary: String, features: [String: [String]] = [:], aliases: [String] = [],
             subs: [Sub] = [], exits: [Int32: String] = [:], run: @escaping ([String]) -> Int32) {
            self.verb = verb; self.kind = kind; self.summary = summary; self.features = features; self.aliases = aliases
            self.subs = subs; self.exits = exits; self.run = run
        }
        /// The full words of a sub-command: "config language set"; an empty sub is the verb alone.
        func words(_ sub: Sub) -> String { sub.words.isEmpty ? verb : verb + " " + sub.words }
    }

    struct Setting {
        enum Value {
            case bool
            case int(ClosedRange<Int>)
            case string
            case choice([String])
            var label: String {
                switch self {
                case .bool: return "on|off"
                case .int(let range): return "\(range.lowerBound)…\(range.upperBound)"
                case .string: return "文字"
                case .choice(let all): return all.joined(separator: "|")
                }
            }
        }
        /// The word used on the command line (`settings set <name> …`).
        let name: String
        /// The key in the product's preferences, the same one the window's control is bound to.
        let key: String
        /// The control's label in the window (→ sop.agent_cli feature).
        let feature: String
        let value: Value
        let fallback: Any
        init(_ name: String, key: String, feature: String, _ value: Value, default fallback: Any) {
            self.name = name; self.key = key; self.feature = feature; self.value = value; self.fallback = fallback
        }
    }

    /// A feature that has no command: only a person can do it or it only makes sense in the window (`human`),
    /// it lives only on that device (`device`), or it is still to be built (`missing`).
    struct Reserved {
        enum Kind: String { case human, device, missing }
        let feature: String
        let kind: Kind
        let reason: String
        init(_ feature: String, _ kind: Kind, _ reason: String) { self.feature = feature; self.kind = kind; self.reason = reason }
    }

    // MARK: - Declaration

    let name: String
    let title: String
    let version: () -> String
    var schema = 1
    var commands: [Command] = []
    var mounts: [Mount] = []
    var settings: [Setting] = []
    var reserved: [Reserved] = []
    /// Window features answered by a built-in command, e.g. ["help": ["用途说明"], "version": ["关于"]].
    var builtinFeatures: [String: [String]] = [:]
    /// Extra lines for the top-level help, e.g. the sub-commands of a mounted command.
    var notes: [String] = []
    /// Replaces the `--json` paragraph of the top-level help. For a product whose mounted commands keep an older
    /// output shape than the layer's own: say what they print, or the help promises a shape they do not have.
    var jsonHelp: String?
    /// The old hand-written dispatcher of a product that moved over: it gets the whole argument list whenever no
    /// declaration claims the first word (no arguments at all included), so those answers stay exactly as they were.
    var fallback: (([String]) -> Int32)?
    /// Where settings live: the product's own preferences domain, so the window sees a command's change.
    var defaults: UserDefaults = .standard
    /// Called after `settings set | reset` changed a setting (its name). The default tells a running copy of the app
    /// (see `announceSettingsChanged`); a product with its own channel to the app replaces it.
    var settingsChanged: (String) -> Void = { _ in AppCommands.announceSettingsChanged() }
    var out: (String) -> Void = { FileHandle.standardOutput.write(Data(($0 + "\n").utf8)) }
    var err: (String) -> Void = { FileHandle.standardError.write(Data(($0 + "\n").utf8)) }

    init(name: String, title: String, version: @escaping () -> String) {
        self.name = name; self.title = title; self.version = version
    }

    static let builtins = ["help", "manifest", "version"]

    // MARK: - Run

    func run(_ arguments: [String]) -> Int32 {
        var arguments = arguments
        let wantsJSON = arguments.contains("--json")
        guard var first = arguments.first else {
            if let fallback { return fallback(arguments) }
            err(help()); return 2
        }
        if first == "--help" || first == "-h" { out(help()); return 0 }
        // A mount answers before the built-ins, so a mounted `version` (alias `--version`) keeps the old output.
        if let mount = mounts.first(where: { $0.verb == first || $0.aliases.contains(first) }) {
            return mount.run(Array(arguments.dropFirst()))
        }
        if first == "--version" {
            // No mount claimed this spelling. In a product that moved over it is the old dispatcher's to answer, as it
            // always did. Otherwise it is the word `version`: `--json` gives JSON, anything extra is a usage error.
            if let fallback { return fallback(arguments) }
            first = "version"; arguments[0] = first
            if let mount = mounts.first(where: { $0.verb == first }) { return mount.run(Array(arguments.dropFirst())) }
        }
        if first == "help" {
            let topic = arguments.dropFirst().filter { !$0.hasPrefix("-") }
            if topic.isEmpty { out(help()); return 0 }
            // Help for mounted code is that code's own `--help`.
            if let mount = mounts.first(where: { $0.verb == topic.first }) { return mount.run(Array(topic.dropFirst()) + ["--help"]) }
            guard let text = help(topic: Array(topic)) else {
                return fail("help", .usage("没有「\(topic.joined(separator: " "))」这个命令"), json: wantsJSON)
            }
            out(text); return 0
        }
        let all = commands + builtinCommands()
        // Longest declared path that prefixes the arguments wins: `relay view` before `relay`.
        let words = arguments.prefix { !$0.hasPrefix("-") }
        guard let command = all.filter({ Array(words.prefix($0.path.count)) == $0.path })
            .max(by: { $0.path.count < $1.path.count }) else {
            let group = all.filter { $0.path.first == first }
            if !group.isEmpty {
                let next = group.map { $0.path.dropFirst().joined(separator: " ") }.joined(separator: " | ")
                return fail(first, .usage("\(first) 后面要接：\(next)"), json: wantsJSON)
            }
            if let fallback { return fallback(arguments) }
            return fail("usage", .usage(first.hasPrefix("-") ? "未知参数「\(first)」" : "未知命令「\(first)」"), json: wantsJSON)
        }
        let rest = Array(arguments.dropFirst(command.path.count))
        if rest.contains("--help") || rest.contains("-h") { out(help(command)); return 0 }
        do {
            let invocation = try parse(rest, for: command)
            if command.confirm && !invocation.flag("yes") {
                throw Failure(exit: 2, code: "confirmation_required", message: "\(name) \(command.words) 会改动状态，确认后加 --yes")
            }
            let output = try command.run(invocation)
            if invocation.json {
                var body: [String: Any] = ["ok": true, "schema": schema, "command": command.words]
                body.merge(output.body) { base, _ in base }
                out(Self.json(body))
            } else {
                out(output.text.isEmpty ? Self.plain(output.body) : output.text)
            }
            return 0
        } catch let failure as Failure {
            return fail(command.words, failure, json: wantsJSON)
        } catch {
            return fail(command.words, .failed("failed", error.localizedDescription), json: wantsJSON)
        }
    }

    private func fail(_ command: String, _ failure: Failure, json: Bool) -> Int32 {
        err("\(name): \(failure.message)" + (failure.exit == 2 ? "\n\(name) --help 查看全部命令。" : ""))
        if json {
            var body: [String: Any] = ["ok": false, "schema": schema, "command": command,
                                       "error": ["code": failure.code, "message": failure.message]]
            body.merge(failure.extra) { base, _ in base }
            out(Self.json(body))
        }
        return failure.exit
    }

    private func parse(_ arguments: [String], for command: Command) throws -> Invocation {
        var result = Invocation()
        var options = Dictionary(uniqueKeysWithValues: command.options.map { ($0.name, $0) })
        options["json"] = Option("json", "输出 JSON")
        if command.confirm { options["yes"] = Option("yes", "确认执行") }
        var index = 0
        while index < arguments.count {
            let argument = arguments[index]
            index += 1
            guard argument.hasPrefix("--"), argument.count > 2 else { result.positionals.append(argument); continue }
            var key = String(argument.dropFirst(2))
            var inline: String?
            if let equals = key.firstIndex(of: "=") { inline = String(key[key.index(after: equals)...]); key = String(key[..<equals]) }
            guard let option = options[key] else { throw Failure.usage("\(name) \(command.words) 不认识参数「--\(key)」") }
            if option.value == nil {
                guard inline == nil else { throw Failure.usage("--\(key) 不接值") }
                result.flags.insert(key)
            } else if let inline {
                result.values[key] = inline
            } else {
                guard index < arguments.count else { throw Failure.usage("--\(key) 后面要接 \(option.value ?? "值")") }
                result.values[key] = arguments[index]
                index += 1
            }
        }
        let required = command.positionals.filter { !$0.optional }.count
        let unlimited = command.positionals.last?.variadic ?? false
        if result.positionals.count < required {
            throw Failure.usage("用法：\(usage(command))")
        }
        if !unlimited && result.positionals.count > command.positionals.count {
            throw Failure.usage("多出的参数「\(result.positionals[command.positionals.count])」。用法：\(usage(command))")
        }
        return result
    }

    // MARK: - Built-in commands

    private func builtinCommands() -> [Command] {
        var list = [
            Command("version", .read, "版本") { _ in Output(["version": self.version()], text: "\(self.title) \(self.version())") },
            Command("manifest", .read, "本命令行的完整清单（命令、设置项、仅在窗口中的项）") { _ in
                Output(self.manifest(), text: Self.json(self.manifest()))
            },
        ]
        list.removeAll { builtin in mounts.contains { $0.verb == builtin.words } }
        guard !settings.isEmpty else { return list }
        let names = settings.map(\.name).joined(separator: "|")
        list += [
            Command("settings list", .read, "列出全部设置项的当前值", features: []) { _ in
                let rows = self.settings.map(self.row)
                return Output(["settings": rows], text: rows.map { "\($0["name"] ?? "")\t\(Self.show($0["value"]))\t\($0["feature"] ?? "")" }.joined(separator: "\n"))
            },
            Command("settings get", .read, "读一项设置", positionals: [Positional("name", names)]) { call in
                let setting = try self.setting(call.at(0))
                let row = self.row(setting)
                return Output(row, text: Self.show(row["value"]))
            },
            Command("settings set", .write, "改一项设置（窗口里的同一项跟着变）",
                    positionals: [Positional("name", names), Positional("value", "新值")]) { call in
                let setting = try self.setting(call.at(0))
                let value = try self.coerce(call.at(1) ?? "", setting)
                self.defaults.set(value, forKey: setting.key)
                self.defaults.synchronize()
                self.settingsChanged(setting.name)
                let row = self.row(setting)
                return Output(row, text: "\(setting.feature)：\(Self.show(row["value"]))")
            },
            Command("settings reset", .write, "把一项设置恢复默认", positionals: [Positional("name", names)]) { call in
                let setting = try self.setting(call.at(0))
                self.defaults.removeObject(forKey: setting.key)
                self.defaults.synchronize()
                self.settingsChanged(setting.name)
                let row = self.row(setting)
                return Output(row, text: "\(setting.feature)：\(Self.show(row["value"]))（默认）")
            },
        ]
        return list
    }

    private func setting(_ name: String?) throws -> Setting {
        guard let found = settings.first(where: { $0.name == name }) else {
            throw Failure.usage("没有「\(name ?? "")」这项设置。可用：\(settings.map(\.name).joined(separator: "、"))")
        }
        return found
    }

    private func row(_ setting: Setting) -> [String: Any] {
        let stored = defaults.object(forKey: setting.key)
        return ["name": setting.name, "key": setting.key, "feature": setting.feature, "type": setting.value.label,
                "value": typed(stored ?? setting.fallback, setting), "default": typed(setting.fallback, setting),
                "is_default": stored == nil]
    }

    /// Preferences hand numbers back as NSNumber; give JSON a real true/false for a switch and a number for a count.
    private func typed(_ value: Any, _ setting: Setting) -> Any {
        switch setting.value {
        case .bool: return (value as? Bool) ?? ((value as? NSNumber)?.boolValue ?? false)
        case .int: return (value as? Int) ?? ((value as? NSNumber)?.intValue ?? 0)
        case .string, .choice: return "\(value)"
        }
    }

    private func coerce(_ raw: String, _ setting: Setting) throws -> Any {
        switch setting.value {
        case .bool:
            if ["on", "true", "1", "yes"].contains(raw.lowercased()) { return true }
            if ["off", "false", "0", "no"].contains(raw.lowercased()) { return false }
            throw Failure.usage("\(setting.name) 只接 on 或 off，收到「\(raw)」")
        case .int(let range):
            guard let number = Int(raw), range.contains(number) else {
                throw Failure.usage("\(setting.name) 要 \(range.lowerBound) 到 \(range.upperBound) 的整数，收到「\(raw)」")
            }
            return number
        case .string:
            return raw
        case .choice(let all):
            guard all.contains(raw) else { throw Failure.usage("\(setting.name) 只接 \(all.joined(separator: "、"))，收到「\(raw)」") }
            return raw
        }
    }

    // MARK: - Manifest

    /// Everything a registration needs. `features` is already in the sop.agent_cli shape.
    func manifest() -> [String: Any] {
        let all = commands + builtinCommands()
        var features: [[String: Any]] = []
        for command in commands {
            for feature in command.features { features.append(["name": feature, "command": "\(name) \(command.words)"]) }
        }
        for (words, labels) in builtinFeatures.sorted(by: { $0.key < $1.key }) {
            for label in labels { features.append(["name": label, "command": "\(name) \(words)"]) }
        }
        for mount in mounts {
            for (sub, labels) in mount.features.sorted(by: { $0.key < $1.key }) {
                for label in labels { features.append(["name": label, "command": "\(name) \(mount.verb)" + (sub.isEmpty ? "" : " \(sub)")]) }
            }
        }
        for setting in settings { features.append(["name": setting.feature, "command": "\(name) settings set"]) }
        for item in reserved { features.append(["name": item.feature, item.kind.rawValue: item.reason]) }
        return [
            "name": name, "title": title, "version": version(), "manifest": 1,
            "commands": all.map { command -> [String: Any] in
                ["command": command.words, "kind": command.kind.rawValue, "summary": command.summary,
                 "features": command.features, "confirm": command.confirm, "usage": usage(command)]
            } + mounts.map { mount -> [String: Any] in
                var entry: [String: Any] = ["command": mount.verb, "kind": mount.kind.rawValue, "summary": mount.summary,
                                            // Sorted like `features` below: dictionary order differs from run to run.
                                            "features": mount.features.sorted { $0.key < $1.key }.flatMap { $0.value }, "mounted": true]
                // Only when declared: `kind` above is the verb's, these are the sub-commands that have their own.
                if !mount.subs.isEmpty {
                    entry["subcommands"] = mount.subs.map { ["command": mount.words($0), "kind": $0.kind.rawValue, "summary": $0.summary] }
                }
                return entry
            },
            "settings": settings.map(row),
            "features": features,
        ]
    }

    // MARK: - Help

    func usage(_ command: Command) -> String {
        var parts = [name, command.words]
        parts += command.positionals.map { $0.optional ? "[\($0.name)\($0.variadic ? "…" : "")]" : "<\($0.name)\($0.variadic ? "…" : "")>" }
        parts += command.options.map { option in option.value.map { "[--\(option.name) \($0)]" } ?? "[--\(option.name)]" }
        if command.confirm { parts.append("--yes") }
        parts.append("[--json]")
        return parts.joined(separator: " ")
    }

    func help(_ command: Command) -> String {
        var lines = ["\(usage(command))", "", command.summary + (command.kind == .read ? "（只读）" : "（会改动，要加 --yes）")]
        if !command.positionals.isEmpty {
            lines += ["", "参数："] + command.positionals.map { "  \($0.name)  \($0.help)" }
        }
        if !command.options.isEmpty {
            lines += ["", "选项："] + command.options.map { "  --\($0.name)\($0.value.map { " " + $0 } ?? "")  \($0.help)" }
        }
        if !command.features.isEmpty { lines += ["", "对应窗口里的：" + command.features.joined(separator: "、")] }
        if !command.exits.isEmpty {
            lines += ["", "另有退出码："] + command.exits.sorted { $0.key < $1.key }.map { "  \($0.key)  \($0.value)" }
        }
        return lines.joined(separator: "\n")
    }

    func help(topic: [String]) -> String? {
        let all = commands + builtinCommands()
        if let exact = all.first(where: { $0.path == topic }) { return help(exact) }
        let group = all.filter { Array($0.path.prefix(topic.count)) == topic }
        guard !group.isEmpty else { return nil }
        return group.map { "  \(usage($0))\n      \($0.summary)" }.joined(separator: "\n")
    }

    /// Top-level help. Each command starts its line with its own words so a registration check that looks for
    /// "the sub-command listed at the start of a line" finds it.
    func help() -> String {
        let all = commands + builtinCommands()
        var listed = all.map { $0.words } + mounts.map { $0.verb }
        for mount in mounts { listed += mount.subs.map { mount.words($0) } }
        let width = listed.map { $0.count }.max() ?? 8
        func line(_ words: String, _ summary: String) -> String {
            "  " + words.padding(toLength: max(width, words.count) + 2, withPad: " ", startingAt: 0) + summary
        }
        // One table per kind: the declared commands, then each mount — its verb under the verb's own kind, the
        // sub-commands it named under theirs (`config get` among the reads although `config` as a whole writes).
        func rows(_ kind: Kind) -> [String] {
            var rows = all.filter { $0.kind == kind }.map { line($0.words, $0.summary + (kind == .write && $0.confirm ? "  --yes" : "")) }
            for mount in mounts {
                if mount.kind == kind { rows.append(line(mount.verb, mount.summary)) }
                for sub in mount.subs where sub.kind == kind {
                    rows.append(sub.summary.isEmpty ? "  " + mount.words(sub) : line(mount.words(sub), sub.summary))
                }
            }
            return rows
        }
        var lines = ["\(title) \(version()) · 命令行", "用法：\(name) <命令> [参数] [--json]", ""]
        lines.append("读命令（不改任何东西）：")
        lines += rows(.read)
        let writes = rows(.write)
        if !writes.isEmpty { lines += ["", "写命令（会改动；标了 --yes 的要加 --yes 才执行）："] + writes }
        if !settings.isEmpty {
            lines += ["", "设置项（\(name) settings list | get <名字> | set <名字> <值> --yes | reset <名字> --yes）："]
            let pad = settings.map { $0.name.count }.max() ?? 8
            lines += settings.map { "    " + $0.name.padding(toLength: pad + 2, withPad: " ", startingAt: 0) + "\($0.value.label)  \($0.feature)" }
        }
        lines += ["", jsonHelp ?? "--json 输出：成功 {\"ok\": true, \"schema\": \(schema), \"command\": \"…\", …}；"
                  + "失败 {\"ok\": false, \"error\": {\"code\": \"稳定短码\", \"message\": \"原因\"}}，原因同时写到标准错误。"]
        var exits: [Int32: String] = [0: "成功（查无结果也算成功）", 1: "操作失败", 2: "用法错误，或写命令没加 --yes"]
        for command in commands { exits.merge(command.exits) { base, _ in base } }
        for mount in mounts { exits.merge(mount.exits) { base, _ in base } }   // mounted code's own statuses: one table
        lines += ["", "退出码："] + exits.sorted { $0.key < $1.key }.map { "  \($0.key)  \($0.value)" }
        let windowOnly = reserved.filter { $0.kind != .missing }
        lines += ["", "仅在窗口中："] + (windowOnly.isEmpty ? ["  （没有：窗口里的每一项都有命令）"] : windowOnly.map { "  \($0.feature) —— \($0.reason)" })
        let missing = reserved.filter { $0.kind == .missing }
        if !missing.isEmpty { lines += ["", "还没有命令："] + missing.map { "  \($0.feature) —— \($0.reason)" } }
        if !notes.isEmpty { lines += [""] + notes }
        // A product that mounted its old `help` answers `help <word>` itself: do not promise the layer's per-command help.
        let ownHelp = mounts.contains { $0.verb == "help" }
        lines += ["", (ownHelp ? "" : "\(name) help <命令> 看单条说明；") + "\(name) manifest --json 是这份清单的机器可读版。"]
        return lines.joined(separator: "\n")
    }

    // MARK: - A command changed something → the running app

    /// The app this executable belongs to, also when it was started through a link (~/.local/bin/x →
    /// X.app/Contents/MacOS/X): `Bundle.main` is the link's folder then and has no identifier.
    static var appBundle: Bundle {
        if Bundle.main.bundleIdentifier != nil { return .main }
        var url = URL(fileURLWithPath: CommandLine.arguments.first ?? "").resolvingSymlinksInPath()
        while url.pathComponents.count > 1 {
            if url.pathExtension == "app", let bundle = Bundle(url: url), bundle.bundleIdentifier != nil { return bundle }
            url.deleteLastPathComponent()
        }
        return .main
    }

    /// The channel a command and a running copy of the app share: the rule of the shared settings layer
    /// (`LifecycleLanguage.channel`, kept identical; this file must also compile without that one). The bundle
    /// identifier; an isolated run (APP_LIFECYCLE_SUPPORT_DIR) reaches no running app, unless a test that starts its
    /// own app names a private channel in APP_LIFECYCLE_FOLLOW_CHANNEL.
    static func followChannel(_ bundle: Bundle = AppCommands.appBundle) -> String? {
        let environment = ProcessInfo.processInfo.environment
        if let channel = environment["APP_LIFECYCLE_FOLLOW_CHANNEL"], !channel.isEmpty { return channel }
        return environment["APP_LIFECYCLE_SUPPORT_DIR"] == nil ? bundle.bundleIdentifier : nil
    }
    /// The notification `AppLifecycleCLI` posts after `config import | sync` and its `follow` listens for.
    static let settingsChangedNotification = "cyou.tianli.lifecycle.configuration-changed."

    /// Command side: a command process just changed stored settings; a running copy of the app should read them again.
    /// A product built on the shared settings layer receives it in `AppLifecycleCLI.follow(configuration)`, which ends
    /// in `configuration.onChange`; any other product listens with `followSettings`. Call it at the end of a write
    /// command that changes what a window shows (`settings set | reset` already do).
    static func announceSettingsChanged(bundle: Bundle = AppCommands.appBundle) {
        #if os(macOS)
        guard let channel = followChannel(bundle) else { return }
        DistributedNotificationCenter.default().postNotificationName(
            Notification.Name(settingsChangedNotification + channel), object: nil, userInfo: nil, deliverImmediately: true)
        #endif
    }

    /// App side, for a product that does not use `AppLifecycleCLI.follow`: `changed` runs on the main queue after a
    /// command announced a change. Preferences written by another process arrive a moment after the notification, so
    /// the call waits for them. Keep the returned observer for as long as the window should follow.
    static func followSettings(bundle: Bundle = AppCommands.appBundle, defaults: UserDefaults = .standard,
                               _ changed: @escaping () -> Void) -> NSObjectProtocol? {
        #if os(macOS)
        guard let channel = followChannel(bundle) else { return nil }
        return DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name(settingsChangedNotification + channel), object: nil, queue: .main) { _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { defaults.synchronize(); changed() }
        }
        #else
        return nil
        #endif
    }

    // MARK: - Started as a command, or as the app?

    /// True when the arguments are a command line. False when the system or a launcher started the app: no arguments,
    /// launch-services and AppKit arguments (one dash: `-psn_0_1234`, `-AppleLanguages (en)`,
    /// `-NSDocumentRevisionsDebugMode YES`, `-lane_quiet YES`), or one of the product's own app flags
    /// (`--background` by default; `prefixes` for a family such as `--app-`).
    /// `--help`, `-h` and `--version` are commands. A product whose `x` with no arguments should print help decides
    /// that itself before asking (only it knows whether it was started through its command link).
    static func isCommandLine(_ arguments: [String], appFlags: Set<String> = ["--background"], appFlagPrefixes: [String] = []) -> Bool {
        guard let first = arguments.first else { return false }
        if ["--help", "-h", "--version"].contains(first) { return true }
        if appFlags.contains(first) || appFlagPrefixes.contains(where: first.hasPrefix) { return false }
        if first.hasPrefix("-") && !first.hasPrefix("--") { return false }
        return true
    }

    // MARK: - Output helpers

    static func json(_ object: [String: Any]) -> String {
        let options: JSONSerialization.WritingOptions = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        guard JSONSerialization.isValidJSONObject(object), let data = try? JSONSerialization.data(withJSONObject: object, options: options) else {
            return "{\"ok\":false,\"error\":{\"code\":\"encoding_failed\",\"message\":\"JSON 编码失败\"}}"
        }
        return String(decoding: data, as: UTF8.self)
    }

    private static func show(_ value: Any?) -> String {
        if let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() { return number.boolValue ? "on" : "off" }
        return value.map { "\($0)" } ?? ""
    }

    private static func plain(_ body: [String: Any]) -> String {
        body.keys.sorted().map { key in
            let value = body[key]!
            if value is [Any] || value is [String: Any] { return "\(key): " + ((value as? [String: Any]).map(json) ?? "\(value)") }
            return "\(key): \(show(value))"
        }.joined(separator: "\n")
    }
}
