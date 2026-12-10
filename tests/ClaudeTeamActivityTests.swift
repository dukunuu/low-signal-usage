import Foundation
import DuckDB

enum UsageError: LocalizedError {
    case message(String)
    var errorDescription: String? { if case .message(let text) = self { return text }; return nil }
}

@main struct ClaudeTeamActivityTests {
    static func expect(_ condition: Bool, _ message: String) {
        guard condition else { fputs("FAIL: \(message)\n", stderr); exit(1) }
    }

    static func main() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        func row(_ id: String, input: Int = 10, output: Int = 20, cached: Int = 100, write: Int = 40,
                 date: String = "2026-11-16T12:00:00Z") -> [String: Any] {
            ["requestId": id, "timestamp": date, "message": ["role": "assistant", "id": "message-\(id)",
                "model": "claude-sonnet-4-20250514", "usage": ["input_tokens": input, "output_tokens": output,
                    "cache_read_input_tokens": cached, "cache_creation_input_tokens": write]]]
        }
        func line(_ row: [String: Any], complete: Bool = true) throws -> Data {
            var data = try JSONSerialization.data(withJSONObject: row)
            if complete { data.append(10) }
            return data
        }
        func save(_ path: String, _ rows: [[String: Any]], root: URL? = nil) throws {
            let url = (root ?? home).appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            var data = Data()
            for row in rows { data.append(try line(row)) }
            try data.write(to: url)
        }
        func append(_ path: String, _ data: Data) throws {
            let file = try FileHandle(forWritingTo: home.appendingPathComponent(path))
            defer { try? file.close() }
            try file.seekToEnd(); try file.write(contentsOf: data)
        }
        func account(_ tools: [ToolTokens], _ id: String) -> ToolTokens {
            guard let result = tools.first(where: { $0.name == "Claude Code" && $0.account == id }) else {
                fatalError("Missing Claude activity account: \(id)")
            }
            return result
        }
        var client: TokenUsageClient? = TokenUsageClient(home: home, livePricing: false)
        _ = await client!.fetch() // A newly discovered Team directory must invalidate the cached scan.
        let teamPath = ".claude-team/projects/project/team.jsonl"
        try save(teamPath, [row("shared")])
        let initial = await client!.fetch()
        let imported = initial.filter { $0.name == "Claude Code" }.reduce(Int64(0)) { $0 + $1.total }
        expect(imported == 170, "Import retained team history: expected 170 tokens, got \(imported)")
        expect(account(initial, "claude-team").total == 170, "Attribute discovered logs to Team")

        let personalPath = ".claude/projects/project/personal.jsonl"
        let subagentPath = ".claude-team/projects/project/session/subagents/agent.jsonl"
        let copyPath = ".claude-team/projects/copy/team.jsonl"
        let team = row("shared", input: 20, output: 40, cached: 200, write: 80, date: "2026-10-19T12:00:00Z")
        try save(personalPath, [row("shared")])
        try save(teamPath, [team, team])
        try save(copyPath, [team])
        try save(subagentPath, [row("subagent", input: 5, output: 5, cached: 0, write: 0)])
        let personalBytes = try Data(contentsOf: home.appendingPathComponent(personalPath))
        let tools = await client!.fetch()
        let personal = account(tools, "claude")
        let teamTool = account(tools, "claude-team")
        expect(personal.total == 170 && teamTool.total == 350, "Deduplicate streaming/copy records within each account, never across accounts")
        expect(teamTool.input == 305 && teamTool.output == 45 && teamTool.cached == 200 && teamTool.cacheWrite == 80,
               "Backfill subagents and preserve inclusive input/output/cache counters")
        expect(abs(teamTool.cost - 0.00111) < 0.00000001 && teamTool.models.first?.rates != nil, "Calculate Team's model pricing and API value")
        expect(teamTool.providerTitle == "Claude · Team" && personal.providerTitle == "Claude · Personal", "Expose account attribution without inventing a different provider")
        expect(Set(tools.map(\.id)).count == tools.count, "Account-scoped SwiftUI IDs remain unique")
        let apps = AppTokens.grouped(tools)
        expect(apps.count == 1 && apps[0].name == "Claude Code" && apps[0].total == 520 && apps[0].providers.count == 2,
               "Keep both accounts in a single Claude Code Activity card")
        let day = Calendar.current.startOfDay(for: ISO8601DateFormatter().date(from: "2026-11-16T12:00:00Z")!)
        let next = Calendar.current.date(byAdding: .day, value: 1, to: day)!
        let scopedTeam = teamTool.scoped(from: day, to: next)
        expect(scopedTeam.total == 10 && scopedTeam.account == "claude-team" && scopedTeam.id == teamTool.id,
               "Daily/weekly scopes preserve the selected account instead of dropping attribution")
        let unchanged = await client!.fetch()
        expect(account(unchanged, "claude-team").total == 350, "Repeated imports do not double-count history")

        try append(teamPath, try line(row("tail", input: 50, output: 10, cached: 0, write: 0)))
        let appended = await client!.fetch()
        expect(account(appended, "claude-team").total == 410 && account(appended, "claude").total == 170,
               "New Team lines invalidate the fingerprint and update only Team")
        try append(teamPath, try line(row("partial", input: 9, output: 1, cached: 0, write: 0), complete: false))
        let partial = await client!.fetch()
        expect(account(partial, "claude-team").total == 410, "Do not import partial trailing lines")
        try append(teamPath, Data([10]))
        let complete = await client!.fetch()
        expect(account(complete, "claude-team").total == 420, "Import a completed trailing Team line exactly once")
        expect(try Data(contentsOf: home.appendingPathComponent(personalPath)) == personalBytes, "Import never rewrites source histories")
        for path in [teamPath, copyPath, subagentPath] { try FileManager.default.removeItem(at: home.appendingPathComponent(path)) }
        let pruned = await client!.fetch()
        expect(account(pruned, "claude-team").total == 420, "Retain imported Team history after source pruning")
        client = nil
        let reopened = TokenUsageClient(home: home, livePricing: false)
        let persisted = await reopened.fetch()
        expect(account(persisted, "claude-team").total == 420 && account(persisted, "claude").total == 170,
               "Both accounts survive an app restart without replaying deleted sessions")

        let studioPath = ".profiles/studio/projects/project/studio.jsonl"
        try save(studioPath, [row("shared")])
        var studio = try ClaudeProfile(name: "Studio", path: "~/.profiles/studio", home: home)
        let custom = await reopened.fetch(profiles: [studio])
        expect(custom.filter { $0.name == "Claude Code" }.count == 1 && account(custom, studio.id).total == 170,
               "Only configured accounts appear, even when old accounts have indexed history")
        studio.name = "Renamed"
        let renamed = account(await reopened.fetch(profiles: [studio]), studio.id)
        expect(renamed.providerTitle == "Claude · Renamed" && renamed.total == 170,
               "A rename invalidates the display cache without duplicating usage")
        expect(renamed.scoped(from: day, to: next).accountTitle == "Renamed", "Date filtering preserves custom names")
        let removed = await reopened.fetch(profiles: [])
        expect(!removed.contains { $0.name == "Claude Code" }, "Removing profiles stops showing their usage")
        try FileManager.default.removeItem(at: home.appendingPathComponent(studioPath))
        let readded = await reopened.fetch(profiles: [studio])
        expect(account(readded, studio.id).total == 170, "Re-adding a profile restores its retained local history")

        // Upgrade an actual pre-account schema with personal facts whose source was pruned.
        let upgradeHome = home.appendingPathComponent("upgrade")
        try seedLegacyIndex(home: upgradeHome)
        try save(teamPath, [team], root: upgradeHome)
        let upgraded = TokenUsageClient(home: upgradeHome, livePricing: false)
        let migrated = await upgraded.fetch()
        expect(account(migrated, "claude").total == 170 && account(migrated, "claude-team").total == 340,
               "Schema migration preserves personal history while importing Team with colliding request IDs")
        try save(personalPath, [row("shared", input: 20, output: 40, cached: 200, write: 80)], root: upgradeHome)
        let reconciled = await upgraded.fetch()
        expect(account(reconciled, "claude").total == 340 && account(reconciled, "claude-team").total == 340,
               "New personal snapshots replace migrated personal facts instead of counting a second account bucket")
        print("Claude Team activity tests passed")
    }

    static func seedLegacyIndex(home: URL) throws {
        let directory = home.appendingPathComponent(".cache/low-signal-usage")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var database: duckdb_database?
        var connection: duckdb_connection?
        expect(duckdb_open(directory.appendingPathComponent("activity.duckdb").path, &database) == DuckDBSuccess, "Open legacy fixture")
        defer { duckdb_close(&database) }
        expect(duckdb_connect(database, &connection) == DuckDBSuccess, "Connect legacy fixture")
        defer { duckdb_disconnect(&connection) }
        var result = duckdb_result()
        defer { duckdb_destroy_result(&result) }
        let sql = """
            CREATE TABLE facts (path VARCHAR, source VARCHAR, key VARCHAR, model VARCHAR, day BIGINT, total BIGINT,
                input BIGINT, output BIGINT, cached BIGINT, cache_write BIGINT, long_write BIGINT,
                recorded_cost DOUBLE, position BIGINT, provider VARCHAR DEFAULT '');
            INSERT INTO facts VALUES ('pruned-personal.jsonl','Claude Code','shared:message-shared',
                'claude-sonnet-4-20250514',NULL,170,150,20,100,40,0,NULL,1,'');
            """
        expect(duckdb_query(connection, sql, &result) == DuckDBSuccess, "Seed retained personal history without an account column")
    }
}
