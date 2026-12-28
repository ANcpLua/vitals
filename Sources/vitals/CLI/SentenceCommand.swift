import Foundation
import VitalsCore
import VitalsKernel

/// `vitals sentence`: the most important sentence as the menu shows it, every one before it, and the way to replace it.
enum SentenceCommand {
    static func run(_ arguments: [String]) throws {
        let store = SentenceStore()
        do {
            switch arguments.first {
            case nil: Printer.out(ImportantSentence.current(try store.entries()) ?? ImportantSentence.none)
            case "history" where arguments.count == 1: Printer.out(ImportantSentence.history(try store.entries()))
            case "set" where arguments.count > 1:
                let change = try store.set(arguments.dropFirst().joined(separator: " "))
                guard case .set = change else {
                    if change == .same { return Printer.out(ImportantSentence.words(of: change)) }
                    throw CommandError.failure(ImportantSentence.words(of: change))
                }
                Printer.out(ImportantSentence.words(of: change))
            default: throw CommandError.usage("sentence [history | set SENTENCE]")
            }
        } catch let error as CommandError {
            throw error
        } catch {
            throw CommandError.failure("\(store.file.path): \(error.localizedDescription)")
        }
    }
}
