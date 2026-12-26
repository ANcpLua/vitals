import Foundation
import VitalsCore

/// Runs the sealed adapter host (`core/host/main.c`) and keeps what the adapters said. Which adapter
/// is asked when, and what one may cost, is decided over there. The host ends with its input, so it
/// cannot outlive the app.
@MainActor
public final class AdapterHost {
    /// A folder below `adapters`: its name and what it calls its button.
    public struct Adapter: Equatable, Sendable {
        public let name: String
        public let title: String
        public let symbol: String?

        public init(name: String, title: String, symbol: String?) {
            self.name = name
            self.title = title
            self.symbol = symbol
        }
    }

    public let adapters: [Adapter]
    public private(set) var board = AdapterBoard()
    public var onChange: (@MainActor () -> Void)?

    private let program: URL
    private let folder: URL
    private var process: Process?
    private var input: Pipe?
    private var task: Task<Void, Never>?

    public init(program: URL, folder: URL) {
        self.program = program
        self.folder = folder
        adapters = Self.discover(folder)
    }

    public static func discover(_ folder: URL) -> [Adapter] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return names.sorted().compactMap { name in
            let place = folder.appendingPathComponent(name, isDirectory: true)
            guard FileManager.default.isExecutableFile(atPath: place.appendingPathComponent("run").path) else { return nil }
            func line(_ file: String) -> String? {
                guard let text = try? String(contentsOf: place.appendingPathComponent(file), encoding: .utf8) else { return nil }
                let first = text.split(separator: "\n").first.map { $0.trimmingCharacters(in: .whitespaces) }
                return first.flatMap { $0.isEmpty ? nil : $0 }
            }
            return Adapter(name: name, title: line("title") ?? name, symbol: line("icon"))
        }
    }

    /// Starts the host and, should it end, starts it again after `pause`.
    public func start(pause: Duration = .seconds(60)) {
        guard task == nil, !adapters.isEmpty else { return }
        task = Task { [weak self] in
            while !Task.isCancelled {
                if let output = self?.launch() {
                    for await line in Self.lines(output) {
                        guard let self else { return }
                        if self.board.take(line) != nil { self.onChange?() }
                    }
                }
                guard !Task.isCancelled else { return }
                self?.ended()
                try? await Task.sleep(for: pause, tolerance: pause / 10)
            }
        }
    }

    public func stop() {
        task?.cancel()
        task = nil
        try? input?.fileHandleForWriting.close()
        input = nil
    }

    private func ended() {
        process = nil
        input = nil
        board.hostStopped(adapters.map(\.name))
        onChange?()
    }

    private func launch() -> FileHandle? {
        let process = Process(), input = Pipe(), output = Pipe()
        process.executableURL = program
        process.arguments = [folder.path]
        // An adapter runs inside the signed app. A file that Python leaves beside it would break the signature.
        process.environment = ProcessInfo.processInfo.environment.merging(["PYTHONDONTWRITEBYTECODE": "1"]) { $1 }
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return nil }
        self.process = process
        self.input = input
        return output.fileHandleForReading
    }

    /// The host's lines, read away from the main thread. A line that says the same as the last one
    /// of its adapter is dropped there, so an adapter with nothing new does not wake the app.
    private nonisolated static func lines(_ output: FileHandle) -> AsyncStream<String> {
        AsyncStream { stream in
            let thread = Thread {
                var rest = Data(), last: [Data: Data] = [:]
                while true {
                    let read = output.availableData
                    if read.isEmpty { break }
                    rest.append(read)
                    while let end = rest.firstIndex(of: 0x0A) {
                        let line = Data(rest[rest.startIndex..<end])
                        rest = Data(rest[rest.index(after: end)...])
                        let name = Data(line.prefix { $0 != 0x09 })
                        if last[name] == line { continue }
                        last[name] = line
                        stream.yield(String(decoding: line, as: UTF8.self))
                    }
                }
                stream.finish()
            }
            thread.name = "vitals adapters"
            thread.qualityOfService = .utility
            thread.start()
        }
    }
}
