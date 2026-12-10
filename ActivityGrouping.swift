import Foundation

// Presentation grouping only: keep provider/model counters and pricing intact.
// Scope ToolTokens to the selected period before grouping them into app cards.
struct AppTokens: Identifiable {
    let name: String
    let providers: [ToolTokens]
    var id: String { name }
    var total: Int64 { providers.reduce(0) { $0 + $1.total } }
    var input: Int64 { providers.reduce(0) { $0 + $1.input } }
    var output: Int64 { providers.reduce(0) { $0 + $1.output } }
    var incompleteSplit: Bool { providers.contains { $0.incompleteSplit } }

    private init(name: String, providers: [ToolTokens]) {
        self.name = name; self.providers = providers
    }

    static func grouped(_ tools: [ToolTokens]) -> [AppTokens] {
        Dictionary(grouping: tools.filter { $0.total > 0 }, by: \.name).map { name, providers in
            AppTokens(name: name, providers: providers.sorted {
                $0.total == $1.total ? $0.id < $1.id : $0.total > $1.total
            })
        }.sorted {
            $0.total == $1.total ? $0.name < $1.name : $0.total > $1.total
        }
    }
}
