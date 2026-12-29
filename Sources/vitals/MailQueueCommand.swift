import Foundation
import VitalsCore
import VitalsKernel

/// `vitals mail-queue`: what the **Mail queue** window lists, for an agent that cannot look at the
/// window. It reads agent-mail's store once, as the window does, prints JSON and ends.
enum MailQueueCommand {
    private static let help = """
    Usage: vitals mail-queue [--unlimited]

    Prints the mail between agents that is on its way, as the Mail queue window lists it, as JSON.
    It names the 20 mails that have waited longest; --unlimited, for an orchestrator that needs
    them all, names every one:
      summary, unread, unanswered, heldForYou   the counts in the window's header
      groups[]                                  id (unread, unanswered, yours, removed), title,
                                                count and mails[], newest first, in the window's
                                                order
      mails[]                                   id, from and to (address, also, inbox), sentAt,
                                                age, tags (the words on the row), state, note,
                                                and undoUntil on a mail Alexander removed
      mailsLeftOut                              how many mails the limit left out; count holds them
      atRelayOnly[]                             mail the relay counts for a web chat that did not
                                                pass through this Mac
      testQueue, store                          whether this is the invented queue, and its file

    `address` is the name agents write to, such as @localWorker-35. `also` is the chat's other
    name: its session's on this Mac, or a web chat's own. No mail text is printed. The window
    shows it, and a chat reads its own mail with agent-mail. A dead letter's note names its
    reason where agent-mail wrote it, and not where a chat wrote it. The group `removed` holds
    the mail Alexander took out of an inbox, until `undoUntil`: so long Undo in the window puts
    it back, and no count includes it.
    """

    static func run(_ arguments: [String]) throws {
        if arguments == ["--help"] || arguments == ["-h"] || arguments == ["help"] {
            Printer.out(help)
            return
        }
        guard arguments.isEmpty || arguments == ["--unlimited"] else { throw CommandError.usage("mail-queue [--unlimited]") }
        do {
            Printer.out(try MailQueueReading.printed(unlimited: !arguments.isEmpty))
        } catch let unread as MailQueueReading.Unread {
            throw CommandError.failure(unread.full)
        }
    }
}
