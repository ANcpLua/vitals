import Darwin
import Foundation
import VitalsCore

/// `~/.config/vitals/keys.json`. Absent is a state of its own (the menu
/// offers to create it); corrupt is an error the menu shows.
public enum KeyRegisterStore {
    public static func url(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL {
        home.appendingPathComponent(".config/vitals/keys.json")
    }

    public static func load(from url: URL = url()) -> Result<KeyRegister?, MetricsError> {
        do {
            guard let data = try read(from: url) else { return .success(nil) }
            return decode(data)
        } catch {
            return .failure(.syscall(name: "read keys.json", code: Int32((error as NSError).code)))
        }
    }

    private static func read(from url: URL) throws -> Data? {
        do { return try Data(contentsOf: url) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile { return nil }
    }

    static func decode(_ data: Data) -> Result<KeyRegister?, MetricsError> {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        do {
            return .success(try decoder.decode(KeyRegister.self, from: data))
        } catch {
            return .failure(.unexpected(name: "keys.json", value: 0))
        }
    }

    public static func save(_ register: KeyRegister, to url: URL = url()) throws {
        try withDirectoryLock(at: url, createDirectory: true) { _ in
            try write(register, to: url)
            try backupCurrentRegistry(from: url)
        }
    }

    /// Apply observations to the exact entries checked. Keep the on-disk JSON
    /// as the source of metadata so a stamp preserves newer fields and kind aliases.
    public static func stampPresence(_ register: KeyRegister, statuses: [KeyStatus], now: Date,
                                     at url: URL) throws -> KeyRegister? {
        guard statuses.map(\.entry) == register.keys,
              let original = try read(from: url),
              case let .success(current?) = decode(original), current == register else { return nil }
        let present = statuses.indices.filter { statuses[$0].presence == .present }
        let due = present.contains { index in
            current.keys[index].verifiedAt.map { now.timeIntervalSince($0) >= 3_600 } ?? true
        }
        guard due else { return current }

        guard var document = try JSONSerialization.jsonObject(with: original) as? [String: Any],
              var entries = document["keys"] as? [[String: Any]], entries.count == current.keys.count else { return nil }
        let formatter = ISO8601DateFormatter()
        let timestamp = formatter.string(from: now)
        guard let savedDate = formatter.date(from: timestamp) else { return nil }
        var stamped = current
        for index in present {
            entries[index]["verifiedAt"] = timestamp
            stamped.keys[index].verifiedAt = savedDate
        }
        document["keys"] = entries
        let data = try JSONSerialization.data(withJSONObject: document, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        guard case let .success(encoded?) = decode(data), encoded == stamped else { return nil }

        do {
            return try withDirectoryLock(at: url) { folder in
                let published = try withStagedData(data, in: folder, name: ".keys-\(UUID().uuidString).tmp") { staging in
                    // Editors need not participate in Vitals' lock.
                    guard try read(from: url) == original else { return false }
                    guard renameat(folder, staging, folder, url.lastPathComponent) == 0 else {
                        throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                    }
                    return true
                }
                guard published else { return nil }
                try backupCurrentRegistry(from: url)
                return stamped
            }
        } catch let error as POSIXError where error.code == .ENOENT { return nil }
    }

    public static func backupURL(for url: URL = url()) -> URL {
        url.deletingPathExtension().appendingPathExtension("last-good.json")
    }

    /// Keep the complete validated registry, including fields a newer version may use.
    public static func backup(from url: URL = url()) throws {
        try withDirectoryLock(at: url) { _ in try backupCurrentRegistry(from: url) }
    }

    static func backupCurrentRegistry(from url: URL) throws {
        let data = try Data(contentsOf: url)
        _ = try decode(data).get()
        let backup = backupURL(for: url)
        if (try? Data(contentsOf: backup)) == data { return }
        let directory = backup.deletingLastPathComponent()
        let folder = Darwin.open(directory.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard folder >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { Darwin.close(folder) }
        try withStagedData(data, in: folder, name: ".last-good-\(UUID().uuidString).tmp") { staging in
            guard renameat(folder, staging, folder, backup.lastPathComponent) == 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
        }
    }

    /// Creation must never replace an existing or unreadable registry, even during startup.
    @discardableResult
    public static func createExampleIfMissing(at url: URL = url()) throws -> Bool {
        try withDirectoryLock(at: url, createDirectory: true) { _ in
            if try load(from: url).get() != nil { return false }
            if FileManager.default.fileExists(atPath: backupURL(for: url).path) {
                throw MetricsError.unexpected(name: "recovery copy exists; use vitals keys restore", value: 0)
            }
            try write(.example, to: url, overwrite: false)
            try backupCurrentRegistry(from: url)
            return true
        }
    }

    /// Explicit recovery only. Preserve the damaged file and never replace a valid registry.
    public static func restore(from url: URL = url()) throws {
        try withDirectoryLock(at: url) { _ in
            if case .success(.some) = load(from: url) {
                throw MetricsError.unexpected(name: "registry is valid; refusing to replace it", value: 0)
            }
            let data = try Data(contentsOf: backupURL(for: url))
            _ = try decode(data).get()
            if FileManager.default.fileExists(atPath: url.path) {
                let damaged = url.deletingPathExtension().appendingPathExtension("damaged-\(UUID().uuidString).json")
                try FileManager.default.copyItem(at: url, to: damaged)
                try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: damaged.path)
            }
            try data.write(to: url, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        }
    }

    /// Atomic replacement keeps single-file reads consistent. Lock the stable
    /// parent directory for operations that also update the recovery copy.
    static func withDirectoryLock<T>(at url: URL, createDirectory: Bool = false, options: Int32 = O_EXLOCK,
                                     _ body: (Int32) throws -> T) throws -> T {
        let directory = url.deletingLastPathComponent()
        let flags = O_RDONLY | O_DIRECTORY | options | O_CLOEXEC
        var fd = Darwin.open(directory.path, flags)
        if fd < 0, errno == ENOENT, createDirectory {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            fd = Darwin.open(directory.path, flags)
        }
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { Darwin.close(fd) }
        return try body(fd)
    }

    static func withStagedData<T>(_ data: Data, in folder: Int32, name: String, _ publish: (String) throws -> T) throws -> T {
        let fd = openat(folder, name, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { unlinkat(folder, name, 0) }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        guard fchmod(fd, 0o600) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        try file.write(contentsOf: data)
        try file.synchronize()
        try file.close()
        return try publish(name)
    }

    private static func write(_ register: KeyRegister, to url: URL, overwrite: Bool = true) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(register).write(to: url, options: overwrite ? .atomic : .withoutOverwriting)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}

/// Presence only, never a value. Keychain: `security find-generic-password`
/// without `-w` returns metadata and never prompts; exit 44 is "not found".
/// Environment: the variable in this process or an `export NAME=` line in
/// the zsh rc files, since a LaunchAgent does not inherit the shell.
/// File: exists and is not empty. Reference: unchecked by design.
public enum KeyChecks {
    public static func presence(
        of storage: KeyEntry.Storage,
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> KeyPresence {
        switch storage {
        case let .keychain(service, account):
            var arguments = ["find-generic-password", "-s", service]
            if let account { arguments += ["-a", account] }
            switch run("/usr/bin/security", arguments) {
            case 0: return .present
            case 44: return .missing
            default: return .unchecked
            }
        case let .environment(variable):
            if environment[variable].map({ !$0.isEmpty }) == true { return .present }
            for name in [".zshenv", ".zshrc", ".zprofile"] {
                let url = home.appendingPathComponent(name)
                guard let text = try? String(contentsOf: url, encoding: .utf8) else { continue }
                if Self.shellDefines(variable: variable, in: text) { return .present }
            }
            return .missing
        case let .file(path):
            let expanded = path.hasPrefix("~") ? home.path + path.dropFirst() : path
            let size = (try? FileManager.default.attributesOfItem(atPath: expanded)[.size] as? Int) ?? 0
            return size > 0 ? .present : .missing
        case .reference:
            return .unchecked
        }
    }

    public static func check(_ register: KeyRegister, home: URL = FileManager.default.homeDirectoryForCurrentUser,
                             localAuthentication: Bool = false, registryURL: URL? = nil) -> [KeyStatus] {
        func usesHelper(_ entry: KeyEntry) -> Bool {
            if entry.remoteChecks?.isEmpty == false { return true }
            guard let local = entry.localCheck else { return false }
            return local.provider != "claude"
        }
        let results = localAuthentication || register.keys.contains(where: usesHelper)
            ? authentication(registry: registryURL ?? KeyRegisterStore.url(home: home), local: localAuthentication) : [:]
        return register.keys.map { entry in
            let check = results[entry.name]
            return KeyStatus(entry: entry, presence: check?.presence.flatMap(KeyPresence.init(rawValue:)) ?? presence(of: entry.storage, home: home),
                             authentication: check?.checks ?? (usesHelper(entry)
                                ? [KeyAuthentication(label: "credential check", state: "unavailable", detail: "Check helper unavailable", checkedAt: "")] : []))
        }
    }

    private struct AuthenticationResult: Decodable {
        let checks: [KeyAuthentication]
        let presence: String?
    }

    private static func authentication(registry: URL, local: Bool) -> [String: AuthenticationResult] {
        guard let script = Bundle.module.url(forResource: "credential_health", withExtension: "py") else { return [:] }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        process.arguments = [script.path, "--registry", registry.path] + (local ? ["--local"] : [])
        process.standardError = FileHandle.nullDevice
        let pipe = Pipe()
        process.standardOutput = pipe
        do { try process.run() } catch { return [:] }
        // Drain while running so a full pipe cannot deadlock the child.
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { return [:] }
        return (try? JSONDecoder().decode([String: AuthenticationResult].self, from: data)) ?? [:]
    }

    private static func shellDefines(variable: String, in text: String) -> Bool {
        let prefix = variable + "="
        for rawLine in text.split(whereSeparator: \.isNewline) {
            for statement in splitShellStatements(stripShellComment(rawLine)) {
                let words = splitShellWords(statement)
                guard let first = words.first else { continue }
                if first == "export" {
                    for word in words.dropFirst() {
                        if word.hasPrefix("-") { continue }
                        if matchesNonEmptyAssignment(word, prefix: prefix) { return true }
                    }
                } else {
                    for word in words {
                        guard isShellAssignmentWord(word) else { break }
                        if matchesNonEmptyAssignment(word, prefix: prefix) { return true }
                    }
                }
            }
        }
        return false
    }

    private static func matchesNonEmptyAssignment(_ word: String, prefix: String) -> Bool {
        guard word.hasPrefix(prefix) else { return false }
        var value = String(word.dropFirst(prefix.count))
        if (value.hasPrefix("\"") && value.hasSuffix("\"") && value.count >= 2)
            || (value.hasPrefix("'") && value.hasSuffix("'") && value.count >= 2) {
            value = String(value.dropFirst().dropLast())
        }
        return !value.isEmpty
    }

    private static func isShellAssignmentWord(_ word: String) -> Bool {
        guard let eq = word.firstIndex(of: "="), eq > word.startIndex else { return false }
        let name = word[..<eq]
        guard let first = name.first, first.isLetter || first == "_" else { return false }
        return name.allSatisfy { $0.isLetter || $0.isNumber || $0 == "_" }
    }

    private static func splitShellStatements(_ line: String) -> [String] {
        var statements: [String] = []
        var current = ""
        var inSingle = false
        var inDouble = false
        var escaped = false
        for ch in line {
            if escaped {
                current.append(ch)
                escaped = false
                continue
            }
            if ch == "\\", !inSingle {
                current.append(ch)
                escaped = true
                continue
            }
            if ch == "'", !inDouble {
                inSingle.toggle()
            } else if ch == "\"", !inSingle {
                inDouble.toggle()
            } else if ch == ";", !inSingle, !inDouble {
                statements.append(current)
                current = ""
                continue
            }
            current.append(ch)
        }
        if !current.isEmpty { statements.append(current) }
        return statements
    }

    private static func splitShellWords(_ statement: String) -> [String] {
        var words: [String] = []
        var current = ""
        var inSingle = false
        var inDouble = false
        var escaped = false
        for ch in statement {
            if escaped {
                current.append(ch)
                escaped = false
                continue
            }
            if ch == "\\", !inSingle {
                current.append(ch)
                escaped = true
                continue
            }
            if ch == "'", !inDouble {
                inSingle.toggle()
                current.append(ch)
            } else if ch == "\"", !inSingle {
                inDouble.toggle()
                current.append(ch)
            } else if ch.isWhitespace, !inSingle, !inDouble {
                if !current.isEmpty {
                    words.append(current)
                    current = ""
                }
            } else {
                current.append(ch)
            }
        }
        if !current.isEmpty { words.append(current) }
        return words
    }

    private static func stripShellComment(_ raw: Substring) -> String {
        var inSingle = false
        var inDouble = false
        var escaped = false
        var previousWasWhitespace = true
        var result = ""
        for ch in raw {
            if escaped {
                result.append(ch)
                escaped = false
                previousWasWhitespace = false
                continue
            }
            if ch == "\\", !inSingle {
                result.append(ch)
                escaped = true
                previousWasWhitespace = false
                continue
            }
            if ch == "'", !inDouble {
                inSingle.toggle()
            } else if ch == "\"", !inSingle {
                inDouble.toggle()
            } else if ch == "#", !inSingle, !inDouble, previousWasWhitespace {
                break
            }
            result.append(ch)
            previousWasWhitespace = ch.isWhitespace
        }
        return result
    }

    private static func run(_ path: String, _ arguments: [String]) -> Int32 {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            return -1
        }
        process.waitUntilExit()
        return process.terminationStatus
    }
}
