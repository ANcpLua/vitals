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
    public let rejectedLast24Hours: [Rejection]

    public static func decode(_ data: Data) throws -> Self {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        decoder.dateDecodingStrategy = .custom { value in
            let container = try value.singleValueContainer()
            let text = try container.decode(String.self)
            let format = ISO8601DateFormatter()
            format.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let date = format.date(from: text) { return date }
            format.formatOptions = [.withInternetDateTime]
            if let date = format.date(from: text) { return date }
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Invalid run time")
        }
        return try decoder.decode(Self.self, from: data)
    }
}

public enum HeatingOilReading: Sendable {
    case ready(HeatingOilOverview)
    case unreachable
    case unavailable
}
