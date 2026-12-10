import Foundation

@main struct LimitsPresentationTests {
    static func expect(_ condition: Bool, _ message: String) {
        guard condition else { fputs("FAIL: \(message)\n", stderr); exit(1) }
    }

    static func main() async {
        let personal = ClaudeUsageProvider().definition
        let team = ClaudeUsageProvider(id: "claude-team", name: "Claude Team", configDirectory: ".claude-team").definition
        let codex = CodexUsageProvider().definition
        let vibe = VibeUsageProvider().definition
        let reset = Date(timeIntervalSince1970: 2_000_000_000)
        let personalState = ProviderUsage(definition: personal, snapshot: UsageSnapshot(
            windows: [WindowUsage(id: "five_hour", title: "5 hours", percent: 45, reset: reset)],
            bankedResets: BankedResets(expirations: [reset])), updated: Date(timeIntervalSince1970: 1000))
        let teamState = ProviderUsage(definition: team, snapshot: UsageSnapshot(
            windows: [WindowUsage(id: "five_hour", title: "5 hours", percent: 95, reset: reset)]), updated: Date(timeIntervalSince1970: 1000))
        let codexState = ProviderUsage(definition: codex, snapshot: UsageSnapshot(windows: [
            WindowUsage(id: "primary_window", title: "5 hours", percent: 20, reset: reset),
            WindowUsage(id: "secondary_window", title: "Weekly", percent: 60, reset: reset.addingTimeInterval(604800))]))
        let groups = LimitsGroup.grouped([personalState, teamState, codexState, ProviderUsage(definition: vibe)])
        expect(groups.count == 3 && groups[0].name == "Claude Code", "Combine personal/team accounts into one Claude Code card")
        expect(groups[0].accounts.map(\.id) == ["claude", "claude-team"], "Keep separate account tabs and data")
        expect(groups[0].account(preferredID: "claude-team")?.windows.first?.percent == 95, "Selecting Team shows only team usage")
        expect(groups[0].account(preferredID: "claude")?.snapshot.bankedResets?.available().count == 1, "Selecting Personal retains its own banked resets")
        expect(groups[0].needsAttention, "An account needing attention remains discoverable even on the other tab")
        let onlyTeam = LimitsGroup.grouped([teamState]).first!
        expect(onlyTeam.account(preferredID: "claude")?.id == "claude-team", "Hiding an account leaves a valid selected tab")
        expect(LimitsGroup.grouped([]).isEmpty, "No phantom account cards")
        expect(groups[1].name == "ChatGPT / Codex", "Identify the ChatGPT subscription allowance clearly")
        expect(groups[1].accounts[0].windows.count == 2 && groups[1].accounts[0].windows.allSatisfy { $0.reset != nil },
               "ChatGPT/Codex retains both usage windows and reset dates")

        let failure = ProviderUsage(definition: personal, error: "Rate limited")
        let retained = personalState.merging(failure)
        expect(retained.windows.first?.percent == 45 && retained.windows.first?.reset == reset,
               "A failed refresh must not hide the last known usage or resets")
        expect(retained.error == "Rate limited" && retained.updated == personalState.updated,
               "Retained usage is explicitly stale, not falsely marked current")
        expect(retained.snapshot.bankedResets?.available().count == 1, "Keep display-safe banked resets with the last successful snapshot")
        expect(personalState.merging(teamState).id == "claude", "Never merge another account's usage")
        let recovered = retained.merging(ProviderUsage(definition: personal, snapshot: UsageSnapshot(windows: [
            WindowUsage(id: "five_hour", title: "5 hours", percent: 5, reset: reset)]), updated: Date(timeIntervalSince1970: 2000)))
        expect(recovered.error == nil && recovered.windows.first?.percent == 5, "Successful refresh replaces stale usage")
        let missing = ProviderUsage(definition: personal).merging(ProviderUsage(definition: personal, error: "Credentials unavailable"))
        expect(missing.windows.isEmpty && !missing.requiresAuthorization && missing.updated == nil,
               "Missing Claude credentials should show neither invented usage nor a connection action")

        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let access = UsageAccess(home: home, environment: [:], keychain: { _, _, interactive in
            expect(!interactive, "Background polling must not prompt")
            return nil
        }, command: { executable, _, _, _ in
            // Fixture-only: the real login Keychain is never read by tests.
            expect(executable.path == "/usr/bin/security", "Only Claude's Keychain lookup runs here")
            return CommandResult(exitCode: 44, stdout: Data(), stderr: Data())
        })
        let client = UsageClient(providers: [ClaudeUsageProvider(), VibeUsageProvider()], access: access)
        let results = await client.fetch(enabledIDs: ["claude", "vibe"])
        expect(results.first { $0.id == "claude" }?.requiresAuthorization == false, "No Claude connection action")
        expect(results.first { $0.id == "vibe" }?.requiresAuthorization == true, "Vibe retains its own connection action")
        print("Limits presentation tests passed")
    }
}
