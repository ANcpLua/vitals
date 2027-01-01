import Foundation
import VitalsCore
import VitalsKernel

private final class MockXClipTransport: XClipTransport, @unchecked Sendable {
    let responses: [String: (Data, String?)]
    let ytDlpBytes: Data?
    private let lock = NSLock()
    var fetchedURLs: [String] = []
    var ytDlpCalls: [String] = []

    init(responses: [String: (Data, String?)], ytDlpBytes: Data? = nil) {
        self.responses = responses
        self.ytDlpBytes = ytDlpBytes
    }

    func fetch(url: URL) async throws -> (data: Data, contentType: String?) {
        lock.withLock { fetchedURLs.append(url.absoluteString) }
        guard let hit = responses[url.absoluteString] else {
            throw XClipStoreError.httpStatus(404, url)
        }
        return hit
    }

    func downloadVideoWithYtDlp(url: URL, assetsDirectory: URL, baseName: String) async throws -> URL {
        lock.withLock { ytDlpCalls.append(url.absoluteString) }
        guard let bytes = ytDlpBytes else {
            throw XClipStoreError.ytDlpFailed("no mock yt-dlp bytes")
        }
        let dest = assetsDirectory.appendingPathComponent("\(baseName).mp4")
        try bytes.write(to: dest, options: .atomic)
        return dest
    }
}

func runXClipChecks() async throws {
    func expect(_ condition: Bool, _ message: String) {
        if !condition { fail("x-clips: \(message)") }
    }

    expect(XClipStore.defaultArchiveRoot.path == NSHomeDirectory() + "/Desktop/x-clips",
           "clips do not go to the Desktop: \(XClipStore.defaultArchiveRoot.path)")

    // 1. URL parsing and clipboard auto-detection.
    let standard = XClipURL.parse("https://x.com/ExampleAuthor/status/1234567890123456789?s=20&t=abc123")
    expect(standard == XClipURL(handle: "ExampleAuthor", postID: "1234567890123456789"),
           "standard x.com URL with query params did not parse: \(String(describing: standard))")
    expect(standard?.canonicalURL == "https://x.com/ExampleAuthor/status/1234567890123456789",
           "canonical URL did not strip query params")
    expect(standard?.fxTwitterAPIURL.absoluteString == "https://api.fxtwitter.com/ExampleAuthor/status/1234567890123456789",
           "FxTwitter API URL mismatch")

    let mobile = XClipURL.parse("https://mobile.twitter.com/dev_user/status/9876543210/photo/1#top")
    expect(mobile == XClipURL(handle: "dev_user", postID: "9876543210"),
           "mobile twitter photo URL did not parse")

    let anonymous = XClipURL.parse("https://x.com/i/status/5555555555")
    expect(anonymous == XClipURL(handle: nil, postID: "5555555555"),
           "/i/status URL did not parse with nil handle")
    expect(anonymous?.fxTwitterAPIURL.absoluteString == "https://api.fxtwitter.com/i/status/5555555555",
           "/i/status API URL mismatch")

    let webAnon = XClipURL.parse("https://twitter.com/i/web/status/4444444444?s=46")
    expect(webAnon == XClipURL(handle: nil, postID: "4444444444"),
           "/i/web/status URL did not parse")

    let bareHost = XClipURL.parse("x.com/alice/status/101010")
    expect(bareHost == XClipURL(handle: "alice", postID: "101010"),
           "schemeless x.com URL did not parse")

    expect(XClipURL.parse("https://example.com/alice/status/101010") == nil, "non-X host parsed")
    expect(XClipURL.parse("https://x.com/alice/status/notanumber") == nil, "non-numeric post id parsed")
    expect(XClipURL.parse("https://x.com/alice") == nil, "profile URL without status parsed")
    expect(XClipURL.extractFromPasteboard("  https://twitter.com/bob/status/777?s=20  \n") == "https://x.com/bob/status/777",
           "pasteboard extraction failed")
    expect(XClipURL.extractFromPasteboard("hello world") == nil, "non-URL pasteboard text matched")

    // 2. Media extension inference (magic bytes > Content-Type > URL query/path, never hardcoded .jpg).
    let pngBytes = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D])
    let jpegBytes = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10])
    let webpBytes = Data([0x52, 0x49, 0x46, 0x46, 0x24, 0x00, 0x00, 0x00, 0x57, 0x45, 0x42, 0x50])
    let gifBytes = Data([0x47, 0x49, 0x46, 0x38, 0x39, 0x61])
    let mp4Bytes = Data([0x00, 0x00, 0x00, 0x18, 0x66, 0x74, 0x79, 0x70, 0x69, 0x73, 0x6F, 0x6D])

    expect(XClipAssetNaming.inferExtension(data: pngBytes, contentType: "image/jpeg", url: URL(string: "https://example.com/a.jpg")) == "png",
           "magic bytes did not beat misleading header/extension")
    expect(XClipAssetNaming.inferExtension(data: webpBytes, contentType: nil, url: URL(string: "https://example.com/a")) == "webp",
           "WebP magic bytes failed")
    expect(XClipAssetNaming.inferExtension(data: gifBytes, contentType: nil, url: nil) == "gif",
           "GIF magic bytes failed")
    expect(XClipAssetNaming.inferExtension(data: mp4Bytes, contentType: nil, url: nil) == "mp4",
           "MP4 magic bytes failed")
    expect(XClipAssetNaming.inferExtension(data: Data([0x01, 0x02, 0x03]), contentType: "image/webp; charset=utf-8", url: nil) == "webp",
           "Content-Type fallback failed")
    expect(XClipAssetNaming.inferExtension(data: nil, contentType: nil, url: URL(string: "https://pbs.twimg.com/media/abc?format=png&name=orig")) == "png",
           "URL format=png query param fallback failed")
    expect(XClipAssetNaming.inferExtension(data: nil, contentType: nil, url: URL(string: "https://example.com/noext")) == "bin",
           "unknown media must not hardcode .jpg")

    // 3. X Article decoding (array entityMap + cover + inline images + headings + bold + link + divider + code + list).
    let articleJSON = """
    {
      "code": 200,
      "message": "OK",
      "tweet": {
        "url": "https://x.com/ExampleAuthor/status/1000000000000000001",
        "id": "1000000000000000001",
        "text": "https://x.com/i/article/9001",
        "author": { "screen_name": "ExampleAuthor", "name": "Example Writer" },
        "created_timestamp": 1786798674,
        "article": {
          "id": "9001",
          "title": "Designing Reliable Agents",
          "preview_text": "Six core architectural choices.",
          "created_at": "2026-08-15T12:57:53.000Z",
          "cover_media": {
            "media_id": "cover-1",
            "media_info": { "original_img_url": "https://example.invalid/cover.jpg" }
          },
          "media_entities": [
            { "media_id": "m-1", "media_info": { "original_img_url": "https://example.invalid/diagram-1.png" } },
            { "media_id": "m-2", "media_info": { "original_img_url": "https://example.invalid/diagram-2.webp" } }
          ],
          "content": {
            "blocks": [
              { "key": "b1", "type": "header-one", "text": "1. The Loop", "inlineStyleRanges": [{"offset": 0, "length": 11, "style": "Bold"}], "entityRanges": [] },
              { "key": "b2", "type": "unstyled", "text": "Do this: read the docs carefully.", "inlineStyleRanges": [{"offset": 0, "length": 9, "style": "Bold"}], "entityRanges": [{"key": 2, "offset": 18, "length": 4}] },
              { "key": "b3", "type": "atomic", "text": " ", "inlineStyleRanges": [], "entityRanges": [{"key": 0, "offset": 0, "length": 1}] },
              { "key": "b4", "type": "unordered-list-item", "text": "First rule", "inlineStyleRanges": [], "entityRanges": [] },
              { "key": "b5", "type": "unordered-list-item", "text": "Second rule", "inlineStyleRanges": [], "entityRanges": [] },
              { "key": "b6", "type": "atomic", "text": " ", "inlineStyleRanges": [], "entityRanges": [{"key": 1, "offset": 0, "length": 1}] },
              { "key": "b7", "type": "code-block", "text": "let ok = true", "inlineStyleRanges": [], "entityRanges": [] }
            ],
            "entityMap": [
              { "key": "0", "value": { "type": "MEDIA", "data": { "mediaItems": [{"mediaId": "m-1"}] } } },
              { "key": "1", "value": { "type": "DIVIDER", "data": {} } },
              { "key": "2", "value": { "type": "LINK", "data": { "url": "https://example.com/docs" } } }
            ]
          }
        }
      }
    }
    """

    // 4. Note tweet with misleading truncated media facet indices, bold facet, video + poster, and quoted X Article.
    let postWithVideoAndQuoteJSON = """
    {
      "code": 200,
      "message": "OK",
      "tweet": {
        "url": "https://x.com/ExampleAuthor/status/1000000000000000002",
        "id": "1000000000000000002",
        "text": "Short lead line.\\n\\nCheck again and again for regressions.\\n\\nTry it now: ",
        "raw_text": {
          "text": "Short lead line.\\n\\nCheck again and again for regressions.\\n\\nTry it now: ",
          "facets": [
            { "type": "media", "indices": [18, 41], "original": "https://t.co/FAKE", "replacement": "https://x.com/ExampleAuthor/status/1000000000000000002/video/1" },
            { "type": "bold", "indices": [58, 70] }
          ]
        },
        "author": { "screen_name": "ExampleAuthor", "name": "Example Writer" },
        "created_timestamp": 1797618116,
        "is_note_tweet": true,
        "media": {
          "videos": [
            {
              "id": "v1",
              "url": "https://example.invalid/vid-1080.mp4",
              "thumbnail_url": "https://example.invalid/poster.jpg",
              "duration": 24,
              "format": "video/mp4",
              "variants": [
                { "url": "https://example.invalid/stream.m3u8", "bitrate": 0, "content_type": "application/x-mpegURL" },
                { "url": "https://example.invalid/vid-480.mp4", "bitrate": 950000, "content_type": "video/mp4" },
                { "url": "https://example.invalid/vid-1080.mp4", "bitrate": 10368000, "content_type": "video/mp4" }
              ]
            }
          ]
        },
        "quote": {
          "url": "https://x.com/ExampleAuthor/status/1000000000000000001",
          "id": "1000000000000000001",
          "text": "https://x.com/i/article/9001",
          "author": { "screen_name": "ExampleAuthor", "name": "Example Writer" },
          "created_timestamp": 1786798674,
          "article": {
            "id": "9001",
            "title": "Designing Reliable Agents",
            "preview_text": "Six core architectural choices."
          }
        }
      }
    }
    """

    // 5. HLS-only video tweet verifying yt-dlp fallback path.
    let hlsOnlyJSON = """
    {
      "code": 200,
      "message": "OK",
      "tweet": {
        "url": "https://x.com/StreamUser/status/1000000000000000003",
        "id": "1000000000000000003",
        "text": "HLS clip only",
        "author": { "screen_name": "StreamUser", "name": "Stream User" },
        "created_timestamp": 1797618200,
        "media": {
          "videos": [
            {
              "id": "v2",
              "url": "https://example.invalid/only.m3u8",
              "duration": 10,
              "variants": [
                { "url": "https://example.invalid/only.m3u8", "bitrate": 0, "content_type": "application/x-mpegURL" }
              ]
            }
          ]
        }
      }
    }
    """

    // 6. Object-keyed entityMap compatibility check.
    let objectEntityMapJSON = articleJSON.replacingOccurrences(
        of: """
            "entityMap": [
              { "key": "0", "value": { "type": "MEDIA", "data": { "mediaItems": [{"mediaId": "m-1"}] } } },
              { "key": "1", "value": { "type": "DIVIDER", "data": {} } },
              { "key": "2", "value": { "type": "LINK", "data": { "url": "https://example.com/docs" } } }
            ]
        """,
        with: """
            "entityMap": {
              "0": { "type": "MEDIA", "data": { "mediaItems": [{"mediaId": "m-1"}] } },
              "1": { "type": "DIVIDER", "data": {} },
              "2": { "type": "LINK", "data": { "url": "https://example.com/docs" } }
            }
        """
    )
    let decodedObjArticle = try XClipNormalizer.decodeFxTwitter(Data(objectEntityMapJSON.utf8))
    let normalizedObjArticle = XClipNormalizer.normalize(tweet: decodedObjArticle)
    expect(normalizedObjArticle.meta.articleBlocks?.contains(where: { $0.kind == .divider }) == true,
           "object-keyed entityMap did not decode divider")

    // End-to-end store test with mock transport in a temporary archive directory.
    let tempRoot = URL(fileURLWithPath: NSTemporaryDirectory())
        .appendingPathComponent("vitals-selftest-xclips-\(getpid())", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: tempRoot) }

    let transport = MockXClipTransport(
        responses: [
            "https://api.fxtwitter.com/ExampleAuthor/status/1000000000000000001": (Data(articleJSON.utf8), "application/json"),
            "https://api.fxtwitter.com/ExampleAuthor/status/1000000000000000002": (Data(postWithVideoAndQuoteJSON.utf8), "application/json"),
            "https://api.fxtwitter.com/StreamUser/status/1000000000000000003": (Data(hlsOnlyJSON.utf8), "application/json"),
            "https://example.invalid/cover.jpg": (jpegBytes, "image/jpeg"),
            "https://example.invalid/diagram-1.png": (pngBytes, "image/png"),
            "https://example.invalid/diagram-2.webp": (webpBytes, "image/webp"),
            "https://example.invalid/vid-1080.mp4": (mp4Bytes, "video/mp4"),
            "https://example.invalid/poster.jpg": (jpegBytes, "image/jpeg")
        ],
        ytDlpBytes: mp4Bytes
    )

    // Name and mail stand only in the global settings of this invented home.
    let tempHome = tempRoot.appendingPathExtension("home")
    defer { try? FileManager.default.removeItem(at: tempHome) }
    try FileManager.default.createDirectory(at: tempHome, withIntermediateDirectories: true)
    try Data("[user]\n\tname = Selftest\n\temail = selftest@example.invalid\n".utf8).write(to: tempHome.appendingPathComponent(".gitconfig"))
    let store = XClipStore(archiveRoot: tempRoot, transport: transport, homeDirectory: tempHome)
    let fixedNow = Date(timeIntervalSince1970: 1_797_642_000)

    // Clip 1: X Article
    let articleResult = try await store.clip(
        url: "https://x.com/ExampleAuthor/status/1000000000000000001?s=20",
        tags: ["agents", "harness", "Agents"],
        note: "Key architecture reference",
        now: fixedNow
    )
    expect(articleResult.folderName == "2026-08-15-exampleauthor-1000000000000000001",
           "unexpected article folder name: \(articleResult.folderName)")
    expect(articleResult.warnings.isEmpty, "unexpected article warnings: \(articleResult.warnings)")
    let articleMD = try String(contentsOf: articleResult.postMarkdownURL, encoding: .utf8)
    expect(articleMD.contains("kind: article"), "article frontmatter missing kind: article")
    expect(articleMD.contains("quoted_url: null"), "article frontmatter missing quoted_url: null")
    expect(articleMD.contains("  - \"assets/cover.jpg\""), "article frontmatter missing cover.jpg")
    expect(articleMD.contains("  - \"assets/img-01.png\""), "article frontmatter missing img-01.png")
    expect(articleMD.contains("  - \"assets/img-02.webp\""), "unreferenced article media_entity was dropped")
    expect(articleMD.contains("# Designing Reliable Agents"), "article title missing")
    expect(articleMD.contains("![Cover](./assets/cover.jpg)"), "article cover link missing")
    expect(articleMD.contains("## 1. The Loop"), "header-one did not render as ## without double bold")
    expect(articleMD.contains("**Do this:** read the [docs](https://example.com/docs) carefully."),
           "inline bold trailing-space trim or link failed:\n\(articleMD)")
    expect(articleMD.contains("- First rule\n- Second rule"), "unordered list items did not group cleanly")
    expect(articleMD.contains("\n---\n"), "divider entity missing")
    expect(articleMD.contains("```\nlet ok = true\n```"), "code block missing")
    expect(FileManager.default.fileExists(atPath: articleResult.folderURL.appendingPathComponent("assets/cover.jpg").path), "cover file missing")
    expect(FileManager.default.fileExists(atPath: articleResult.folderURL.appendingPathComponent("assets/img-01.png").path), "img-01.png missing")
    expect(FileManager.default.fileExists(atPath: articleResult.folderURL.appendingPathComponent("assets/img-02.webp").path), "img-02.webp missing")

    // Re-clip with a transient media fetch failure: previously downloaded assets must NOT be pruned.
    let failingMediaTransport = MockXClipTransport(
        responses: [
            "https://api.fxtwitter.com/ExampleAuthor/status/1000000000000000001": (Data(articleJSON.utf8), "application/json")
        ],
        ytDlpBytes: mp4Bytes
    )
    let failingStore = XClipStore(archiveRoot: tempRoot, transport: failingMediaTransport)
    let partialReclip = try await failingStore.clip(
        url: "https://x.com/ExampleAuthor/status/1000000000000000001",
        tags: ["agents"],
        now: fixedNow.addingTimeInterval(30)
    )
    expect(!partialReclip.warnings.isEmpty, "expected download warnings on transient failure")
    expect(FileManager.default.fileExists(atPath: articleResult.folderURL.appendingPathComponent("assets/cover.jpg").path),
           "transient download failure must not prune previously saved cover.jpg")
    // Restore clean article state for downstream assertions.
    _ = try await store.clip(
        url: "https://x.com/ExampleAuthor/status/1000000000000000001?s=20",
        tags: ["agents", "harness", "Agents"],
        note: "Key architecture reference",
        now: fixedNow
    )

    // Clip 2: Post with video, poster, bogus media facet indices, and quoted X Article
    let postResult = try await store.clip(
        url: "https://x.com/ExampleAuthor/status/1000000000000000002",
        tags: ["freehand"],
        now: fixedNow.addingTimeInterval(60)
    )
    expect(postResult.folderName == "2026-12-18-exampleauthor-1000000000000000002",
           "unexpected post folder name: \(postResult.folderName)")
    let postMD = try String(contentsOf: postResult.postMarkdownURL, encoding: .utf8)
    expect(postMD.contains("kind: post"), "post frontmatter missing kind: post")
    expect(postMD.contains("quoted_url: \"https://x.com/ExampleAuthor/status/1000000000000000001\""),
           "post frontmatter missing quoted_url")
    expect(postMD.contains("Check again and again for regressions."),
           "truncated media facet corrupted note tweet body")
    expect(postMD.contains("**Try it now:**"), "bold facet did not render cleanly")
    expect(postMD.contains("[![Video 1 poster](./assets/vid-01-poster.jpg)](./assets/vid-01.mp4)"),
           "video poster link missing")
    expect(postMD.contains("## Quoted Post") && postMD.contains("> **Designing Reliable Agents**"),
           "quoted X Article title missing in blockquote")
    expect(FileManager.default.fileExists(atPath: postResult.folderURL.appendingPathComponent("assets/vid-01.mp4").path), "vid-01.mp4 missing")
    expect(FileManager.default.fileExists(atPath: postResult.folderURL.appendingPathComponent("assets/vid-01-poster.jpg").path), "vid-01-poster.jpg missing")
    expect(transport.ytDlpCalls.isEmpty, "direct MP4 should not have invoked yt-dlp")

    // Clip 3: HLS-only video uses yt-dlp fallback
    let hlsResult = try await store.clip(
        url: "https://x.com/StreamUser/status/1000000000000000003",
        now: fixedNow.addingTimeInterval(120)
    )
    expect(transport.ytDlpCalls == ["https://example.invalid/only.m3u8"],
           "HLS-only video did not fall back to yt-dlp: \(transport.ytDlpCalls)")
    expect(hlsResult.meta.assets.first?.downloadedVia == "yt-dlp",
           "yt-dlp fallback was not recorded in meta.json")

    // Re-clipping an existing post_id updates the exact same folder in place (idempotency)
    // and prunes stale files left in assets/.
    let staleAsset = articleResult.folderURL.appendingPathComponent("assets/stale-old.jpg")
    try Data([0x01, 0x02]).write(to: staleAsset, options: .atomic)
    let reclipped = try await store.clip(
        url: "https://x.com/ExampleAuthor/status/1000000000000000001",
        tags: ["reclipped"],
        now: fixedNow.addingTimeInterval(150)
    )
    expect(reclipped.folderName == articleResult.folderName,
           "second store.clip did not reuse folder in place: \(reclipped.folderName)")
    expect(!FileManager.default.fileExists(atPath: staleAsset.path),
           "re-clip did not prune stale asset file")
    let renamedExisting = XClipNormalizer.resolveFolderName(
        meta: XClipMeta(
            url: "https://x.com/NewHandle/status/1000000000000000001",
            postID: "1000000000000000001",
            authorHandle: "NewHandle",
            authorName: "New Name",
            createdAt: "2026-08-16T00:00:00Z",
            clippedAt: "2026-12-19T01:00:00Z",
            kind: .article,
            title: "Updated",
            summary: "Updated",
            bodyText: ""
        ),
        existingFolders: ["2026-08-15-exampleauthor-1000000000000000001"]
    )
    expect(renamedExisting == "2026-08-15-exampleauthor-1000000000000000001",
           "re-clip did not reuse existing folder for same post_id: \(renamedExisting)")

    // Manual fallback produces the exact same folder layout and updates INDEX.md.
    let manualResult = try store.saveManualClip(
        url: "https://x.com/LockedUser/status/1000000000000000004?s=20",
        title: "Locked post notes",
        pastedText: "Manually pasted body | with pipe",
        tags: ["manual"],
        now: fixedNow.addingTimeInterval(180)
    )
    expect(manualResult.folderName == "2026-12-19-lockeduser-1000000000000000004",
           "manual clip folder name mismatch: \(manualResult.folderName)")
    expect(manualResult.meta.source == "manual", "manual source tag missing")

    // Check INDEX.md and .gitignore
    let indexMD = try String(contentsOf: store.indexURL, encoding: .utf8)
    expect(indexMD.contains("# X Clips Index"), "INDEX.md header missing")
    expect(indexMD.contains("1000000000000000001") && indexMD.contains("1000000000000000002") && indexMD.contains("1000000000000000004"),
           "INDEX.md missing clipped posts")
    expect(indexMD.contains("clips/2026-08-15-exampleauthor-1000000000000000001/post.md"),
           "INDEX.md relative link missing")
    let gitignore = try String(contentsOf: store.gitignoreURL, encoding: .utf8)
    expect(gitignore.contains("clips/**/assets/*.mp4") && gitignore.contains("clips/**/assets/*.webm"),
           ".gitignore missing video exclusion patterns")

    // Verify recent clips ordering (most recently clipped first; re-clipped article rises above older clips).
    let recent = store.recentClips(limit: 10)
    expect(recent.map(\.postID) == [
        "1000000000000000004",
        "1000000000000000001",
        "1000000000000000003",
        "1000000000000000002"
    ], "recent clips order wrong: \(recent.map(\.postID))")
    expect(recent[3].assetCount == 1, "a video and its still count as \(recent[3].assetCount)")

    // Verify git sync in a local repo ignores video binaries while tracking post.md, meta.json, images, and INDEX.md.
    func runGit(_ args: [String]) -> Int32 {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        p.arguments = args
        p.currentDirectoryURL = tempRoot
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try? p.run()
        p.waitUntilExit()
        return p.terminationStatus
    }
    expect(runGit(["init", "-q"]) == 0, "git init failed")

    let syncResult = await store.syncGit(
        folderName: postResult.folderName,
        authorHandle: postResult.meta.authorHandle,
        postID: postResult.meta.postID
    )
    if case let .warning(msg) = syncResult {
        expect(msg.contains("Committed locally"), "expected local commit warning with no remote, got: \(msg)")
    } else {
        fail("x-clips: expected no-remote warning after local commit, got \(syncResult)")
    }

    func gitLines(_ args: [String]) throws -> [String] {
        let git = Process()
        git.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        git.arguments = args
        git.currentDirectoryURL = tempRoot
        let pipe = Pipe()
        git.standardOutput = pipe
        try git.run()
        git.waitUntilExit()
        return String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            .split(whereSeparator: \.isNewline).map(String.init)
    }
    let author = try gitLines(["log", "-1", "--format=%an <%ae>"])
    expect(author == ["Selftest <selftest@example.invalid>"], "the clip was not committed with the global name and mail: \(author)")
    let tracked = try gitLines(["ls-files"])
    expect(tracked.contains("INDEX.md"), "INDEX.md not committed")
    expect(tracked.contains(".gitignore"), ".gitignore not committed")
    expect(tracked.contains("clips/\(postResult.folderName)/post.md"), "post.md not committed")
    expect(tracked.contains("clips/\(postResult.folderName)/meta.json"), "meta.json not committed")
    expect(tracked.contains("clips/\(postResult.folderName)/assets/vid-01-poster.jpg"), "video poster image not committed")
    expect(!tracked.contains(where: { $0.hasSuffix(".mp4") }), "video binary must be gitignored, not committed: \(tracked)")

    print("ok    x-clips: URL parsing, FxTwitter articles/posts/quotes/videos, magic-byte extensions, idempotent folders, manual fallback, INDEX.md and gitignore")
}
