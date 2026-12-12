import Foundation

struct IndicatorSeed: Codable, Sendable {
    let category: String
    let canonical: String
    let aliases: [String]
    let units: [String]
    let loinc: String?
}

enum IndicatorCatalog {
    /// 优先从与桌面端共享的 indicators.json 加载,确保双端指标词典单一数据源;
    /// 无 Bundle 资源时回退到由 `scripts/sync_shared_resources.sh` 自动生成的同源词典。
    static let defaults: [IndicatorSeed] = loadFromBundle() ?? indicatorCatalogFallback

    private static func loadFromBundle() -> [IndicatorSeed]? {
        let bundles = [Bundle.main] + Bundle.allBundles
        for bundle in bundles {
            if let url = bundle.url(forResource: "indicators", withExtension: "json"),
               let data = try? Data(contentsOf: url),
               let parsed = try? JSONDecoder().decode([IndicatorSeed].self, from: data),
               !parsed.isEmpty {
                return parsed
            }
        }
        return nil
    }
}
