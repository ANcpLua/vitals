import Foundation
import VitalsCore

public enum XClipProgress: Equatable, Sendable {
    case fetching
    case downloadingAssets(completed: Int, total: Int)
    case writingFiles
    case committing

    public var label: String {
        switch self {
        case .fetching:
            return "Fetching…"
        case let .downloadingAssets(completed, total):
            return total > 0 ? "Downloading assets (\(completed)/\(total))…" : "Downloading assets…"
        case .writingFiles:
            return "Writing clip files…"
        case .committing:
            return "Committing and pushing…"
        }
    }
}

public struct XClipResult: Equatable, Sendable {
    public let meta: XClipMeta
    public let folderName: String
    public let folderURL: URL
    public let postMarkdownURL: URL
    public let metaJSONURL: URL
    public let indexURL: URL
    public let warnings: [String]

    public init(meta: XClipMeta, folderName: String, folderURL: URL, postMarkdownURL: URL,
                metaJSONURL: URL, indexURL: URL, warnings: [String]) {
        self.meta = meta
        self.folderName = folderName
        self.folderURL = folderURL
        self.postMarkdownURL = postMarkdownURL
        self.metaJSONURL = metaJSONURL
        self.indexURL = indexURL
        self.warnings = warnings
    }
}

public enum XClipGitSyncResult: Equatable, Sendable {
    case pushed(commitSHA: String?)
    case noChanges
    case warning(String)
}

public enum XClipStoreError: LocalizedError, Sendable {
    case invalidURL(String)
    case emptyManualText
    case httpStatus(Int, URL)
    case ytDlpUnavailable
    case ytDlpFailed(String)

    public var errorDescription: String? {
        switch self {
        case let .invalidURL(raw):
            return "Not a recognized X/Twitter status URL: \(raw)"
        case .emptyManualText:
            return "Paste the post text for manual fallback before saving."
        case let .httpStatus(code, url):
            return "HTTP \(code) while fetching \(url.host ?? url.absoluteString)."
        case .ytDlpUnavailable:
            return "yt-dlp is not installed at /opt/homebrew/bin/yt-dlp (or /usr/local/bin/yt-dlp)."
        case let .ytDlpFailed(detail):
            return "yt-dlp failed: \(detail)"
        }
    }
}

public protocol XClipTransport: Sendable {
    func fetch(url: URL) async throws -> (data: Data, contentType: String?)
    func downloadVideoWithYtDlp(url: URL, assetsDirectory: URL, baseName: String) async throws -> URL
}

/// Live HTTP + yt-dlp transport. Ephemeral URLSession: no cookies, no credentials, no disk cache,
/// and zero work until an explicit human clip action runs.
public final class LiveXClipTransport: XClipTransport, @unchecked Sendable {
    private let sessionLock = NSLock()
    private var cachedSession: URLSession?
    private let ytDlpCandidates: [String]

    public init(ytDlpCandidates: [String] = ["/opt/homebrew/bin/yt-dlp", "/usr/local/bin/yt-dlp"]) {
        self.ytDlpCandidates = ytDlpCandidates
    }

    private func session() -> URLSession {
        sessionLock.lock()
        defer { sessionLock.unlock() }
        if let cachedSession { return cachedSession }
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = 20
        config.timeoutIntervalForResource = 120
        config.httpAdditionalHeaders = [
            "User-Agent": "Vitals-XClips/1.0 (+https://github.com/ANcpLua/vitals)"
        ]
        let created = URLSession(configuration: config)
        cachedSession = created
        return created
    }

    public func fetch(url: URL) async throws -> (data: Data, contentType: String?) {
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("*/*", forHTTPHeaderField: "Accept")
        let (data, response) = try await session().data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw XClipStoreError.httpStatus(0, url)
        }
        guard (200...299).contains(http.statusCode) else {
            throw XClipStoreError.httpStatus(http.statusCode, url)
        }
        let contentType = http.value(forHTTPHeaderField: "Content-Type") ?? http.mimeType
        return (data, contentType)
    }

    public func downloadVideoWithYtDlp(url: URL, assetsDirectory: URL, baseName: String) async throws -> URL {
        guard let executable = ytDlpCandidates.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else {
            throw XClipStoreError.ytDlpUnavailable
        }
        let template = assetsDirectory.appendingPathComponent("\(baseName).%(ext)s").path
        let result = await XClipSubprocess.run(
            executablePath: executable,
            arguments: [
                "--no-playlist",
                "--no-warnings",
                "--force-overwrites",
                "-f", "bv*[ext=mp4]+ba[ext=m4a]/b[ext=mp4]/b",
                "--merge-output-format", "mp4",
                "-o", template,
                url.absoluteString
            ],
            workingDirectory: assetsDirectory,
            environment: ["PATH": "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"],
            timeout: 120
        )
        guard result.exitCode == 0 else {
            let msg = [result.stderr, result.stdout]
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .first { !$0.isEmpty } ?? "exit \(result.exitCode)"
            throw XClipStoreError.ytDlpFailed(msg)
        }
        let files = (try? FileManager.default.contentsOfDirectory(
            at: assetsDirectory,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        )) ?? []
        guard let matched = files.first(where: {
            $0.deletingPathExtension().lastPathComponent == baseName && !$0.pathExtension.isEmpty
        }) else {
            throw XClipStoreError.ytDlpFailed("yt-dlp exited 0 but wrote no \(baseName).* file")
        }
        return matched
    }
}

/// Manages the local X clips archive at `~/RiderProjects/x-clips` (by default).
/// Performs zero background polling or watching; every method runs strictly on demand.
public final class XClipStore: Sendable {
    public let archiveRoot: URL
    private let transport: any XClipTransport
    private let homeDirectory: URL

    public static var defaultArchiveRoot: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("RiderProjects", isDirectory: true)
            .appendingPathComponent("x-clips", isDirectory: true)
    }

    public init(archiveRoot: URL = XClipStore.defaultArchiveRoot,
                transport: any XClipTransport = LiveXClipTransport(),
                homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser) {
        self.archiveRoot = archiveRoot
        self.transport = transport
        self.homeDirectory = homeDirectory
    }

    public var clipsDirectory: URL {
        archiveRoot.appendingPathComponent("clips", isDirectory: true)
    }

    public var indexURL: URL {
        archiveRoot.appendingPathComponent("INDEX.md", isDirectory: false)
    }

    public var gitignoreURL: URL {
        archiveRoot.appendingPathComponent(".gitignore", isDirectory: false)
    }

    /// Fetches a post or X Article via FxTwitter, downloads its media assets, writes `post.md`,
    /// `meta.json`, and `INDEX.md`, and returns the saved clip immediately before git sync.
    public func clip(url rawURL: String, tags: [String] = [], note: String? = nil,
                     now: Date = Date(),
                     onProgress: @escaping @Sendable (XClipProgress) -> Void = { _ in }) async throws -> XClipResult {
        guard let parsed = XClipURL.parse(rawURL) else {
            throw XClipStoreError.invalidURL(rawURL)
        }
        onProgress(.fetching)
        let (jsonData, _) = try await transport.fetch(url: parsed.fxTwitterAPIURL)
        let tweet = try XClipNormalizer.decodeFxTwitter(jsonData)
        let extraction = XClipNormalizer.normalize(tweet: tweet, tags: tags, note: note, now: now)

        let (folderName, clipDir, assetsDir) = try prepareClipDirectories(for: extraction.meta)

        var resolvedAssets: [XClipAssetRecord] = []
        var warnings: [String] = []
        let total = extraction.downloads.count
        if total > 0 {
            onProgress(.downloadingAssets(completed: 0, total: total))
        }

        for (index, item) in extraction.downloads.enumerated() {
            let record = await downloadAsset(item, into: assetsDir)
            if let error = record.error {
                warnings.append("\(item.slotID): \(error)")
            }
            resolvedAssets.append(record)
            onProgress(.downloadingAssets(completed: index + 1, total: total))
        }

        // Remove stale assets left over from an earlier clip of the same post_id that are no longer referenced.
        // Skip pruning when any download failed so transient network errors do not destroy previously saved media.
        if warnings.isEmpty {
            let keepNames = Set(resolvedAssets.compactMap { $0.error == nil ? URL(fileURLWithPath: $0.relativePath).lastPathComponent : nil })
            pruneStaleAssets(in: assetsDir, keeping: keepNames)
        }

        let finalMeta = XClipMeta(
            schemaVersion: extraction.meta.schemaVersion,
            url: extraction.meta.url,
            postID: extraction.meta.postID,
            authorHandle: extraction.meta.authorHandle,
            authorName: extraction.meta.authorName,
            createdAt: extraction.meta.createdAt,
            clippedAt: extraction.meta.clippedAt,
            kind: extraction.meta.kind,
            title: extraction.meta.title,
            summary: extraction.meta.summary,
            bodyText: extraction.meta.bodyText,
            articleBlocks: extraction.meta.articleBlocks,
            quotedPost: extraction.meta.quotedPost,
            tags: extraction.meta.tags,
            note: extraction.meta.note,
            source: extraction.meta.source,
            assets: resolvedAssets
        )

        onProgress(.writingFiles)
        return try writeClipFiles(meta: finalMeta, folderName: folderName, clipDir: clipDir, warnings: warnings)
    }

    /// Saves a login-walled post manually using the exact same folder layout, `post.md`, `meta.json`, and `INDEX.md`.
    public func saveManualClip(url rawURL: String, authorHandle: String? = nil, authorName: String? = nil,
                               title: String? = nil, pastedText: String, tags: [String] = [],
                               note: String? = nil, now: Date = Date()) throws -> XClipResult {
        guard let parsed = XClipURL.parse(rawURL) else {
            throw XClipStoreError.invalidURL(rawURL)
        }
        let trimmedText = pastedText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedText.isEmpty else {
            throw XClipStoreError.emptyManualText
        }
        let meta = XClipNormalizer.makeManualClip(
            parsedURL: parsed,
            authorHandleOverride: authorHandle,
            authorNameOverride: authorName,
            title: title,
            pastedText: trimmedText,
            tags: tags,
            note: note,
            now: now
        )
        let (folderName, clipDir, _) = try prepareClipDirectories(for: meta)
        return try writeClipFiles(meta: meta, folderName: folderName, clipDir: clipDir, warnings: [])
    }

    /// Reads recent clips directly from `clips/*/meta.json` on disk. Never polls or watches.
    public func recentClips(limit: Int = 30) -> [XClipIndexEntry] {
        let entries = scanIndexEntries()
        let sorted = entries.sorted { lhs, rhs in
            if lhs.clippedAt != rhs.clippedAt { return lhs.clippedAt > rhs.clippedAt }
            if lhs.date != rhs.date { return lhs.date > rhs.date }
            return lhs.postID > rhs.postID
        }
        return Array(sorted.prefix(max(0, limit)))
    }

    public func postMarkdownURL(for entry: XClipIndexEntry) -> URL {
        clipsDirectory
            .appendingPathComponent(entry.folderName, isDirectory: true)
            .appendingPathComponent("post.md", isDirectory: false)
    }

    public func folderURL(for entry: XClipIndexEntry) -> URL {
        clipsDirectory.appendingPathComponent(entry.folderName, isDirectory: true)
    }

    /// Stages tracked files (respecting `.gitignore` so video binaries stay local), commits, and pushes.
    /// Non-fatal: offline or push errors return `.warning(...)` while preserving the local clip.
    public func syncGit(folderName: String, authorHandle: String, postID: String) async -> XClipGitSyncResult {
        let gitDir = archiveRoot.appendingPathComponent(".git")
        guard FileManager.default.fileExists(atPath: gitDir.path) else {
            return .warning("Saved locally · archive is not a git repository yet")
        }

        // Without HOME git does not find the global settings, and name and mail often stand only there.
        let env = [
            "HOME": homeDirectory.path,
            "PATH": "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin",
            "GIT_TERMINAL_PROMPT": "0"
        ]
        let gitPath = "/usr/bin/git"

        // Stage INDEX.md, .gitignore, and the clip folder (respects .gitignore for video binaries).
        let add = await XClipSubprocess.run(
            executablePath: gitPath,
            arguments: ["add", "--", "INDEX.md", ".gitignore", "clips/\(folderName)"],
            workingDirectory: archiveRoot,
            environment: env,
            timeout: 15
        )
        guard add.exitCode == 0 else {
            return .warning("Saved locally · git add failed: \(compactMessage(add.stderr, fallback: add.stdout))")
        }

        let diff = await XClipSubprocess.run(
            executablePath: gitPath,
            arguments: ["diff", "--cached", "--quiet"],
            workingDirectory: archiveRoot,
            environment: env,
            timeout: 10
        )

        var committedSHA: String?
        if diff.exitCode != 0 {
            let commit = await XClipSubprocess.run(
                executablePath: gitPath,
                arguments: ["commit", "-m", "clip: @\(authorHandle) \(postID)"],
                workingDirectory: archiveRoot,
                environment: env,
                timeout: 20
            )
            guard commit.exitCode == 0 else {
                return .warning("Saved locally · git commit failed: \(compactMessage(commit.stderr, fallback: commit.stdout))")
            }
            let rev = await XClipSubprocess.run(
                executablePath: gitPath,
                arguments: ["rev-parse", "--short", "HEAD"],
                workingDirectory: archiveRoot,
                environment: env,
                timeout: 5
            )
            if rev.exitCode == 0 {
                let sha = rev.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
                if !sha.isEmpty { committedSHA = sha }
            }
        } else {
            // Check whether local branch has unpushed commits from an earlier offline clip.
            let ahead = await XClipSubprocess.run(
                executablePath: gitPath,
                arguments: ["rev-list", "--count", "@{u}..HEAD"],
                workingDirectory: archiveRoot,
                environment: env,
                timeout: 10
            )
            let count = Int(ahead.stdout.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
            if ahead.exitCode != 0 || count == 0 {
                return .noChanges
            }
        }

        // Only push if a remote exists.
        let remotes = await XClipSubprocess.run(
            executablePath: gitPath,
            arguments: ["remote"],
            workingDirectory: archiveRoot,
            environment: env,
            timeout: 5
        )
        if remotes.stdout.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return .warning("Committed locally · no git remote configured")
        }

        let push = await XClipSubprocess.run(
            executablePath: gitPath,
            arguments: ["push"],
            workingDirectory: archiveRoot,
            environment: env,
            timeout: 30
        )
        guard push.exitCode == 0 else {
            let reason = compactMessage(push.stderr, fallback: push.stdout)
            return .warning("Committed locally · push failed (offline?): \(reason)")
        }
        return .pushed(commitSHA: committedSHA)
    }

    // MARK: - Private Helpers

    private func prepareClipDirectories(for meta: XClipMeta) throws -> (String, URL, URL) {
        let fm = FileManager.default
        try fm.createDirectory(at: clipsDirectory, withIntermediateDirectories: true)
        let existingFolders = (try? fm.contentsOfDirectory(atPath: clipsDirectory.path)) ?? []
        let folderName = XClipNormalizer.resolveFolderName(meta: meta, existingFolders: existingFolders)
        let clipDir = clipsDirectory.appendingPathComponent(folderName, isDirectory: true)
        let assetsDir = clipDir.appendingPathComponent("assets", isDirectory: true)
        try fm.createDirectory(at: assetsDir, withIntermediateDirectories: true)
        return (folderName, clipDir, assetsDir)
    }

    private func downloadAsset(_ item: XClipDownloadItem, into assetsDir: URL) async -> XClipAssetRecord {
        switch item.kind {
        case .cover, .image, .videoPoster:
            guard let url = item.sourceURL else {
                return XClipAssetRecord(
                    slotID: item.slotID, kind: item.kind, relativePath: "", sourceURL: nil,
                    altText: item.altText, error: "missing source URL"
                )
            }
            do {
                let (data, contentType) = try await transport.fetch(url: url)
                guard !data.isEmpty else {
                    return XClipAssetRecord(
                        slotID: item.slotID, kind: item.kind, relativePath: "",
                        sourceURL: url.absoluteString, altText: item.altText, error: "empty response"
                    )
                }
                let ext = XClipAssetNaming.inferExtension(data: data, contentType: contentType, url: url, fallback: "bin")
                let relativePath: String
                switch item.kind {
                case .cover: relativePath = XClipAssetNaming.coverRelativePath(ext: ext)
                case .image: relativePath = XClipAssetNaming.imageRelativePath(index: item.sequenceIndex, ext: ext)
                case .videoPoster: relativePath = XClipAssetNaming.videoPosterRelativePath(index: item.sequenceIndex, ext: ext)
                case .video: relativePath = XClipAssetNaming.videoRelativePath(index: item.sequenceIndex, ext: ext)
                }
                let destination = assetsDir.deletingLastPathComponent().appendingPathComponent(relativePath)
                try data.write(to: destination, options: .atomic)
                return XClipAssetRecord(
                    slotID: item.slotID, kind: item.kind, relativePath: relativePath,
                    sourceURL: url.absoluteString, altText: item.altText,
                    byteCount: data.count, downloadedVia: "urlsession"
                )
            } catch {
                return XClipAssetRecord(
                    slotID: item.slotID, kind: item.kind, relativePath: "",
                    sourceURL: url.absoluteString, altText: item.altText,
                    error: error.localizedDescription
                )
            }

        case .video:
            var directError: String?
            if let directURL = item.sourceURL {
                do {
                    let (data, contentType) = try await transport.fetch(url: directURL)
                    if !data.isEmpty {
                        let ext = XClipAssetNaming.inferExtension(data: data, contentType: contentType, url: directURL, fallback: "mp4")
                        let relativePath = XClipAssetNaming.videoRelativePath(index: item.sequenceIndex, ext: ext)
                        let destination = assetsDir.deletingLastPathComponent().appendingPathComponent(relativePath)
                        try data.write(to: destination, options: .atomic)
                        return XClipAssetRecord(
                            slotID: item.slotID, kind: .video, relativePath: relativePath,
                            sourceURL: directURL.absoluteString, altText: item.altText,
                            durationSeconds: item.durationSeconds, byteCount: data.count,
                            downloadedVia: "urlsession"
                        )
                    }
                    directError = "empty direct MP4 response"
                } catch {
                    directError = error.localizedDescription
                }
            }

            // Fallback to yt-dlp when direct MP4 is absent (HLS-only) or failed.
            if let fallbackURL = item.hlsURL ?? item.pageURL {
                let baseName = String(format: "vid-%02d", item.sequenceIndex)
                do {
                    let downloaded = try await transport.downloadVideoWithYtDlp(
                        url: fallbackURL,
                        assetsDirectory: assetsDir,
                        baseName: baseName
                    )
                    let size = (try? FileManager.default.attributesOfItem(atPath: downloaded.path)[.size] as? Int)
                    let relativePath = "assets/\(downloaded.lastPathComponent)"
                    return XClipAssetRecord(
                        slotID: item.slotID, kind: .video, relativePath: relativePath,
                        sourceURL: (item.sourceURL ?? fallbackURL).absoluteString,
                        altText: item.altText, durationSeconds: item.durationSeconds,
                        byteCount: size, downloadedVia: "yt-dlp"
                    )
                } catch {
                    let combined = directError.map { "\($0); \(error.localizedDescription)" } ?? error.localizedDescription
                    return XClipAssetRecord(
                        slotID: item.slotID, kind: .video, relativePath: "",
                        sourceURL: (item.sourceURL ?? fallbackURL).absoluteString,
                        altText: item.altText, durationSeconds: item.durationSeconds,
                        error: combined
                    )
                }
            }

            return XClipAssetRecord(
                slotID: item.slotID, kind: .video, relativePath: "",
                sourceURL: item.sourceURL?.absoluteString, altText: item.altText,
                durationSeconds: item.durationSeconds, error: directError ?? "no video URL available"
            )
        }
    }

    private func pruneStaleAssets(in assetsDir: URL, keeping keepNames: Set<String>) {
        guard let items = try? FileManager.default.contentsOfDirectory(
            at: assetsDir,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else { return }
        for file in items where !keepNames.contains(file.lastPathComponent) {
            try? FileManager.default.removeItem(at: file)
        }
    }

    private func writeClipFiles(meta: XClipMeta, folderName: String, clipDir: URL,
                                warnings: [String]) throws -> XClipResult {
        try ensureGitignore()

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let metaData = try encoder.encode(meta) + Data("\n".utf8)
        let metaURL = clipDir.appendingPathComponent("meta.json", isDirectory: false)
        try metaData.write(to: metaURL, options: .atomic)

        let markdown = XClipNormalizer.renderPostMarkdown(meta: meta)
        let postURL = clipDir.appendingPathComponent("post.md", isDirectory: false)
        try Data(markdown.utf8).write(to: postURL, options: .atomic)

        let entries = scanIndexEntries()
        let indexMarkdown = XClipNormalizer.renderIndexMarkdown(entries: entries)
        try Data(indexMarkdown.utf8).write(to: indexURL, options: .atomic)

        return XClipResult(
            meta: meta,
            folderName: folderName,
            folderURL: clipDir,
            postMarkdownURL: postURL,
            metaJSONURL: metaURL,
            indexURL: indexURL,
            warnings: warnings
        )
    }

    private func ensureGitignore() throws {
        let fm = FileManager.default
        if !fm.fileExists(atPath: gitignoreURL.path) {
            try Data((XClipAssetNaming.repoGitignoreContent + "\n").utf8).write(to: gitignoreURL, options: .atomic)
            return
        }
        let existing = (try? String(contentsOf: gitignoreURL, encoding: .utf8)) ?? ""
        let missing = XClipAssetNaming.gitignoredVideoExtensions.sorted()
            .map { "clips/**/assets/*.\($0)" }
            .filter { !existing.contains($0) }
        guard !missing.isEmpty else { return }
        let separator = existing.hasSuffix("\n") || existing.isEmpty ? "" : "\n"
        let updated = existing + separator + missing.joined(separator: "\n") + "\n"
        try Data(updated.utf8).write(to: gitignoreURL, options: .atomic)
    }

    private func scanIndexEntries() -> [XClipIndexEntry] {
        let fm = FileManager.default
        guard let folders = try? fm.contentsOfDirectory(
            at: clipsDirectory,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else { return [] }
        let decoder = JSONDecoder()
        var entries: [XClipIndexEntry] = []
        for folder in folders {
            let metaURL = folder.appendingPathComponent("meta.json", isDirectory: false)
            guard let data = try? Data(contentsOf: metaURL),
                  let meta = try? decoder.decode(XClipMeta.self, from: data) else { continue }
            entries.append(XClipNormalizer.indexEntry(meta: meta, folderName: folder.lastPathComponent))
        }
        return entries
    }

    private func compactMessage(_ primary: String, fallback: String) -> String {
        let text = primary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? fallback : primary
        let firstLine = text
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty } ?? "unknown error"
        return firstLine.count > 120 ? String(firstLine.prefix(117)) + "..." : firstLine
    }
}

// MARK: - Bounded Async Subprocess Runner

private enum XClipSubprocess {
    struct Output: Sendable {
        let exitCode: Int32
        let stdout: String
        let stderr: String
    }

    static func run(executablePath: String, arguments: [String], workingDirectory: URL,
                    environment: [String: String], timeout: TimeInterval) async -> Output {
        await Task.detached(priority: .utility) {
            runBlocking(
                executablePath: executablePath,
                arguments: arguments,
                workingDirectory: workingDirectory,
                environment: environment,
                timeout: timeout
            )
        }.value
    }

    private final class OutputBox: @unchecked Sendable {
        private let lock = NSLock()
        var stdout = Data()
        var stderr = Data()

        func setStdout(_ data: Data) {
            lock.lock()
            stdout = data
            lock.unlock()
        }

        func setStderr(_ data: Data) {
            lock.lock()
            stderr = data
            lock.unlock()
        }

        func read() -> (String, String) {
            lock.lock()
            defer { lock.unlock() }
            return (String(decoding: stdout, as: UTF8.self), String(decoding: stderr, as: UTF8.self))
        }
    }

    private static func runBlocking(executablePath: String, arguments: [String], workingDirectory: URL,
                                    environment: [String: String], timeout: TimeInterval) -> Output {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executablePath)
        process.arguments = arguments
        process.currentDirectoryURL = workingDirectory
        process.environment = environment

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exited.signal() }

        do {
            try process.run()
        } catch {
            process.terminationHandler = nil
            return Output(exitCode: -1, stdout: "", stderr: error.localizedDescription)
        }

        let box = OutputBox()
        let group = DispatchGroup()

        group.enter()
        DispatchQueue.global(qos: .utility).async {
            box.setStdout(stdoutPipe.fileHandleForReading.readDataToEndOfFile())
            group.leave()
        }

        group.enter()
        DispatchQueue.global(qos: .utility).async {
            box.setStderr(stderrPipe.fileHandleForReading.readDataToEndOfFile())
            group.leave()
        }

        if exited.wait(timeout: .now() + timeout) == .timedOut {
            process.terminate()
            if exited.wait(timeout: .now() + 2) == .timedOut {
                kill(process.processIdentifier, SIGKILL)
                _ = exited.wait(timeout: .now() + 2)
            }
            _ = group.wait(timeout: .now() + 2)
            return Output(exitCode: 124, stdout: "", stderr: "timed out after \(Int(timeout))s")
        }

        _ = group.wait(timeout: .now() + 5)
        let (out, err) = box.read()
        return Output(exitCode: process.terminationStatus, stdout: out, stderr: err)
    }
}
