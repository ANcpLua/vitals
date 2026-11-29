import Darwin
import Foundation

/// Canonical terminal input can fill its kernel line buffer before a long pasted
/// token reaches Return. Drain input as it arrives with echo off, including on overflow.
enum TerminalKeyInput {
    static func read(limit: Int) throws -> Data {
        let tty = STDIN_FILENO
        var original = termios()
        guard tcgetattr(tty, &original) == 0, tcgetpgrp(tty) == getpgrp() else {
            throw CommandError.failure("vitals keys set: use a foreground terminal or protected standard input")
        }
        let queue = kqueue()
        guard queue >= 0 else { throw systemError() }
        defer { close(queue) }
        let interrupts = [SIGHUP, SIGINT, SIGQUIT, SIGTERM, SIGPIPE, SIGTSTP, SIGTTIN, SIGTTOU]
        var subscriptions = interrupts.map { event(UInt($0), Int16(EVFILT_SIGNAL)) }
        subscriptions.append(event(UInt(tty), Int16(EVFILT_READ)))
        let count = Int32(subscriptions.count)
        guard kevent(queue, &subscriptions, count, nil, 0, nil) == 0 else { throw systemError() }

        // kqueue delivers these signals even while ignored. Restore the original
        // tty before restoring dispositions, including for Ctrl+C or a disconnect.
        var ignored = sigaction(), dispositions: [(Int32, sigaction)] = []
        ignored.__sigaction_u.__sa_handler = SIG_IGN
        sigemptyset(&ignored.sa_mask)
        defer {
            for (signum, saved) in dispositions {
                var previous = saved
                sigaction(signum, &previous, nil)
            }
        }
        for signum in interrupts {
            var previous = sigaction()
            guard sigaction(signum, &ignored, &previous) == 0 else { throw systemError() }
            dispositions.append((signum, previous))
        }
        var hidden = original
        hidden.c_lflag &= ~tcflag_t(ICANON | ECHO | ECHONL)
        hidden.c_lflag |= tcflag_t(ISIG)
        withUnsafeMutableBytes(of: &hidden.c_cc) { chars in
            chars[Int(VMIN)] = 1
            chars[Int(VTIME)] = 0
        }
        guard tcsetattr(tty, TCSAFLUSH, &hidden) == 0 else { throw systemError() }
        defer {
            tcsetattr(tty, TCSAFLUSH, &original)
            try? FileHandle.standardError.write(contentsOf: Data([10]))
        }
        try FileHandle.standardError.write(contentsOf: Data("Key: ".utf8))

        let controls = withUnsafeBytes(of: &original.c_cc) { ($0[Int(VEOF)], $0[Int(VERASE)], $0[Int(VKILL)]) }
        var value = Data(), overflow = false, buffer = [UInt8](repeating: 0, count: 1024)
        var events = subscriptions
        while true {
            let ready = kevent(queue, nil, 0, &events, count, nil)
            if ready < 0, errno == EINTR { continue }
            guard ready > 0 else { throw systemError() }
            if events.prefix(Int(ready)).contains(where: { $0.filter == EVFILT_SIGNAL }) { throw cancelled }
            let received = Darwin.read(tty, &buffer, buffer.count)
            if received < 0, errno == EINTR { continue }
            guard received > 0 else { throw cancelled }
            for (index, byte) in buffer.prefix(received).enumerated() {
                switch byte {
                case 10, 13:
                    guard !overflow, index == received - 1 || (byte == 13 && index == received - 2 && buffer[index + 1] == 10) else {
                        throw CommandError.failure("vitals keys set: invalid or overlong key")
                    }
                    return value
                case controls.0: throw cancelled
                case controls.2:
                    value.removeAll(keepingCapacity: true)
                    overflow = false
                case controls.1, 8:
                    if !overflow, var last = value.popLast() {
                        while last & 0xc0 == 0x80, let preceding = value.popLast() { last = preceding }
                    }
                default:
                    if value.count < limit { value.append(byte) } else { overflow = true }
                }
            }
        }
    }

    private static var cancelled: CommandError { .failure("vitals keys set: input cancelled") }
    private static func event(_ ident: UInt, _ filter: Int16) -> kevent {
        kevent(ident: ident, filter: filter, flags: UInt16(EV_ADD), fflags: 0, data: 0, udata: nil)
    }
    private static func systemError() -> POSIXError { POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
}
