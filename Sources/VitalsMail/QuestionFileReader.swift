import Darwin
import Foundation
import os
import VitalsCore

public struct QuestionFileReader {
    /// How much of a transcript a first reading takes. An agent that asks waits for the answer, so an
    /// open question stands at the end; transcripts reach more than 100 MB.
    public static let firstReading: UInt64 = 8 << 20

    /// Bytes read so far, for the checks.
    public static let bytesRead = OSAllocatedUnfairLock(initialState: 0)

    public let peer: AgentMailPeer
    public private(set) var transcript: QuestionTranscript
    private var device: dev_t?
    private var inode: ino_t?
    private var offset: UInt64 = 0
    private var modified = timespec()
    private var fragment = Data()
    private var suffix = Data()

    public init(peer: AgentMailPeer) {
        self.peer = peer
        transcript = QuestionTranscript(peer: peer)
    }

    public var pending: [AgentQuestion] {
        guard !fragment.isEmpty else { return transcript.pending }
        var atEOF = transcript
        atEOF.consume(fragment)
        return atEOF.pending
    }

    public mutating func update(_ url: URL) throws {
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
            Self.bytesRead.withLock { [count = suffix.count] in $0 += count }
        }
        if !append {
            self = QuestionFileReader(peer: peer)
            // A line cut off at its start is no JSON and says nothing.
            offset = size > Self.firstReading ? size - Self.firstReading : 0
        }
        device = info.st_dev
        inode = info.st_ino
        modified = info.st_mtimespec
        try handle.seek(toOffset: offset)
        while offset < size {
            let remaining = min(size - offset, 128 * 1024)
            guard let bytes = try handle.read(upToCount: Int(remaining)), !bytes.isEmpty else { break }
            suffix = Data((suffix + bytes).suffix(128))
            offset += UInt64(bytes.count)
            Self.bytesRead.withLock { $0 += bytes.count }
            bytes.withUnsafeBytes { raw in
                // memchr instead of a look at each byte: a first reading goes through 8 MB.
                var rest = raw[...]
                while let base = UnsafeRawBufferPointer(rebasing: rest).baseAddress, let newline = memchr(base, 10, rest.count) {
                    let length = UnsafeRawPointer(newline) - base
                    fragment.append(contentsOf: rest.prefix(length))
                    transcript.consume(fragment)
                    fragment.removeAll(keepingCapacity: false)
                    rest = rest.dropFirst(length + 1)
                }
                fragment.append(contentsOf: rest)
            }
        }
    }
}
