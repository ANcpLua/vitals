import AppKit
import Darwin
import VitalsCore

/// The heating-oil service in the launcher: whether it runs, and nothing else. It has no window.
///
/// The check is one TCP connection to the service's port when the menu opens, never on a timer.
/// It sends no request, so opening Vitals still leaves the service idle. It tells that something
/// listens on the port, which is as much as a status button needs.
@MainActor
final class HeatingOilStatus {
    nonisolated static let port: UInt16 = 8000

    var onStatusChange: (@MainActor () -> Void)?
    private(set) var running: Bool?
    private var checking = false
    private let probe: @Sendable () -> Bool

    init(probe: @escaping @Sendable () -> Bool = { LocalPort.accepts(HeatingOilStatus.port) }) {
        self.probe = probe
    }

    static var isEnabled: Bool { UserDefaults.standard.bool(forKey: HeatingOilMenu.preference) }

    /// Asked when the menu opens.
    func check() {
        guard Self.isEnabled, !checking else { return }
        checking = true
        let probe = probe
        Task { [weak self] in
            let running = await Task.detached(priority: .utility) { probe() }.value
            guard let self else { return }
            self.checking = false
            guard self.running != running else { return }
            self.running = running
            self.onStatusChange?()
        }
    }

    var slice: LauncherSlice {
        LauncherSlice(id: "heating-oil") { [weak self] in
            guard let self, Self.isEnabled else { return nil }
            return LauncherEntry(id: "heating-oil", name: "Heizöl-Monitor", caption: "Heizöl", face: .symbol("flame.fill"),
                                 status: .service(running: self.running), open: nil)
        }
    }
}

enum LocalPort {
    /// True when something accepts TCP connections on this port of this Mac.
    static func accepts(_ port: UInt16, timeoutMilliseconds: Int32 = 300) -> Bool {
        let descriptor = socket(AF_INET, SOCK_STREAM, 0)
        guard descriptor >= 0 else { return false }
        defer { close(descriptor) }
        _ = fcntl(descriptor, F_SETFL, fcntl(descriptor, F_GETFL, 0) | O_NONBLOCK)
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        let connected = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        if connected == 0 { return true }
        guard errno == EINPROGRESS else { return false }
        var waiting = pollfd(fd: descriptor, events: Int16(POLLOUT), revents: 0)
        guard poll(&waiting, 1, timeoutMilliseconds) > 0 else { return false }
        var failure: Int32 = 0
        var length = socklen_t(MemoryLayout<Int32>.size)
        guard getsockopt(descriptor, SOL_SOCKET, SO_ERROR, &failure, &length) == 0 else { return false }
        return failure == 0
    }
}
