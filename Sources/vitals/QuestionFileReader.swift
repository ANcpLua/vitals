import Darwin
import Foundation
import VitalsCore

struct QuestionFileReader {
    let peer: AgentMailPeer
    private(set) var transcript: QuestionTranscript
    private var device: dev_t?
    private var inode: ino_t?
    private var offset: UInt64 = 0
    private var modified = timespec()
    private var fragment = Data()
    private var suffix = Data()

    init(peer: AgentMailPeer) {
        self.peer = peer
        transcript = QuestionTranscript(peer: peer)
    }

    var pending: [AgentQuestion] {
        guard !fragment.isEmpty else { return transcript.pending }
        var atEOF = transcript
        atEOF.consume(fragment)
        return atEOF.pending
    }

    mutating func update(_ url: URL) throws {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var info = stat()
        guard fstat(handle.fileDescriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG else {
            throw CocoaError(.fileReadUnknown)
        }
        let size = UInt64(info.st_size)
        let sameFile = device == info.st_dev && inode == info.st_ino
        let sameTime = modified.tv_sec == info.st_mtimespec.tv_sec && modified.tv_nsec == info.st_mtimespec.tv_nsec
        if sameFile && size == offset && sameTime { return }

        var append = sameFile && size > offset
        if append && !suffix.isEmpty {
            // Also recognize a truncate and regrow between coalesced events.
            try handle.seek(toOffset: offset - UInt64(suffix.count))
            append = try handle.read(upToCount: suffix.count) == suffix
        }
        if !append { self = QuestionFileReader(peer: peer) }
        device = info.st_dev
        inode = info.st_ino
        modified = info.st_mtimespec
        try handle.seek(toOffset: offset)
        while offset < size {
            let remaining = min(size - offset, 128 * 1024)
            guard let bytes = try handle.read(upToCount: Int(remaining)), !bytes.isEmpty else { break }
            suffix = Data((suffix + bytes).suffix(128))
            offset += UInt64(bytes.count)
            var start = bytes.startIndex
            for newline in bytes.indices where bytes[newline] == 10 {
                fragment.append(contentsOf: bytes[start..<newline])
                transcript.consume(fragment)
                fragment.removeAll(keepingCapacity: false)
                start = newline + 1
            }
            fragment.append(contentsOf: bytes[start...])
        }
    }
}
