import AppKit
import VitalsCore

/// The sentence in the header of Agents: in whole at the limit in the narrowest menu, beside the buttons and with
/// no agent at all, and plain text that nothing presses.
@MainActor
enum SentenceLineChecks {
    /// An invented sentence, for pictures and checks.
    static let example = "Measure it on the Mac before you tell anybody that it works."
    /// As long as a sentence may be, in words of wide letters.
    static let widest = String(String(repeating: "Mammoth mowers warm woven wool ", count: 4).prefix(ImportantSentence.limit))

    private static func expect(_ condition: Bool, _ message: String) throws {
        if !condition { throw CommandError.failure("Sentence: \(message)") }
    }

    /// - Parameters:
    ///   - busy: A model with agents, whose line under the title has several counts.
    ///   - empty: One without any agent.
    static func run(busy: ClaudeSectionModel, empty: ClaudeSectionModel) throws {
        // Two columns are the narrowest menu (`ClaudeSectionModel.menuWidth`).
        let narrowest: CGFloat = 674
        for (name, model) in [("with agents", busy), ("with no agent", empty)] {
            let view = ClaudeSectionView(model: model, width: narrowest)
            let height = view.frame.height
            view.layoutSubtreeIfNeeded()
            let line = view.sentenceLine
            let labels = view.subviews.compactMap { $0 as? NSTextField }.filter { $0 !== line }
            let buttons = view.subviews.compactMap { $0 as? PillButton }.filter { !$0.isHidden && $0.frame.width > 0 }
            let before = labels.map(\.frame)
            try expect(line.isHidden && line.frame == .zero, "without a sentence the place is not empty, \(name).")

            for sentence in [widest, example, "Short."] {
                view.sentence = sentence
                view.layoutSubtreeIfNeeded()
                try expect(!line.isHidden && line.stringValue == sentence && line.showsAll,
                           "\(sentence.count) characters are cut in the narrowest menu, \(name): \(line.frame).")
                try expect(view.frame.height == height && view.bounds.contains(line.frame), "the header grew, or the sentence leaves it, \(name).")
                try expect(buttons.allSatisfy { !$0.frame.insetBy(dx: -4, dy: 0).intersects(line.frame) }
                               && labels.allSatisfy { !$0.frame.intersects(line.frame) },
                           "the sentence lies on a button or on the title, \(name).")
                try expect(labels.allSatisfy { $0.frame.width >= min(SentenceLine.leastBeside, $0.intrinsicContentSize.width + 4) },
                           "the sentence leaves the title no room, \(name).")
            }
            try expect(line.frame.height < 20, "a short sentence takes two lines.")
            try expect(line.accessibilityRole() == .staticText && line.accessibilityValue() as? String == "Short."
                           && !line.acceptsFirstResponder, "the sentence is not plain text that VoiceOver reads: \(String(describing: line.accessibilityRole())), \(String(describing: line.accessibilityValue())), \(line.acceptsFirstResponder).")

            view.sentence = nil
            view.layoutSubtreeIfNeeded()
            try expect(line.isHidden && labels.map(\.frame) == before, "taking the sentence away does not give the room back, \(name).")
        }
    }
}
