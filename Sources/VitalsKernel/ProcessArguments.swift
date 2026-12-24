import Darwin

public enum ProcessArguments {
    /// argv of a process from `KERN_PROCARGS2`; nil when it exited or belongs
    /// to another user.
    public static func read(_ pid: Int32) -> [String]? {
        guard var block = Block(pid) else { return nil }
        return (0..<block.argc).compactMap { _ in block.next() }
    }

    /// The named variables from the environment a process was started with, empty when it cannot be read.
    public static func environment(_ pid: Int32, _ names: Set<String>) -> [String: String] {
        guard var block = Block(pid) else { return [:] }
        for _ in 0..<block.argc { _ = block.next() }
        var found: [String: String] = [:]
        while found.count < names.count, let entry = block.next(), !entry.isEmpty {
            guard let equals = entry.firstIndex(of: "=") else { continue }
            let name = String(entry[..<equals])
            if names.contains(name) { found[name] = String(entry[entry.index(after: equals)...]) }
        }
        return found
    }

    /// argc, the executable path, NUL padding, then argv and the environment, each ended by NUL.
    private struct Block {
        let argc: Int
        private let buffer: [UInt8]
        private let size: Int
        private var index: Int

        init?(_ pid: Int32) {
            var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
            var size = 0
            guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else { return nil }
            var buffer = [UInt8](repeating: 0, count: size)
            guard sysctl(&mib, 3, &buffer, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else { return nil }
            var index = MemoryLayout<Int32>.size
            while index < size, buffer[index] != 0 { index += 1 }
            while index < size, buffer[index] == 0 { index += 1 }
            argc = max(0, buffer.withUnsafeBytes { Int($0.loadUnaligned(as: Int32.self)) })
            self.buffer = buffer
            self.size = size
            self.index = index
        }

        mutating func next() -> String? {
            guard index < size else { return nil }
            let start = index
            while index < size, buffer[index] != 0 { index += 1 }
            defer { index += 1 }
            return String(decoding: buffer[start..<index], as: UTF8.self)
        }
    }
}
