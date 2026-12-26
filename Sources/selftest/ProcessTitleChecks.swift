import Foundation
import VitalsCore
import VitalsKernel

// A process row in the System window must say what is running. Named after the topmost process it
// could read, everything in a terminal tab was "zsh", whatever used the processor.

func runProcessTitleChecks() {
    func expect(_ title: String, _ folder: String?, _ tree: [(Int32, Int32, String)],
                home: String = "/Users/example", _ message: String) {
        let views = tree.map { pid, ppid, name in
            ProcessView(pid: pid, ppid: ppid, name: name, cpuPercent: 1, footprintBytes: 1, residentBytes: 1)
        }
        let groups = Derive.groups(views)
        guard groups.count == 1, let group = groups.first, group.members.count == tree.count else {
            fail("process title: \(message): the sample is not one group")
        }
        let read = group.title(folder: folder, home: home)
        if read != title { fail("process title: \(message): \(read), not \(title)") }
    }
    let project = "/Users/example/projects/website"
    // 90 stands for `login`, which belongs to root and is missing from the list.
    expect("claude · website", project, [(100, 90, "zsh"), (101, 100, "claude"), (102, 101, "python3"), (103, 101, "zsh")],
           "an agent in a terminal tab")
    expect("agy · website", project, [(100, 1, "tmux"), (101, 100, "zsh"), (102, 101, "agy")], "a shell in tmux")
    expect("swift-build · website", project, [(100, 90, "zsh"), (101, 100, "bash"), (102, 101, "swift-build"), (103, 102, "swift-frontend")],
           "a script in a terminal tab")
    expect("zsh · website", project, [(100, 90, "zsh")], "a waiting shell")
    expect("zsh · website", project, [(100, 90, "zsh"), (101, 100, "make"), (102, 100, "tee")], "a shell with two jobs")
    expect("tmux", project, [(100, 1, "tmux"), (101, 100, "claude"), (102, 100, "zsh")], "tmux with two panes")
    expect("tmux", project, [(100, 90, "zsh"), (101, 100, "tmux")], "a tmux client in a shell")
    expect("Example", "/", [(100, 1, "Example"), (101, 100, "zsh"), (102, 101, "claude")], "an app keeps its name")
    expect("mdworker_shared", project, [(100, 1, "mdworker_shared")], "a system daemon keeps its name")
    expect("pid 42", project, [(42, 1, "pid 42")], "an unnamed process keeps its fallback name")
    expect("claude · website", project, [(101, 1, "claude"), (102, 101, "python3")], "an agent whose tab is gone")
    expect("claude · ~", "/Users/example", [(100, 90, "zsh"), (101, 100, "claude")], "the home folder")
    expect("claude · ~", "/Users/example/", [(100, 90, "zsh"), (101, 100, "claude")], "the home folder with a trailing slash")
    expect("claude · ~", "/Users/example", [(100, 90, "zsh"), (101, 100, "claude")],
           home: "/Users/example/", "a home path with a trailing slash")
    expect("claude", "/", [(100, 90, "zsh"), (101, 100, "claude")], "the root folder says nothing")
    expect("claude", "/", [(100, 90, "zsh"), (101, 100, "claude")], home: "/", "root as home still says nothing")
    expect("claude", nil, [(100, 90, "zsh"), (101, 100, "claude")], "a folder that cannot be read")
    expect("claude · Client App", "/Users/example/My Projects/Client App", [(100, 90, "zsh"), (101, 100, "claude")],
           "a folder with spaces")
    expect("claude · vitals-wt-process-titles", "/Users/example/RiderProjects/vitals-wt-process-titles",
           [(100, 90, "zsh"), (101, 100, "claude")], "a git worktree folder")
    expect("zsh · tmp", "/private/tmp", [(100, 90, "zsh")], "a non-git folder")
    expect("zsh · Übung", "/Users/example/Übung", [(100, 90, "zsh")], "a non-ASCII folder")
    expect("claude · foo bar", "/Users/example/foo\nbar", [(100, 90, "zsh"), (101, 100, "claude")],
           "control characters in a folder name become spaces")
    expect("claude", "/Users/example/   ", [(100, 90, "zsh"), (101, 100, "claude")],
           "a whitespace-only folder name is omitted")

    // Display path abbreviation for tooltips.
    guard ProcessGroup.displayPath("/Users/example", home: "/Users/example") == "~",
          ProcessGroup.displayPath("/Users/example/", home: "/Users/example/") == "~",
          ProcessGroup.displayPath("/Users/example/projects/website", home: "/Users/example") == "~/projects/website",
          ProcessGroup.displayPath("/Users/example2/projects/website", home: "/Users/example") == "/Users/example2/projects/website",
          ProcessGroup.displayPath("/", home: "/Users/example") == nil else {
        fail("process title: displayPath did not shorten home cleanly")
    }

    // Synthetic cycle in a manually built ProcessGroup must terminate cleanly.
    let cycleA = ProcessView(pid: 10, ppid: 11, name: "zsh", cpuPercent: 1, footprintBytes: 1, residentBytes: 1)
    let cycleB = ProcessView(pid: 11, ppid: 10, name: "bash", cpuPercent: 1, footprintBytes: 1, residentBytes: 1)
    let cyclic = ProcessGroup(root: cycleA, members: [cycleA, cycleB], cpuPercent: 2, footprintBytes: 2)
    guard cyclic.hostChain.map(\.pid) == [10, 11], cyclic.program.pid == 11 else {
        fail("process title: cyclic group did not stop at the visited process")
    }

    var own = [CChar](repeating: 0, count: Int(MAXPATHLEN))
    guard getcwd(&own, own.count) != nil else { fail("process title: getcwd failed") }
    let expected = String(decoding: own.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self)
    guard Sampler.workingDirectory(getpid()) == expected else {
        fail("process title: the folder of this process must come back from proc_pidinfo")
    }
    checkWorkingDirectoryWithSpacesAndSymlink()
    checkNameAfterExec()
    print("ok    process titles: a terminal tab is named after what runs in it and its folder")
}

/// Verifies `Sampler.workingDirectory` on a child process started via a symlink into a directory with spaces.
private func checkWorkingDirectoryWithSpacesAndSymlink() {
    let fm = FileManager.default
    let base = fm.temporaryDirectory.appendingPathComponent("vitals-cwd-\(UUID().uuidString)", isDirectory: true)
    let real = base.appendingPathComponent("My Project", isDirectory: true)
    let link = base.appendingPathComponent("link-dir", isDirectory: true)
    do {
        try fm.createDirectory(at: real, withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: link, withDestinationURL: real)
    } catch {
        fail("process title cwd setup: \(error)")
    }
    defer { try? fm.removeItem(at: base) }

    let child = Process()
    let input = Pipe()
    child.executableURL = URL(fileURLWithPath: "/bin/cat")
    child.currentDirectoryURL = link
    child.standardInput = input
    do { try child.run() } catch { fail("process title cwd child: \(error)") }
    defer {
        child.terminate()
        child.waitUntilExit()
    }
    guard let resolvedPointer = realpath(real.path, nil) else { fail("process title cwd: realpath failed") }
    defer { free(resolvedPointer) }
    let resolved = String(cString: resolvedPointer)
    let deadline = Date().addingTimeInterval(5)
    while Sampler.workingDirectory(child.processIdentifier) != resolved {
        guard Date() < deadline else {
            fail("process title cwd: got \(Sampler.workingDirectory(child.processIdentifier) ?? "nil"), not \(resolved)")
        }
        usleep(20_000)
    }
}

/// `exec` puts another program into the same process: same PID, same start time, another name.
private func checkNameAfterExec() {
    let shell = Process()
    let input = Pipe()
    shell.executableURL = URL(fileURLWithPath: "/bin/sh")
    shell.arguments = ["-c", "read line; exec /bin/cat"]
    shell.standardInput = input
    do { try shell.run() } catch { fail("process name after exec: \(error)") }
    defer {
        shell.terminate()
        shell.waitUntilExit()
    }
    func name() -> String? {
        guard case let .success(frame) = Sampler.capture(refreshPurgeableDisk: false, includeProcessFootprint: false) else { return nil }
        return frame.processes.first { $0.pid == shell.processIdentifier }?.name
    }
    guard let before = name(), before != "cat" else { fail("process name after exec: the shell was not sampled first") }
    input.fileHandleForWriting.write(Data("\n".utf8))
    let deadline = Date().addingTimeInterval(5)
    while name() != "cat" {
        guard Date() < deadline else { fail("process name after exec: still \(name() ?? "nothing"), not cat") }
        usleep(50_000)
    }
}
