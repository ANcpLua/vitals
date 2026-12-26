import Foundation
import VitalsCore

/// Finished sketches, in folders that only their owner can read: one folder for each sketch with
/// `sketch.json` and a PNG for each screen that has marks. They never leave this Mac by themselves, and
/// nothing removes them: they stay until somebody deletes them.
public struct SketchStore: Sendable {
    public let directory: URL

    public init(directory: URL = SketchStore.defaultDirectory()) {
        self.directory = directory
    }

    public static func defaultDirectory() -> URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Vitals/sketches", isDirectory: true)
    }

    public static func folderName(_ number: Int) -> String {
        "sketch-" + String(format: "%04d", number)
    }

    /// A number is given once. The file `last-number` holds the highest one given so far, so the number of a
    /// sketch that was deleted stays free, and an old text in a chat never points at a newer picture.
    public func nextNumber() -> Int {
        max(lastGiven(), highestFolder()) + 1
    }

    private var counter: URL { directory.appendingPathComponent("last-number") }

    private func lastGiven() -> Int {
        guard let text = try? String(contentsOf: counter, encoding: .utf8) else { return 0 }
        return Int(text.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
    }

    private func highestFolder() -> Int {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        let numbers = names.compactMap { name -> Int? in
            guard name.hasPrefix("sketch-") else { return nil }
            return Int(name.dropFirst("sketch-".count))
        }
        return numbers.max() ?? 0
    }

    /// Writes the sketch's folder and returns it. `pictures` are PNG data by file name.
    public func save(_ record: SketchRecord, pictures: [String: Data]) throws -> URL {
        let folder = directory.appendingPathComponent(Self.folderName(record.number), isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        // First, so that the number is spent also when the rest fails.
        try write(Data("\(max(record.number, lastGiven()))\n".utf8), to: counter)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        try write(try encoder.encode(record), to: folder.appendingPathComponent("sketch.json"))
        for (name, data) in pictures {
            try write(data, to: folder.appendingPathComponent(name))
        }
        return folder
    }

    /// The kept sketches, oldest first. A folder whose `sketch.json` cannot be read is left out.
    public func records() -> [(record: SketchRecord, folder: URL)] {
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []).sorted()
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return names.compactMap { name in
            let folder = directory.appendingPathComponent(name, isDirectory: true)
            guard let data = try? Data(contentsOf: folder.appendingPathComponent("sketch.json")),
                  let record = try? decoder.decode(SketchRecord.self, from: data) else { return nil }
            return (record, folder)
        }
    }

    private func write(_ data: Data, to url: URL) throws {
        try data.write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}
