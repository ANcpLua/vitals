import AppKit
import VitalsCore

enum CommandError: Error {
    case usage(String)
    case failure(String)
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
    case "burn": ClaudeCommands.burn()
    case "mcp": ClaudeCommands.mcp(refresh: arguments.first == "refresh")
    case "keys": try KeysCommand.run(arguments.first)
    case "checklist": exit(ChecklistCommand.run(arguments))
    case "dotfiles": exit(DotfilesCLI.run(arguments: arguments))
    case "placement": try PlacementCommand.run(arguments)
    case "sessions-preview": try PreviewCommands.sessions(arguments)
    case "placement-preview": try PreviewCommands.placement(arguments)
    case "keys-menu-selftest":
        _ = NSApplication.shared
        try CredentialMenu.keysLoadingSelftest()
        Printer.out("PASS  existing registry stays visible while credential checks run")
    case "checklist-menu-selftest":
        _ = NSApplication.shared
        try ChecklistPanel.selectionSelftest()
        Printer.out("PASS  checklist selection follows new lists and preserves drafts")
    case "bar":
        let application = NSApplication.shared
        application.setActivationPolicy(.accessory)
        let controller = MenuBarController()
        controller.start()
        withExtendedLifetime(controller) { application.run() }
    default:
        throw CommandError.usage("[snapshot | json | predict <pid> | watch [s] [diskGB] | claude | burn | checklist | dotfiles | keys [init|check|restore] | mcp [refresh] | awake | placement [s] [Mbit/s] | bar]")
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
