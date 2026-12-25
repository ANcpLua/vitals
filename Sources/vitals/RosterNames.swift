import Foundation
import SQLite3

/// Tells a change of names in agent-mail's store from the turns that change it all day.
///
/// A new name has to be on the board within 3 seconds (Alexander, 2026-12-24). Asking agent-mail for
/// the roster starts a program and took 0.14 s of CPU, and working agents write to the store every
/// few seconds. So a change of the roster is answered with one small query here, and agent-mail is asked
/// soon only when a name came, went or changed.
@MainActor
final class RosterNames {
    private let store: URL
    private var last: [String]?
    private var checking = false
    private var again = false

    init(store: URL) { self.store = store }

    /// - Parameter answer: True when the names differ from the last check, or when nothing was read before.
    func check(_ answer: @escaping @MainActor (Bool) -> Void) {
        guard !checking else { again = true; return }
        checking = true
        Task {
            let names = await Task.detached(priority: .userInitiated) { [store] in Self.read(store) }.value
            checking = false
            // A store that cannot be read says nothing about names; the ordinary pace goes on.
            let changed = names.map { $0 != last } ?? false
            if let names { last = names }
            answer(changed)
            if again { again = false; check(answer) }
        }
    }

    func forget() { last = nil }

    /// Whether agent-mail has a session as signed in right now. Nil when its store cannot be read.
    nonisolated static func isSignedIn(_ session: String, in store: URL) -> Bool? {
        var connection: OpaquePointer?
        defer { sqlite3_close(connection) }
        guard sqlite3_open_v2(store.path, &connection, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else { return nil }
        sqlite3_busy_timeout(connection, 250)
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        guard sqlite3_prepare_v2(connection, "SELECT 1 FROM peers WHERE lower(id)=? AND signed_out=0", -1, &statement, nil) == SQLITE_OK else { return nil }
        sqlite3_bind_text(statement, 1, "claude:" + session.lowercased(), -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
        switch sqlite3_step(statement) {
        case SQLITE_ROW: return true
        case SQLITE_DONE: return false
        default: return nil
        }
    }

    /// Who is signed in under which name, who has which number and role, and who signed out: nothing that a turn
    /// changes.
    nonisolated static func read(_ store: URL) -> [String]? {
        var connection: OpaquePointer?
        defer { sqlite3_close(connection) }
        guard sqlite3_open_v2(store.path, &connection, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else { return nil }
        sqlite3_busy_timeout(connection, 250)
        func column(_ query: String) -> [String]? {
            var statement: OpaquePointer?
            defer { sqlite3_finalize(statement) }
            guard sqlite3_prepare_v2(connection, query, -1, &statement, nil) == SQLITE_OK else { return nil }
            var rows: [String] = []
            while true {
                switch sqlite3_step(statement) {
                case SQLITE_ROW: rows.append(sqlite3_column_text(statement, 0).map { String(cString: $0) } ?? "")
                case SQLITE_DONE: return rows
                default: return nil
                }
            }
        }
        // Stores from before agent-mail knew addresses or sign-outs lack the later columns.
        let columns = ["id || char(31) || name || char(31) || address || char(31) || (signed_out>0)",
                       "id || char(31) || name || char(31) || address", "id || char(31) || name"]
        for query in columns {
            guard let peers = column("SELECT \(query) FROM peers ORDER BY id") else { continue }
            // Since 2026-12-24: `local-46` becomes `localOrchestrator-46` here or gets another orderer, and no row of
            // `peers` changes with it. A subagent (`session/agent`) has a number too, but no address.
            let numbers = column("SELECT id || char(31) || n || char(31) || role || char(31) || boss FROM names WHERE held=1 AND instr(id,'/')=0 ORDER BY id,n")
            return peers + (numbers ?? [])
        }
        return nil
    }
}
