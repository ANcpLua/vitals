import Foundation

/// A message begun in Message agents and not sent yet: its text, whom it goes to and how. Vitals keeps it in a
/// file on this Mac that only its owner can read, so that neither a restart nor closing the window loses it. On
/// 2026-12-26 an update restarted Vitals while Alexander was typing, and the text was gone.
public struct ComposeDraft: Codable, Equatable, Sendable {
    public var text: String
    /// The agents ticked by name, as agent-mail names them.
    public var recipients: [String]
    public var toAll: Bool
    public var requestReply: Bool
    /// The two filters of the list. An agent ticked with a filter off would be left out with it on again.
    public var skipSubagents: Bool
    public var skipQuiet: Bool
    /// "Me", which goes out with Alexander's signature, or peer mail.
    public var signed: Bool
    /// The request this text answers, when it is a reply.
    public var replyID: String?

    public init(text: String = "", recipients: [String] = [], toAll: Bool = false, requestReply: Bool = false,
                skipSubagents: Bool = true, skipQuiet: Bool = true, signed: Bool = true, replyID: String? = nil) {
        self.text = text
        self.recipients = recipients
        self.toAll = toAll
        self.requestReply = requestReply
        self.skipSubagents = skipSubagents
        self.skipQuiet = skipQuiet
        self.signed = signed
        self.replyID = replyID
    }

    /// Only the text has to be there. A field that a later version adds is missing in a file from before it, and
    /// the update that brings that version is the restart this file is for.
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        text = try values.decode(String.self, forKey: .text)
        recipients = try values.decodeIfPresent([String].self, forKey: .recipients) ?? []
        toAll = try values.decodeIfPresent(Bool.self, forKey: .toAll) ?? false
        requestReply = try values.decodeIfPresent(Bool.self, forKey: .requestReply) ?? false
        skipSubagents = try values.decodeIfPresent(Bool.self, forKey: .skipSubagents) ?? true
        skipQuiet = try values.decodeIfPresent(Bool.self, forKey: .skipQuiet) ?? true
        signed = try values.decodeIfPresent(Bool.self, forKey: .signed) ?? true
        replyID = try values.decodeIfPresent(String.self, forKey: .replyID)
    }

    /// Without text there is nothing to keep: ticks and switches alone are set again in a moment.
    public var isEmpty: Bool { text.allSatisfy(\.isWhitespace) }

    /// Whether the window takes the keyboard again when it returns after a restart: only where somebody was
    /// typing in it. Returned behind the app in front and without the keyboard, it let the keys that followed a
    /// pause go to that app. A window that only stood open stays behind and takes no key meant for another app.
    /// So does one whose human types somewhere else by now: while Vitals was away the keyboard went to another
    /// app, and a key there within the last typing pause says that it is in use.
    /// - Parameter seconds: Since a key last went down anywhere on the Mac.
    public func takesKeyboardBack(hadKeyboard: Bool, sinceLastKey seconds: TimeInterval) -> Bool {
        hadKeyboard && !isEmpty && seconds >= TypingPause.quiet
    }

    /// A reply's text is kept for the one who asked and for nobody else. "All agents" and ticks from before the
    /// reply stay out of the file: after a restart the text would otherwise stand in Compose, one key away from
    /// going to all of them.
    public var replyOnly: ComposeDraft {
        var reply = self
        reply.toAll = false
        reply.recipients = []
        return reply
    }

    /// What the window takes over after a restart. A reply waits for its request to show in the inbox, and until
    /// then it can go to nobody.
    public var restored: ComposeDraft { replyID == nil ? self : replyOnly }

    /// The ticks of a draft from before a restart come back one by one. Right after it the list holds few
    /// agents: the roster and each agent's last activity arrive one after the other, and until then an agent
    /// stands under "Left out" or nowhere. `awaited` are ticks whose agents the list does not offer yet.
    public static func settle(ticked: Set<String>, awaited: Set<String>,
                              offered: Set<String>) -> (ticked: Set<String>, awaited: Set<String>) {
        (ticked.intersection(offered).union(awaited.intersection(offered)), awaited.subtracting(offered))
    }
}

/// Whether an installer may put a new Vitals in place of the running one now. The restart closes every window of
/// Vitals, and keys typed after that land in whichever app is in front. So it waits for a pause in the typing.
public enum TypingPause {
    /// So long without a key in a window of Vitals counts as a pause.
    public static let quiet: TimeInterval = 30
    /// So long an installer waits for that pause before it gives up for this time.
    public static let patience: TimeInterval = 300

    public enum Step: Equatable, Sendable {
        case go
        /// Look again after so many seconds.
        case wait(TimeInterval)
        /// No pause within `patience`: the updater leaves it to its next run.
        case stillTyping
    }

    /// `lastKey` is when a key last went to a window of Vitals, nil when none is on record.
    public static func step(lastKey: Date?, now: Date, waited: TimeInterval) -> Step {
        guard let lastKey else { return .go }
        let since = now.timeIntervalSince(lastKey)
        // A time in the future is a clock that was set back, and nobody typing.
        guard since >= 0, since < quiet else { return .go }
        guard waited < patience else { return .stillTyping }
        return .wait(max(1, min(quiet - since, patience - waited)))
    }
}
