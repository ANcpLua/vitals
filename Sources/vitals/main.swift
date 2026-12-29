import AppKit
import VitalsCore
import VitalsKernel

enum CommandError: Error {
    case usage(String)
    case failure(String)
}

/// Finder and the installed CLI open the same menu that runs at login.
private func handOffInstalledMenu() throws -> Bool {
    let label = "dev.ancplua.vitals"
    let home = FileManager.default.homeDirectoryForCurrentUser
    let binary = home.appendingPathComponent("Applications/Vitals.app/Contents/MacOS/vitals")
    guard Bundle.main.executableURL?.resolvingSymlinksInPath().path == binary.resolvingSymlinksInPath().path,
          ProcessInfo.processInfo.environment["XPC_SERVICE_NAME"] != label else { return false }

    func launchctl(_ arguments: [String]) -> String? {
        let task = Process()
        let output = Pipe()
        task.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        task.arguments = arguments
        task.standardOutput = output
        task.standardError = FileHandle.nullDevice
        do { try task.run() } catch { return nil }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()
        return task.terminationStatus == 0 ? String(decoding: data, as: UTF8.self) : nil
    }

    let service = "gui/\(getuid())/\(label)"
    let plist = home.appendingPathComponent("Library/LaunchAgents/\(label).plist")
    guard let job = launchctl(["print", service]),
          job.contains("\n\tpath = \(plist.path)\n"),
          job.contains("\n\tprogram = \(binary.path)\n"),
          job.contains("\n\targuments = {\n\t\t\(binary.path)\n\t\tbar\n\t}\n"),
          !job.contains("\n\tpid = \(getpid())\n") else { return false }
    guard launchctl(["kickstart", service]) != nil else {
        throw CommandError.failure("Could not start the installed Vitals LaunchAgent.")
    }
    return true
}

let input = CommandLine.arguments.dropFirst()
let command = input.first ?? (isatty(STDIN_FILENO) != 0 ? "snapshot" : "bar")
let arguments = Array(input.dropFirst())

do {
    switch command {
    case "snapshot": Printer.snapshot(try SystemCommands.sample(), top: 20)
    case "json": Printer.json(try SystemCommands.sample())
    case "predict": try SystemCommands.predict(arguments)
    case "watch": try SystemCommands.watch(arguments)
    case "awake": SystemCommands.awake()
    case "claude": ClaudeCommands.telemetry()
    case "gemini": try ClaudeCommands.gemini(arguments)
    case "burn": ClaudeCommands.burn()
    case "transcripts": try ClaudeCommands.transcripts(arguments)
    case "end-session": try ClaudeCommands.endSession(arguments)
    case "mcp": ClaudeCommands.mcp(refresh: arguments.first == "refresh")
    case "keys": try KeysCommand.run(arguments)
    case "checklist": exit(ChecklistCommand.run(arguments))
    case "mail-queue": try MailQueueCommand.run(arguments)
    case "sketch": try SketchCommand.run(arguments)
    case "hotkeys": try HotkeysCommand.run(arguments)
    case "guard": try GuardCommand.run(arguments)
    case "typing-pause": exit(try TypingPauseCommand.run(arguments))
    case "human-key":
        do { Printer.out(try HumanKey().publicKey()) }
        catch { throw CommandError.failure(error.localizedDescription) }
    case "agy-is-neon": exit(AgyNeonCommand.run(arguments))
    case "poll-status":
        Task { @MainActor in
            do { try await PollStatusCommand.run(arguments); exit(0) }
            catch let CommandError.usage(syntax) { Printer.err("usage: vitals " + syntax); exit(2) }
            catch let CommandError.failure(reason) { Printer.err(reason); exit(1) }
            catch { Printer.err(error.localizedDescription); exit(1) }
        }
        dispatchMain()
    case "adapters":
        Task { @MainActor in
            do { try await AdaptersCommand.run(arguments); exit(0) }
            catch let CommandError.usage(syntax) { Printer.err("usage: vitals " + syntax); exit(2) }
            catch let CommandError.failure(reason) { Printer.err(reason); exit(1) }
            catch { Printer.err(error.localizedDescription); exit(1) }
        }
        dispatchMain()
    case "dotfiles": exit(DotfilesCLI.run(arguments: arguments))
    case "placement": try PlacementCommand.run(arguments)
    case "sessions-preview": try PreviewCommands.sessions(arguments)
    case "sentence": try SentenceCommand.run(arguments)
    case "canaries": try CanariesCommand.run(arguments)
    case "canaries-preview": try PreviewCommands.canaries(arguments)
    case "placement-preview": try PreviewCommands.placement(arguments)
    case "clipboard-preview": try PreviewCommands.clipboard(arguments)
    case "launcher-preview": try PreviewCommands.launcher(arguments)
    case "numbers-selftest":
        try NumberFormatChecks.run()
        Printer.out("PASS  units: memory in binary, disk and network in decimal, CPU per core, unit changes at rounding edges")
    case "activation-selftest":
        try AccessoryApplication.selftest()
        Printer.out("PASS  activation: accessory policy at start and again after it changed")
    case "keys-menu-selftest":
        AccessoryApplication.sharedForChecks()
        try CredentialMenu.keysLoadingSelftest()
        Printer.out("PASS  existing registry stays visible while credential checks run")
    case "guard-menu-selftest":
        AccessoryApplication.sharedForChecks()
        Task { @MainActor in
            do {
                try await GuardMenuChecks.run()
                Printer.out("PASS  guard window: one press asks once, and it says what came of it")
                exit(0)
            } catch {
                Printer.err(String(describing: error))
                exit(1)
            }
        }
        // Not dispatchMain(), which lets go of the main thread that AppKit needs.
        RunLoop.main.run()
    case "clipboard-panel-selftest":
        AccessoryApplication.sharedForChecks(takesKeyboard: true)
        try ClipboardPanelChecks.run()
        Printer.out("ok    \(AccessoryApplication.keyboardReport)")
        Printer.out("PASS  clipboard panel: removal, retry and image pruning; lock, close, limit, export and clear")
    case "checklist-menu-selftest":
        AccessoryApplication.sharedForChecks()
        try ChecklistPanel.selectionSelftest()
        Printer.out("PASS  checklist selection follows new lists, preserves drafts, collects the person's items and returns after a restart")
    case "agent-roster-selftest":
        try AgentRosterChecks.run()
        Printer.out("PASS  agent roster: names, turns, sign-outs, questions, and nothing while no window shows it")
    case "menu-overflow-selftest":
        AccessoryApplication.sharedForChecks()
        try MenuInteractionChecks.run()
        Printer.out("PASS  menu overflow actions, Placement and X Clips")
    case "checklist-events-selftest":
        Task {
            do {
                try await ChecklistEventChecks.run()
                Printer.out("PASS  checklist events: agents hear of clicks once, and agy-is-neon")
                exit(0)
            } catch {
                Printer.err(String(describing: error))
                exit(1)
            }
        }
        dispatchMain()
    case "bar":
        if try handOffInstalledMenu() { exit(0) }
        let application = AccessoryApplication.shared()
        AccessoryApplication.keepPolicy()
        let controller = MenuBarController()
        controller.start()
        withExtendedLifetime(controller) { application.run() }
    default:
        throw CommandError.usage("[snapshot | json | predict <pid> | watch [s] [diskGB] | claude | gemini | burn | transcripts [--json] | end-session PID | checklist | mail-queue | sketch [show [N]] | hotkeys [free | set WINDOW KEYS | reset WINDOW|all | undo] | guard | typing-pause | agy-is-neon <uuid> | human-key | poll-status REQUEST_ID | dotfiles | adapters [DIRECTORY] | keys [init|check|restore|set NAME|path NAME] | mcp [refresh] | awake | placement [s] [Mbit/s] | canaries [tests | runs | example] | sentence [history | set SENTENCE] | bar]")
    }
} catch let CommandError.usage(syntax) {
    Printer.err("usage: vitals \(syntax)")
    exit(2)
} catch let CommandError.failure(message) {
    Printer.err(message)
    exit(1)
} catch let error as MetricsError {
    Printer.failure(error)
    exit(1)
} catch {
    Printer.err("FAIL  \(error)")
    exit(1)
}
