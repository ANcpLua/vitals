import Foundation

// MARK: - URL Parsing

/// Canonical identity parsed from an X / Twitter status URL.
public struct XClipURL: Equatable, Sendable {
    public let handle: String?
    public let postID: String

    public init(handle: String?, postID: String) {
        self.handle = handle
        self.postID = postID
    }

    public var canonicalURL: String {
        "https://x.com/\(handle ?? "i")/status/\(postID)"
    }

    public var fxTwitterAPIURL: URL {
        URL(string: "https://api.fxtwitter.com/\(handle ?? "i")/status/\(postID)")!
    }

    private static let allowedHosts: Set<String> = [
        "x.com", "www.x.com", "mobile.x.com", "m.x.com",
        "twitter.com", "www.twitter.com", "mobile.twitter.com", "m.twitter.com",
        "fxtwitter.com", "www.fxtwitter.com",
        "vxtwitter.com", "www.vxtwitter.com",
        "fixupx.com", "www.fixupx.com",
        "fixvx.com", "www.fixvx.com"
    ]

    public static func parse(_ raw: String) -> XClipURL? {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("<"), trimmed.hasSuffix(">") {
            trimmed = String(trimmed.dropFirst().dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard !trimmed.isEmpty, !trimmed.contains(where: \.isWhitespace) else { return nil }
        if !trimmed.contains("://"),
           allowedHosts.contains(where: { trimmed.lowercased().hasPrefix($0 + "/") }) {
            trimmed = "https://" + trimmed
        }
        guard let components = URLComponents(string: trimmed),
              let scheme = components.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = components.host?.lowercased(),
              allowedHosts.contains(host) else {
            return nil
        }

        let parts = components.path.split(separator: "/").map(String.init)
        // Expected shapes:
        //   /<handle>/status/<id>[/photo/1 | /video/1 | ...]
        //   /<handle>/statuses/<id>
        //   /i/status/<id>
        //   /i/web/status/<id>
        guard parts.count >= 3 else { return nil }

        let handleCandidate: String?
        let idCandidate: String
        if parts[0].lowercased() == "i" {
            if parts.count >= 4, parts[1].lowercased() == "web", isStatusSegment(parts[2]) {
                handleCandidate = nil
                idCandidate = parts[3]
            } else if isStatusSegment(parts[1]) {
                handleCandidate = nil
                idCandidate = parts[2]
            } else {
                return nil
            }
        } else if isStatusSegment(parts[1]) {
            guard isValidHandle(parts[0]) else { return nil }
            handleCandidate = parts[0]
            idCandidate = parts[2]
        } else {
            return nil
        }

        guard isValidPostID(idCandidate) else { return nil }
        return XClipURL(handle: handleCandidate, postID: idCandidate)
    }

    /// Returns a clean canonical URL if the pasteboard text is an X/Twitter status URL.
    public static func extractFromPasteboard(_ pasteboardText: String?) -> String? {
        guard let pasteboardText, let parsed = parse(pasteboardText) else { return nil }
        return parsed.canonicalURL
    }

    private static func isStatusSegment(_ segment: String) -> Bool {
        let lower = segment.lowercased()
        return lower == "status" || lower == "statuses"
    }

    private static func isValidPostID(_ id: String) -> Bool {
        !id.isEmpty && id.count <= 30 && id.allSatisfy { $0.isASCII && $0.isNumber }
    }

    private static func isValidHandle(_ handle: String) -> Bool {
        !handle.isEmpty && handle.count <= 32 && handle.allSatisfy {
            $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_")
        }
    }
}

// MARK: - Media Extension & Asset Naming

/// Pure media extension resolution (magic bytes -> Content-Type -> URL query/path) and file naming.
public enum XClipAssetNaming {
    public static func inferExtension(data: Data?, contentType: String?, url: URL?, fallback: String = "bin") -> String {
        if let data, let magic = extensionFromMagicBytes(data) {
            return magic
        }
        if let contentType, let mime = extensionFromContentType(contentType) {
            return mime
        }
        if let url, let fromURL = extensionFromURL(url) {
            return fromURL
        }
        return fallback
    }

    public static func extensionFromMagicBytes(_ data: Data) -> String? {
        let bytes = Array(data.prefix(16))
        guard bytes.count >= 3 else { return nil }

        // PNG: 89 50 4E 47 0D 0A 1A 0A
        if bytes.count >= 8,
           bytes[0] == 0x89, bytes[1] == 0x50, bytes[2] == 0x4E, bytes[3] == 0x47,
           bytes[4] == 0x0D, bytes[5] == 0x0A, bytes[6] == 0x1A, bytes[7] == 0x0A {
            return "png"
        }
        // JPEG: FF D8 FF
        if bytes[0] == 0xFF, bytes[1] == 0xD8, bytes[2] == 0xFF {
            return "jpg"
        }
        // GIF: GIF87a / GIF89a
        if bytes.count >= 6,
           bytes[0] == 0x47, bytes[1] == 0x49, bytes[2] == 0x46, bytes[3] == 0x38 {
            return "gif"
        }
        // WebP: RIFF....WEBP
        if bytes.count >= 12,
           bytes[0] == 0x52, bytes[1] == 0x49, bytes[2] == 0x46, bytes[3] == 0x46,
           bytes[8] == 0x57, bytes[9] == 0x45, bytes[10] == 0x42, bytes[11] == 0x50 {
            return "webp"
        }
        // ISO Base Media File Format: ....ftyp<brand>
        if bytes.count >= 12,
           bytes[4] == 0x66, bytes[5] == 0x74, bytes[6] == 0x79, bytes[7] == 0x70 {
            let brand = String(decoding: bytes[8..<12], as: UTF8.self).lowercased()
            if brand == "avif" || brand == "avis" { return "avif" }
            if brand == "heic" || brand == "heix" || brand == "mif1" { return "heic" }
            if brand == "qt  " { return "mov" }
            return "mp4"
        }
        // EBML (WebM / Matroska): 1A 45 DF A3
        if bytes.count >= 4,
           bytes[0] == 0x1A, bytes[1] == 0x45, bytes[2] == 0xDF, bytes[3] == 0xA3 {
            return "webm"
        }
        return nil
    }

    public static func extensionFromContentType(_ header: String) -> String? {
        let mime = header.split(separator: ";").first?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased() ?? ""
        switch mime {
        case "image/jpeg", "image/jpg": return "jpg"
        case "image/png": return "png"
        case "image/webp": return "webp"
        case "image/gif": return "gif"
        case "image/avif": return "avif"
        case "image/heic": return "heic"
        case "video/mp4": return "mp4"
        case "video/quicktime": return "mov"
        case "video/webm": return "webm"
        case "video/x-matroska": return "mkv"
        default: return nil
        }
    }

    public static func extensionFromURL(_ url: URL) -> String? {
        if let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
           let format = components.queryItems?.first(where: { $0.name.lowercased() == "format" })?.value {
            if let normalized = normalizeExtension(format) { return normalized }
        }
        return normalizeExtension(url.pathExtension)
    }

    public static func normalizeExtension(_ raw: String) -> String? {
        let lower = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch lower {
        case "jpg", "jpeg": return "jpg"
        case "png", "webp", "gif", "avif", "heic", "mp4", "mov", "m4v", "webm", "mkv": return lower
        default: return nil
        }
    }

    public static func coverRelativePath(ext: String) -> String {
        "assets/cover.\(ext)"
    }

    public static func imageRelativePath(index: Int, ext: String) -> String {
        String(format: "assets/img-%02d.%@", index, ext)
    }

    public static func videoRelativePath(index: Int, ext: String) -> String {
        String(format: "assets/vid-%02d.%@", index, ext)
    }

    public static func videoPosterRelativePath(index: Int, ext: String) -> String {
        String(format: "assets/vid-%02d-poster.%@", index, ext)
    }

    /// Video file extensions ignored by git so binaries stay local without bloating the repo.
    public static let gitignoredVideoExtensions: Set<String> = ["mp4", "mov", "m4v", "webm", "mkv"]

    public static let repoGitignoreContent: String = """
    # Video binaries stay persistent locally on disk without bloating git or hitting GitHub limits.
    clips/**/assets/*.mp4
    clips/**/assets/*.mov
    clips/**/assets/*.m4v
    clips/**/assets/*.webm
    clips/**/assets/*.mkv
    .DS_Store
    """
}

// MARK: - FxTwitter JSON Wire Models

public struct FxTwitterResponse: Decodable, Sendable {
    public let code: Int
    public let message: String?
    public let tweet: FxTweet?
}

public struct FxAuthor: Decodable, Sendable {
    public let screenName: String
    public let name: String?
    public let url: String?
    public let id: String?

    enum CodingKeys: String, CodingKey {
        case screenName = "screen_name"
        case name, url, id
    }
}

public struct FxRawText: Decodable, Sendable {
    public let text: String
    public let facets: [FxTextFacet]?
}

public struct FxTextFacet: Decodable, Sendable {
    public let type: String
    public let indices: [Int]?
    public let original: String?
    public let replacement: String?
    public let display: String?
}

public struct FxMedia: Decodable, Sendable {
    public let photos: [FxPhoto]?
    public let videos: [FxVideo]?
}

public struct FxPhoto: Decodable, Sendable {
    public let id: String?
    public let url: String
    public let width: Int?
    public let height: Int?
    public let altText: String?
}

public struct FxVideoVariant: Decodable, Sendable {
    public let url: String
    public let bitrate: Int?
    public let contentType: String?

    enum CodingKeys: String, CodingKey {
        case url, bitrate
        case contentType = "content_type"
    }
}

public struct FxVideoFormat: Decodable, Sendable {
    public let url: String
    public let bitrate: Int?
    public let container: String?
    public let codec: String?
}

public struct FxVideo: Decodable, Sendable {
    public let id: String?
    public let url: String?
    public let thumbnailURL: String?
    public let duration: Double?
    public let width: Int?
    public let height: Int?
    public let format: String?
    public let type: String?
    public let variants: [FxVideoVariant]?
    public let formats: [FxVideoFormat]?

    enum CodingKeys: String, CodingKey {
        case id, url, duration, width, height, format, type, variants, formats
        case thumbnailURL = "thumbnail_url"
    }

    /// Selects the highest-bitrate direct MP4 URL if available; returns nil if only HLS/m3u8 exists.
    public var bestDirectMP4URL: URL? {
        var candidates: [(url: URL, bitrate: Int, priority: Int)] = []
        if let variants {
            for variant in variants where Self.isMP4(urlString: variant.url, contentType: variant.contentType, container: nil) {
                if let parsed = URL(string: variant.url) {
                    candidates.append((parsed, variant.bitrate ?? 0, 2))
                }
            }
        }
        if let formats {
            for item in formats where Self.isMP4(urlString: item.url, contentType: nil, container: item.container) {
                if let parsed = URL(string: item.url) {
                    candidates.append((parsed, item.bitrate ?? 0, 1))
                }
            }
        }
        if let url, Self.isMP4(urlString: url, contentType: format, container: nil), let parsed = URL(string: url) {
            // FxTwitter's top-level `url` is typically already the highest bitrate MP4.
            let maxBitrate = candidates.map(\.bitrate).max() ?? 0
            candidates.append((parsed, maxBitrate, 3))
        }
        return candidates.max { lhs, rhs in
            if lhs.bitrate != rhs.bitrate { return lhs.bitrate < rhs.bitrate }
            return lhs.priority < rhs.priority
        }?.url
    }

    /// Returns an HLS/m3u8 URL if present (used as fallback target for yt-dlp).
    public var hlsURL: URL? {
        if let variants,
           let m3u8 = variants.first(where: { $0.contentType?.lowercased().contains("mpegurl") == true || $0.url.contains(".m3u8") }),
           let parsed = URL(string: m3u8.url) {
            return parsed
        }
        if let formats,
           let m3u8 = formats.first(where: { $0.container?.lowercased() == "m3u8" || $0.url.contains(".m3u8") }),
           let parsed = URL(string: m3u8.url) {
            return parsed
        }
        if let url, url.contains(".m3u8") {
            return URL(string: url)
        }
        return nil
    }

    private static func isMP4(urlString: String, contentType: String?, container: String?) -> Bool {
        if let contentType, contentType.lowercased().contains("mp4") { return true }
        if let container, container.lowercased() == "mp4" { return true }
        if let parsed = URL(string: urlString), parsed.pathExtension.lowercased() == "mp4" { return true }
        return false
    }
}

public struct FxArticle: Decodable, Sendable {
    public let id: String?
    public let title: String
    public let previewText: String?
    public let createdAt: String?
    public let modifiedAt: String?
    public let coverMedia: FxArticleMedia?
    public let content: FxArticleContent?
    public let mediaEntities: [FxArticleMedia]?

    enum CodingKeys: String, CodingKey {
        case id, title, content
        case previewText = "preview_text"
        case createdAt = "created_at"
        case modifiedAt = "modified_at"
        case coverMedia = "cover_media"
        case mediaEntities = "media_entities"
    }
}

public struct FxArticleMedia: Decodable, Sendable {
    public let id: String?
    public let mediaId: String?
    public let mediaKey: String?
    public let mediaInfo: FxArticleMediaInfo?

    enum CodingKeys: String, CodingKey {
        case id
        case mediaId = "media_id"
        case mediaKey = "media_key"
        case mediaInfo = "media_info"
    }
}

public struct FxArticleMediaInfo: Decodable, Sendable {
    public let typename: String?
    public let originalImgURL: String?
    public let originalImgWidth: Int?
    public let originalImgHeight: Int?

    enum CodingKeys: String, CodingKey {
        case typename = "__typename"
        case originalImgURL = "original_img_url"
        case originalImgWidth = "original_img_width"
        case originalImgHeight = "original_img_height"
    }
}

public struct FxArticleContent: Decodable, Sendable {
    public let blocks: [FxArticleBlock]
    public let entityMap: FxArticleEntityMap

    enum CodingKeys: String, CodingKey {
        case blocks, entityMap
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        blocks = try container.decodeIfPresent([FxArticleBlock].self, forKey: .blocks) ?? []
        entityMap = try container.decodeIfPresent(FxArticleEntityMap.self, forKey: .entityMap) ?? FxArticleEntityMap(entries: [:])
    }
}

/// Decodes Draft.js `entityMap` whether encoded as a JSON array of `{key, value}` pairs
/// (FxTwitter's format as of 2026-12-19) or as a JSON object keyed by entity key.
public struct FxArticleEntityMap: Decodable, Sendable {
    public let entries: [String: FxArticleEntity]

    public init(entries: [String: FxArticleEntity]) {
        self.entries = entries
    }

    private struct Pair: Decodable {
        let key: String
        let value: FxArticleEntity

        enum CodingKeys: String, CodingKey { case key, value }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            if let stringKey = try? container.decode(String.self, forKey: .key) {
                key = stringKey
            } else {
                key = String(try container.decode(Int.self, forKey: .key))
            }
            value = try container.decode(FxArticleEntity.self, forKey: .value)
        }
    }

    public init(from decoder: Decoder) throws {
        let single = try decoder.singleValueContainer()
        if let pairs = try? single.decode([Pair].self) {
            var map: [String: FxArticleEntity] = [:]
            for pair in pairs { map[pair.key] = pair.value }
            entries = map
        } else if let dict = try? single.decode([String: FxArticleEntity].self) {
            entries = dict
        } else {
            entries = [:]
        }
    }
}

public struct FxArticleEntity: Decodable, Sendable {
    public let type: String
    public let mutability: String?
    public let data: FxArticleEntityData?
}

public struct FxArticleEntityData: Decodable, Sendable {
    public let url: String?
    public let markdown: String?
    public let tweetId: String?
    public let caption: String?
    public let mediaItems: [FxArticleEntityMediaItem]?
}

public struct FxArticleEntityMediaItem: Decodable, Sendable {
    public let mediaId: String?
    public let localMediaId: String?
    public let mediaCategory: String?
}

public struct FxArticleBlock: Decodable, Sendable {
    public let key: String?
    public let text: String
    public let type: String
    public let inlineStyleRanges: [FxInlineStyleRange]?
    public let entityRanges: [FxEntityRange]?
}

public struct FxInlineStyleRange: Decodable, Sendable {
    public let offset: Int
    public let length: Int
    public let style: String
}

public struct FxEntityRange: Decodable, Sendable {
    public let key: String
    public let offset: Int
    public let length: Int

    enum CodingKeys: String, CodingKey { case key, offset, length }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if let intKey = try? container.decode(Int.self, forKey: .key) {
            key = String(intKey)
        } else {
            key = try container.decode(String.self, forKey: .key)
        }
        offset = try container.decode(Int.self, forKey: .offset)
        length = try container.decode(Int.self, forKey: .length)
    }
}

public struct FxQuotedTweet: Decodable, Sendable {
    public let url: String?
    public let id: String
    public let text: String?
    public let author: FxAuthor
    public let createdAt: String?
    public let createdTimestamp: Double?
    public let article: FxArticle?

    enum CodingKeys: String, CodingKey {
        case url, id, text, author, article
        case createdAt = "created_at"
        case createdTimestamp = "created_timestamp"
    }
}

public struct FxTweet: Decodable, Sendable {
    public let url: String?
    public let id: String
    public let text: String?
    public let rawText: FxRawText?
    public let author: FxAuthor
    public let createdAt: String?
    public let createdTimestamp: Double?
    public let lang: String?
    public let isNoteTweet: Bool?
    public let likes: Int?
    public let retweets: Int?
    public let replies: Int?
    public let bookmarks: Int?
    public let quotes: Int?
    public let views: Int?
    public let replyingTo: String?
    public let replyingToStatus: String?
    public let media: FxMedia?
    public let article: FxArticle?
    public let quote: FxQuotedTweet?

    enum CodingKeys: String, CodingKey {
        case url, id, text, author, lang, likes, retweets, replies, bookmarks, quotes, views, media, article, quote
        case rawText = "raw_text"
        case createdAt = "created_at"
        case createdTimestamp = "created_timestamp"
        case isNoteTweet = "is_note_tweet"
        case replyingTo = "replying_to"
        case replyingToStatus = "replying_to_status"
    }
}

// MARK: - Normalized Clip Models & Download Plan

public enum XClipKind: String, Codable, Equatable, Sendable {
    case post
    case article
    case thread
}

public enum XClipAssetKind: String, Codable, Equatable, Sendable {
    case cover
    case image
    case video
    case videoPoster = "video_poster"
}

/// Planned download before bytes are fetched from remote servers.
public struct XClipDownloadItem: Equatable, Sendable {
    public let slotID: String
    public let kind: XClipAssetKind
    public let sequenceIndex: Int
    public let sourceURL: URL?
    public let hlsURL: URL?
    public let pageURL: URL?
    public let altText: String?
    public let durationSeconds: Double?

    public init(slotID: String, kind: XClipAssetKind, sequenceIndex: Int, sourceURL: URL?,
                hlsURL: URL? = nil, pageURL: URL? = nil, altText: String? = nil, durationSeconds: Double? = nil) {
        self.slotID = slotID
        self.kind = kind
        self.sequenceIndex = sequenceIndex
        self.sourceURL = sourceURL
        self.hlsURL = hlsURL
        self.pageURL = pageURL
        self.altText = altText
        self.durationSeconds = durationSeconds
    }
}

public struct XClipAssetRecord: Codable, Equatable, Sendable {
    public let slotID: String
    public let kind: XClipAssetKind
    public let relativePath: String
    public let sourceURL: String?
    public let altText: String?
    public let durationSeconds: Double?
    public let byteCount: Int?
    public let downloadedVia: String?
    public let error: String?

    public init(slotID: String, kind: XClipAssetKind, relativePath: String, sourceURL: String?,
                altText: String? = nil, durationSeconds: Double? = nil, byteCount: Int? = nil,
                downloadedVia: String? = nil, error: String? = nil) {
        self.slotID = slotID
        self.kind = kind
        self.relativePath = relativePath
        self.sourceURL = sourceURL
        self.altText = altText
        self.durationSeconds = durationSeconds
        self.byteCount = byteCount
        self.downloadedVia = downloadedVia
        self.error = error
    }
}

public struct XClipQuoteRecord: Codable, Equatable, Sendable {
    public let url: String
    public let postID: String
    public let authorHandle: String
    public let authorName: String?
    public let createdAt: String?
    public let title: String?
    public let text: String

    public init(url: String, postID: String, authorHandle: String, authorName: String?,
                createdAt: String?, title: String?, text: String) {
        self.url = url
        self.postID = postID
        self.authorHandle = authorHandle
        self.authorName = authorName
        self.createdAt = createdAt
        self.title = title
        self.text = text
    }
}

public struct XClipBlockRecord: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Equatable, Sendable {
        case paragraph
        case heading1
        case heading2
        case heading3
        case blockquote
        case unorderedList
        case orderedList
        case codeBlock
        case divider
        case media
        case rawMarkdown
    }

    public let kind: Kind
    public let text: String
    public let mediaSlotIDs: [String]?

    public init(kind: Kind, text: String, mediaSlotIDs: [String]? = nil) {
        self.kind = kind
        self.text = text
        self.mediaSlotIDs = mediaSlotIDs
    }
}

/// Normalized clip persisted to `meta.json` so `post.md` and `INDEX.md` can always be re-rendered locally.
public struct XClipMeta: Codable, Equatable, Sendable {
    public let schemaVersion: Int
    public let url: String
    public let postID: String
    public let authorHandle: String
    public let authorName: String
    public let createdAt: String?
    public let clippedAt: String
    public let kind: XClipKind
    public let title: String?
    public let summary: String
    public let bodyText: String
    public let articleBlocks: [XClipBlockRecord]?
    public let quotedPost: XClipQuoteRecord?
    public let tags: [String]
    public let note: String?
    public let source: String
    public let assets: [XClipAssetRecord]

    public init(schemaVersion: Int = 1, url: String, postID: String, authorHandle: String, authorName: String,
                createdAt: String?, clippedAt: String, kind: XClipKind, title: String?, summary: String,
                bodyText: String, articleBlocks: [XClipBlockRecord]? = nil, quotedPost: XClipQuoteRecord? = nil,
                tags: [String] = [], note: String? = nil, source: String = "fxtwitter",
                assets: [XClipAssetRecord] = []) {
        self.schemaVersion = schemaVersion
        self.url = url
        self.postID = postID
        self.authorHandle = authorHandle
        self.authorName = authorName
        self.createdAt = createdAt
        self.clippedAt = clippedAt
        self.kind = kind
        self.title = title
        self.summary = summary
        self.bodyText = bodyText
        self.articleBlocks = articleBlocks
        self.quotedPost = quotedPost
        self.tags = tags
        self.note = note
        self.source = source
        self.assets = assets
    }

    public var quotedURL: String? { quotedPost?.url }
}

/// Summary row for `INDEX.md` and the Vitals recent-clips list.
public struct XClipIndexEntry: Equatable, Sendable, Identifiable {
    public var id: String { postID }
    public let postID: String
    public let folderName: String
    public let date: String
    public let authorHandle: String
    public let kind: XClipKind
    public let summary: String
    public let clippedAt: String
    public let assetCount: Int

    public init(postID: String, folderName: String, date: String, authorHandle: String,
                kind: XClipKind, summary: String, clippedAt: String, assetCount: Int) {
        self.postID = postID
        self.folderName = folderName
        self.date = date
        self.authorHandle = authorHandle
        self.kind = kind
        self.summary = summary
        self.clippedAt = clippedAt
        self.assetCount = assetCount
    }
}

// MARK: - Normalization & Markdown Rendering

public enum XClipNormalizer {
    public struct Extraction: Sendable {
        public let meta: XClipMeta
        public let downloads: [XClipDownloadItem]
    }

    public static func decodeFxTwitter(_ data: Data) throws -> FxTweet {
        let response = try JSONDecoder().decode(FxTwitterResponse.self, from: data)
        guard response.code == 200, let tweet = response.tweet else {
            let reason = response.message ?? "HTTP/API code \(response.code)"
            throw NSError(domain: "XClip", code: response.code,
                          userInfo: [NSLocalizedDescriptionKey: "FxTwitter returned \(reason)."])
        }
        return tweet
    }

    /// Normalizes a decoded FxTwitter tweet into `XClipMeta` plus an ordered list of media downloads.
    public static func normalize(tweet: FxTweet, tags: [String] = [], note: String? = nil,
                                 now: Date = Date()) -> Extraction {
        let handle = tweet.author.screenName
        let authorName = tweet.author.name?.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedAuthorName = (authorName?.isEmpty == false) ? authorName! : handle
        let canonicalURL = "https://x.com/\(handle)/status/\(tweet.id)"
        let createdDate = parseCreatedDate(timestamp: tweet.createdTimestamp,
                                           articleISO: tweet.article?.createdAt,
                                           twitterDate: tweet.createdAt)
        let createdAtISO = createdDate.map(formatISO8601)
        let clippedAtISO = formatISO8601(now)
        let cleanTags = normalizeTags(tags)
        let cleanNote = normalizeNote(note)

        var downloads: [XClipDownloadItem] = []
        var imageCounter = 0
        var videoCounter = 0

        let kind: XClipKind
        let title: String?
        let bodyText: String
        let articleBlocks: [XClipBlockRecord]?

        if let article = tweet.article {
            kind = .article
            title = article.title.trimmingCharacters(in: .whitespacesAndNewlines)

            // 1. Cover image
            if let coverURLString = article.coverMedia?.mediaInfo?.originalImgURL,
               let coverURL = URL(string: coverURLString) {
                downloads.append(XClipDownloadItem(
                    slotID: "cover",
                    kind: .cover,
                    sequenceIndex: 0,
                    sourceURL: coverURL,
                    altText: "Cover"
                ))
            }

            // Index article media_entities by media_id.
            var mediaByID: [String: URL] = [:]
            var mediaOrder: [(id: String, url: URL)] = []
            for entity in article.mediaEntities ?? [] {
                if let mediaID = entity.mediaId,
                   let urlString = entity.mediaInfo?.originalImgURL,
                   let url = URL(string: urlString) {
                    mediaByID[mediaID] = url
                    mediaOrder.append((mediaID, url))
                }
            }

            var assignedSlotByMediaID: [String: String] = [:]
            func assignImageSlot(mediaID: String?, url: URL, caption: String?) -> String {
                if let mediaID, let existing = assignedSlotByMediaID[mediaID] {
                    return existing
                }
                imageCounter += 1
                let slotID = String(format: "img-%02d", imageCounter)
                if let mediaID { assignedSlotByMediaID[mediaID] = slotID }
                downloads.append(XClipDownloadItem(
                    slotID: slotID,
                    kind: .image,
                    sequenceIndex: imageCounter,
                    sourceURL: url,
                    altText: caption
                ))
                return slotID
            }

            // 2. Convert Draft.js blocks and collect inline media in reading order.
            var blocks: [XClipBlockRecord] = []
            let entityMap = article.content?.entityMap.entries ?? [:]
            for rawBlock in article.content?.blocks ?? [] {
                switch rawBlock.type {
                case "atomic":
                    guard let entityKey = rawBlock.entityRanges?.first?.key,
                          let entity = entityMap[entityKey] else { continue }
                    switch entity.type.uppercased() {
                    case "DIVIDER":
                        blocks.append(XClipBlockRecord(kind: .divider, text: "---"))
                    case "MEDIA":
                        var slots: [String] = []
                        for item in entity.data?.mediaItems ?? [] {
                            if let mediaID = item.mediaId, let url = mediaByID[mediaID] {
                                let slot = assignImageSlot(mediaID: mediaID, url: url, caption: entity.data?.caption)
                                slots.append(slot)
                            }
                        }
                        if !slots.isEmpty {
                            blocks.append(XClipBlockRecord(kind: .media, text: entity.data?.caption ?? "", mediaSlotIDs: slots))
                        }
                    case "IMAGE":
                        if let urlString = entity.data?.url, let url = URL(string: urlString) {
                            let slot = assignImageSlot(mediaID: nil, url: url, caption: entity.data?.caption)
                            blocks.append(XClipBlockRecord(kind: .media, text: entity.data?.caption ?? "", mediaSlotIDs: [slot]))
                        }
                    case "MARKDOWN":
                        if let md = entity.data?.markdown?.trimmingCharacters(in: .whitespacesAndNewlines), !md.isEmpty {
                            blocks.append(XClipBlockRecord(kind: .rawMarkdown, text: md))
                        }
                    case "TWEET":
                        if let tweetID = entity.data?.tweetId, !tweetID.isEmpty {
                            blocks.append(XClipBlockRecord(
                                kind: .paragraph,
                                text: "[Embedded post](https://x.com/i/status/\(tweetID))"
                            ))
                        }
                    default:
                        if let urlString = entity.data?.url, !urlString.isEmpty {
                            blocks.append(XClipBlockRecord(kind: .paragraph, text: urlString))
                        }
                    }
                case "header-one":
                    let heading = rawBlock.text.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !heading.isEmpty {
                        blocks.append(XClipBlockRecord(kind: .heading1, text: heading))
                    }
                case "header-two":
                    let heading = rawBlock.text.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !heading.isEmpty {
                        blocks.append(XClipBlockRecord(kind: .heading2, text: heading))
                    }
                case "header-three":
                    let heading = rawBlock.text.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !heading.isEmpty {
                        blocks.append(XClipBlockRecord(kind: .heading3, text: heading))
                    }
                case "blockquote":
                    let styled = applyDraftInlineFormatting(text: rawBlock.text, styles: rawBlock.inlineStyleRanges,
                                                            entityRanges: rawBlock.entityRanges, entityMap: entityMap)
                    blocks.append(XClipBlockRecord(kind: .blockquote, text: styled))
                case "unordered-list-item":
                    let styled = applyDraftInlineFormatting(text: rawBlock.text, styles: rawBlock.inlineStyleRanges,
                                                            entityRanges: rawBlock.entityRanges, entityMap: entityMap)
                    blocks.append(XClipBlockRecord(kind: .unorderedList, text: styled))
                case "ordered-list-item":
                    let styled = applyDraftInlineFormatting(text: rawBlock.text, styles: rawBlock.inlineStyleRanges,
                                                            entityRanges: rawBlock.entityRanges, entityMap: entityMap)
                    blocks.append(XClipBlockRecord(kind: .orderedList, text: styled))
                case "code-block":
                    blocks.append(XClipBlockRecord(kind: .codeBlock, text: rawBlock.text))
                default:
                    let styled = applyDraftInlineFormatting(text: rawBlock.text, styles: rawBlock.inlineStyleRanges,
                                                            entityRanges: rawBlock.entityRanges, entityMap: entityMap)
                    if !styled.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        blocks.append(XClipBlockRecord(kind: .paragraph, text: styled))
                    }
                }
            }

            // Append any media_entities not already referenced by an atomic block.
            for (mediaID, url) in mediaOrder where assignedSlotByMediaID[mediaID] == nil {
                let slot = assignImageSlot(mediaID: mediaID, url: url, caption: nil)
                blocks.append(XClipBlockRecord(kind: .media, text: "", mediaSlotIDs: [slot]))
            }

            articleBlocks = blocks
            bodyText = article.previewText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        } else {
            kind = .post
            title = nil
            articleBlocks = nil
            bodyText = formatPostText(tweet: tweet)

            for photo in tweet.media?.photos ?? [] {
                guard let url = URL(string: photo.url) else { continue }
                imageCounter += 1
                downloads.append(XClipDownloadItem(
                    slotID: String(format: "img-%02d", imageCounter),
                    kind: .image,
                    sequenceIndex: imageCounter,
                    sourceURL: url,
                    altText: photo.altText
                ))
            }

            for video in tweet.media?.videos ?? [] {
                videoCounter += 1
                let videoSlot = String(format: "vid-%02d", videoCounter)
                downloads.append(XClipDownloadItem(
                    slotID: videoSlot,
                    kind: .video,
                    sequenceIndex: videoCounter,
                    sourceURL: video.bestDirectMP4URL,
                    hlsURL: video.hlsURL,
                    pageURL: URL(string: canonicalURL),
                    altText: nil,
                    durationSeconds: video.duration
                ))
                if let thumbString = video.thumbnailURL, let thumbURL = URL(string: thumbString) {
                    downloads.append(XClipDownloadItem(
                        slotID: String(format: "vid-%02d-poster", videoCounter),
                        kind: .videoPoster,
                        sequenceIndex: videoCounter,
                        sourceURL: thumbURL,
                        altText: "Video \(videoCounter) poster"
                    ))
                }
            }
        }

        let quoted: XClipQuoteRecord? = tweet.quote.map { q in
            let qHandle = q.author.screenName
            let qURL = q.url ?? "https://x.com/\(qHandle)/status/\(q.id)"
            let qCreated = parseCreatedDate(timestamp: q.createdTimestamp,
                                            articleISO: q.article?.createdAt,
                                            twitterDate: q.createdAt).map(formatISO8601)
            let qTitle = q.article?.title.trimmingCharacters(in: .whitespacesAndNewlines)
            let qBody: String
            if let qArticle = q.article {
                qBody = qArticle.previewText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            } else {
                qBody = (q.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            }
            return XClipQuoteRecord(
                url: qURL,
                postID: q.id,
                authorHandle: qHandle,
                authorName: q.author.name,
                createdAt: qCreated,
                title: qTitle,
                text: qBody
            )
        }

        let summary = makeSummary(title: title, bodyText: bodyText, fallback: "@\(handle) status \(tweet.id)")
        let meta = XClipMeta(
            url: canonicalURL,
            postID: tweet.id,
            authorHandle: handle,
            authorName: resolvedAuthorName,
            createdAt: createdAtISO,
            clippedAt: clippedAtISO,
            kind: kind,
            title: title,
            summary: summary,
            bodyText: bodyText,
            articleBlocks: articleBlocks,
            quotedPost: quoted,
            tags: cleanTags,
            note: cleanNote,
            source: "fxtwitter",
            assets: []
        )
        return Extraction(meta: meta, downloads: downloads)
    }

    /// Creates a manual-fallback `XClipMeta` when X hard-locks a post behind a login wall.
    public static func makeManualClip(parsedURL: XClipURL, authorHandleOverride: String? = nil,
                                      authorNameOverride: String? = nil, title: String? = nil,
                                      pastedText: String, tags: [String] = [], note: String? = nil,
                                      now: Date = Date()) -> XClipMeta {
        let trimmedHandle = authorHandleOverride?.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "@"))
        let handle = (trimmedHandle?.isEmpty == false ? trimmedHandle! : nil) ?? parsedURL.handle ?? "unknown"
        let trimmedName = authorNameOverride?.trimmingCharacters(in: .whitespacesAndNewlines)
        let authorName = (trimmedName?.isEmpty == false) ? trimmedName! : handle
        let trimmedTitle = title?.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedTitle = (trimmedTitle?.isEmpty == false) ? trimmedTitle : nil
        let body = pastedText.trimmingCharacters(in: .whitespacesAndNewlines)
        let canonical = "https://x.com/\(handle)/status/\(parsedURL.postID)"
        let clippedAt = formatISO8601(now)
        let summary = makeSummary(title: resolvedTitle, bodyText: body, fallback: "@\(handle) status \(parsedURL.postID)")

        return XClipMeta(
            url: canonical,
            postID: parsedURL.postID,
            authorHandle: handle,
            authorName: authorName,
            createdAt: nil,
            clippedAt: clippedAt,
            kind: .post,
            title: resolvedTitle,
            summary: summary,
            bodyText: body,
            articleBlocks: nil,
            quotedPost: nil,
            tags: normalizeTags(tags),
            note: normalizeNote(note),
            source: "manual",
            assets: []
        )
    }

    // MARK: - Folder Naming & Idempotency

    /// Computes `<YYYY-MM-DD>-<sanitized_handle>-<post_id>`.
    public static func defaultFolderName(meta: XClipMeta) -> String {
        let datePrefix = dateDayPrefix(meta.createdAt) ?? dateDayPrefix(meta.clippedAt) ?? "0000-00-00"
        let handleSlug = sanitizeHandle(meta.authorHandle)
        return "\(datePrefix)-\(handleSlug)-\(meta.postID)"
    }

    /// Reuses an existing folder ending with `-\(postID)` so re-clipping updates in place rather than duplicating.
    public static func resolveFolderName(meta: XClipMeta, existingFolders: [String]) -> String {
        let suffix = "-\(meta.postID)"
        if let existing = existingFolders.sorted().first(where: { $0.hasSuffix(suffix) }) {
            return existing
        }
        return defaultFolderName(meta: meta)
    }

    public static func sanitizeHandle(_ handle: String) -> String {
        let cleaned = handle.lowercased().filter { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == "-") }
        return cleaned.isEmpty ? "unknown" : cleaned
    }

    public static func dateDayPrefix(_ iso: String?) -> String? {
        guard let iso, iso.count >= 10 else { return nil }
        let prefix = String(iso.prefix(10))
        let parts = prefix.split(separator: "-")
        guard parts.count == 3, parts[0].count == 4, parts[1].count == 2, parts[2].count == 2,
              prefix.allSatisfy({ $0 == "-" || ($0.isASCII && $0.isNumber) }) else { return nil }
        return prefix
    }

    // MARK: - Markdown & Index Rendering

    public static func renderPostMarkdown(meta: XClipMeta) -> String {
        var lines: [String] = []
        lines.append("---")
        lines.append("url: \(yamlString(meta.url))")
        lines.append("post_id: \(yamlString(meta.postID))")
        lines.append("author_handle: \(yamlString(meta.authorHandle))")
        lines.append("author_name: \(yamlString(meta.authorName))")
        if let createdAt = meta.createdAt {
            lines.append("created_at: \(yamlString(createdAt))")
        } else {
            lines.append("created_at: null")
        }
        lines.append("clipped_at: \(yamlString(meta.clippedAt))")
        lines.append("kind: \(meta.kind.rawValue)")
        if let quotedURL = meta.quotedURL {
            lines.append("quoted_url: \(yamlString(quotedURL))")
        } else {
            lines.append("quoted_url: null")
        }
        if meta.tags.isEmpty {
            lines.append("tags: []")
        } else {
            lines.append("tags:")
            for tag in meta.tags {
                lines.append("  - \(yamlString(tag))")
            }
        }
        if let note = meta.note, !note.isEmpty {
            lines.append("note: \(yamlString(note))")
        }
        let successfulAssets = meta.assets.filter { $0.error == nil && !$0.relativePath.isEmpty }
        if successfulAssets.isEmpty {
            lines.append("assets: []")
        } else {
            lines.append("assets:")
            for asset in successfulAssets {
                lines.append("  - \(yamlString(asset.relativePath))")
            }
        }
        lines.append("---")
        lines.append("")

        let assetsBySlot = Dictionary(uniqueKeysWithValues: meta.assets.map { ($0.slotID, $0) })

        if meta.kind == .article {
            let heading = meta.title ?? "@\(meta.authorHandle)"
            lines.append("# \(heading)")
            lines.append("")
            lines.append("By **\(meta.authorName)** (@\(meta.authorHandle)) · [Original post](\(meta.url))")
            if let note = meta.note, !note.isEmpty {
                lines.append("")
                lines.append("> **Note:** \(note)")
            }
            if let cover = assetsBySlot["cover"], cover.error == nil {
                lines.append("")
                lines.append("![Cover](./\(cover.relativePath))")
            }
            if let blocks = meta.articleBlocks, !blocks.isEmpty {
                lines.append("")
                lines.append(renderArticleBlocks(blocks, assetsBySlot: assetsBySlot))
            } else if !meta.bodyText.isEmpty {
                lines.append("")
                lines.append(meta.bodyText)
            }
        } else {
            if let title = meta.title, !title.isEmpty {
                lines.append("# \(title)")
                lines.append("")
                lines.append("By **\(meta.authorName)** (@\(meta.authorHandle)) · [Original post](\(meta.url))")
            } else {
                lines.append("# \(meta.authorName) (@\(meta.authorHandle))")
                lines.append("")
                lines.append("[Original post](\(meta.url))")
            }
            if let note = meta.note, !note.isEmpty {
                lines.append("")
                lines.append("> **Note:** \(note)")
            }
            if !meta.bodyText.isEmpty {
                lines.append("")
                lines.append(meta.bodyText)
            }

            let mediaLines = renderPostMediaSection(assets: meta.assets, assetsBySlot: assetsBySlot)
            if !mediaLines.isEmpty {
                lines.append("")
                lines.append("## Media")
                lines.append("")
                lines.append(contentsOf: mediaLines)
            }
        }

        if let quote = meta.quotedPost {
            lines.append("")
            lines.append("## Quoted Post")
            lines.append("")
            let authorLine: String
            if let name = quote.authorName, !name.isEmpty, name != quote.authorHandle {
                authorLine = "**\(name)** (@\(quote.authorHandle))"
            } else {
                authorLine = "**@\(quote.authorHandle)**"
            }
            let dateSuffix = dateDayPrefix(quote.createdAt).map { " · \($0)" } ?? ""
            lines.append("> \(authorLine)\(dateSuffix) · [Original](\(quote.url))")
            if let qTitle = quote.title, !qTitle.isEmpty {
                lines.append(">")
                lines.append("> **\(qTitle)**")
            }
            if !quote.text.isEmpty {
                lines.append(">")
                for quoteLine in quote.text.split(separator: "\n", omittingEmptySubsequences: false) {
                    lines.append(quoteLine.isEmpty ? ">" : "> \(quoteLine)")
                }
            }
        }

        return lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines) + "\n"
    }

    public static func renderIndexMarkdown(entries: [XClipIndexEntry]) -> String {
        let sorted = entries.sorted { lhs, rhs in
            if lhs.date != rhs.date { return lhs.date > rhs.date }
            if lhs.clippedAt != rhs.clippedAt { return lhs.clippedAt > rhs.clippedAt }
            return lhs.postID > rhs.postID
        }
        var lines: [String] = [
            "# X Clips Index",
            "",
            "| Date | Handle | Post ID | Kind | Title / Summary | Path |",
            "| --- | --- | --- | --- | --- | --- |"
        ]
        for entry in sorted {
            let safeSummary = escapeTableCell(entry.summary)
            let safeHandle = escapeTableCell("@\(entry.authorHandle)")
            let relPath = "clips/\(entry.folderName)/post.md"
            lines.append("| \(entry.date) | \(safeHandle) | `\(entry.postID)` | \(entry.kind.rawValue) | \(safeSummary) | [post.md](\(relPath)) |")
        }
        return lines.joined(separator: "\n") + "\n"
    }

    public static func indexEntry(meta: XClipMeta, folderName: String) -> XClipIndexEntry {
        let day = dateDayPrefix(meta.createdAt) ?? dateDayPrefix(meta.clippedAt) ?? "0000-00-00"
        let validAssets = meta.assets.filter { $0.error == nil }.count
        return XClipIndexEntry(
            postID: meta.postID,
            folderName: folderName,
            date: day,
            authorHandle: meta.authorHandle,
            kind: meta.kind,
            summary: meta.summary,
            clippedAt: meta.clippedAt,
            assetCount: validAssets
        )
    }

    // MARK: - Internal Formatting Helpers

    private static func renderArticleBlocks(_ blocks: [XClipBlockRecord],
                                            assetsBySlot: [String: XClipAssetRecord]) -> String {
        var chunks: [String] = []
        var index = 0
        while index < blocks.count {
            let block = blocks[index]
            switch block.kind {
            case .heading1:
                chunks.append("## \(block.text)")
                index += 1
            case .heading2:
                chunks.append("### \(block.text)")
                index += 1
            case .heading3:
                chunks.append("#### \(block.text)")
                index += 1
            case .divider:
                chunks.append("---")
                index += 1
            case .rawMarkdown:
                chunks.append(block.text)
                index += 1
            case .blockquote:
                let quoted = block.text
                    .split(separator: "\n", omittingEmptySubsequences: false)
                    .map { $0.isEmpty ? ">" : "> \($0)" }
                    .joined(separator: "\n")
                chunks.append(quoted)
                index += 1
            case .unorderedList:
                var listLines: [String] = []
                while index < blocks.count, blocks[index].kind == .unorderedList {
                    listLines.append("- \(blocks[index].text)")
                    index += 1
                }
                chunks.append(listLines.joined(separator: "\n"))
            case .orderedList:
                var listLines: [String] = []
                var number = 1
                while index < blocks.count, blocks[index].kind == .orderedList {
                    listLines.append("\(number). \(blocks[index].text)")
                    number += 1
                    index += 1
                }
                chunks.append(listLines.joined(separator: "\n"))
            case .codeBlock:
                var codeLines: [String] = []
                while index < blocks.count, blocks[index].kind == .codeBlock {
                    codeLines.append(blocks[index].text)
                    index += 1
                }
                chunks.append("```\n\(codeLines.joined(separator: "\n"))\n```")
            case .media:
                var mediaChunks: [String] = []
                for slotID in block.mediaSlotIDs ?? [] {
                    if let asset = assetsBySlot[slotID], asset.error == nil {
                        let alt = sanitizedAltText(asset.altText ?? (block.text.isEmpty ? slotID : block.text))
                        mediaChunks.append("![\(alt)](./\(asset.relativePath))")
                    } else if let asset = assetsBySlot[slotID], let sourceURL = asset.sourceURL {
                        mediaChunks.append("<!-- asset download failed (\(asset.error ?? "unknown")): \(sourceURL) -->")
                    }
                }
                if !mediaChunks.isEmpty {
                    chunks.append(mediaChunks.joined(separator: "\n\n"))
                }
                index += 1
            case .paragraph:
                chunks.append(block.text)
                index += 1
            }
        }
        return chunks.joined(separator: "\n\n")
    }

    private static func renderPostMediaSection(assets: [XClipAssetRecord],
                                               assetsBySlot: [String: XClipAssetRecord]) -> [String] {
        var output: [String] = []
        for asset in assets {
            switch asset.kind {
            case .cover:
                if asset.error == nil {
                    output.append("![Cover](./\(asset.relativePath))")
                }
            case .image:
                if asset.error == nil {
                    let alt = sanitizedAltText(asset.altText ?? asset.slotID)
                    output.append("![\(alt)](./\(asset.relativePath))")
                } else if let sourceURL = asset.sourceURL {
                    output.append("- Image unavailable locally (\(asset.error ?? "error")): \(sourceURL)")
                }
            case .video:
                let posterSlot = "\(asset.slotID)-poster"
                let poster = assetsBySlot[posterSlot]
                let durationText = asset.durationSeconds.map { String(format: "%.0fs, ", $0) } ?? ""
                if asset.error == nil {
                    if let poster, poster.error == nil {
                        output.append("[![\(sanitizedAltText(poster.altText ?? "Video poster"))](./\(poster.relativePath))](./\(asset.relativePath))")
                    }
                    output.append("- Video (\(durationText)local asset, gitignored): [`./\(asset.relativePath)`](./\(asset.relativePath))")
                } else {
                    if let poster, poster.error == nil {
                        output.append("![\(sanitizedAltText(poster.altText ?? "Video poster"))](./\(poster.relativePath))")
                    }
                    let fallback = asset.sourceURL ?? "no direct URL"
                    output.append("- Video download failed (\(asset.error ?? "error")): \(fallback)")
                }
            case .videoPoster:
                // Rendered together with its video above; only emit standalone if no parent video exists.
                let parentSlot = asset.slotID.replacingOccurrences(of: "-poster", with: "")
                if assetsBySlot[parentSlot] == nil, asset.error == nil {
                    output.append("![\(sanitizedAltText(asset.altText ?? "Video poster"))](./\(asset.relativePath))")
                }
            }
        }
        return output
    }

    private static func formatPostText(tweet: FxTweet) -> String {
        var text = (tweet.text ?? tweet.rawText?.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard let raw = tweet.rawText, let facets = raw.facets, !facets.isEmpty else {
            return text
        }
        // Only apply inline style facets when raw_text.text matches tweet.text verbatim, so note-tweet
        // index mismatches (such as truncated media facets) can never corrupt sentences.
        let trimmedRaw = raw.text.trimmingCharacters(in: .whitespacesAndNewlines)
        if text == trimmedRaw {
            let leadingTrimUTF16 = raw.text.utf16.count - raw.text.drop(while: \.isWhitespace).utf16.count
            let styleSpans: [InlineSpan] = facets.compactMap { facet in
                guard let indices = facet.indices, indices.count == 2 else { return nil }
                let start = indices[0] - leadingTrimUTF16
                let end = indices[1] - leadingTrimUTF16
                guard start >= 0, end > start else { return nil }
                switch facet.type.lowercased() {
                case "bold": return InlineSpan(start: start, end: end, kind: .bold)
                case "italic": return InlineSpan(start: start, end: end, kind: .italic)
                default: return nil
                }
            }
            if !styleSpans.isEmpty {
                text = applyInlineSpans(text: text, spans: styleSpans)
            }
        }
        // Expand any remaining t.co URL facets not already expanded by FxTwitter.
        for facet in facets where facet.type.lowercased() == "url" {
            if let original = facet.original, let replacement = facet.replacement,
               !original.isEmpty, !replacement.isEmpty, text.contains(original) {
                text = text.replacingOccurrences(of: original, with: replacement)
            }
        }
        return text
    }

    private struct InlineSpan {
        enum Kind {
            case link(String)
            case code
            case bold
            case italic
            case strikethrough

            var priority: Int {
                switch self {
                case .link: return 5
                case .code: return 4
                case .bold: return 3
                case .italic: return 2
                case .strikethrough: return 1
                }
            }
        }
        let start: Int
        let end: Int
        let kind: Kind
    }

    private static func applyDraftInlineFormatting(text: String, styles: [FxInlineStyleRange]?,
                                                   entityRanges: [FxEntityRange]?,
                                                   entityMap: [String: FxArticleEntity]) -> String {
        var spans: [InlineSpan] = []
        for style in styles ?? [] where style.length > 0 {
            let start = style.offset
            let end = style.offset + style.length
            switch style.style.lowercased() {
            case "bold": spans.append(InlineSpan(start: start, end: end, kind: .bold))
            case "italic": spans.append(InlineSpan(start: start, end: end, kind: .italic))
            case "code": spans.append(InlineSpan(start: start, end: end, kind: .code))
            case "strikethrough": spans.append(InlineSpan(start: start, end: end, kind: .strikethrough))
            default: break
            }
        }
        for range in entityRanges ?? [] where range.length > 0 {
            guard let entity = entityMap[range.key],
                  entity.type.uppercased() == "LINK",
                  let url = entity.data?.url, !url.isEmpty else { continue }
            spans.append(InlineSpan(start: range.offset, end: range.offset + range.length, kind: .link(url)))
        }
        return applyInlineSpans(text: text, spans: spans)
    }

    /// Applies non-overlapping UTF-16 inline spans from right to left, keeping outer whitespace
    /// outside emphasis markers so CommonMark parses `**Do this:** ` instead of `**Do this: **`.
    private static func applyInlineSpans(text: String, spans: [InlineSpan]) -> String {
        guard !spans.isEmpty else { return text }
        let utf16Count = text.utf16.count
        let clamped = spans
            .map { InlineSpan(start: max(0, min(utf16Count, $0.start)),
                              end: max(0, min(utf16Count, $0.end)),
                              kind: $0.kind) }
            .filter { $0.end > $0.start }
            .sorted { lhs, rhs in
                if lhs.start != rhs.start { return lhs.start < rhs.start }
                if lhs.kind.priority != rhs.kind.priority { return lhs.kind.priority > rhs.kind.priority }
                return lhs.end > rhs.end
            }

        // Keep non-overlapping spans (preferring earlier/outer spans if overlaps occur).
        var nonOverlapping: [InlineSpan] = []
        var cursor = 0
        for span in clamped {
            if span.start >= cursor {
                nonOverlapping.append(span)
                cursor = span.end
            }
        }

        var result = text
        for span in nonOverlapping.reversed() {
            let utf16 = result.utf16
            guard let rawStart = utf16.index(utf16.startIndex, offsetBy: span.start, limitedBy: utf16.endIndex),
                  let rawEnd = utf16.index(utf16.startIndex, offsetBy: span.end, limitedBy: utf16.endIndex),
                  let startIdx = rawStart.samePosition(in: result),
                  let endIdx = rawEnd.samePosition(in: result),
                  startIdx < endIdx else { continue }

            let slice = String(result[startIdx..<endIdx])
            let leadingSpaces = String(slice.prefix(while: \.isWhitespace))
            let afterLeading = slice.dropFirst(leadingSpaces.count)
            let trailingSpaces = String(afterLeading.reversed().prefix(while: \.isWhitespace).reversed())
            let core = String(afterLeading.dropLast(trailingSpaces.count))
            guard !core.isEmpty else { continue }

            let wrapped: String
            switch span.kind {
            case .bold: wrapped = "**\(core)**"
            case .italic: wrapped = "*\(core)*"
            case .code: wrapped = "`\(core)`"
            case .strikethrough: wrapped = "~~\(core)~~"
            case let .link(url): wrapped = "[\(core)](\(url))"
            }
            result.replaceSubrange(startIdx..<endIdx, with: leadingSpaces + wrapped + trailingSpaces)
        }
        return result
    }

    public static func normalizeTags(_ raw: [String]) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for item in raw {
            let clean = item
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .trimmingCharacters(in: CharacterSet(charactersIn: "#"))
            guard !clean.isEmpty else { continue }
            let key = clean.lowercased()
            if seen.insert(key).inserted { result.append(clean) }
        }
        return result
    }

    public static func parseTagInput(_ input: String) -> [String] {
        let parts = input.split { $0 == "," || $0 == ";" || $0.isWhitespace }.map(String.init)
        return normalizeTags(parts)
    }

    private static func normalizeNote(_ note: String?) -> String? {
        guard let trimmed = note?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }

    private static func makeSummary(title: String?, bodyText: String, fallback: String) -> String {
        let source: String
        if let title, !title.isEmpty {
            source = title
        } else if !bodyText.isEmpty {
            source = bodyText.split(whereSeparator: \.isNewline).first.map(String.init) ?? bodyText
        } else {
            source = fallback
        }
        let collapsed = source.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        if collapsed.count <= 120 { return collapsed }
        return String(collapsed.prefix(117)) + "..."
    }

    private static func parseCreatedDate(timestamp: Double?, articleISO: String?, twitterDate: String?) -> Date? {
        if let timestamp, timestamp > 0 {
            return Date(timeIntervalSince1970: timestamp)
        }
        if let articleISO {
            let iso = ISO8601DateFormatter()
            iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let date = iso.date(from: articleISO) { return date }
            iso.formatOptions = [.withInternetDateTime]
            if let date = iso.date(from: articleISO) { return date }
        }
        if let twitterDate {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = TimeZone(secondsFromGMT: 0)
            formatter.dateFormat = "EEE MMM dd HH:mm:ss Z yyyy"
            if let date = formatter.date(from: twitterDate) { return date }
        }
        return nil
    }

    public static func formatISO8601(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.string(from: date)
    }

    private static func yamlString(_ value: String) -> String {
        let escaped = value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\n", with: "\\n")
            .replacingOccurrences(of: "\r", with: "\\r")
            .replacingOccurrences(of: "\t", with: "\\t")
        return "\"\(escaped)\""
    }

    private static func escapeTableCell(_ value: String) -> String {
        value
            .replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "|", with: "\\|")
    }

    private static func sanitizedAltText(_ value: String) -> String {
        value
            .replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "[", with: "(")
            .replacingOccurrences(of: "]", with: ")")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
