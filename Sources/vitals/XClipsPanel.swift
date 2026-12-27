import AppKit
import SwiftUI
import VitalsCore
import VitalsKernel

@MainActor
final class XClipsModel: ObservableObject {
    enum GitBadge: Equatable {
        case idle
        case syncing
        case pushed(String?)
        case noChanges
        case warning(String)
    }

    let store: XClipStore
    private let readPasteboard: () -> String?
    private let writePasteboard: (String) -> Void
    private let revealInFinder: ([URL]) -> Void

    @Published var urlInput = ""
    @Published var tagsInput = ""
    @Published var noteInput = ""
    @Published var detectedFromClipboard = false

    @Published var showManualFallback = false
    @Published var manualTitle = ""
    @Published var manualHandle = ""
    @Published var manualText = ""

    @Published private(set) var isClipping = false
    @Published private(set) var progressText: String?
    @Published private(set) var errorMessage: String?
    @Published private(set) var lastClip: XClipResult?
    @Published private(set) var gitBadge: GitBadge = .idle
    @Published private(set) var copyNotice: String?
    @Published private(set) var recentClips: [XClipIndexEntry] = []

    private var clipTask: Task<Void, Never>?
    private var clipToken: Int = 0
    private var gitSyncTask: Task<Void, Never>?
    private var reloadTask: Task<Void, Never>?

    init(
        store: XClipStore = XClipStore(),
        readPasteboard: @escaping () -> String? = { NSPasteboard.general.string(forType: .string) },
        writePasteboard: @escaping (String) -> Void = { text in
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
        },
        revealInFinder: @escaping ([URL]) -> Void = { urls in
            NSWorkspace.shared.activateFileViewerSelecting(urls)
        }
    ) {
        self.store = store
        self.readPasteboard = readPasteboard
        self.writePasteboard = writePasteboard
        self.revealInFinder = revealInFinder
    }

    var parsedURL: XClipURL? {
        XClipURL.parse(urlInput)
    }

    var canClip: Bool {
        !isClipping && parsedURL != nil
    }

    var canSaveManual: Bool {
        !isClipping && parsedURL != nil && !manualText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    func onOpen() {
        if !isClipping, let detected = XClipURL.extractFromPasteboard(readPasteboard()) {
            urlInput = detected
            detectedFromClipboard = true
            errorMessage = nil
        } else {
            detectedFromClipboard = false
        }
        reloadRecentClips()
    }

    func onClose() {
        reloadTask?.cancel()
        reloadTask = nil
    }

    func pasteFromClipboard() {
        guard let text = readPasteboard()?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else {
            return
        }
        urlInput = XClipURL.extractFromPasteboard(text) ?? text
        detectedFromClipboard = XClipURL.parse(urlInput) != nil
        errorMessage = nil
    }

    func reloadRecentClips() {
        reloadTask?.cancel()
        let store = self.store
        reloadTask = Task { [weak self] in
            let loaded = await Task.detached(priority: .utility) {
                store.recentClips(limit: 30)
            }.value
            guard !Task.isCancelled, let self else { return }
            self.recentClips = loaded
        }
    }

    func clip() {
        guard !isClipping else { return }
        let rawURL = urlInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard XClipURL.parse(rawURL) != nil else {
            errorMessage = "Enter a valid x.com or twitter.com status URL."
            return
        }

        let tags = XClipNormalizer.parseTagInput(tagsInput)
        let note = noteInput.trimmingCharacters(in: .whitespacesAndNewlines)
        let store = self.store

        isClipping = true
        clipToken &+= 1
        let token = clipToken
        progressText = XClipProgress.fetching.label
        errorMessage = nil
        copyNotice = nil
        gitBadge = .idle
        gitSyncTask?.cancel()

        clipTask = Task { [weak self] in
            guard let self else { return }
            do {
                let result = try await store.clip(
                    url: rawURL,
                    tags: tags,
                    note: note.isEmpty ? nil : note,
                    onProgress: { [weak self] progress in
                        Task { @MainActor [weak self] in
                            guard let self, self.clipToken == token, self.isClipping else { return }
                            self.progressText = progress.label
                        }
                    }
                )
                self.finishLocalSave(result)
            } catch {
                self.isClipping = false
                self.progressText = nil
                self.errorMessage = error.localizedDescription
            }
        }
    }

    func saveManualClip() {
        guard !isClipping else { return }
        let rawURL = urlInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard XClipURL.parse(rawURL) != nil else {
            errorMessage = "Enter the X/Twitter status URL for this manual clip."
            return
        }
        let body = manualText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty else {
            errorMessage = "Paste the post text before saving."
            return
        }

        let tags = XClipNormalizer.parseTagInput(tagsInput)
        let note = noteInput.trimmingCharacters(in: .whitespacesAndNewlines)
        let title = manualTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let handle = manualHandle.trimmingCharacters(in: .whitespacesAndNewlines)

        isClipping = true
        progressText = XClipProgress.writingFiles.label
        errorMessage = nil
        copyNotice = nil
        gitBadge = .idle
        gitSyncTask?.cancel()

        do {
            let result = try store.saveManualClip(
                url: rawURL,
                authorHandle: handle.isEmpty ? nil : handle,
                title: title.isEmpty ? nil : title,
                pastedText: body,
                tags: tags,
                note: note.isEmpty ? nil : note
            )
            manualText = ""
            manualTitle = ""
            manualHandle = ""
            showManualFallback = false
            finishLocalSave(result)
        } catch {
            isClipping = false
            progressText = nil
            errorMessage = error.localizedDescription
        }
    }

    func copyPostPath(_ url: URL) {
        writePasteboard(url.path)
        copyNotice = "Copied \(abbreviatedPath(url.path))"
    }

    func copyFolderPath(_ url: URL) {
        writePasteboard(url.path)
        copyNotice = "Copied folder \(abbreviatedPath(url.path))"
    }

    func reveal(_ url: URL) {
        revealInFinder([url])
    }

    func copyRecentPath(_ entry: XClipIndexEntry) {
        copyPostPath(store.postMarkdownURL(for: entry))
    }

    func revealRecent(_ entry: XClipIndexEntry) {
        reveal(store.postMarkdownURL(for: entry))
    }

    func abbreviatedPath(_ path: String) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        if path.hasPrefix(home + "/") {
            return "~" + path.dropFirst(home.count)
        }
        return path
    }

    private func finishLocalSave(_ result: XClipResult) {
        isClipping = false
        progressText = nil
        lastClip = result
        detectedFromClipboard = false
        writePasteboard(result.postMarkdownURL.path)
        copyNotice = "Copied \(abbreviatedPath(result.postMarkdownURL.path))"
        recentClips = store.recentClips(limit: 30)

        // Commit and push asynchronously so UI stays responsive and offline pushes never fail the clip.
        gitBadge = .syncing
        let store = self.store
        let folderName = result.folderName
        let handle = result.meta.authorHandle
        let postID = result.meta.postID
        gitSyncTask = Task { [weak self] in
            let outcome = await store.syncGit(folderName: folderName, authorHandle: handle, postID: postID)
            guard !Task.isCancelled, let self else { return }
            switch outcome {
            case let .pushed(sha):
                self.gitBadge = .pushed(sha)
            case .noChanges:
                self.gitBadge = .noChanges
            case let .warning(reason):
                self.gitBadge = .warning(reason)
            }
        }
    }

    var isBusy: Bool {
        isClipping || gitBadge == .syncing
    }
}

/// Strictly human-only floating panel for clipping X posts and articles into `~/RiderProjects/x-clips`.
/// Zero timers, zero polling, and zero network calls while closed; no CLI or MCP entry point exists.
@MainActor
final class XClipsPanel: NSPanel {
    let model: XClipsModel
    private let usesAutosave: Bool

    static func slice(toggle: @escaping @MainActor () -> Void) -> LauncherSlice {
        LauncherSlice(id: "x-clips") {
            LauncherEntry(
                id: "x-clips",
                name: "X Clips",
                caption: "X Clips",
                face: .symbol("scissors"),
                status: LauncherStatus(.neutral, "clip X posts and articles to ~/RiderProjects/x-clips"),
                open: toggle
            )
        }
    }

    init(model: XClipsModel = XClipsModel(), autosave: Bool = true) {
        self.model = model
        self.usesAutosave = autosave
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: 580, height: 520),
            styleMask: [.titled, .closable, .resizable, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        title = "X Clips"
        level = .floating
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        contentMinSize = NSSize(width: 500, height: 420)
        center()
        if autosave { setFrameAutosaveName("XClipsPanel") }
    }

    override var canBecomeKey: Bool { true }

    func toggle() {
        if isVisible {
            close()
        } else {
            open()
        }
    }

    func open(activating: Bool = true) {
        if !(contentView is NSHostingView<XClipsView>) {
            contentView = NSHostingView(rootView: XClipsView(model: model))
        }
        model.onOpen()
        if activating {
            makeKeyAndOrderFront(nil)
            orderFrontRegardless()
        } else {
            orderFront(nil)
        }
    }

    override func close() {
        model.onClose()
        super.close()
        Task { @MainActor [weak self] in
            guard let self, !self.isVisible else { return }
            self.contentView = nil
        }
    }

    override func cancelOperation(_ sender: Any?) {
        close()
    }

    // Accessory apps have no Edit menu; forward standard editing shortcuts to the active field editor.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command {
            let key = event.charactersIgnoringModifiers
            if key == "w" {
                close()
                return true
            }
            if let editor = firstResponder as? NSTextView {
                switch key {
                case "a": editor.selectAll(nil)
                case "c": editor.copy(nil)
                case "v": editor.paste(nil)
                case "x": editor.cut(nil)
                case "z": editor.undoManager?.undo()
                default: return super.performKeyEquivalent(with: event)
                }
                return true
            }
        }
        return super.performKeyEquivalent(with: event)
    }
}

private struct XClipsView: View {
    @ObservedObject var model: XClipsModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            headerSection
            inputSection
            statusSection
            if let result = model.lastClip {
                resultSection(result)
            }
            Divider()
            recentSection
        }
        .padding(16)
        .frame(minWidth: 500, minHeight: 420)
    }

    private var headerSection: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text("X Clips")
                    .font(.headline)
                Text("Archives posts, X Articles, and media locally in \(model.abbreviatedPath(model.store.archiveRoot.path))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button("Show archive in Finder") {
                model.reveal(model.store.archiveRoot)
            }
            .controlSize(.small)
            .accessibilityLabel("Show the X Clips archive in Finder")
        }
    }

    private var inputSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                TextField("https://x.com/handle/status/...", text: $model.urlInput)
                    .textFieldStyle(.roundedBorder)
                    .accessibilityLabel("X post URL")
                    .disabled(model.isClipping)
                    .onChange(of: model.urlInput) { _, _ in
                        model.detectedFromClipboard = false
                    }
                    .onSubmit {
                        if model.canClip { model.clip() }
                    }

                Button("Paste") {
                    model.pasteFromClipboard()
                }
                .disabled(model.isClipping)
                .accessibilityLabel("Paste URL from clipboard")

                Button(model.isClipping ? "Extracting…" : "Extract") {
                    model.clip()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(!model.canClip)
                .accessibilityLabel("Extract X post")
            }

            if model.detectedFromClipboard {
                Text("Detected X status URL from clipboard.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 8) {
                TextField("Tags (optional, comma-separated)", text: $model.tagsInput)
                    .textFieldStyle(.roundedBorder)
                    .accessibilityLabel("Tags")
                    .disabled(model.isClipping)
                TextField("Note (optional)", text: $model.noteInput)
                    .textFieldStyle(.roundedBorder)
                    .accessibilityLabel("Note")
                    .disabled(model.isClipping)
            }

            DisclosureGroup("Manual fallback (if X requires login)", isExpanded: $model.showManualFallback) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        TextField("Author handle override (optional)", text: $model.manualHandle)
                            .textFieldStyle(.roundedBorder)
                            .accessibilityLabel("Manual author handle")
                        TextField("Title (optional)", text: $model.manualTitle)
                            .textFieldStyle(.roundedBorder)
                            .accessibilityLabel("Manual post title")
                    }
                    TextEditor(text: $model.manualText)
                        .font(.body)
                        .frame(minHeight: 72, maxHeight: 110)
                        .overlay(RoundedRectangle(cornerRadius: 5).stroke(.secondary.opacity(0.3)))
                        .accessibilityLabel("Manual post text")
                    HStack {
                        Text("Uses the same clips/<date>-<handle>-<post_id>/ layout.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("Save manually") {
                            model.saveManualClip()
                        }
                        .disabled(!model.canSaveManual)
                        .accessibilityLabel("Save manually")
                    }
                }
                .padding(.top, 6)
            }
            .font(.callout)
            .disabled(model.isClipping)
        }
    }

    @ViewBuilder
    private var statusSection: some View {
        if let progress = model.progressText {
            HStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                Text(progress)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
        if let error = model.errorMessage {
            Text(error)
                .font(.callout)
                .foregroundStyle(.red)
                .textSelection(.enabled)
        }
    }

    private func resultSection(_ result: XClipResult) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("Saved @\(result.meta.authorHandle) (\(result.meta.kind.rawValue))")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                gitBadgeView
            }

            Text(result.meta.summary)
                .font(.callout)
                .lineLimit(2)

            HStack(spacing: 8) {
                Text(assetSummary(result.meta.assets))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if let copyNotice = model.copyNotice {
                    Text("· \(copyNotice)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }

            if !result.warnings.isEmpty {
                Text("Asset warnings: " + result.warnings.joined(separator: "; "))
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .lineLimit(2)
            }

            HStack(spacing: 8) {
                Button("Copy path") {
                    model.copyPostPath(result.postMarkdownURL)
                }
                .accessibilityLabel("Copy post.md path")

                Button("Copy folder path") {
                    model.copyFolderPath(result.folderURL)
                }
                .accessibilityLabel("Copy clip folder path")

                Button("Show in Finder") {
                    model.reveal(result.postMarkdownURL)
                }
                .accessibilityLabel("Show post.md in Finder")

                Spacer()
            }
            .controlSize(.small)
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 8).fill(.quaternary.opacity(0.45)))
    }

    @ViewBuilder
    private var gitBadgeView: some View {
        switch model.gitBadge {
        case .idle:
            EmptyView()
        case .syncing:
            HStack(spacing: 4) {
                ProgressView().controlSize(.mini)
                Text("Committing…").font(.caption).foregroundStyle(.secondary)
            }
        case let .pushed(sha):
            Text(sha.map { "Pushed (\($0))" } ?? "Pushed")
                .font(.caption)
                .foregroundStyle(.green)
        case .noChanges:
            Text("Up to date")
                .font(.caption)
                .foregroundStyle(.secondary)
        case let .warning(reason):
            Text(reason)
                .font(.caption)
                .foregroundStyle(.orange)
                .lineLimit(1)
                .truncationMode(.tail)
                .help(reason)
        }
    }

    private var recentSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Recent clips")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                if !model.recentClips.isEmpty {
                    Text("\(model.recentClips.count) archived")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            if model.recentClips.isEmpty {
                Text("No clips saved yet. Paste an x.com status URL above and press Extract.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 6) {
                        ForEach(model.recentClips) { entry in
                            HStack(alignment: .center, spacing: 8) {
                                VStack(alignment: .leading, spacing: 2) {
                                    HStack(spacing: 6) {
                                        Text(entry.date)
                                            .font(.caption.monospacedDigit())
                                            .foregroundStyle(.secondary)
                                        Text("@\(entry.authorHandle)")
                                            .font(.caption.weight(.semibold))
                                        Text(entry.kind.rawValue)
                                            .font(.caption2)
                                            .padding(.horizontal, 5)
                                            .padding(.vertical, 1)
                                            .background(Capsule().fill(.quaternary))
                                        if entry.assetCount > 0 {
                                            Text("\(entry.assetCount) \(entry.assetCount == 1 ? "asset" : "assets")")
                                                .font(.caption2)
                                                .foregroundStyle(.secondary)
                                        }
                                    }
                                    Text(entry.summary)
                                        .font(.callout)
                                        .lineLimit(1)
                                        .truncationMode(.tail)
                                }
                                Spacer()
                                Button("Copy path") {
                                    model.copyRecentPath(entry)
                                }
                                .controlSize(.small)
                                .accessibilityLabel("Copy path for @\(entry.authorHandle) \(entry.postID)")

                                Button("Show in Finder") {
                                    model.revealRecent(entry)
                                }
                                .controlSize(.small)
                                .accessibilityLabel("Show @\(entry.authorHandle) \(entry.postID) in Finder")
                            }
                            .padding(.vertical, 4)
                            .padding(.horizontal, 6)
                            .background(RoundedRectangle(cornerRadius: 6).fill(.quaternary.opacity(0.25)))
                        }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private func assetSummary(_ assets: [XClipAssetRecord]) -> String {
        let valid = assets.filter { $0.error == nil }
        if valid.isEmpty { return "Text only" }
        let videos = valid.filter { $0.kind == .video }.count
        let images = valid.count - videos
        var parts: [String] = []
        if images > 0 { parts.append("\(images) \(images == 1 ? "image" : "images")") }
        if videos > 0 { parts.append("\(videos) \(videos == 1 ? "video" : "videos")") }
        return parts.joined(separator: ", ")
    }
}

// MARK: - AppKit Selftest (runs inside menu-overflow-selftest; no CLI subcommand)

@MainActor
enum XClipsPanelChecks {
    private struct StubTransport: XClipTransport {
        let json: Data
        let png: Data

        func fetch(url: URL) async throws -> (data: Data, contentType: String?) {
            if url.host == "api.fxtwitter.com" { return (json, "application/json") }
            return (png, "image/png")
        }

        func downloadVideoWithYtDlp(url: URL, assetsDirectory: URL, baseName: String) async throws -> URL {
            throw XClipStoreError.ytDlpUnavailable
        }
    }

    static func run() throws {
        func wait(until done: () -> Bool) throws {
            let deadline = Date().addingTimeInterval(6)
            while !done(), Date() < deadline {
                _ = RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.03))
            }
            if !done() { throw CommandError.failure("XClipsPanel fixture timed out.") }
        }

        let tempRoot = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("vitals-xclips-panel-selftest-\(getpid())", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let sampleJSON = Data("""
        {
          "code": 200,
          "message": "OK",
          "tweet": {
            "url": "https://x.com/SampleUser/status/4242424242",
            "id": "4242424242",
            "text": "Sample clipped post body.",
            "author": { "screen_name": "SampleUser", "name": "Sample User" },
            "created_timestamp": 1797618116,
            "media": {
              "photos": [{ "id": "p1", "url": "https://example.invalid/pic.png", "altText": "Diagram" }]
            }
          }
        }
        """.utf8)
        let pngBytes = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])

        let store = XClipStore(archiveRoot: tempRoot, transport: StubTransport(json: sampleJSON, png: pngBytes))
        var copied: [String] = []
        var revealed: [[URL]] = []
        let model = XClipsModel(
            store: store,
            readPasteboard: { "https://x.com/SampleUser/status/4242424242?s=20" },
            writePasteboard: { copied.append($0) },
            revealInFinder: { revealed.append($0) }
        )
        let panel = XClipsPanel(model: model, autosave: false)
        panel.alphaValue = 0

        // Slice reports neutral state without opening or doing network work.
        var openedViaSlice = false
        let slice = XClipsPanel.slice { openedViaSlice = true }
        guard let entry = slice.entry(), entry.id == "x-clips", entry.caption == "X Clips",
              entry.status.tone == .neutral else {
            throw CommandError.failure("XClipsPanel.slice did not produce the expected launcher entry.")
        }
        entry.open()
        guard openedViaSlice else {
            throw CommandError.failure("XClipsPanel.slice open action did not fire.")
        }

        // Opening auto-detects the X URL from the pasteboard.
        panel.open(activating: false)
        guard panel.isVisible,
              model.urlInput == "https://x.com/SampleUser/status/4242424242",
              model.detectedFromClipboard,
              model.canClip else {
            throw CommandError.failure("XClipsPanel did not pre-fill the X URL from clipboard on open.")
        }

        // Clipping writes post.md, copies its full path to clipboard, updates recentClips, and surfaces non-fatal git warning.
        model.tagsInput = "design, agents"
        model.clip()
        try wait { model.lastClip != nil && !model.isBusy }
        guard let clipped = model.lastClip,
              clipped.meta.postID == "4242424242",
              FileManager.default.fileExists(atPath: clipped.postMarkdownURL.path),
              copied.last == clipped.postMarkdownURL.path,
              model.recentClips.count == 1 else {
            throw CommandError.failure("XClipsPanel clip flow did not save, copy path, and refresh recent clips.")
        }
        if case let .warning(msg) = model.gitBadge {
            guard msg.contains("not a git repository") else {
                throw CommandError.failure("Unexpected git badge warning: \(msg)")
            }
        } else {
            throw CommandError.failure("Expected non-fatal git warning for non-git temp dir, got \(model.gitBadge)")
        }

        // Quick actions copy folder and reveal in Finder.
        model.copyFolderPath(clipped.folderURL)
        model.reveal(clipped.postMarkdownURL)
        guard copied.last == clipped.folderURL.path,
              revealed.last == [clipped.postMarkdownURL] else {
            throw CommandError.failure("Quick action buttons did not copy folder or reveal in Finder.")
        }

        // Manual fallback works cleanly and updates recentClips.
        model.urlInput = "https://x.com/Locked/status/9999999999"
        model.manualText = "Manual body text"
        model.saveManualClip()
        try wait { model.lastClip?.meta.postID == "9999999999" && !model.isBusy }
        guard model.recentClips.count == 2,
              model.lastClip?.meta.source == "manual" else {
            throw CommandError.failure("Manual fallback did not save and refresh recent clips.")
        }

        panel.close()
        guard !panel.isVisible else {
            throw CommandError.failure("XClipsPanel did not close.")
        }
    }
}
