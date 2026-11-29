import AppKit
import VitalsCore
import VitalsKernel

@MainActor
enum HeatingOilMenuChecks {
    // Explicit smoke check for an installed, opted-in app. The release suite stays offline.
    static func checkLocalMenu() async throws -> String {
        guard UserDefaults.standard.bool(forKey: HeatingOilMenu.preference) else {
            throw CommandError.failure("The local monitor menu is disabled.")
        }
        let controller = HeatingOilMenu()
        let item = controller.makeItem()
        defer { controller.closed() }
        await controller.refresh()?.value
        guard let menu = item.submenu, menu.items.first?.title.hasPrefix("Dienst läuft") == true,
              let list = menu.items.last else {
            throw CommandError.failure(item.submenu?.items.first?.title ?? "Monitor menu unavailable")
        }
        let shown = list.submenu?.items.reduce(0) { $0 + ($1.submenu?.numberOfItems ?? 0) } ?? 0
        guard list.title.hasSuffix(" · \(shown)") else {
            throw CommandError.failure("The rejection count does not match the visible listings.")
        }
        return menu.items.filter { !$0.isSeparatorItem }.map(\.title).joined(separator: "\n")
    }

    static func run() throws {
        let fixture = """
        {"scheduler_running":true,"last_successful_willhaben_cycle_at":"2026-03-29T01:30:12.123456Z",
         "alerts_sent_today":3,"reserved_seen_today":2,"rejected_last_24_hours":[
         {"title":"Beispielpumpe","reason":"Gerät"},{"title":null,"reason":"Gerät"},
         {"title":"Beispieltank","reason":"Behälter"}]}
        """
        let overview = try HeatingOilOverview.decode(Data(fixture.utf8))
        let menu = NSMenu()
        HeatingOilMenu.render(.ready(overview), in: menu)
        guard menu.item(withTitle: "Dienst läuft · Suche aktiv") != nil,
              menu.item(withTitle: "Letzter erfolgreicher Willhaben-Lauf · 29.03.2026, 03:30:12") != nil,
              menu.item(withTitle: "Handyalarme heute · 3") != nil,
              menu.item(withTitle: "Heute erstmals reserviert gesehen · 2") != nil,
              let groups = menu.items.last?.submenu, groups.items.count == 2,
              let devices = groups.item(withTitle: "Gerät · 2")?.submenu,
              devices.items.map(\.title) == ["Beispielpumpe", "Titel fehlt im Suchergebnis"],
              devices.items.allSatisfy({ !$0.isEnabled && $0.action == nil }),
              groups.item(withTitle: "Behälter · 1")?.submenu?.items.first?.title == "Beispieltank"
        else { throw CommandError.failure("The read-only monitor summary lost a value or a rejected title.") }
        HeatingOilMenu.render(.unreachable, in: menu)
        guard menu.items.map(\.title) == ["Dienst nicht erreichbar"] else {
            throw CommandError.failure("An unreachable service still displayed old counts.")
        }
        HeatingOilMenu.render(.unavailable, in: menu)
        guard menu.items.count == 1, menu.items[0].title.contains("nicht verfügbar") else {
            throw CommandError.failure("An unavailable overview was shown as healthy.")
        }
        let paused = """
        {"scheduler_running":false,"last_successful_willhaben_cycle_at":null,
         "alerts_sent_today":0,"reserved_seen_today":0,"rejected_last_24_hours":[]}
        """
        HeatingOilMenu.render(.ready(try HeatingOilOverview.decode(Data(paused.utf8))), in: menu)
        guard menu.items[0].title.contains("Suche pausiert"), menu.items.last?.submenu == nil,
              menu.items[1].title.contains("Noch kein erfolgreicher Lauf") else {
            throw CommandError.failure("Paused, empty and first-run monitor states were lost.")
        }

        let url = HeatingOilClient.endpoint
        guard url.absoluteString == "http://127.0.0.1:8000/api/v1/heating-oil/overview" else {
            throw CommandError.failure("The monitor reader is not pinned to its local endpoint.")
        }
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let task = session.dataTask(with: url) // Never resumed.
        let redirect = HTTPURLResponse(url: url, statusCode: 302, httpVersion: nil, headerFields: nil)!
        let checked = DispatchSemaphore(value: 0)
        HeatingOilClient().urlSession(session, task: task, willPerformHTTPRedirection: redirect,
                                      newRequest: URLRequest(url: URL(string: "https://example.invalid/fixture")!)) {
            if $0 == nil { checked.signal() }
        }
        guard checked.wait(timeout: .now()) == .success else {
            throw CommandError.failure("The local monitor reader followed a redirect.")
        }
    }
}
