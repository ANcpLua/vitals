import Foundation

/// One live tab recovered from a Chromium `SNSS` (`Session_*`) log.
public struct ChromiumTab: Equatable, Sendable {
    public let windowID: UInt32
    public let tabID: UInt32
    public let url: String
    public let title: String
    public let isSelectedInWindow: Bool
    public let isInActiveWindow: Bool
    public let lastActiveAt: Date?

    public var isActive: Bool { isSelectedInWindow && isInActiveWindow }

    public init(
        windowID: UInt32,
        tabID: UInt32,
        url: String,
        title: String,
        isSelectedInWindow: Bool = false,
        isInActiveWindow: Bool = false,
        lastActiveAt: Date? = nil
    ) {
        self.windowID = windowID
        self.tabID = tabID
        self.url = url
        self.title = title
        self.isSelectedInWindow = isSelectedInWindow
        self.isInActiveWindow = isInActiveWindow
        self.lastActiveAt = lastActiveAt
    }
}

/// Binary reader for Chromium `SNSS` (`Session_*`) session restore logs.
/// Reads open window/tab commands without Apple Events or Accessibility permissions.
public enum ChromiumSessionParser {
    private static let magic: [UInt8] = [0x53, 0x4E, 0x53, 0x53] // "SNSS"
    /// Seconds between Windows FILETIME / WebKit epoch (1601-01-01) and Unix epoch (1970-01-01).
    private static let windowsEpochDeltaSeconds: Double = 11_644_473_600

    private enum Command: UInt8 {
        case setTabWindow = 0
        case setTabIndexInWindow = 2
        case pruneNavigationsFromBack = 5
        case updateTabNavigation = 6
        case setSelectedNavigationIndex = 7
        case setSelectedTabInIndex = 8
        case pruneNavigationsFromFront = 11
        case tabClosed = 16
        case windowClosed = 17
        case setActiveWindow = 20
        case setLastActiveTime = 21
    }

    /// Returns `nil` when `data` does not start with a valid `SNSS` header.
    public static func parseTabs(_ data: Data) -> [ChromiumTab]? {
        let bytes = Array(data)
        guard bytes.count >= 8, Array(bytes[0..<4]) == magic else { return nil }
        let version = readUInt32(bytes, at: 4)
        guard (1...4).contains(version) else { return nil }

        var tabWindow: [UInt32: UInt32] = [:]
        var tabIndexInWindow: [UInt32: Int32] = [:]
        var selectedTabInWindow: [UInt32: Int32] = [:]
        var tabNavigations: [UInt32: [Int32: (url: String, title: String)]] = [:]
        var tabSelectedNavigation: [UInt32: Int32] = [:]
        var tabLastActive: [UInt32: Date] = [:]
        var closedTabs: Set<UInt32> = []
        var closedWindows: Set<UInt32> = []
        var activeWindow: UInt32?

        var pos = 8
        while pos + 2 <= bytes.count {
            let recordSize = Int(readUInt16(bytes, at: pos))
            pos += 2
            guard recordSize > 0, pos + recordSize <= bytes.count else { break }
            let commandByte = bytes[pos]
            let payloadStart = pos + 1
            let payloadLength = recordSize - 1
            pos += recordSize

            guard let command = Command(rawValue: commandByte) else { continue }
            switch command {
            case .setTabWindow where payloadLength >= 8:
                let windowID = readUInt32(bytes, at: payloadStart)
                let tabID = readUInt32(bytes, at: payloadStart + 4)
                tabWindow[tabID] = windowID
                closedTabs.remove(tabID)
                closedWindows.remove(windowID)

            case .setTabIndexInWindow where payloadLength >= 8:
                let tabID = readUInt32(bytes, at: payloadStart)
                let index = readInt32(bytes, at: payloadStart + 4)
                tabIndexInWindow[tabID] = index

            case .pruneNavigationsFromBack where payloadLength >= 8:
                let tabID = readUInt32(bytes, at: payloadStart)
                let index = readInt32(bytes, at: payloadStart + 4)
                if var navs = tabNavigations[tabID] {
                    navs = navs.filter { $0.key < index }
                    tabNavigations[tabID] = navs
                }

            case .pruneNavigationsFromFront where payloadLength >= 8:
                let tabID = readUInt32(bytes, at: payloadStart)
                let count = readInt32(bytes, at: payloadStart + 4)
                if count > 0, let navs = tabNavigations[tabID] {
                    var shifted: [Int32: (url: String, title: String)] = [:]
                    for (idx, value) in navs where idx >= count {
                        shifted[idx - count] = value
                    }
                    tabNavigations[tabID] = shifted
                    if let selected = tabSelectedNavigation[tabID] {
                        tabSelectedNavigation[tabID] = selected > count ? selected - count : 0
                    }
                }

            case .updateTabNavigation where payloadLength >= 16:
                parseUpdateTabNavigation(bytes, start: payloadStart, length: payloadLength, into: &tabNavigations)

            case .setSelectedNavigationIndex where payloadLength >= 8:
                let tabID = readUInt32(bytes, at: payloadStart)
                let index = readInt32(bytes, at: payloadStart + 4)
                tabSelectedNavigation[tabID] = index

            case .setSelectedTabInIndex where payloadLength >= 8:
                let windowID = readUInt32(bytes, at: payloadStart)
                let index = readInt32(bytes, at: payloadStart + 4)
                selectedTabInWindow[windowID] = index

            case .tabClosed where payloadLength >= 4:
                let tabID = readUInt32(bytes, at: payloadStart)
                closedTabs.insert(tabID)

            case .windowClosed where payloadLength >= 4:
                let windowID = readUInt32(bytes, at: payloadStart)
                closedWindows.insert(windowID)

            case .setActiveWindow where payloadLength >= 4:
                activeWindow = readUInt32(bytes, at: payloadStart)

            case .setLastActiveTime where payloadLength >= 16:
                let tabID = readUInt32(bytes, at: payloadStart)
                let micros = readInt64(bytes, at: payloadStart + 8)
                if let date = dateFromChromeMicros(micros) {
                    tabLastActive[tabID] = date
                }

            default:
                break
            }
        }

        var result: [ChromiumTab] = []
        for (tabID, navs) in tabNavigations {
            guard !navs.isEmpty, !closedTabs.contains(tabID) else { continue }
            let windowID = tabWindow[tabID] ?? 0
            if let assigned = tabWindow[tabID], closedWindows.contains(assigned) { continue }
            guard let maxKey = navs.keys.max() else { continue }
            let chosenIndex = tabSelectedNavigation[tabID] ?? maxKey
            guard let entry = navs[chosenIndex] ?? navs[maxKey] else { continue }
            let selected = tabWindow[tabID].flatMap { wid -> Bool? in
                guard let tabIdx = tabIndexInWindow[tabID], let selIdx = selectedTabInWindow[wid] else { return nil }
                return tabIdx == selIdx
            } ?? false
            let inActiveWindow = tabWindow[tabID].map { activeWindow == nil || activeWindow == $0 } ?? false
            result.append(ChromiumTab(
                windowID: windowID,
                tabID: tabID,
                url: entry.url,
                title: entry.title,
                isSelectedInWindow: selected,
                isInActiveWindow: inActiveWindow,
                lastActiveAt: tabLastActive[tabID]
            ))
        }
        return result.sorted { ($0.windowID, $0.tabID) < ($1.windowID, $1.tabID) }
    }

    private static func parseUpdateTabNavigation(
        _ bytes: [UInt8],
        start: Int,
        length: Int,
        into navigations: inout [UInt32: [Int32: (url: String, title: String)]]
    ) {
        let end = start + length
        // Leading UInt32 is Chromium Pickle payload size.
        var p = start + 4
        guard p + 12 <= end else { return }
        let tabID = readUInt32(bytes, at: p)
        let navIndex = readInt32(bytes, at: p + 4)
        let urlLength = Int(readUInt32(bytes, at: p + 8))
        p += 12
        guard urlLength >= 0, urlLength <= end - p else { return }
        let url = String(decoding: bytes[p..<(p + urlLength)], as: UTF8.self)
        let urlAligned = (urlLength + 3) & ~3
        guard urlAligned <= end - p else {
            navigations[tabID, default: [:]][navIndex] = (url, "")
            return
        }
        p += urlAligned
        var title = ""
        if p + 4 <= end {
            let charCount = Int(readUInt32(bytes, at: p))
            p += 4
            if charCount > 0, charCount <= (end - p) / 2 {
                let byteCount = charCount * 2
                var units: [UInt16] = []
                units.reserveCapacity(charCount)
                var offset = p
                while offset < p + byteCount {
                    units.append(readUInt16(bytes, at: offset))
                    offset += 2
                }
                title = String(decoding: units, as: UTF16.self)
            }
        }
        navigations[tabID, default: [:]][navIndex] = (url, title)
    }

    private static func dateFromChromeMicros(_ micros: Int64) -> Date? {
        guard micros > 0 else { return nil }
        let unix = Double(micros) / 1_000_000 - windowsEpochDeltaSeconds
        // Guard against zeroed or bogus timestamps outside 2000..2100.
        guard unix >= 946_684_800, unix <= 4_102_444_800 else { return nil }
        return Date(timeIntervalSince1970: unix)
    }

    private static func readUInt16(_ bytes: [UInt8], at offset: Int) -> UInt16 {
        UInt16(bytes[offset]) | (UInt16(bytes[offset + 1]) << 8)
    }

    private static func readUInt32(_ bytes: [UInt8], at offset: Int) -> UInt32 {
        UInt32(bytes[offset])
            | (UInt32(bytes[offset + 1]) << 8)
            | (UInt32(bytes[offset + 2]) << 16)
            | (UInt32(bytes[offset + 3]) << 24)
    }

    private static func readInt32(_ bytes: [UInt8], at offset: Int) -> Int32 {
        Int32(bitPattern: readUInt32(bytes, at: offset))
    }

    private static func readInt64(_ bytes: [UInt8], at offset: Int) -> Int64 {
        let low = UInt64(readUInt32(bytes, at: offset))
        let high = UInt64(readUInt32(bytes, at: offset + 4))
        return Int64(bitPattern: low | (high << 32))
    }
}
