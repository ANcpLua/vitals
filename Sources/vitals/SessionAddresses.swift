import Foundation

/// Offline projection of the menu's last successful roster. An address is
/// usable only when the local Claude registry independently confirms the UUID.
struct SessionAddresses {
    let file: URL

    init(directory: URL = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("dev.ancplua.vitals", isDirectory: true)) {
        file = directory.appendingPathComponent("claude-addresses.json")
    }

    func load() -> [String: String] {
        guard let data = try? Data(contentsOf: file),
              let addresses = try? JSONDecoder().decode([String: String].self, from: data) else { return [:] }
        return addresses
    }

    func replace(_ addresses: [String: String]) throws {
        var normalized: [String: String] = [:]
        for (id, name) in addresses where !id.isEmpty && !name.isEmpty {
            normalized[id.lowercased()] = name
        }
        guard load() != normalized else { return }
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try JSONEncoder().encode(normalized).write(to: file, options: .atomic)
    }
}
