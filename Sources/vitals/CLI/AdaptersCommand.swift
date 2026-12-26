import Foundation
import VitalsCore
import VitalsKernel

/// `vitals adapters`: what each adapter answers, one line each, as its button and window show it.
@MainActor
enum AdaptersCommand {
    static func run(_ arguments: [String]) async throws {
        guard arguments.count <= 1 else { throw CommandError.usage("adapters [DIRECTORY]") }
        let folder = arguments.first.map { URL(fileURLWithPath: $0, isDirectory: true) } ?? AdapterSlices.folder
        let host = AdapterHost(program: AdapterSlices.program, folder: folder)
        guard !host.adapters.isEmpty else { throw CommandError.failure("no adapters in \(folder.path)") }
        host.start()
        // Every adapter is asked at once, one after the other. Whoever takes longer is named as late.
        let deadline = ContinuousClock.now + .seconds(8)
        while host.board.entries.count < host.adapters.count, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        host.stop()
        var failed = false
        for adapter in host.adapters {
            let status = LauncherStatus.adapter(host.board.entries[adapter.name])
            failed = failed || host.board.entries[adapter.name]?.answer == nil
            Printer.out("\(adapter.name)\t\(status.tone.rawValue)\t\(status.text)")
        }
        if failed { throw CommandError.failure("not every adapter answered") }
    }
}
