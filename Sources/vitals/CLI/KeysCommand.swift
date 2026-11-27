import Foundation
import VitalsCore
import VitalsKernel

enum KeysCommand {
    static func run(_ action: String?) throws {
        let url = KeyRegisterStore.url()
        switch action {
        case "restore":
            do {
                try KeyRegisterStore.restore(from: url)
                Printer.out("restored  \(url.path)")
            } catch {
                throw CommandError.failure("vitals: cannot restore registry: \(error)")
            }
        case "init":
            do {
                let created = try KeyRegisterStore.createExampleIfMissing(at: url)
                Printer.out("\(created ? "created" : "exists")   \(url.path)")
            } catch {
                throw CommandError.failure("vitals: cannot create \(url.path): \(error)")
            }
        default: break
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
}
