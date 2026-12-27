import Foundation
import VitalsCore
import VitalsKernel

/// The draft of Message agents and the pause an installer waits for, on invented values.
func runComposeDraftChecks() {
    // Text decides whether there is a draft.
    guard ComposeDraft().isEmpty, ComposeDraft(text: " \n\t", recipients: ["first"], toAll: true).isEmpty,
          !ComposeDraft(text: " a ").isEmpty else {
        fail("a draft without text counted as one, or one with text as none")
    }
    // A reply is kept for the one who asked: after a restart its text must not stand ready for all agents.
    let reply = ComposeDraft(text: "answer", recipients: ["first"], toAll: true, requestReply: true,
                             skipSubagents: false, signed: false, replyID: "request")
    guard reply.restored == ComposeDraft(text: "answer", requestReply: true, skipSubagents: false, signed: false,
                                         replyID: "request"),
          reply.replyOnly == reply.restored else {
        fail("a reply came back with \"All agents\" or with ticks")
    }
    let plain = ComposeDraft(text: "note", recipients: ["first", "second"], toAll: true, skipQuiet: false)
    guard plain.restored == plain else { fail("a draft that is no reply changed on its way back") }

    // The window takes the keyboard back only where somebody was typing: text in it, and the keyboard at the end.
    guard plain.takesKeyboardBack(hadKeyboard: true, sinceLastKey: 30), !plain.takesKeyboardBack(hadKeyboard: false, sinceLastKey: 30),
          !ComposeDraft(text: " ", toAll: true).takesKeyboardBack(hadKeyboard: true, sinceLastKey: 30) else {
        fail("a window nobody was typing in would take the keyboard after a restart, or one somebody was typing in would not")
    }
    // A key that went down somewhere within the last typing pause: somebody types in another app by now.
    guard !plain.takesKeyboardBack(hadKeyboard: true, sinceLastKey: 29.9), !plain.takesKeyboardBack(hadKeyboard: true, sinceLastKey: 0) else {
        fail("a window that returns after a restart would take the keyboard from somebody who types in another app")
    }

    // Ticks return as their agents show: one is offered at once, one after its activity is known, one never.
    var ticks = ComposeDraft.settle(ticked: [], awaited: ["first", "idle", "gone"], offered: ["first", "second"])
    guard ticks.ticked == ["first"], ticks.awaited == ["idle", "gone"] else { fail("a tick did not wait for its agent") }
    ticks = ComposeDraft.settle(ticked: ticks.ticked, awaited: ticks.awaited, offered: ["first", "second", "idle"])
    guard ticks.ticked == ["first", "idle"], ticks.awaited == ["gone"] else { fail("a tick did not come back with its agent") }
    // An agent that goes quiet loses its tick, as before.
    ticks = ComposeDraft.settle(ticked: ticks.ticked, awaited: ticks.awaited, offered: ["idle"])
    guard ticks.ticked == ["idle"], ticks.awaited == ["gone"] else { fail("a tick outlived its agent in the list") }

    // The file: only its owner reads it, and a draft without text removes it.
    let manager = FileManager.default
    let root = manager.temporaryDirectory.appendingPathComponent("vitals-draft-\(UUID().uuidString)")
    defer { try? manager.removeItem(at: root) }
    let store = ComposeDraftStore(url: root.appendingPathComponent("kept/message-draft.json"))
    func mode(_ url: URL) -> Int? {
        ((try? manager.attributesOfItem(atPath: url.path))?[.posixPermissions] as? NSNumber)?.intValue
    }
    do {
        guard store.load() == nil else { fail("a draft was read where no file is") }
        try store.save(ComposeDraft())
        guard !manager.fileExists(atPath: store.url.path) else { fail("an empty draft wrote a file") }
        try store.save(plain)
        guard store.load() == plain, mode(store.url) == 0o600, mode(store.url.deletingLastPathComponent()) == 0o700 else {
            fail("the draft did not come back as written, or others can read it")
        }
        try store.save(reply)
        guard store.load() == reply else { fail("a second draft did not replace the first") }
        let folder = try manager.contentsOfDirectory(atPath: store.url.deletingLastPathComponent().path)
        guard folder == ["message-draft.json"] else { fail("saving left files behind: \(folder)") }
        try store.save(ComposeDraft(text: "  "))
        guard !manager.fileExists(atPath: store.url.path), store.load() == nil else { fail("a sent draft stayed in its file") }
        try Data("{".utf8).write(to: store.url)
        guard store.load() == nil else { fail("a broken file was read as a draft") }
        // A file from a version that knew fewer fields keeps its text, and one from a later version too.
        try Data(#"{"text":"note","later":7}"#.utf8).write(to: store.url)
        guard store.load() == ComposeDraft(text: "note") else { fail("a draft with fewer or other fields lost its text") }
    } catch {
        fail("draft store: \(error)")
    }

    // The mark of the last key is an empty file with that moment as its date.
    let mark = TypingMark(url: root.appendingPathComponent("mark/last-key"))
    guard mark.last == nil else { fail("a key was on record before any") }
    let moment = Date(timeIntervalSince1970: 1_800_000_000.25)
    mark.touch(at: moment)
    guard let read = mark.last, abs(read.timeIntervalSince(moment)) < 0.001, mode(mark.url) == 0o600,
          (try? Data(contentsOf: mark.url))?.isEmpty == true else {
        fail("the mark of the last key lost its moment, holds something, or others can read it")
    }
    mark.touch(at: moment.addingTimeInterval(40))
    guard let later = mark.last, abs(later.timeIntervalSince(moment) - 40) < 0.001 else { fail("a later key did not move the mark") }

    // An installer goes on at once when nobody types, waits for half a minute without a key, and gives up after five.
    let now = Date(timeIntervalSince1970: 1_800_000_100)
    func step(_ since: TimeInterval?, waited: TimeInterval = 0) -> TypingPause.Step {
        TypingPause.step(lastKey: since.map { now.addingTimeInterval(-$0) }, now: now, waited: waited)
    }
    guard step(nil) == .go, step(30) == .go, step(3600) == .go, step(-5) == .go else {
        fail("an installer waited though nobody typed")
    }
    guard step(0) == .wait(30), step(12) == .wait(18), step(29.8) == .wait(1), step(0, waited: 290) == .wait(10) else {
        fail("an installer did not wait for the rest of the pause")
    }
    guard step(5, waited: 300) == .stillTyping, step(5, waited: 301) == .stillTyping, step(31, waited: 400) == .go else {
        fail("an installer waited beyond five minutes, or gave up though the typing had stopped")
    }
    print("ok    message draft: kept with its recipients for its owner only, a reply for its request alone, ticks return with their agents; an installer waits for a pause in the typing")
}
