import Darwin
import Foundation
import VitalsCore
import VitalsKernel

/// `swift run -c release selftest clipboard-bench [ENTRIES...]` measures what a
/// history of that size costs in a temporary store: one capture, the page the
/// panel opens with, a search over everything and an export. The entries are
/// synthetic, about 780 bytes on average with one in twenty at 8 KB.
private func syntheticText(_ index: Int) -> String {
    let size = index % 20 == 0 ? 8_000 : (index % 5 == 0 ? 1_500 : 200)
    var text = "entry \(index) synthetic fixture "
    var state = UInt64(index) &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
    while text.utf8.count < size {
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        text += String(state, radix: 36) + ((state >> 60) % 5 == 0 ? "\n" : " ")
    }
    return text
}

private func syntheticHistory(_ size: Int, endingAt date: Date) -> ClipboardHistory {
    ClipboardHistory(entries: (0..<size).reversed().map {
        ClipboardEntry(text: syntheticText($0), capturedAt: date.addingTimeInterval(Double($0 - size) * 60))
    })
}

/// `swift run -c release selftest clipboard-fixture DIRECTORY [ENTRIES]`
/// writes a synthetic history with no limit into a new folder, for trying the
/// installed panel through `defaults write dev.ancplua.vitals
/// ClipboardStoreDirectory`. It refuses a folder that already holds a history.
func writeClipboardFixture(_ arguments: [String]) {
    guard let path = arguments.first, path.hasPrefix("/") else { fail("usage: selftest clipboard-fixture /absolute/directory [entries]") }
    let url = URL(fileURLWithPath: path, isDirectory: true).appendingPathComponent("clipboard.sqlite")
    guard !FileManager.default.fileExists(atPath: url.path),
          !FileManager.default.fileExists(atPath: ClipboardStore.legacyURL(for: url).path) else {
        fail("\(path) already holds a clipboard history")
    }
    let size = arguments.dropFirst().first.flatMap(Int.init) ?? 300
    do {
        try ClipboardStore.setLimit(.unlimited, at: url)
        try ClipboardStore.save(syntheticHistory(size, endingAt: Date()), to: url)
        print("wrote \(size) synthetic entries to \(url.path)")
    } catch {
        fail("clipboard fixture: \(error)")
    }
}

func runClipboardBench(_ arguments: [String]) {
    let sizes = arguments.compactMap(Int.init).filter { $0 > 0 }
    let directory = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("vitals-clipboard-bench-\(getpid())")
    defer { try? FileManager.default.removeItem(at: directory) }
    let url = directory.appendingPathComponent("clipboard.sqlite")
    func milliseconds(_ body: () throws -> Void) rethrows -> Double {
        let start = DispatchTime.now().uptimeNanoseconds
        try body()
        return Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6
    }
    func median(_ runs: Int, _ body: () throws -> Void) rethrows -> Double {
        var times: [Double] = []
        for _ in 0..<runs { times.append(try milliseconds(body)) }
        return times.sorted()[runs / 2]
    }
    print("entries   database   capture   open page   search all   search hit   export")
    do {
        for size in sizes.isEmpty ? [200, 500, 10_000, 50_000] : sizes {
            try? FileManager.default.removeItem(at: directory)
            let history = syntheticHistory(size, endingAt: Date(timeIntervalSince1970: 1_800_000_000))
            try ClipboardStore.setLimit(.unlimited, at: url)
            try ClipboardStore.save(history, to: url)
            let bytes = (try FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
            var counter = 0
            let capture = try median(9) {
                counter += 1
                try ClipboardStore.apply([.addText("fresh capture \(counter) of \(size)", at: Date())], at: url)
            }
            let open = try median(9) { _ = try ClipboardStore.page(at: url, query: "", count: 200) }
            // A query that matches nothing reads every entry; one that matches often also builds its page.
            let miss = try median(5) { _ = try ClipboardStore.page(at: url, query: "no such needle äöü", count: 200) }
            let hit = try median(5) { _ = try ClipboardStore.page(at: url, query: "Synthetic FIXTURE", count: 200) }
            let export = try milliseconds { try ClipboardStore.export(at: url, clearing: false) }
            print(String(format: "%7d  %6.2f MB  %6.2f ms  %7.2f ms  %9.2f ms  %9.2f ms  %6.0f ms",
                         size, Double(bytes) / 1e6, capture, open, miss, hit, export))
        }
    } catch {
        fail("clipboard bench: \(error)")
    }
}
