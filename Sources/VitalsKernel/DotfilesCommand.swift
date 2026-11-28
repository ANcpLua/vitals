import Darwin
import Foundation

enum DotfilesCommandResult: Sendable {
    case exited(Int32, String), unavailable, timedOut
}

enum DotfilesCommand {
    static func run(_ executable: URL, _ arguments: [String], environment: [String: String],
                    captureOutput: Bool = false, timeout: TimeInterval = 20,
                    input: URL? = nil, directory: URL? = nil, includeDiagnostics: Bool = false,
                    cancellable: Bool = false) -> DotfilesCommandResult {
        guard timeout.isFinite, timeout >= 0 else { return .unavailable }
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        var descriptors: [Int32] = [-1, -1]
        if captureOutput {
            guard pipe(&descriptors) == 0 else { return .unavailable }
        }
        defer {
            for fd in descriptors where fd >= 0 { close(fd) }
        }
        if captureOutput {
            guard fcntl(descriptors[0], F_SETFD, FD_CLOEXEC) == 0,
                  fcntl(descriptors[1], F_SETFD, FD_CLOEXEC) == 0,
                  fcntl(descriptors[0], F_SETFL, O_NONBLOCK) == 0 else { return .unavailable }
        }
        guard let pid = spawn(executable.path, arguments, environment, output: descriptors[1],
                              input: input, directory: directory, includeDiagnostics: includeDiagnostics) else {
            return .unavailable
        }
        if captureOutput {
            close(descriptors[1])
            descriptors[1] = -1
        }
        return collect(pid: pid, output: &descriptors[0], deadline: deadline, cancellable: cancellable)
    }

    private static func spawn(_ path: String, _ arguments: [String], _ environment: [String: String],
                              output: Int32, input: URL?, directory: URL?, includeDiagnostics: Bool) -> pid_t? {
        var actions: posix_spawn_file_actions_t?
        guard posix_spawn_file_actions_init(&actions) == 0 else { return nil }
        defer { posix_spawn_file_actions_destroy(&actions) }
        let stdoutAction = output >= 0
            ? posix_spawn_file_actions_adddup2(&actions, output, STDOUT_FILENO)
            : posix_spawn_file_actions_addopen(&actions, STDOUT_FILENO, "/dev/null", O_WRONLY, 0)
        let stderrAction = includeDiagnostics && output >= 0
            ? posix_spawn_file_actions_adddup2(&actions, output, STDERR_FILENO)
            : posix_spawn_file_actions_addopen(&actions, STDERR_FILENO, "/dev/null", O_WRONLY, 0)
        if let directory, posix_spawn_file_actions_addchdir_np(&actions, directory.path) != 0 { return nil }
        guard stdoutAction == 0, stderrAction == 0,
              posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, input?.path ?? "/dev/null", O_RDONLY, 0) == 0 else {
            return nil
        }
        var attributes: posix_spawnattr_t?
        guard posix_spawnattr_init(&attributes) == 0 else { return nil }
        defer { posix_spawnattr_destroy(&attributes) }
        // Dispatch workers block SIGCHLD. Codex must receive it when an async
        // subprocess exits, or it can wait forever with that child already a zombie.
        var mask = sigset_t()
        sigemptyset(&mask)
        let flags = Int16(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGMASK)
        guard posix_spawnattr_setflags(&attributes, flags) == 0,
              posix_spawnattr_setsigmask(&attributes, &mask) == 0,
              posix_spawnattr_setpgroup(&attributes, 0) == 0 else { return nil }

        var argv = ([path] + arguments).map { strdup($0) }
        var envp = environment.map { strdup("\($0.key)=\($0.value)") }
        defer {
            argv.forEach { free($0) }
            envp.forEach { free($0) }
        }
        guard !argv.contains(nil), !envp.contains(nil) else { return nil }
        argv.append(nil)
        envp.append(nil)
        var pid: pid_t = 0
        guard posix_spawn(&pid, path, &actions, &attributes, &argv, &envp) == 0 else { return nil }
        return pid
    }

    private static func collect(pid: pid_t, output: inout Int32, deadline: TimeInterval, cancellable: Bool) -> DotfilesCommandResult {
        var ownsChild = true
        defer { if ownsChild { stop(pid) } }
        let queue = kqueue()
        guard queue >= 0 else { return .unavailable }
        defer { close(queue) }
        func watch(_ id: Int32, _ filter: Int32, notes: UInt32 = 0) -> Bool {
            var change = kevent(ident: UInt(id), filter: Int16(filter), flags: UInt16(EV_ADD),
                                fflags: notes, data: 0, udata: nil)
            return kevent(queue, &change, 1, nil, 0, nil) == 0
        }
        // The leader can already be a zombie when its exit watch is registered.
        var exited = !watch(pid, EVFILT_PROC, notes: UInt32(NOTE_EXIT))
        guard !exited || errno == ESRCH else { return .unavailable }
        guard output < 0 || watch(output, EVFILT_READ) else { return .unavailable }
        var buffer = [UInt8](repeating: 0, count: 8192)
        var bytes: [UInt8] = []
        let limit = 16 * 1024
        while true {
            if cancellable && Task.isCancelled { return .unavailable }
            // Wait for stdout EOF before reaping. If a descendant holds the pipe open,
            // the leader's PID still identifies this process group when the deadline expires.
            if output < 0 {
                var status: Int32 = 0
                let waited = waitpid(pid, &status, exited ? 0 : WNOHANG)
                if waited == pid {
                    ownsChild = false
                    let signal = status & 0x7f
                    let code = signal == 0 ? (status >> 8) & 0xff : 128 + signal
                    return .exited(code, String(decoding: bytes, as: UTF8.self))
                }
                if waited < 0 {
                    if errno == EINTR { continue }
                    ownsChild = errno != ECHILD
                    return .unavailable
                }
            }
            let remaining = deadline - ProcessInfo.processInfo.systemUptime
            guard remaining > 0 else { return .timedOut }
            let seconds = min(remaining, cancellable ? 1 : TimeInterval(Int32.max))
            var duration = timespec(tv_sec: Int(seconds), tv_nsec: Int(seconds.truncatingRemainder(dividingBy: 1) * 1e9))
            var event = kevent()
            let ready = kevent(queue, nil, 0, &event, 1, &duration)
            if ready == 0 || (ready < 0 && errno == EINTR) { continue }
            guard ready > 0 else { return .unavailable }
            if event.filter == EVFILT_PROC {
                exited = true
                continue
            }
            let count = read(output, &buffer, buffer.count)
            if count == 0 {
                close(output) // Closing also removes the EOF watch from the queue.
                output = -1
            } else if count > 0 {
                bytes.append(contentsOf: buffer.prefix(min(count, limit - bytes.count)))
            } else if errno != EAGAIN && errno != EINTR {
                return .unavailable
            }
        }
    }

    private static func stop(_ pid: pid_t) {
        kill(-pid, SIGKILL)
        // Reaping off the caller's queue also bounds the wait for a kernel-blocked child.
        DispatchQueue.global(qos: .utility).async {
            var status: Int32 = 0
            while waitpid(pid, &status, 0) < 0 && errno == EINTR {}
        }
    }
}
