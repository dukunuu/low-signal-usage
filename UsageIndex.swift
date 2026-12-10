import Foundation
import DuckDB

// The index stores only token counters and file cursors, never session text.
// Facts outlive their source files: deleting or pruning a session keeps its history.
struct UsageFact {
    let source: String
    let key: String
    let model: String
    let day: Date?
    let total: Int64
    let input: Int64?
    let output: Int64?
    let cached: Int64
    let cacheWrite: Int64
    let longWrite: Int64
    let recordedCost: Double?
    var provider = ""
    var account = ""
}

struct UsageParseState: Codable {
    var provider = ""
    var model = "Unknown model"
    var session = ""
    var previousTotal: Int64 = 0
    var previousInput: Int64 = 0
    var previousOutput: Int64 = 0
    var previousCached: Int64 = 0
    var tail: UInt64?
}

final class UsageIndex {
    private var database: duckdb_database?
    private var connection: duckdb_connection?
    private let decoder = JSONDecoder()
    private let encoder = JSONEncoder()

    init(home: URL, ephemeral: Bool = false) throws {
        let directory = home.appendingPathComponent(".cache/low-signal-usage")
        if !ephemeral {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
        }
        let path: String? = ephemeral ? nil : directory.appendingPathComponent("activity.duckdb").path
        guard duckdb_open(path, &database) == DuckDBSuccess, duckdb_connect(database, &connection) == DuckDBSuccess else {
            duckdb_close(&database)
            throw UsageError.message("Cannot open the local activity index")
        }
        do {
            if let path { try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path) }
            try execute("SET memory_limit='256MB'")
            try execute("SET threads=2")
            try execute("CREATE TABLE IF NOT EXISTS file_state (path VARCHAR PRIMARY KEY, source VARCHAR, inode BIGINT, size BIGINT, modified BIGINT, cursor BIGINT, context VARCHAR)")
            try execute("ALTER TABLE file_state ADD COLUMN IF NOT EXISTS parser_version INTEGER DEFAULT 0")
            try execute("CREATE TABLE IF NOT EXISTS facts (path VARCHAR, source VARCHAR, key VARCHAR, model VARCHAR, day BIGINT, total BIGINT, input BIGINT, output BIGINT, cached BIGINT, cache_write BIGINT, long_write BIGINT, recorded_cost DOUBLE, position BIGINT)")
            try execute("ALTER TABLE facts ADD COLUMN IF NOT EXISTS provider VARCHAR DEFAULT ''")
            try execute("ALTER TABLE facts ADD COLUMN IF NOT EXISTS account VARCHAR DEFAULT ''")
            // Preserve already-indexed/pruned personal history without rereading it.
            try execute("UPDATE facts SET account='claude' WHERE source='Claude Code' AND (account='' OR account IS NULL)")
        } catch {
            duckdb_disconnect(&connection)
            duckdb_close(&database)
            throw error
        }
    }

    deinit {
        duckdb_disconnect(&connection)
        duckdb_close(&database)
    }

    private func quote(_ string: String) -> String { "'" + string.replacingOccurrences(of: "'", with: "''") + "'" }

    private func withResult<T>(_ sql: String, _ body: (inout duckdb_result) throws -> T) throws -> T {
        var result = duckdb_result()
        let status = duckdb_query(connection, sql, &result)
        defer { duckdb_destroy_result(&result) }
        guard status == DuckDBSuccess else {
            throw UsageError.message("Activity index: \(String(cString: duckdb_result_error(&result)))")
        }
        return try body(&result)
    }
    private func execute(_ sql: String) throws { try withResult(sql) { _ in } }
    private func text(_ result: inout duckdb_result, _ column: UInt64, _ row: UInt64) -> String? {
        guard !duckdb_value_is_null(&result, column, row), let pointer = duckdb_value_varchar(&result, column, row) else { return nil }
        defer { duckdb_free(pointer) }
        return String(cString: pointer)
    }
    private func number(_ result: inout duckdb_result, _ column: UInt64, _ row: UInt64) -> Int64? {
        duckdb_value_is_null(&result, column, row) ? nil : duckdb_value_int64(&result, column, row)
    }
    private func decimal(_ result: inout duckdb_result, _ column: UInt64, _ row: UInt64) -> Double? {
        duckdb_value_is_null(&result, column, row) ? nil : duckdb_value_double(&result, column, row)
    }

    // Detect a truncate-and-regrow between polls even when the inode and final size increase.
    private func tailHash(_ url: URL, cursor: Int64) throws -> UInt64? {
        guard cursor > 0 else { return nil }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let start = max(0, cursor - 128)
        try handle.seek(toOffset: UInt64(start))
        let bytes = try handle.read(upToCount: Int(cursor - start)) ?? Data()
        guard bytes.count == cursor - start else { return nil }
        return bytes.reduce(UInt64(14_695_981_039_346_656_037)) { ($0 ^ UInt64($1)) &* 1_099_511_628_211 }
    }

    // A cursor and its facts commit together. A crash can only replay uncommitted bytes.
    @discardableResult
    func ingest(_ url: URL, source: String, parserVersion: Int = 0, parse: ([String: Any], inout UsageParseState) -> UsageFact?) throws -> Bool {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        let size = (attributes[.size] as? NSNumber)?.int64Value ?? 0
        let inode = (attributes[.systemFileNumber] as? NSNumber)?.int64Value ?? 0
        let modified = Int64(((attributes[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0) * 1_000_000_000)
        let path = quote(url.path)
        var oldInode: Int64?, oldSize: Int64 = 0, oldModified: Int64 = 0, offset: Int64 = 0
        var state = UsageParseState()
        var oldParserVersion: Int64 = 0
        try withResult("SELECT inode,size,modified,cursor,context,parser_version FROM file_state WHERE path=\(path)") { result in
            guard duckdb_row_count(&result) > 0 else { return }
            oldInode = number(&result, 0, 0)
            oldSize = number(&result, 1, 0) ?? 0
            oldModified = number(&result, 2, 0) ?? 0
            offset = number(&result, 3, 0) ?? 0
            oldParserVersion = number(&result, 5, 0) ?? 0
            if let json = text(&result, 4, 0)?.data(using: .utf8), let saved = try? decoder.decode(UsageParseState.self, from: json) { state = saved }
        }
        let parserChanged = oldParserVersion != Int64(parserVersion)
        if !parserChanged && oldInode == inode && oldSize == size && oldModified == modified { return false }
        var changedTail = false
        if offset > 0 { changedTail = try tailHash(url, cursor: offset) != state.tail }
        let replaced = oldInode != nil && (parserChanged || oldInode != inode || size < oldSize ||
            (size == oldSize && modified != oldModified) || changedTail)
        if replaced { offset = 0; state = UsageParseState() }
        if source == "Codex" && state.session.isEmpty { state.session = url.lastPathComponent }
        try execute("BEGIN TRANSACTION")
        do {
            if replaced { try execute("DELETE FROM facts WHERE path=\(path)") }
            var appender: duckdb_appender?
            guard duckdb_appender_create(connection, nil, "facts", &appender) == DuckDBSuccess else {
                throw UsageError.message("Cannot write local activity index")
            }
            do {
                let handle = try FileHandle(forReadingFrom: url)
                defer { try? handle.close() }
                try handle.seek(toOffset: UInt64(offset))
                var pending = Data()
                while let chunk = try handle.read(upToCount: 65536), !chunk.isEmpty {
                    pending.append(chunk)
                    while let end = pending.firstIndex(of: 10) {
                        let line = pending[..<end]
                        let fact = autoreleasepool { () -> UsageFact? in
                            guard let json = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any] else { return nil }
                            return parse(json, &state)
                        }
                        if let fact { try append(fact, path: url.path, position: offset + Int64(end + 1), to: appender) }
                        offset += Int64(end + 1)
                        pending.removeSubrange(...end)
                    }
                }
                // Incomplete trailing lines are retried when the file grows.
                guard duckdb_appender_flush(appender) == DuckDBSuccess else { throw UsageError.message("Cannot flush local activity index") }
            } catch {
                duckdb_appender_destroy(&appender)
                throw error
            }
            guard duckdb_appender_destroy(&appender) == DuckDBSuccess else { throw UsageError.message("Cannot close local activity index") }
            state.tail = try tailHash(url, cursor: offset)
            let context = String(data: try encoder.encode(state), encoding: .utf8)!
            try execute("INSERT OR REPLACE INTO file_state VALUES (\(path),\(quote(source)),\(inode),\(size),\(modified),\(offset),\(quote(context)),\(parserVersion))")
            try execute("COMMIT")
            return true
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
    }

    private func append(_ fact: UsageFact, path: String, position: Int64, to appender: duckdb_appender?) throws {
        func check(_ status: duckdb_state) throws {
            guard status == DuckDBSuccess else { throw UsageError.message("Cannot append local activity counters") }
        }
        try check(duckdb_appender_begin_row(appender))
        try check(duckdb_append_varchar(appender, path))
        try check(duckdb_append_varchar(appender, fact.source))
        try check(duckdb_append_varchar(appender, fact.key))
        try check(duckdb_append_varchar(appender, fact.model))
        if let day = fact.day { try check(duckdb_append_int64(appender, Int64(day.timeIntervalSince1970))) }
        else { try check(duckdb_append_null(appender)) }
        try check(duckdb_append_int64(appender, fact.total))
        if let input = fact.input { try check(duckdb_append_int64(appender, input)) }
        else { try check(duckdb_append_null(appender)) }
        if let output = fact.output { try check(duckdb_append_int64(appender, output)) }
        else { try check(duckdb_append_null(appender)) }
        try check(duckdb_append_int64(appender, fact.cached))
        try check(duckdb_append_int64(appender, fact.cacheWrite))
        try check(duckdb_append_int64(appender, fact.longWrite))
        if let cost = fact.recordedCost { try check(duckdb_append_double(appender, cost)) }
        else { try check(duckdb_append_null(appender)) }
        try check(duckdb_append_int64(appender, position))
        try check(duckdb_append_varchar(appender, fact.provider))
        let account = fact.source == "Claude Code" && fact.account.isEmpty ? "claude" : fact.account
        try check(duckdb_append_varchar(appender, account))
        try check(duckdb_appender_end_row(appender))
    }

    func facts(source: String) throws -> [UsageFact] {
        var records: [UsageFact] = []
        try withResult("""
            SELECT source,key,model,day,total,input,output,cached,cache_write,long_write,recorded_cost,provider,account
            FROM facts WHERE source=\(quote(source))
            QUALIFY row_number() OVER (PARTITION BY source,provider,account,key ORDER BY total DESC, path DESC, position DESC) = 1
            """) { result in
            for row in 0..<duckdb_row_count(&result) {
                guard let key = text(&result, 1, row), let model = text(&result, 2, row) else { continue }
                records.append(UsageFact(source: source, key: key, model: model,
                    day: number(&result, 3, row).map { Date(timeIntervalSince1970: Double($0)) },
                    total: number(&result, 4, row) ?? 0, input: number(&result, 5, row), output: number(&result, 6, row),
                    cached: number(&result, 7, row) ?? 0, cacheWrite: number(&result, 8, row) ?? 0,
                    longWrite: number(&result, 9, row) ?? 0, recordedCost: decimal(&result, 10, row),
                    provider: text(&result, 11, row) ?? "", account: text(&result, 12, row) ?? ""))
            }
        }
        return records
    }
}
