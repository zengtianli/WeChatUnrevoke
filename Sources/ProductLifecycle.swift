import Foundation

/// AppConfiguration flushes after applying all portable keys. Write the set and removals
/// to CFPreferences together so that another process never sees an intermediate empty suite.
private final class TransferDefaults: UserDefaults {
    private let domain: CFString
    private let lock = NSLock()
    private var updates = [String: Any]()
    private var removals = Set<String>()

    init?(domain: String) {
        self.domain = domain as CFString
        super.init(suiteName: domain == Bundle.main.bundleIdentifier ? nil : domain)
    }

    override func set(_ value: Any?, forKey key: String) {
        guard ProductLifecycle.portableKeys.contains(key) else { super.set(value, forKey: key); return }
        lock.lock(); defer { lock.unlock() }
        updates[key] = value
        if value == nil { removals.insert(key) } else { removals.remove(key) }
    }

    override func removeObject(forKey key: String) {
        if ProductLifecycle.portableKeys.contains(key) { set(nil, forKey: key) }
        else { super.removeObject(forKey: key) }
    }

    override func synchronize() -> Bool {
        lock.lock(); defer { lock.unlock() }
        if !updates.isEmpty || !removals.isEmpty {
            CFPreferencesSetMultiple(updates as CFDictionary, Array(removals) as CFArray, domain,
                                     kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
            guard CFPreferencesSynchronize(domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost) else { return false }
            updates.removeAll()
            removals.removeAll()
        }
        return super.synchronize()
    }
}

/// Identify one portable backup before opening the shared configuration transaction.
/// Archive members are read on stdout. Their paths never become extraction destinations.
struct SettingsImport {
    private let backup: Data
    private let mergeFields: Bool
    let name: String
    let skipped: [String]
    var summary: String {
        let identified = LifecycleText.pick("Settings found: ", "识别为配置：") + name
        guard !skipped.isEmpty else { return identified }
        return identified + "\n" + LifecycleText.pick("Skipped (\(skipped.count)): ", "跳过（\(skipped.count)）：") + skipped.prefix(8).joined(separator: ", ")
    }
    private static let limit = 4 * 1024 * 1024
    private static let rawName = ProductLifecycle.productID + ".plist"

    func prepared(for configuration: AppConfiguration) throws -> Data {
        if !mergeFields { return backup }
        guard var current = try JSONSerialization.jsonObject(with: configuration.exportData()) as? [String: Any],
              let values = current["values"] as? [String: Any],
              let incoming = try JSONSerialization.jsonObject(with: backup) as? [String: Any] else { throw CocoaError(.fileReadCorruptFile) }
        current["values"] = values.merging(incoming) { _, new in new }
        return try JSONSerialization.data(withJSONObject: current)
    }

    private static func error(_ en: String, _ zh: String) -> AppUpdateError {
        AppUpdateError(LifecycleText.pick(en, zh))
    }

    init(url: URL) throws {
        var found: (String, Data)?
        var ignored = [String]()
        var total = 0
        var entries = 0
        func consider(_ name: String, read: () throws -> Data) throws {
            let base = (name as NSString).lastPathComponent
            guard base == Self.rawName || base.lowercased().hasSuffix(".json") else {
                ignored.append(name); return
            }
            let bytes = try read()
            total += bytes.count
            guard total <= Self.limit else { throw Self.error("Settings exceed 4 MB.", "配置超过 4 MB。") }
            let prepared: Data
            if base == Self.rawName {
                let plist = try PropertyListSerialization.propertyList(from: bytes, format: nil)
                guard let raw = plist as? [String: Any] else { throw CocoaError(.fileReadCorruptFile) }
                var values = [String: Any]()
                for (key, value) in raw where ProductLifecycle.portableKeys.contains(key) {
                    if let binary = value as? Data { values["defaults." + key] = ["$data": binary.base64EncodedString()] }
                    else { values["defaults." + key] = value }
                }
                guard !values.isEmpty else { ignored.append(name); return }
                ignored += raw.keys.filter { !ProductLifecycle.portableKeys.contains($0) }.sorted().map { name + " · " + $0 }
                prepared = try JSONSerialization.data(withJSONObject: values)
            } else {
                guard let object = (try? JSONSerialization.jsonObject(with: bytes)) as? [String: Any],
                      object["product"] as? String == ProductLifecycle.productID else { ignored.append(name); return }
                guard object["version"] as? Int == 1, let values = object["values"] as? [String: Any],
                      Set(values.keys).isSubset(of: Set(ProductLifecycle.portableKeys.map { "defaults." + $0 })) else {
                    throw Self.error("Unsupported backup version or settings.", "备份版本或配置字段不受支持。")
                }
                prepared = bytes
            }
            guard found == nil else { throw Self.error("Choose one settings backup at a time.", "找到多份配置，请单独选择一份。") }
            found = (name, prepared)
        }
        func count() throws {
            entries += 1
            guard entries <= 2048 else { throw Self.error("Choose a smaller folder or archive.", "请选择较小的文件夹或压缩包。") }
        }
        func readFile(_ file: URL) throws -> Data {
            let handle = try FileHandle(forReadingFrom: file)
            defer { try? handle.close() }
            return try handle.read(upToCount: Self.limit - total + 1) ?? Data()
        }
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey]
        let info = try url.resourceValues(forKeys: keys)
        if info.isSymbolicLink == true { throw CocoaError(.fileReadUnsupportedScheme) }
        if info.isDirectory == true {
            var failure: Error?
            guard let listing = FileManager.default.enumerator(at: url, includingPropertiesForKeys: Array(keys),
                options: [.skipsHiddenFiles, .skipsPackageDescendants], errorHandler: { _, error in failure = error; return false })
            else { throw CocoaError(.fileReadNoPermission) }
            for case let file as URL in listing {
                try count()
                let item = try file.resourceValues(forKeys: keys)
                if file.lastPathComponent == "__MACOSX" || item.isSymbolicLink == true { listing.skipDescendants(); continue }
                if item.isRegularFile == true {
                    let name = file.pathComponents.dropFirst(url.pathComponents.count).joined(separator: "/")
                    try consider(name) { try readFile(file) }
                }
            }
            if let failure { throw failure }
        } else if info.isRegularFile == true && ["zip", "rar", "7z"].contains(url.pathExtension.lowercased()) {
            var options = [String]()
            let list = ["-tf", url.path]
            var names = try? Self.tar(list, limit: 256 * 1024)
            if url.pathExtension.lowercased() == "zip" && names.flatMap({ String(data: $0, encoding: .utf8) }) == nil {
                options = ["--options", "zip:hdrcharset=CP936"]
                names = try Self.tar(options + list, limit: 256 * 1024)
            }
            guard let names, let listing = String(data: names, encoding: .utf8) else {
                throw Self.error("Could not read archive filenames.", "无法读取压缩包中的文件名。")
            }
            var seen = Set<String>()
            for name in listing.split(separator: "\n").map(String.init) {
                try count()
                let components = name.split(separator: "/")
                guard !name.hasSuffix("/"), !name.hasPrefix("/"),
                      !components.contains(where: { ($0 != "." && $0.hasPrefix(".")) || $0 == "__MACOSX" }) else { continue }
                guard seen.insert(name).inserted else { throw Self.error("Duplicate archive entry.", "压缩包有重名文件。") }
                try consider(name) {
                    let pattern = name.reduce(into: "") { if "\\*?[]".contains($1) { $0.append("\\") }; $0.append($1) }
                    return try Self.tar(options + ["-xOf", url.path, "--", pattern], limit: Self.limit - total)
                }
            }
        } else if info.isRegularFile == true {
            try consider(url.lastPathComponent) { try readFile(url) }
        }
        guard let found else { throw Self.error("No WeChatUnrevoke settings found.", "没有找到 WeChatUnrevoke 配置。") }
        (name, backup) = found
        mergeFields = (name as NSString).lastPathComponent == Self.rawName
        skipped = ignored.sorted()
    }

    private static func tar(_ arguments: [String], limit: Int) throws -> Data {
        let process = Process(), pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/bsdtar")
        process.arguments = arguments
        // The last one is the text encoding CoreFoundation otherwise reads from ~/.CFUserTextEncoding.
        process.environment = ["PATH": "/usr/bin:/bin", "LC_ALL": "en_US.UTF-8",
                               "__CF_USER_TEXT_ENCODING": "0x\(String(getuid(), radix: 16)):0x0:0x0"]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        try process.run()
        defer { try? pipe.fileHandleForReading.close(); if process.isRunning { process.terminate() }; process.waitUntilExit() }
        var data = Data()
        while let block = try pipe.fileHandleForReading.read(upToCount: 65536), !block.isEmpty {
            guard data.count + block.count <= limit else { throw error("Archive exceeds the size limit.", "压缩包内容超过大小上限。") }
            data.append(block)
        }
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw error("Unreadable or password-protected archive.", "压缩包无法读取或受密码保护。") }
        return data
    }
}

/// The window and its companion command use this exact configuration allowlist
/// and update-channel decision. Local paths and protection/permission state stay
/// on this Mac and are never part of a configuration transfer.
enum ProductLifecycle {
    static let productID = "io.github.zengtianli.unrevoke"
    static let name = "WeChatUnrevoke"
    // Configuration schema is shared with the companion CLI, which has no AppKit
    // menu adapter. The GUI acceptance checks these names against AppShortcuts.
    static let portableKeys = ["variant", "autoRepatch", "appUpdateOptions",
                               "appShortcuts.refresh.enabled", "appShortcuts.refresh.binding"]

    /// Keep the shared CLI's backup, sync, notification and error behavior for every input form.
    static func run(_ words: [String], product: AppLifecycleCLI.Product) -> Int32 {
        let operands = words.filter { !$0.hasPrefix("-") }
        let flags = words.filter { $0.hasPrefix("-") }
        guard operands.prefix(2) == ["config", "import"], !flags.contains("--help"), !flags.contains("-h"),
              let config = product.configuration else { return AppLifecycleCLI.run(words, product: product) }
        let json = flags.contains("--json")
        func output(_ body: [String: Any]) {
            if let bytes = try? JSONSerialization.data(withJSONObject: body, options: [.sortedKeys]) {
                product.out(String(decoding: bytes, as: UTF8.self))
            }
        }
        func fail(_ code: String, _ message: String, _ exit: Int32) -> Int32 {
            if json { output(["ok": false, "command": "config import", "error": ["code": code, "message": message]]) }
            else { product.err(message) }
            return exit
        }
        guard operands.count == 3, Set(flags).count == flags.count,
              flags.allSatisfy({ ["--yes", "--json", "--dry-run"].contains($0) }) else {
            return fail("usage", "config import <path> --yes|--dry-run [--json]", 2)
        }
        let url = URL(fileURLWithPath: (operands[2] as NSString).expandingTildeInPath)
        guard FileManager.default.fileExists(atPath: url.path) else { return fail("not_found", url.path, 1) }
        guard flags.contains("--yes") || flags.contains("--dry-run") else {
            return fail("confirmation_required", "确认导入请加 --yes，预览用 --dry-run。", 2)
        }
        do {
            let plan = try SettingsImport(url: url)
            let details: [String: Any] = ["path": url.path, "included": [plan.name], "skipped": plan.skipped]
            if flags.contains("--dry-run") {
                if json { output(details.merging(["command": "config import", "ok": true, "dry_run": true]) { _, new in new }) }
                else { product.out(plan.summary) }
                return 0
            }
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            defer { try? FileManager.default.removeItem(at: dir) }
            let input = dir.appendingPathComponent("settings.json")
            try plan.prepared(for: config).write(to: input, options: .atomic)
            var delegate = product
            if json {
                delegate.out = { line in
                    guard let record = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any]
                    else { product.out(line); return }
                    output(record.merging(details) { _, new in new })
                }
            }
            return AppLifecycleCLI.run(["config", "import", input.path, "--yes"] + (json ? ["--json"] : []), product: delegate)
        } catch { return fail("import_rejected", error.localizedDescription, 1) }
    }

    static func preferences() -> UserDefaults {
        let env = ProcessInfo.processInfo.environment
        if let support = env["APP_LIFECYCLE_SUPPORT_DIR"] {
            guard !support.isEmpty, let suite = env["UNREVOKE_LIFECYCLE_SUITE"],
                  suite.hasPrefix(productID + ".accept."), suite != productID else {
                fatalError("Isolated lifecycle requires its own preference suite and support directory")
            }
            if suite == Bundle.main.bundleIdentifier { return .standard }
            guard let defaults = UserDefaults(suiteName: suite) else { fatalError("Isolated preference suite unavailable") }
            return defaults
        }
        return UserDefaults(suiteName: productID) ?? .standard
    }

    /// The app and its companion command share one preference domain. The command reaches it
    /// as a suite; inside the app that domain is the process's own, and `UserDefaults(suiteName:)`
    /// returns nil for a process's own bundle identifier — there `.standard` *is* that domain.
    static func makeConfiguration(defaults: UserDefaults? = nil, defaultsDomain: String? = nil) -> AppConfiguration {
        let backing = defaults ?? preferences()
        let env = ProcessInfo.processInfo.environment
        let appDomain = env["APP_LIFECYCLE_SUPPORT_DIR"] == nil ? productID : env["UNREVOKE_LIFECYCLE_SUITE"]
        let domain = defaultsDomain ?? (defaults == nil ? appDomain : nil)
        return AppConfiguration(productID: productID, defaultsKeys: portableKeys,
                                defaults: domain.flatMap(TransferDefaults.init(domain:)) ?? backing)
    }

    static func updateSource(bundle: Bundle = .main) -> AppUpdateSource {
        let env = ProcessInfo.processInfo.environment
        if env["APP_LIFECYCLE_SUPPORT_DIR"] != nil,
           (bundle.bundleIdentifier ?? "").hasPrefix(productID + ".accept."),
           env["UNREVOKE_TEST_UPDATE_CHANNEL"] == "test" {
            return .privateCloud(channel: "test")
        }
        if bundle.object(forInfoDictionaryKey: "AppLifecycleUpdateChannel") as? String == "personal" {
            return .privateCloud(channel: "personal")
        }
        return .github(repository: "zengtianli/WeChatUnrevoke")
    }

}
