import Darwin
import Foundation
import VitalsCore
import VitalsKernel

enum KeysCommand {
    private static let usage = "keys [init|check|restore|set NAME [--variable ENV]|path NAME]"

    static func run(_ arguments: [String]) throws {
        let url = KeyRegisterStore.url()
        let action = arguments.first
        switch action {
        case "set":
            guard arguments.count == 2 || (arguments.count == 4 && arguments[2] == "--variable"),
                  Keys.isFileKeyName(arguments[1]) else { throw CommandError.usage(usage) }
            let variable = arguments.count == 4 ? arguments[3] : nil
            if let variable, !Keys.isVariableName(variable) { throw CommandError.usage(usage) }
            let value = try readKey()
            do { try KeyRegisterStore.setFileKey(arguments[1], value: value, variable: variable, at: url) }
            catch { throw CommandError.failure("vitals keys set: \(error.localizedDescription)") }
            Printer.out("registered  \(arguments[1]) · ~/.config/vitals/\(arguments[1])")
            return
        case "path":
            guard arguments.count == 2, Keys.isFileKeyName(arguments[1]) else { throw CommandError.usage(usage) }
            do { Printer.out(try KeyRegisterStore.fileKeyPath(arguments[1], at: url)) }
            catch { throw CommandError.failure("vitals keys path: \(error.localizedDescription)") }
            return
        case "--help", "-h", "help":
            Printer.out("usage: vitals " + usage)
            return
        case "restore":
            guard arguments.count == 1 else { throw CommandError.usage(usage) }
            do {
                try KeyRegisterStore.restore(from: url)
                Printer.out("restored  \(url.path)")
            } catch {
                throw CommandError.failure("vitals: cannot restore registry: \(error)")
            }
        case "init":
            guard arguments.count == 1 else { throw CommandError.usage(usage) }
            do {
                let created = try KeyRegisterStore.createExampleIfMissing(at: url)
                Printer.out("\(created ? "created" : "exists")   \(url.path)")
            } catch {
                throw CommandError.failure("vitals: cannot create \(url.path): \(error)")
            }
        case "check" where arguments.count == 1, nil: break
        default: throw CommandError.usage(usage)
        }

        let register: KeyRegister?
        do { register = try KeyRegisterStore.load(from: url).get() }
        catch { throw CommandError.failure("vitals: \(url.path) unreadable: \(error)") }
        guard let register else {
            let recovery = FileManager.default.fileExists(atPath: KeyRegisterStore.backupURL(for: url).path) ? "restore" : "init"
            Printer.out("register  none · run `vitals keys \(recovery)` for \(url.path)")
            return
        }
        do { try KeyRegisterStore.backup(from: url) }
        catch { Printer.err("vitals: registry loaded, but recovery copy could not be saved") }
        let statuses = KeyChecks.check(register, localAuthentication: action == "check", registryURL: url)
        Printer.out("register  \(url.path) · \(Keys.summary(statuses))")
        let now = Date()
        for status in statuses {
            Printer.out("key       \(Keys.line(status, now: now))")
            for check in status.authentication { Printer.out("          \(check.line)") }
            if let note = status.entry.note { Printer.out("          \(note)") }
            if let link = status.entry.url { Printer.out("          \(link)") }
        }
    }

    private static func readKey() throws -> Data {
        let limit = Keys.maxFileKeyBytes
        if isatty(STDIN_FILENO) != 0 { return try TerminalKeyInput.read(limit: limit) }
        var data = Data()
        while data.count <= limit + 2 {
            guard let chunk = try FileHandle.standardInput.read(upToCount: limit + 3 - data.count), !chunk.isEmpty else { break }
            data.append(chunk)
        }
        if data.last == 10 {
            data.removeLast()
            if data.last == 13 { data.removeLast() }
        }
        return data
    }
}
