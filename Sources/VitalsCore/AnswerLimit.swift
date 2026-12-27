import Foundation

/// How much one command prints for an agent, unless it asks with `--unlimited`: what is printed goes into
/// its context. Alexander named 10 to 20 mails and about 30k on 2026-12-27; the relay's `ANSWER_ROWS` and
/// `ANSWER_BYTES` hold the same for web chats.
public enum AnswerLimit {
    public static let rows = 20
    public static let bytes = 30_000

    /// How many of `values` fit, from the first on. The first always does.
    public static func fit(_ values: [some Encodable], rows: Int = .max) -> Int {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = .withoutEscapingSlashes
        var used = 0
        for (index, value) in values.enumerated() {
            used += (try? encoder.encode(value).count) ?? 0
            if index > 0, index >= rows || used > bytes { return index }
        }
        return values.count
    }
}

extension ChecklistView {
    /// The list with the items that fit: open ones stay before done ones, and of the done ones the newest.
    /// Items keep their order.
    public func limited() -> (view: ChecklistView, openLeft: Int, doneLeft: Int) {
        let order = items.indices.filter { !items[$0].done } + items.indices.reversed().filter { items[$0].done }
        let left = Set(order.dropFirst(AnswerLimit.fit(order.map { items[$0] })))
        var view = self
        view.items = items.indices.filter { !left.contains($0) }.map { items[$0] }
        let done = left.count(where: { items[$0].done })
        return (view, left.count - done, done)
    }
}
