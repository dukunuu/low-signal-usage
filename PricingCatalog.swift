import Foundation

// All rates are USD per million tokens, shared by estimates and the UI.
struct ModelRate {
    let source: String
    var minimumPrompt: Int64 = 0
    let input: Double
    let output: Double
    let cacheRead: Double?
    let cacheWrite: Double?
    let cacheWrite1h: Double?
    var tiers: [ModelRate] = []

    func cost(input: Int64, output: Int64, cached: Int64, write: Int64, longWrite: Int64) -> Double? {
        let size = input + cached + write
        let rate = tiers.last(where: { size >= $0.minimumPrompt }) ?? self
        guard cached == 0 || rate.cacheRead != nil, write - longWrite <= 0 || rate.cacheWrite != nil,
              longWrite == 0 || rate.cacheWrite1h != nil else { return nil }
        return (Double(input) * rate.input + Double(output) * rate.output + Double(cached) * (rate.cacheRead ?? 0)
            + Double(max(0, write - longWrite)) * (rate.cacheWrite ?? 0) + Double(longWrite) * (rate.cacheWrite1h ?? 0)) / 1_000_000
    }
}

// Exact Mistral-hosted model IDs, not prices from another hosting provider.
// Sources and verification date: research/mistral-model-pricing.md.
// Vibe aliases use the first-party CLI's estimates, not subscription charges.
enum MistralPricing {
    static func rates(model: String) -> ModelRate? {
        let input: Double, output: Double, cached: Double
        let source: String
        switch model {
        case "mistral-large-4", "mistral-large-4-0", "mistral-large-latest":
            (input, output, cached) = (0.7, 2.1, 0.07)
            source = "Mistral published rates"
        case "deepseek-v4-1-flash-1017":
            (input, output, cached) = (0.3, 1.2, 0.007)
            source = "Mistral published rates"
        case "glm-5-2", "zai-glm-5-2":
            (input, output, cached) = (1.4, 4.4, 0.14)
            source = "Mistral published rates"
        case "glm-5-3", "zai-glm-5-3", "zai-glm-5", "zai-glm-latest":
            (input, output, cached) = (1.4, 4.4, 0.14)
            source = "Mistral published rates"
        case "glm-5-3-flash", "zai-glm-5-3-flash":
            (input, output, cached) = (0.15, 0.5, 0.03)
            source = "Mistral published rates"
        case "mistral-vibe-cli-latest":
            (input, output, cached) = (1.5, 7.5, 0.15)
            source = "Vibe CLI v3.1.0 estimate"
        case "mistral-vibe-cli-fast":
            // The CLI leaves cached_input_price unset: cache uses input_price.
            (input, output, cached) = (0.1, 0.3, 0.1)
            source = "Vibe CLI v3.1.0 estimate"
        default: return nil
        }
        return ModelRate(source: source, input: input, output: output, cacheRead: cached,
                         cacheWrite: nil, cacheWrite1h: nil)
    }
}

struct PricingCatalog {
    private var models: [String: [String: Any]] = [:]
    private var updated: Date?
    private var attempted = Date.distantPast
    private(set) var status = "Pricing not loaded"
    private let cache: URL

    init(home: URL) {
        cache = home.appendingPathComponent(".cache/low-signal-usage/openrouter.json")
        if let data = try? Data(contentsOf: cache), load(data) {
            updated = (try? cache.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            status = "OpenRouter · cached rates"
        }
    }
    @discardableResult mutating func load(_ data: Data) -> Bool {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let rows = root["data"] as? [[String: Any]], !rows.isEmpty else { return false }
        var result: [String: [String: Any]] = [:]
        for row in rows {
            guard let id = row["id"] as? String, let pricing = row["pricing"] as? [String: Any] else { continue }
            result[id] = pricing
        }
        guard !result.isEmpty else { return false }
        models = result
        return true
    }
    mutating func refresh() async {
        guard Date().timeIntervalSince(attempted) > 300,
              updated.map({ Date().timeIntervalSince($0) > 86400 }) ?? true else { return }
        attempted = Date()
        do {
            let config = URLSessionConfiguration.ephemeral
            config.httpCookieStorage = nil
            config.urlCache = nil
            let session = URLSession(configuration: config)
            defer { session.finishTasksAndInvalidate() }
            var request = URLRequest(url: URL(string: "https://openrouter.ai/api/v1/models")!)
            request.timeoutInterval = 15
            let (data, response) = try await session.data(for: request)
            guard (response as? HTTPURLResponse)?.statusCode == 200, load(data) else { throw URLError(.badServerResponse) }
            updated = Date()
            status = "OpenRouter · updated today"
            try? FileManager.default.createDirectory(at: cache.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? data.write(to: cache, options: .atomic)
        } catch {
            status = models.isEmpty ? "Pricing offline · using fallback rates" : "OpenRouter offline · cached rates"
        }
    }
    func cost(model: String, input: Int64, output: Int64, cached: Int64, write: Int64, longWrite: Int64) -> Double? {
        rates(model: model)?.cost(input: input, output: output, cached: cached, write: write, longWrite: longWrite)
    }
    func rates(model: String) -> ModelRate? {
        let vendor: String
        if model.hasPrefix("claude-") { vendor = "anthropic/" }
        else if model.hasPrefix("gemini-") { vendor = "google/" }
        else if ["mistral-", "ministral-", "mixtral-", "devstral-", "codestral-", "voxtral-", "magistral-"].contains(where: { model.hasPrefix($0) }) {
            vendor = "mistralai/"
        } else { vendor = "openai/" }
        let id = model.contains("/") ? model : vendor + model
        // Normalize dated Claude snapshots, numeric version separators, and Antigravity
        // reasoning-effort suffixes only; never fuzzy-match a different model, variant, or batch tier.
        func normalize(_ value: String) -> String {
            value.replacingOccurrences(of: #"-\d{8}$"#, with: "", options: .regularExpression)
                .replacingOccurrences(of: #"(claude-(?:opus|sonnet|haiku|fable)-\d+)-(\d+)$"#, with: "$1.$2", options: .regularExpression)
        }
        let normalized = normalize(id)
        let effortStripped = normalize(id.replacingOccurrences(of: #"-(?:low|medium|high|xhigh)$"#, with: "", options: .regularExpression))
        guard var raw = models[id] ?? models[normalized] ?? models[effortStripped] else { return nil }
        func convert(_ raw: [String: Any], threshold: Int64 = 0) -> ModelRate? {
            guard let i = value(raw["prompt"]), let o = value(raw["completion"]) else { return nil }
            return ModelRate(source: "OpenRouter", minimumPrompt: threshold, input: i * 1_000_000, output: o * 1_000_000,
                cacheRead: value(raw["input_cache_read"]).map { $0 * 1_000_000 },
                cacheWrite: value(raw["input_cache_write"]).map { $0 * 1_000_000 },
                cacheWrite1h: value(raw["input_cache_write_1h"]).map { $0 * 1_000_000 })
        }
        guard var rate = convert(raw) else { return nil }
        if let overrides = raw["overrides"] as? [[String: Any]] {
            for tier in overrides.sorted(by: { (value($0["min_prompt_tokens"]) ?? 0) < (value($1["min_prompt_tokens"]) ?? 0) }) {
                guard let threshold = value(tier["min_prompt_tokens"]), threshold < Double(Int64.max) else { continue }
                raw.merge(tier) { _, new in new }
                if let converted = convert(raw, threshold: Int64(threshold)) { rate.tiers.append(converted) }
            }
        }
        return rate
    }
    private func value(_ value: Any?) -> Double? {
        let n = (value as? String).flatMap(Double.init) ?? (value as? NSNumber)?.doubleValue
        return n.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil }
    }
}
