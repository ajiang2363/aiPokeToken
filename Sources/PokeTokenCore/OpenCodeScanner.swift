import Foundation
import SQLite3

/// Reads token counts from OpenCode's SQLite database. Only the `tokens` numbers of
/// `message` rows (older OpenCode) and assistant `session_message` rows (OpenCode 2.x) are
/// queried; prompts, responses and every other table are never read.
/// Messages are rewritten as they stream, so only growth over the highest count already
/// seen for an id is reported.
public final class OpenCodeScanner: UsageSource {
    public static let cursorKey = "opencode:message.time_updated"
    public static let sessionCursorKey = "opencode:session_message.time_updated"

    private struct Table {
        let name: String
        let cursorKey: String
        let filter: String
    }

    private static let tables = [
        Table(
            name: "message", cursorKey: cursorKey,
            filter: "json_extract(data, '$.tokens.total') IS NOT NULL"),
        Table(
            name: "session_message", cursorKey: sessionCursorKey,
            filter: "type = 'assistant' AND json_extract(data, '$.tokens.input') IS NOT NULL"),
    ]

    public let databaseURL: URL
    private var ledger: [String: Int] = [:]
    private let batchSize = 20_000
    private let replayWindowMs: UInt64 = 24 * 60 * 60 * 1000

    public init(databaseURL: URL) {
        self.databaseURL = databaseURL
    }

    /// True when the database exists but cannot be opened for reading (e.g. blocked by the sandbox).
    public var existsButUnreadable: Bool {
        guard FileManager.default.fileExists(atPath: databaseURL.path) else { return false }
        guard let db = open() else { return true }
        sqlite3_close(db)
        return false
    }

    public func fastForward(offsets: inout [String: UInt64]) {
        guard let db = open() else { return }
        defer { sqlite3_close(db) }
        // Messages still streaming at launch are replayed against their current totals, so
        // only growth after launch counts.
        ledger.removeAll()
        for table in Self.tables where exists(table, in: db) {
            let latest = latestUpdate(table, in: db) ?? 0
            offsets[table.cursorKey] = latest
            query(table, in: db, from: latest > replayWindowMs ? latest - replayWindowMs : 0) { id, _, tokens in
                ledger[id] = max(ledger[id] ?? 0, tokens)
            }
        }
    }

    public func scan(offsets: inout [String: UInt64], since: Date) -> [UsageEvent] {
        guard let db = open() else { return [] }
        defer { sqlite3_close(db) }
        var events: [UsageEvent] = []
        for table in Self.tables where exists(table, in: db) {
            var cursor = offsets[table.cursorKey] ?? UInt64(max(0, since.timeIntervalSince1970 * 1000))
            query(table, in: db, from: cursor) { id, updated, tokens in
                cursor = max(cursor, updated)
                let seen = ledger[id] ?? 0
                ledger[id] = max(seen, tokens)
                let date = Date(timeIntervalSince1970: Double(updated) / 1000)
                if tokens > seen, date >= since {
                    events.append(UsageEvent(timestamp: date, tokens: tokens - seen))
                }
            }
            offsets[table.cursorKey] = cursor
        }
        return events
    }

    // MARK: SQLite

    private func open() -> OpaquePointer? {
        guard FileManager.default.fileExists(atPath: databaseURL.path) else { return nil }
        var db: OpaquePointer?
        guard sqlite3_open_v2(databaseURL.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else {
            sqlite3_close(db)
            return nil
        }
        sqlite3_busy_timeout(db, 2000)
        return db
    }

    private func exists(_ table: Table, in db: OpaquePointer) -> Bool {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = ?1", -1, &statement, nil) == SQLITE_OK
        else { return false }
        defer { sqlite3_finalize(statement) }
        sqlite3_bind_text(statement, 1, table.name, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
        return sqlite3_step(statement) == SQLITE_ROW
    }

    private func latestUpdate(_ table: Table, in db: OpaquePointer) -> UInt64? {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT MAX(time_updated) FROM \(table.name) WHERE \(table.filter)", -1, &statement, nil) == SQLITE_OK
        else { return nil }
        defer { sqlite3_finalize(statement) }
        guard sqlite3_step(statement) == SQLITE_ROW, sqlite3_column_type(statement, 0) != SQLITE_NULL else {
            return nil
        }
        return UInt64(max(0, sqlite3_column_int64(statement, 0)))
    }

    /// Calls `handler(id, time_updated, tokens)` for each message with usage updated at or after
    /// `cursor`. Cache reads are excluded: they re-count the whole context every turn.
    private func query(
        _ table: Table, in db: OpaquePointer, from cursor: UInt64, _ handler: (String, UInt64, Int) -> Void
    ) {
        let sql = """
            SELECT id, time_updated,
                   COALESCE(json_extract(data, '$.tokens.input'), 0)
                 + COALESCE(json_extract(data, '$.tokens.output'), 0)
                 + COALESCE(json_extract(data, '$.tokens.reasoning'), 0)
                 + COALESCE(json_extract(data, '$.tokens.cache.write'), 0)
            FROM \(table.name)
            WHERE time_updated >= ?1 AND \(table.filter)
            ORDER BY time_updated
            LIMIT ?2
            """
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { return }
        defer { sqlite3_finalize(statement) }
        sqlite3_bind_int64(statement, 1, Int64(cursor))
        sqlite3_bind_int64(statement, 2, Int64(batchSize))
        while sqlite3_step(statement) == SQLITE_ROW {
            guard let text = sqlite3_column_text(statement, 0) else { continue }
            handler(
                "\(table.name):" + String(cString: text),
                UInt64(max(0, sqlite3_column_int64(statement, 1))),
                Int(sqlite3_column_int64(statement, 2)))
        }
    }
}
