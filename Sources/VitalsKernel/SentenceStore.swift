import Foundation
import VitalsCore

/// The file with the most important sentence and every one before it. Entries are added at its end;
/// nothing in it is rewritten or removed.
public struct SentenceStore: Sendable {
    public let file: URL

    /// `~/Downloads/bissentance`, or the folder that `VITALS_SENTENCE_DIRECTORY` names, for a try that leaves the real one alone.
    public static var folder: URL {
        if let other = ProcessInfo.processInfo.environment["VITALS_SENTENCE_DIRECTORY"], !other.isEmpty {
            return URL(fileURLWithPath: other, isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Downloads/\(ImportantSentence.folderName)", isDirectory: true)
    }

    public init(folder: URL = SentenceStore.folder) {
        file = folder.appendingPathComponent(ImportantSentence.fileName)
    }

    /// Oldest first. A missing file has none; one that cannot be read throws, so that nothing is added blindly.
    public func entries() throws -> [ImportantSentence.Entry] {
        guard FileManager.default.fileExists(atPath: file.path) else { return [] }
        return ImportantSentence.entries(in: String(decoding: try Data(contentsOf: file), as: UTF8.self))
    }

    public var current: String? { (try? entries()).flatMap(ImportantSentence.current) }

    /// Sets the sentence and adds the entry. The same sentence, an empty one and one that is too long add nothing.
    @discardableResult
    public func set(_ text: String, at: Date = .now) throws -> ImportantSentence.Change {
        let change = ImportantSentence.change(to: text, current: ImportantSentence.current(try entries()), at: at)
        guard case .set(let entry) = change else { return change }
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let before = (try? Data(contentsOf: file)) ?? Data()
        // Lines that somebody wrote by hand may end without a line break.
        let gap = before.isEmpty || before.last == UInt8(ascii: "\n") ? "" : "\n\n"
        if before.isEmpty { FileManager.default.createFile(atPath: file.path, contents: nil) }
        let handle = try FileHandle(forWritingTo: file)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: Data((gap + ImportantSentence.block(entry)).utf8))
        return change
    }
}
