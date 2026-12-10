import Foundation

@main struct AntigravityTests {
    static func expect(_ condition: Bool, _ message: String) {
        guard condition else { fputs("FAIL: \(message)\n", stderr); exit(1) }
    }

    static func main() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }

        func makeExecutable(_ url: URL) throws {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("#!/bin/sh\nexit 0\n".utf8).write(to: url)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        }

        func jsonData(_ object: [String: Any]) -> Data {
            try! JSONSerialization.data(withJSONObject: object)
        }

        // 1. Discovery precedence and non-directory / missing-binary checks.
        let missingProvider = AntigravityUsageProvider(systemPaths: [])
        do {
            _ = try await missingProvider.fetch(using: UsageAccess(home: home, environment: [:]), interactive: false)
            expect(false, "Missing agy binary should fail with guidance")
        } catch {
            expect(error.localizedDescription.contains("Antigravity CLI (agy) not found"), "Missing binary guidance: \(error.localizedDescription)")
        }

        // A directory named `agy` with +x must never be treated as an executable binary.
        let dirCandidate = home.appendingPathComponent(".local/bin/agy")
        try FileManager.default.createDirectory(at: dirCandidate, withIntermediateDirectories: true)
        expect(missingProvider.resolveExecutable(using: UsageAccess(home: home, environment: [:])) == nil,
               "Directories must not match binary discovery")
        try FileManager.default.removeItem(at: dirCandidate)

        let candidates: [(key: String, url: URL)] = [
            ("gemini-cli-bin", home.appendingPathComponent(".gemini/antigravity-cli/bin/agy")),
            ("antigravity-bin", home.appendingPathComponent(".antigravity/bin/agy")),
            ("mise-shims", home.appendingPathComponent(".local/share/mise/shims/agy")),
            ("mise-latest", home.appendingPathComponent(".local/share/mise/installs/agy/latest/agy")),
            ("local-bin", home.appendingPathComponent(".local/bin/agy")),
            ("path", home.appendingPathComponent("path-bin/agy")),
            ("env", home.appendingPathComponent("custom-bin/agy"))
        ]
        for (label, url) in candidates {
            try makeExecutable(url)
            let env: [String: String]
            switch label {
            case "path": env = ["PATH": home.appendingPathComponent("path-bin").path]
            case "env": env = ["ANTIGRAVITY_CLI_PATH": url.path, "PATH": home.appendingPathComponent("path-bin").path]
            default: env = [:]
            }
            let resolved = missingProvider.resolveExecutable(using: UsageAccess(home: home, environment: env))
            expect(resolved?.path == url.path, "Precedence for \(label): expected \(url.path), got \(resolved?.path ?? "nil")")
        }

        // 2. Multi-group parsing, percentage conversion, window ordering, summaries, and LimitsGroup.
        var capturedExecutable: URL?
        var capturedArguments: [String] = []
        var capturedEnv: [String: String] = [:]
        let usagePayload: [String: Any] = [
            "conversation_id": "",
            "status": "SUCCESS",
            "command": [
                "name": "usage",
                "data": [
                    "groups": [
                        [
                            "name": "Gemini Models",
                            "buckets": [
                                [
                                    "id": "gemini-weekly",
                                    "name": "Weekly Limit Remaining",
                                    "window": "weekly",
                                    "remaining_fraction": 0.9215957522392273,
                                    "reset_time": "2026-11-28T12:24:04Z"
                                ],
                                [
                                    "id": "gemini-5h",
                                    "name": "Five Hour Limit Remaining",
                                    "window": "5h",
                                    "remaining_fraction": 0.05,
                                    "reset_time": "2026-11-22T05:16:49Z"
                                ]
                            ]
                        ],
                        [
                            "name": "Claude and GPT models",
                            "buckets": [
                                [
                                    "id": "3p-weekly",
                                    "name": "Weekly Limit Remaining",
                                    "window": "weekly",
                                    "remaining_fraction": 1,
                                    "reset_time": "2026-11-29T00:54:38Z"
                                ],
                                [
                                    "id": "3p-5h",
                                    "name": "Five Hour Limit Remaining",
                                    "window": "5h",
                                    "remaining_fraction": 0.75,
                                    "reset_time": "2026-11-22T05:54:38Z"
                                ]
                            ]
                        ],
                        [
                            "name": "Gemini 4 Argon",
                            "buckets": [
                                [
                                    "id": "gemini-argon-wtu-weekly",
                                    "name": "Gemini 4 Argon Weekly Limit",
                                    "window": "weekly",
                                    "remaining_fraction": 1,
                                    "reset_time": "2026-11-29T00:54:38Z"
                                ]
                            ]
                        ]
                    ]
                ]
            ]
        ]

        let agyBin = home.appendingPathComponent("custom-bin/agy")
        let access = UsageAccess(
            home: home,
            environment: ["ANTIGRAVITY_CLI_PATH": agyBin.path],
            command: { executable, arguments, environment, _ in
                capturedExecutable = executable
                capturedArguments = arguments
                capturedEnv = environment
                return CommandResult(exitCode: 0, stdout: jsonData(usagePayload), stderr: Data())
            }
        )
        let provider = AntigravityUsageProvider(systemPaths: [])
        let snapshot = try await provider.fetch(using: access, interactive: false)
        expect(capturedExecutable?.path == agyBin.path, "Invoke resolved agy executable")
        expect(capturedArguments == ["-p", "/usage", "--output-format", "json"], "Use non-interactive /usage JSON command")
        expect(capturedEnv["AGY_CLI_DISABLE_AUTO_UPDATE"] == "true", "Disable CLI auto-update during background checks")
        expect(capturedEnv["HOME"] == home.path && capturedEnv["NO_COLOR"] == "1" && capturedEnv["TERM"] == "dumb",
               "Set clean environment for child process")

        expect(snapshot.windows.count == 5, "Parse all five Antigravity quota buckets")
        expect(snapshot.windows.map(\.id) == ["gemini-5h", "gemini-weekly", "3p-5h", "3p-weekly", "gemini-argon-wtu-weekly"],
               "Order 5h before weekly within each group")
        expect(snapshot.windows.map(\.title) == ["5 hours", "Weekly", "5 hours", "Weekly", "Weekly"],
               "Map window titles consistently")
        expect(snapshot.windows.map(\.group) == ["Gemini Models", "Gemini Models", "Claude and GPT models", "Claude and GPT models", "Gemini 4 Argon"],
               "Retain group labels per window")
        expect(abs(snapshot.windows[0].percent - 95.0) < 0.0001 && snapshot.windows[0].reset != nil,
               "Convert remaining_fraction to used percentage and parse reset_time")
        expect(abs(snapshot.windows[1].percent - 7.84042477607727) < 0.0001,
               "Preserve fractional remaining_fraction precision")
        expect(snapshot.windows[2].percent == 25.0 && snapshot.windows[3].percent == 0.0,
               "Handle integer and decimal remaining_fraction values")

        let state = ProviderUsage(definition: provider.definition, snapshot: snapshot, updated: Date())
        expect(state.summary.contains("Gemini Models (5 hours): 95% used"), "Summary includes group names: \(state.summary)")
        let groups = LimitsGroup.grouped([state])
        expect(groups.count == 1 && groups[0].id == "antigravity" && groups[0].name == "Antigravity CLI" && groups[0].needsAttention,
               "LimitsGroup displays Antigravity CLI and flags >= 90% usage")

        // 3. Empty groups -> explicit message, no error.
        for emptyGroups: Any in [NSNull(), [], [["name": "Gemini Models", "buckets": []]]] {
            let emptyAccess = UsageAccess(home: home, environment: ["ANTIGRAVITY_CLI_PATH": agyBin.path],
                                          command: { _, _, _, _ in
                                              CommandResult(exitCode: 0, stdout: jsonData(["status": "SUCCESS", "command": ["name": "usage", "data": ["groups": emptyGroups]]]), stderr: Data())
                                          })
            let emptySnapshot = try await provider.fetch(using: emptyAccess, interactive: false)
            expect(emptySnapshot.windows.isEmpty && emptySnapshot.message == "No Antigravity quota windows reported for this account.",
                   "Empty groups produce explicit message")
        }

        // 4. Malformed payloads & invalid fractions -> sanitized error.
        let malformedPayloads: [Data] = [
            Data("not json".utf8),
            jsonData(["status": "SUCCESS", "command": ["name": "credits", "data": ["groups": []]]]),
            jsonData(["status": "SUCCESS", "command": ["name": "usage", "data": ["groups": "bad"]]]),
            jsonData(["status": "SUCCESS", "command": ["name": "usage", "data": ["groups": [["name": "Gemini Models", "buckets": [["window": "5h", "remaining_fraction": 1.5]]]]]]]),
            jsonData(["status": "SUCCESS", "command": ["name": "usage", "data": ["groups": [["name": "Gemini Models", "buckets": [["window": "5h", "remaining_fraction": -0.1]]]]]]]),
            jsonData(["status": "SUCCESS", "command": ["name": "usage", "data": ["groups": [["name": "Gemini Models", "buckets": [["window": "5h", "remaining_fraction": true]]]]]]])
        ]
        for payload in malformedPayloads {
            let badAccess = UsageAccess(home: home, environment: ["ANTIGRAVITY_CLI_PATH": agyBin.path],
                                        command: { _, _, _, _ in CommandResult(exitCode: 0, stdout: payload, stderr: Data()) })
            do {
                _ = try await provider.fetch(using: badAccess, interactive: false)
                expect(false, "Malformed payload must fail")
            } catch {
                expect(error.localizedDescription == "Unrecognized Antigravity usage response",
                       "Unexpected malformed error: \(error.localizedDescription)")
            }
        }

        // 5. Auth failure, generic non-zero exit (no stderr leak), timeout, and non-SUCCESS JSON status.
        let authAccess = UsageAccess(home: home, environment: ["ANTIGRAVITY_CLI_PATH": agyBin.path],
                                     command: { _, _, _, _ in
                                         CommandResult(exitCode: 1, stdout: Data(), stderr: Data("Error: user not logged in SECRET_TOKEN".utf8))
                                     })
        do {
            _ = try await provider.fetch(using: authAccess, interactive: false)
            expect(false, "Auth error must fail")
        } catch {
            expect(error.localizedDescription == "Sign in with agy in your terminal to check Antigravity usage."
                   && !error.localizedDescription.contains("SECRET_TOKEN"),
                   "Sanitized auth guidance without secret leaks")
        }

        let statusAuthAccess = UsageAccess(home: home, environment: ["ANTIGRAVITY_CLI_PATH": agyBin.path],
                                           command: { _, _, _, _ in
                                               CommandResult(exitCode: 0, stdout: jsonData(["status": "ERROR", "error": "401 unauthenticated SECRET_BODY"]), stderr: Data())
                                           })
        do {
            _ = try await provider.fetch(using: statusAuthAccess, interactive: false)
            expect(false, "Non-SUCCESS status must fail")
        } catch {
            expect(error.localizedDescription == "Sign in with agy in your terminal to check Antigravity usage."
                   && !error.localizedDescription.contains("SECRET_BODY"),
                   "Non-SUCCESS JSON status classifies auth errors cleanly")
        }

        let genericErrorAccess = UsageAccess(home: home, environment: ["ANTIGRAVITY_CLI_PATH": agyBin.path],
                                             command: { _, _, _, _ in
                                                 CommandResult(exitCode: 2, stdout: Data(), stderr: Data("PRIVATE_DEBUG_TRACE".utf8))
                                             })
        do {
            _ = try await provider.fetch(using: genericErrorAccess, interactive: false)
            expect(false, "Non-zero exit must fail")
        } catch {
            expect(error.localizedDescription == "Antigravity CLI usage check failed (exit 2). Try again later."
                   && !error.localizedDescription.contains("PRIVATE_DEBUG_TRACE"),
                   "Never expose raw stderr in generic exit errors")
        }

        let timeoutAccess = UsageAccess(home: home, environment: ["ANTIGRAVITY_CLI_PATH": agyBin.path],
                                        command: { _, _, _, _ in throw UsageError.commandTimedOut })
        do {
            _ = try await provider.fetch(using: timeoutAccess, interactive: false)
            expect(false, "Timeout must fail")
        } catch {
            expect(error.localizedDescription == "Antigravity CLI timed out while checking usage. Try again later.",
                   "Timeout message: \(error.localizedDescription)")
        }

        // 6. Rate-limit backoff avoids spawning agy for 5 minutes.
        var clock = Date(timeIntervalSince1970: 10_000)
        var invocations = 0
        let rateLimitedProvider = AntigravityUsageProvider(systemPaths: [], now: { clock })
        let rateLimitAccess = UsageAccess(home: home, environment: ["ANTIGRAVITY_CLI_PATH": agyBin.path],
                                          command: { _, _, _, _ in
                                              invocations += 1
                                              if invocations == 1 {
                                                  return CommandResult(exitCode: 1, stdout: Data(), stderr: Data("429 RESOURCE_EXHAUSTED".utf8))
                                              }
                                              return CommandResult(exitCode: 0, stdout: jsonData(usagePayload), stderr: Data())
                                          })
        do {
            _ = try await rateLimitedProvider.fetch(using: rateLimitAccess, interactive: false)
            expect(false, "Rate limit must fail")
        } catch {
            expect(error.localizedDescription == "Rate limited. Pausing checks for at least 5 minutes.", "Initial 429 message")
        }
        clock = clock.addingTimeInterval(299)
        do {
            _ = try await rateLimitedProvider.fetch(using: rateLimitAccess, interactive: false)
            expect(false, "Backoff must block before 300s")
        } catch {
            expect(error.localizedDescription.hasPrefix("Rate limited. Retrying after "), "Cooldown error message")
        }
        expect(invocations == 1, "Child command must not be spawned during rate-limit backoff")
        clock = clock.addingTimeInterval(2)
        let recovered = try await rateLimitedProvider.fetch(using: rateLimitAccess, interactive: false)
        expect(invocations == 2 && recovered.windows.count == 5, "Provider recovers once backoff expires")

        // 7. Real Process runner tests: stdout/stderr separation, exit codes, and timeout termination.
        let echoResult = try await UsageAccess.runCommand(
            executable: URL(fileURLWithPath: "/bin/sh"),
            arguments: ["-c", "printf 'out'; printf 'err' >&2"],
            environment: [:],
            timeout: 5
        )
        expect(echoResult.exitCode == 0
               && String(data: echoResult.stdout, encoding: .utf8) == "out"
               && String(data: echoResult.stderr, encoding: .utf8) == "err",
               "runCommand captures stdout and stderr separately")

        let falseResult = try await UsageAccess.runCommand(
            executable: URL(fileURLWithPath: "/usr/bin/false"),
            arguments: [],
            environment: [:],
            timeout: 5
        )
        expect(falseResult.exitCode == 1, "runCommand preserves non-zero exit codes")

        do {
            _ = try await UsageAccess.runCommand(
                executable: URL(fileURLWithPath: "/bin/sleep"),
                arguments: ["5"],
                environment: [:],
                timeout: 0.2
            )
            expect(false, "runCommand should time out sleeping process")
        } catch UsageError.commandTimedOut {
            // Expected.
        }

        print("Antigravity provider tests passed")
    }
}
