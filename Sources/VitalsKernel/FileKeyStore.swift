import Darwin
import Foundation
import VitalsCore

private enum FileKeyError: String, LocalizedError {
    case invalidName = "Use a simple file key name (1 to 64 ASCII letters, digits, hyphens or underscores)."
    case invalidVariable = "Use a valid environment variable name."
    case invalidValue = "Enter a nonempty single-line key of at most 16 KiB, without whitespace or control characters."
    case unsafeDirectory = "The Vitals directory must be owned by you and writable only by you."
    case unsafeFile = "Expected a regular, owner-only file belonging to the current user."
    case ambiguous = "The key name or file location conflicts with another registry entry."
    case missing = "No registered, nonempty private file for this name."
    case unregisteredFile = "A different unregistered file already uses this name. Register its existing value first or choose another name."
    case recover = "The registry is missing or damaged. Recover the registry before setting a key."
    case changed = "The registry changed during registration. Retry with the same key."

    var errorDescription: String? { rawValue }
}

extension KeyRegisterStore {
    /// Publish the private value first. If registration is interrupted, the next
    /// set with the same value adopts that file without creating a second entry.
    public static func setFileKey(_ name: String, value: Data, variable: String? = nil, at url: URL = url()) throws {
        guard Keys.isFileKeyName(name), name != url.lastPathComponent else { throw FileKeyError.invalidName }
        if let variable, !Keys.isVariableName(variable) { throw FileKeyError.invalidVariable }
        guard Keys.isFileKeyValue(value) else { throw FileKeyError.invalidValue }
        let directory = url.deletingLastPathComponent()
        let staging = ".vitals-key-set.pending"
        try withDirectoryLock(at: url, createDirectory: true, options: O_EXLOCK | O_NOFOLLOW) { folder in
            try checkFileKeyDirectory(folder)
            // This one reserved name belongs to the locked writer. Reclaim it after a crash.
            if let interrupted = try privateKeyFile(staging, in: folder) {
                try interrupted.close()
                guard unlinkat(folder, staging, 0) == 0 else { throw fileKeySystemError() }
            }
            let original = try privateRegistryData(url.lastPathComponent, in: folder)
            let backup = try privateKeyFile(backupURL(for: url).lastPathComponent, in: folder)
            defer { try? backup?.close() }
            guard original != nil || backup == nil else { throw FileKeyError.recover }
            let register = try fileKeyRegister(original)
            let entry = try matchingFileKey(name, in: register, directory: directory)
            let file = try privateKeyFile(name, in: folder)
            defer { try? file?.close() }
            let existing = try file?.read(upToCount: value.count + 3) ?? Data()
            let sameToken = existing == value || existing == value + Data([10]) || existing == value + Data([13, 10])
            guard existing.isEmpty || entry != nil || sameToken else { throw FileKeyError.unregisteredFile }

            var registration: Data?
            if entry == nil {
                var document: [String: Any] = ["keys": [[String: Any]]()]
                if let original {
                    guard let parsed = try JSONSerialization.jsonObject(with: original) as? [String: Any] else { throw FileKeyError.recover }
                    document = parsed
                }
                guard var entries = document["keys"] as? [[String: Any]] else { throw FileKeyError.recover }
                var newEntry = ["name": name, "kind": "file", "path": "~/.config/vitals/\(name)"]
                if let binding = variable ?? (name == "anthropic-agents-token" ? "ANTHROPIC_API_KEY" : nil) {
                    newEntry["note"] = "Use as \(binding) for the calling process."
                }
                entries.append(newEntry)
                document["keys"] = entries
                registration = try JSONSerialization.data(withJSONObject: document, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
            }
            if existing != value {
                try withStagedData(value, in: folder, name: staging) { source in
                    try publishKeyFile(source, as: name, in: folder, new: file == nil)
                }
            }
            if let registration {
                try withStagedData(registration, in: folder, name: staging) { source in
                    guard try privateRegistryData(url.lastPathComponent, in: folder) == original else { throw FileKeyError.changed }
                    try publishKeyFile(source, as: url.lastPathComponent, in: folder, new: original == nil)
                }
            }
            try backupCurrentRegistry(from: url)
        }
    }

    /// Resolve the current registration on demand. This only checks metadata;
    /// the requesting process reads the value itself.
    public static func fileKeyPath(_ name: String, at url: URL = url()) throws -> String {
        guard Keys.isFileKeyName(name), name != url.lastPathComponent else { throw FileKeyError.invalidName }
        let directory = url.deletingLastPathComponent()
        return try withDirectoryLock(at: url, options: O_SHLOCK | O_NOFOLLOW) { folder in
            try checkFileKeyDirectory(folder)
            let register = try fileKeyRegister(privateRegistryData(url.lastPathComponent, in: folder))
            guard try matchingFileKey(name, in: register, directory: directory) != nil,
                  let file = try privateKeyFile(name, in: folder) else { throw FileKeyError.missing }
            defer { try? file.close() }
            guard try file.seekToEnd() > 0 else { throw FileKeyError.missing }
            return directory.appendingPathComponent(name).path
        }
    }

    private static func fileKeyRegister(_ data: Data?) throws -> KeyRegister {
        guard let data else { return .empty }
        guard case let .success(register?) = decode(data) else { throw FileKeyError.recover }
        return register
    }

    private static func matchingFileKey(_ name: String, in register: KeyRegister, directory: URL) throws -> KeyEntry? {
        let parent = directory.resolvingSymlinksInPath().standardizedFileURL.path
        let caseSensitive = try directory.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey]).volumeSupportsCaseSensitiveNames ?? true
        let comparison: String.CompareOptions = caseSensitive ? [.literal] : [.literal, .caseInsensitive]
        let prefix = "~/.config/vitals/"
        func pointsHere(_ entry: KeyEntry) -> Bool {
            guard case let .file(location) = entry.storage else { return false }
            let candidate: URL
            if location.hasPrefix(prefix) {
                candidate = directory.appendingPathComponent(String(location.dropFirst(prefix.count))).standardizedFileURL
            } else if location.hasPrefix("/") {
                candidate = URL(fileURLWithPath: location).standardizedFileURL
            } else { return false }
            guard candidate.lastPathComponent.compare(name, options: comparison) == .orderedSame else { return false }
            return candidate.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL.path.compare(parent, options: comparison) == .orderedSame
        }
        let matches = register.keys.filter(pointsHere)
        guard matches.count <= 1, !register.keys.contains(where: { $0.name == name && !pointsHere($0) }) else { throw FileKeyError.ambiguous }
        return matches.first
    }

    private static func checkFileKeyDirectory(_ folder: Int32) throws {
        var info = stat()
        guard fstat(folder, &info) == 0 else { throw fileKeySystemError() }
        guard info.st_uid == geteuid(), info.st_mode & 0o022 == 0 else { throw FileKeyError.unsafeDirectory }
    }

    private static func privateKeyFile(_ name: String, in folder: Int32) throws -> FileHandle? {
        let fd = openat(folder, name, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else {
            if errno == ENOENT { return nil }
            throw fileKeySystemError()
        }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var info = stat()
        guard fstat(fd, &info) == 0 else { throw fileKeySystemError() }
        guard info.st_uid == geteuid(), info.st_mode & S_IFMT == S_IFREG, info.st_mode & 0o077 == 0 else { throw FileKeyError.unsafeFile }
        return file
    }

    private static func privateRegistryData(_ name: String, in folder: Int32) throws -> Data? {
        guard let file = try privateKeyFile(name, in: folder) else { return nil }
        defer { try? file.close() }
        return try file.readToEnd() ?? Data()
    }

    private static func publishKeyFile(_ staging: String, as name: String, in folder: Int32, new: Bool) throws {
        let result = renameatx_np(folder, staging, folder, name, new ? UInt32(RENAME_EXCL) : 0)
        guard result == 0 else { throw fileKeySystemError() }
    }

    private static func fileKeySystemError() -> POSIXError { POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
}
