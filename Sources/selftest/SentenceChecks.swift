import Foundation
import VitalsCore
import VitalsKernel

/// The most important sentence: set, replaced, added to its file and never rewritten. Invented sentences in a temporary folder.
func runSentenceChecks() {
    func expect(_ condition: Bool, _ message: String) {
        if !condition { print("FAIL  sentence: \(message)"); exit(1) }
    }
    let first = "Measure it on the Mac before you tell anybody that it works."
    let second = "A green check proves no click."
    let at = Date(timeIntervalSince1970: 1_800_000_000)

    // The rules, without a file.
    expect(ImportantSentence.clean("  A green\n check \t proves  no click. ") == second, "line breaks and double spaces stay")
    expect(ImportantSentence.change(to: first, current: nil, at: at) == .set(.init(at: at, sentence: first, replaced: nil)),
           "the first sentence replaces something")
    expect(ImportantSentence.change(to: second, current: first, at: at) == .set(.init(at: at, sentence: second, replaced: first)),
           "a new sentence does not name the one it replaces")
    expect(ImportantSentence.change(to: " \(first)\n", current: first, at: at) == .same, "the same sentence counts as new")
    expect(ImportantSentence.change(to: " \n ", current: first, at: at) == .empty, "an empty sentence is taken")
    let longest = String(repeating: "a", count: ImportantSentence.limit)
    expect(ImportantSentence.change(to: longest, current: nil, at: at) == .set(.init(at: at, sentence: longest, replaced: nil))
               && ImportantSentence.change(to: longest + "b", current: nil, at: at) == .tooLong(ImportantSentence.limit + 1),
           "the limit is not \(ImportantSentence.limit) characters")
    expect(ImportantSentence.limit >= 90, "a sentence of 90 characters is refused")
    let changes: [ImportantSentence.Change] = [.set(.init(at: at, sentence: first, replaced: nil)), .set(.init(at: at, sentence: second, replaced: first)),
                                               .same, .empty, .tooLong(140)]
    expect(Set(changes.map(ImportantSentence.words)).count == changes.count
               && changes.dropFirst(2).allSatisfy { ImportantSentence.words(of: $0).hasSuffix("Nothing was added.") },
           "two outcomes read the same, or one that adds nothing does not say so")

    // The file, in a folder that is not there yet.
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("vitals-sentence-\(UUID().uuidString)/missing/bissentance")
    defer { try? FileManager.default.removeItem(at: folder.deletingLastPathComponent().deletingLastPathComponent()) }
    let store = SentenceStore(folder: folder)
    func entries() -> [ImportantSentence.Entry] { (try? store.entries()) ?? [] }
    func bytes() -> Data { (try? Data(contentsOf: store.file)) ?? Data() }
    do {
        expect(store.current == nil && entries().isEmpty, "a missing folder has a sentence")
        expect(try store.set(" \n") == .empty && store.set(longest + "b") == .tooLong(ImportantSentence.limit + 1)
                   && !FileManager.default.fileExists(atPath: folder.path), "a refused sentence makes the folder")
        guard case .set = try store.set(first, at: at) else { return expect(false, "the first sentence is not set") }
        let one = bytes()
        expect(store.file.lastPathComponent == ImportantSentence.fileName && store.current == first
                   && entries() == [.init(at: at, sentence: first, replaced: nil)], "the first entry is not read back")
        expect(try store.set(first, at: at.addingTimeInterval(60)) == .same && bytes() == one, "the same sentence adds an entry")
        guard case .set = try store.set(second, at: at.addingTimeInterval(3_600)) else { return expect(false, "the sentence is not replaced") }
        let two = bytes()
        expect(two.starts(with: one) && two.count > one.count, "an earlier entry was rewritten")
        expect(store.current == second && entries().last == .init(at: at.addingTimeInterval(3_600), sentence: second, replaced: first),
               "the second entry does not hold the sentence it replaced")
        // Back to the first one: a third entry, and both earlier ones stay.
        guard case .set = try store.set(first, at: at.addingTimeInterval(7_200)) else { return expect(false, "the way back is refused") }
        expect(bytes().starts(with: two) && entries().map(\.sentence) == [first, second, first]
                   && entries().map(\.replaced) == [nil, first, second], "the way back is no entry of its own")

        // Lines by hand, and a file that ends without a line break.
        let handle = try FileHandle(forWritingTo: store.file)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("a note by hand\nSentence: not an entry".utf8))
        try handle.close()
        let noted = bytes()
        expect(store.current == first, "a line by hand counts as the sentence")
        guard case .set = try store.set(second, at: at.addingTimeInterval(9_000)) else { return expect(false, "nothing is added after a line by hand") }
        expect(bytes().starts(with: noted) && store.current == second && entries().count == 4
                   && entries().last?.replaced == first, "an entry after a line by hand is lost")
        let history = ImportantSentence.history(entries())
        expect(history.components(separatedBy: "\n\n").count == 4 && history.contains("First sentence.")
                   && history.contains("Replaced: \(first)") && ImportantSentence.history([]) == ImportantSentence.none,
               "the history leaves an entry out")
        let zone = TimeZone(identifier: "Europe/Vienna") ?? .current
        expect(ImportantSentence.block(.init(at: at, sentence: second, replaced: first), timeZone: zone)
                   == "2027-01-15 09:00:00 +0100\nSentence: \(second)\nReplaced: \(first)\n\n", "an entry is not date, time, sentence and the one before")
    } catch {
        expect(false, "\(error)")
    }
    print("ok    sentence: set, the same one, replaced and back, added to a file in a missing folder, nothing rewritten, at most \(ImportantSentence.limit) characters")
}
