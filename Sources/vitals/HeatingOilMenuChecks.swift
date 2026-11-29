import AppKit
import VitalsCore
import VitalsKernel

@MainActor
enum HeatingOilMenuChecks {
    static func checkLocalMenu() async throws -> String {
        guard UserDefaults.standard.bool(forKey: HeatingOilMenu.preference) else {
            throw CommandError.failure("The local monitor menu is disabled.")
        }
        let controller = HeatingOilMenu()
        defer { controller.closed() }
        let root = controller.makeItem().submenu!
        await controller.open(root)?.value
        guard root.items.first?.title.hasPrefix("Dienst läuft") == true, let list = root.items.last else {
            throw CommandError.failure(root.items.first?.title ?? "Monitor menu unavailable")
        }
        var shown = 0
        if let groups = list.submenu {
            await controller.open(groups)?.value
            for item in groups.items {
                guard let titles = item.submenu else { continue }
                titles.delegate?.menuNeedsUpdate?(titles)
                shown += titles.numberOfItems
            }
        }
        guard list.title.hasSuffix(" · \(shown)") else {
            throw CommandError.failure("The rejection count does not match the visible listings.")
        }
        return root.items.filter { !$0.isSeparatorItem }.map(\.title).joined(separator: "\n")
    }

    static func run() async throws {
        let json = """
        {"scheduler_running":true,"last_successful_willhaben_cycle_at":"2026-03-29T01:30:12.123456Z",
         "alerts_sent_today":3,"reserved_seen_today":2,"rejected_count_last_24_hours":3}
        """
        let summary = try HeatingOilOverview.decode(Data(json.utf8))
        var summaries = 0, detailReads = 0
        let controller = HeatingOilMenu(readSummary: {
            summaries += 1
            return .ready(summary)
        }, readGroups: {
            detailReads += 1
            return .ready(["Gerät": ["  Beispielpumpe\n", nil], "Behälter": ["Beispieltank", "Beispielfass"]])
        })
        let item = controller.makeItem()
        let root = item.submenu!
        root.update()
        guard summaries == 0, detailReads == 0, controller.makeItem() === item else {
            throw CommandError.failure("Building the main menu started a read or replaced the submenu.")
        }
        controller.menuWillOpen(root)
        await controller.open(root)?.value
        await controller.open(root)?.value
        guard summaries == 1, detailReads == 0,
              root.item(withTitle: "Dienst läuft · Suche aktiv") != nil,
              root.item(withTitle: "Letzter erfolgreicher Willhaben-Lauf · 29.03.2026, 03:30:12") != nil,
              root.item(withTitle: "Handyalarme heute · 3") != nil,
              root.item(withTitle: "Heute erstmals reserviert gesehen · 2") != nil,
              let listItem = root.item(withTitle: "Neu im Ablehnungsprotokoll · 24 Std. · 3"),
              let list = listItem.submenu else { throw CommandError.failure("Incorrect local summary or eager detail fetch.") }
        controller.menuWillOpen(list)
        await controller.open(list)?.value
        await controller.open(list)?.value
        guard detailReads == 1, listItem.title.hasSuffix(" · 4"),
              let devices = list.item(withTitle: "Gerät · 2")?.submenu,
              let containers = list.item(withTitle: "Behälter · 2")?.submenu,
              devices.numberOfItems == 1, containers.numberOfItems == 1 else {
            throw CommandError.failure("A changed count, deferred titles or shared list read was lost.")
        }
        devices.delegate?.menuNeedsUpdate?(devices)
        devices.delegate?.menuNeedsUpdate?(devices)
        guard devices.items.map(\.title) == ["Beispielpumpe", "Titel fehlt im Suchergebnis"],
              devices.items.allSatisfy({ !$0.isEnabled && $0.action == nil }), containers.numberOfItems == 1 else {
            throw CommandError.failure("Opening one reason populated the wrong titles.")
        }
        controller.closed()
        let next = controller.makeItem().submenu!
        guard next !== root, next.numberOfItems == 1 else { throw CommandError.failure("Old data survived closure.") }
        await controller.open(next)?.value
        guard summaries == 2, detailReads == 1 else { throw CommandError.failure("Reopening did not read fresh metrics.") }

        let legacy = try HeatingOilOverview.decode(Data("""
          {"scheduler_running":false,"last_successful_willhaben_cycle_at":null,"alerts_sent_today":0,
           "reserved_seen_today":0,"rejected_last_24_hours":[{"title":"Fixture","reason":"Gerät"}]}
          """.utf8))
        let older = HeatingOilMenu(readSummary: { .ready(legacy) }, readGroups: {
            detailReads += 1
            return .unavailable
        })
        let oldRoot = older.makeItem().submenu!
        await older.open(oldRoot)?.value
        guard let oldList = oldRoot.items.last?.submenu,
              oldRoot.items[0].title.contains("pausiert"), oldRoot.items[1].title.contains("Noch kein") else {
            throw CommandError.failure("An older monitor lost its status.")
        }
        await older.open(oldList)?.value
        guard detailReads == 1, oldList.item(withTitle: "Gerät · 1") != nil else {
            throw CommandError.failure("Older monitors must use the rejection rows already returned.")
        }

        let unavailable = HeatingOilMenu(readSummary: { .ready(summary) }, readGroups: { .unavailable })
        let failureRoot = unavailable.makeItem().submenu!
        await unavailable.open(failureRoot)?.value
        let failureList = failureRoot.items.last!.submenu!
        await unavailable.open(failureList)?.value
        guard failureList.items.first?.title.contains("nicht verfügbar") == true,
              failureRoot.items[0].title.contains("Suche aktiv") else {
            throw CommandError.failure("A detail failure replaced a valid status.")
        }
        let offline = HeatingOilMenu(readSummary: { .unreachable })
        let offlineRoot = offline.makeItem().submenu!
        await offline.open(offlineRoot)?.value
        guard offlineRoot.items.map(\.title) == ["Dienst nicht erreichbar"] else {
            throw CommandError.failure("An offline service displayed stale counts.")
        }
        try await checkCancelledRead(summary)
        try checkLocalTransport()
    }

    private static func checkCancelledRead(_ summary: HeatingOilOverview) async throws {
        var pending: CheckedContinuation<HeatingOilReading<HeatingOilMenu.Groups>, Never>?
        let controller = HeatingOilMenu(readSummary: { .ready(summary) }, readGroups: {
            await withCheckedContinuation { pending = $0 }
        })
        let root = controller.makeItem().submenu!
        await controller.open(root)?.value
        let list = root.items.last!.submenu!
        let read = controller.open(list)
        let deadline = ContinuousClock.now + .seconds(3)
        while pending == nil && ContinuousClock.now < deadline { await Task.yield() }
        guard let pending else { throw CommandError.failure("Detail read did not start.") }
        controller.closed()
        let fresh = controller.makeItem().submenu!
        pending.resume(returning: .ready(["Veraltet": ["Fixture"]]))
        await read?.value
        guard fresh.numberOfItems == 1, list.item(withTitle: "Veraltet · 1") == nil else {
            throw CommandError.failure("A cancelled read repopulated a closed menu.")
        }
    }

    private static func checkLocalTransport() throws {
        let summary = HeatingOilClient.summaryURL, details = HeatingOilClient.rejectionsURL
        guard summary.absoluteString == "http://127.0.0.1:8000/api/v1/heating-oil/overview?details=false",
              details.absoluteString == "http://127.0.0.1:8000/api/v1/heating-oil/rejections" else {
            throw CommandError.failure("Monitor reads must be pinned to loopback.")
        }
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        for url in [summary, details] {
            let task = session.dataTask(with: url) // Never resumed.
            let redirect = HTTPURLResponse(url: url, statusCode: 302, httpVersion: nil, headerFields: nil)!
            let checked = DispatchSemaphore(value: 0)
            HeatingOilClient.shared.urlSession(session, task: task, willPerformHTTPRedirection: redirect,
                                               newRequest: URLRequest(url: URL(string: "https://example.invalid/fixture")!)) {
                if $0 == nil { checked.signal() }
            }
            guard checked.wait(timeout: .now()) == .success else { throw CommandError.failure("Unexpected redirect.") }
        }
    }
}
