import Foundation

struct VibeUsageProvider: UsageProvider {
    let definition: ProviderDefinition
    private let directory: URL?

    init(profile: SubscriptionProfile? = nil) {
        directory = profile?.directory
        definition = ProviderDefinition(id: profile?.id ?? "vibe", name: profile?.name ?? "Mistral Vibe",
                                        symbol: "sun.max.fill", accent: .violet, pollInterval: 120,
                                        authorizationTitle: profile == nil ? "Allow Vibe Keychain Access…" : nil, groupID: "vibe")
    }

    func fetch(using access: UsageAccess, interactive: Bool) async throws -> UsageSnapshot {
        let token = try credential(using: access, interactive: interactive)
        guard token != "vibe-cli-oidc" else {
            throw UsageError.message("Experimental Vibe OIDC sign-in is not supported. Use a subscription API key saved by Vibe.")
        }
        let json = try await access.http.request("https://api.mistral.ai/v1/billing/budget", token: token,
            forbiddenMessage: "Vibe budget access denied. The account needs the see_org_inference_usage permission.")
        // api_budget is API spend, NOT the Vibe subscription allowance.
        guard let budget = json["vibe_budget"] as? [String: Any] else {
            if json["vibe_budget"] is NSNull {
                return UsageSnapshot(message: "No Vibe subscription allowance reported for this account.")
            }
            throw UsageError.message("Unrecognized Vibe budget response")
        }
        guard let initial = UsageAccess.percent(budget["initial_budget"]),
              let percent = UsageAccess.percent(budget["usage_percentage"]) else {
            throw UsageError.message("Unrecognized Vibe budget response")
        }
        guard initial > 0 else { return UsageSnapshot(message: "No Vibe subscription allowance reported for this account.") }
        let allowance = (budget["currency"] as? String).flatMap {
            PlanAllowance(total: initial, usedPercentage: percent, currency: $0)
        }
        let window = WindowUsage(id: "monthly", title: "Monthly", percent: percent,
                                 reset: UsageAccess.date(budget["reset_at"]), allowance: allowance)
        let message = (budget["payg_enabled"] as? Bool) == true ? "Pay-as-you-go enabled: usage beyond the allowance may be billed." : nil
        return UsageSnapshot(windows: [window], message: message)
    }

    private func credential(using access: UsageAccess, interactive: Bool) throws -> String {
        if let directory {
            if let text = try? String(contentsOf: directory.appendingPathComponent(".env"), encoding: .utf8),
               let token = Self.dotenvToken(text) { return token }
            throw UsageError.credentialsUnavailable("No Vibe sign-in in this folder’s .env")
        }
        if let token = access.environment["MISTRAL_API_KEY"], !token.isEmpty { return token }
        let vibeHome = access.environment["VIBE_HOME"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0) }
            ?? access.home.appendingPathComponent(".vibe")
        if let text = try? String(contentsOf: vibeHome.appendingPathComponent(".env"), encoding: .utf8),
           let token = Self.dotenvToken(text) { return token }
        for service in ["ai.mistral.vibe", "vibe"] {
            if let data = access.keychain(service, "MISTRAL_API_KEY", interactive),
               let token = String(data: data, encoding: .utf8), !token.isEmpty { return token }
        }
        throw UsageError.credentialsUnavailable("Sign in with Vibe to view limits")
    }

    // Read only the literal key; never source shell code or expand substitutions.
    static func dotenvToken(_ text: String) -> String? {
        var token: String?
        for raw in text.components(separatedBy: .newlines) {
            var line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("export ") { line = String(line.dropFirst(7)).trimmingCharacters(in: .whitespaces) }
            guard let equal = line.firstIndex(of: "="), line[..<equal].trimmingCharacters(in: .whitespaces) == "MISTRAL_API_KEY" else { continue }
            var value = String(line[line.index(after: equal)...]).trimmingCharacters(in: .whitespaces)
            if let quote = value.first, quote == "\"" || quote == "'" {
                let rest = value.dropFirst()
                guard let end = rest.firstIndex(of: quote) else { continue }
                let suffix = rest[rest.index(after: end)...].trimmingCharacters(in: .whitespaces)
                guard suffix.isEmpty || suffix.hasPrefix("#") else { continue }
                value = String(rest[..<end])
            } else if let comment = value.range(of: #"\s+#"#, options: .regularExpression) {
                value = String(value[..<comment.lowerBound])
            }
            if !value.isEmpty { token = value }
        }
        return token
    }
}
