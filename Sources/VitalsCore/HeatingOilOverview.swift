import Foundation

public struct HeatingOilOverview: Decodable, Sendable {
    public struct Rejection: Decodable, Sendable {
        public let title: String?
        public let reason: String
    }

    public let schedulerRunning: Bool
    public let lastSuccessfulWillhabenCycleAt: Date?
    public let alertsSentToday: Int
    public let reservedSeenToday: Int
    public let rejectedLast24Hours: [Rejection]?
    private let rejectedCountLast24Hours: Int?
    public var rejectionCount: Int { rejectedCountLast24Hours ?? rejectedLast24Hours?.count ?? 0 }

    public static func decode(_ data: Data) throws -> Self {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        decoder.dateDecodingStrategy = .custom { value in
            let container = try value.singleValueContainer()
            let text = try container.decode(String.self)
            if let date = try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(text) { return date }
            if let date = try? Date.ISO8601FormatStyle().parse(text) { return date }
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Invalid run time")
        }
        let result = try decoder.decode(Self.self, from: data)
        // Older monitors return the complete list even when asked for just the count.
        guard result.rejectionCount >= 0, result.rejectedCountLast24Hours != nil || result.rejectedLast24Hours != nil else {
            throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "Missing rejection count"))
        }
        return result
    }
}

public enum HeatingOilReading<Value: Sendable>: Sendable {
    case ready(Value)
    case unreachable
    case unavailable
}
