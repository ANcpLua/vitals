import Darwin
import Foundation
import VitalsCore
import VitalsKernel

func runWebChatShadowChecks() {
    checkWebChatAddresses()
    checkWebChatShadowDays()
    checkWebChatShadowStore()
    print("ok    web chats: + reads claude.ai and Gemini Web addresses, × hides for the day, /tmp file round-trips")
}

private func checkWebChatAddresses() {
    let cases: [(String, String?)] = [
        ("https://claude.ai/chat/5BC5C9FA-ADAD-3A90-BDF1-0A1B65DEA0BB", "https://claude.ai/chat/5bc5c9fa-adad-3a90-bdf1-0a1b65dea0bb"),
        ("  https://claude.ai/chat/5bc5c9fa-adad-3a90-bdf1-0a1b65dea0bb?ref=x#end \n", "https://claude.ai/chat/5bc5c9fa-adad-3a90-bdf1-0a1b65dea0bb"),
        ("https://gemini.google.com/app/deadbeef12345678", "https://gemini.google.com/app/deadbeef12345678"),
        ("https://GEMINI.google.com/app/deadbeef12345678?hl=de", "https://gemini.google.com/app/deadbeef12345678"),
        ("https://gemini.google.com/u/1/app/deadbeef12345678", "https://gemini.google.com/app/deadbeef12345678"),
        ("HTTPS://claude.ai/chat/5bc5c9fa-adad-3a90-bdf1-0a1b65dea0bb", "https://claude.ai/chat/5bc5c9fa-adad-3a90-bdf1-0a1b65dea0bb"),
        ("https://claude.ai/chat/not-a-uuid", nil),
        ("https://claude.ai/new", nil),
        ("http://claude.ai/chat/5bc5c9fa-adad-3a90-bdf1-0a1b65dea0bb", nil),
        ("https://gemini.google.com/customize/skills", nil),
        ("https://example.com/chat/5bc5c9fa-adad-3a90-bdf1-0a1b65dea0bb", nil),
        ("two words https://claude.ai/chat/5bc5c9fa-adad-3a90-bdf1-0a1b65dea0bb", nil),
        ("", nil),
    ]
    for (text, expected) in cases where WebChatLink.canonical(text) != expected {
        fail("WebChatLink.canonical(\(text.debugDescription)) = \(String(describing: WebChatLink.canonical(text))), expected \(String(describing: expected))")
    }
    let claude = WebChatLink(url: "https://claude.ai/chat/5bc5c9fa-adad-3a90-bdf1-0a1b65dea0bb", addedAt: .distantPast)
    let gemini = WebChatLink(url: "https://gemini.google.com/app/deadbeef12345678", addedAt: .distantPast)
    guard claude.site == "claude.ai", claude.chatID == "5bc5c9fa-adad-3a90-bdf1-0a1b65dea0bb",
          gemini.site == "gemini.app", gemini.chatID == "deadbeef12345678" else {
        fail("a web chat link named the wrong site or chat: \(claude.site) \(claude.chatID), \(gemini.site) \(gemini.chatID)")
    }
}

private func checkWebChatShadowDays() {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "Europe/Vienna")!
    let evening = ISO8601DateFormatter().date(from: "2026-12-15T22:30:00Z")! // 23:30 in Vienna
    let nextMorning = evening.addingTimeInterval(9 * 3600)
    let url = "https://claude.ai/chat/5bc5c9fa-adad-3a90-bdf1-0a1b65dea0bb"

    var shadow = WebChatShadow(day: WebChatShadow.day(of: evening, calendar: calendar))
    shadow.hide(WebChatShadow.hostedKey("cloud-opus-check-1a2b"), now: evening, calendar: calendar)
    shadow.add(url, now: evening, calendar: calendar)
    shadow.add(url, now: evening, calendar: calendar)
    guard shadow.day == "2026-12-15", shadow.hidden == ["cloud:cloud-opus-check-1a2b"], shadow.added.count == 1 else {
        fail("× and + did not record one hidden inbox and one added chat for 2026-12-15: \(shadow)")
    }

    shadow.hide(WebChatShadow.linkKey(url), now: evening, calendar: calendar)
    shadow.hide(WebChatShadow.webKey("deadbeef12345678"), now: evening, calendar: calendar)
    shadow.add(url, now: evening, calendar: calendar)
    shadow.add("https://gemini.google.com/app/deadbeef12345678", now: evening, calendar: calendar)
    guard shadow.hidden == ["cloud:cloud-opus-check-1a2b"], shadow.added.count == 2 else {
        fail("+ did not show a chat again that × had hidden the same day: \(shadow)")
    }

    var closed = shadow
    closed.hide(WebChatShadow.linkKey(url), now: evening, calendar: calendar)
    guard closed.added.map(\.url) == ["https://gemini.google.com/app/deadbeef12345678"],
          closed.current(nextMorning, calendar: calendar).added.map(\.url) == ["https://gemini.google.com/app/deadbeef12345678"] else {
        fail("× on an added chat did not remove it for good: \(closed)")
    }

    let morning = shadow.current(nextMorning, calendar: calendar)
    guard morning.day == "2026-12-16", morning.hidden.isEmpty, morning.added == shadow.added else {
        fail("a new day did not show the hidden rows again while keeping the added chats: \(morning)")
    }
}

private func checkWebChatShadowStore() {
    let folder = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("vitals-webchat-\(UUID().uuidString)")
    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let store = WebChatShadowStore(url: folder.appendingPathComponent("webchats.json"))

    let empty = store.load()
    guard empty.hidden.isEmpty, empty.added.isEmpty else { fail("a missing shadow file was not empty: \(empty)") }
    do {
        try store.update { $0.hide(WebChatShadow.hostedKey("cloud-gemini-skillcheck-4m9x"), now: .now) }
        try store.update { $0.add("https://gemini.google.com/app/deadbeef12345678", now: .now) }
    } catch {
        fail("the shadow file could not be written: \(error)")
    }
    let back = store.load()
    guard back.hidden == ["cloud:cloud-gemini-skillcheck-4m9x"], back.added.map(\.url) == ["https://gemini.google.com/app/deadbeef12345678"] else {
        fail("the shadow file did not round-trip: \(back)")
    }
    let mode = (try? FileManager.default.attributesOfItem(atPath: store.url.path)[.posixPermissions] as? Int) ?? -1
    let leftovers = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
    guard mode == 0o600, leftovers == ["webchats.json"] else {
        fail("the shadow file has mode \(String(mode, radix: 8)) or left temporary files: \(leftovers)")
    }
    try? Data("not json".utf8).write(to: store.url)
    guard store.load().added.isEmpty else { fail("an unreadable shadow file was not read as empty") }
}
