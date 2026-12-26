import Foundation
import VitalsCore

/// Finished sketches, in folders that only their owner can read: one folder for each sketch with
/// `sketch.json` and a PNG for each screen that has marks. They never leave this Mac by themselves.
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

    /// One more than the highest number kept so far.
    public func nextNumber() -> Int {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        let numbers = names.compactMap { name -> Int? in
            guard name.hasPrefix("sketch-") else { return nil }
            return Int(name.dropFirst("sketch-".count))
        }
        return (numbers.max() ?? 0) + 1
    }

    /// Writes the sketch's folder and returns it. `pictures` are PNG data by file name.
    public func save(_ record: SketchRecord, pictures: [String: Data]) throws -> URL {
        let folder = directory.appendingPathComponent(Self.folderName(record.number), isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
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
