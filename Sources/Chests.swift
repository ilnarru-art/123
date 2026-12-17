import Foundation
import CoreLocation

struct Chest: Identifiable, Hashable, Codable {
    let id: String
    let lat: Double
    let lon: Double
    let coins: Int
    let tier: Int        // 0 — обычный, 1 — редкий, 2 — легендарный
    let title: String

    var coordinate: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: lat, longitude: lon)
    }
}

/// Сундуки строятся из реальных мест OpenStreetMap (через Overpass API).
/// Чем труднодоступнее место, тем больше монет:
///   вершины, пещеры, водопады — легендарные,
///   леса, заповедники, родники, смотровые — редкие,
///   парки, площадки, жилые дворы — обычные.
enum OSMChests {
    // Несколько зеркал Overpass: если одно не отвечает, пробуем следующее
    static let endpoints: [URL] = [
        "https://overpass-api.de/api/interpreter",
        "https://overpass.kumi.systems/api/interpreter",
        "https://overpass.private.coffee/api/interpreter"
    ].compactMap { URL(string: $0) }
    /// Последняя ошибка загрузки (показывается в карточке сверху)
    static var lastError = ""
    static let userAgent = "CoinWalk/1.0 (+https://github.com/ilnarru-art/123)"

    // MARK: Загрузка

    /// nil — если не удалось загрузить ни один из двух запросов.
    static func fetch(around c: CLLocationCoordinate2D) async -> [Chest]? {
        let a = await run(areaQuery(c, d: 0.03))
        let b = await run(rareQuery(c, d: 0.15))
        if a == nil && b == nil { return nil }
        var seen = Set<String>()
        return ((a ?? []) + (b ?? [])).filter { seen.insert($0.id).inserted }
    }

    private static func bbox(_ c: CLLocationCoordinate2D, _ d: Double) -> String {
        let s = c.latitude - d, n = c.latitude + d
        let w = c.longitude - d * 1.5, e = c.longitude + d * 1.5
        return String(format: "(%.5f,%.5f,%.5f,%.5f)", s, w, n, e)
    }

    private static func areaQuery(_ c: CLLocationCoordinate2D, d: Double) -> String {
        let b = bbox(c, d)
        return """
        [out:json][timeout:25];
        (
          way["leisure"~"^(park|garden|playground|nature_reserve)$"]\(b);
          way["landuse"~"^(forest|meadow|cemetery|allotments|residential)$"]\(b);
          way["natural"~"^(wood|scrub|heath|beach)$"]\(b);
        );
        out center tags 400;
        """
    }

    private static func rareQuery(_ c: CLLocationCoordinate2D, d: Double) -> String {
        let b = bbox(c, d)
        return """
        [out:json][timeout:25];
        (
          node["natural"~"^(peak|cave_entrance|waterfall|spring)$"]\(b);
          node["tourism"="viewpoint"]\(b);
          node["historic"~"^(ruins|castle)$"]\(b);
        );
        out body 300;
        """
    }

    private struct Response: Decodable { let elements: [Element]? }
    private struct Element: Decodable {
        struct Center: Decodable { let lat: Double; let lon: Double }
        let type: String
        let id: Int
        let lat: Double?
        let lon: Double?
        let center: Center?
        let tags: [String: String]?
    }

    private static func run(_ query: String) async -> [Chest]? {
        let enc = query.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""
        var errs: [String] = []
        for url in endpoints {
            let host = url.host ?? "overpass"
            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            req.timeoutInterval = 40
            req.setValue(userAgent, forHTTPHeaderField: "User-Agent")
            req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            req.setValue("*/*", forHTTPHeaderField: "Accept")
            req.httpBody = "data=\(enc)".data(using: .utf8)
            do {
                let (data, resp) = try await URLSession.shared.data(for: req)
                let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
                guard code == 200 else {
                    errs.append("\(host) HTTP \(code)")
                    continue
                }
                if let decoded = try? JSONDecoder().decode(Response.self, from: data),
                   let elements = decoded.elements {
                    lastError = ""
                    return elements.compactMap(makeChest)
                }
                let head = String(decoding: data.prefix(50), as: UTF8.self)
                    .replacingOccurrences(of: "\n", with: " ")
                errs.append("\(host) ответ: \(head)")
            } catch {
                errs.append("\(host) \(error.localizedDescription)")
            }
        }
        lastError = errs.joined(separator: "; ")
        return nil
    }

    // MARK: Превращаем объект OSM в сундук

    private static func makeChest(_ e: Element) -> Chest? {
        guard let tags = e.tags, let kind = classify(tags) else { return nil }
        guard let lat = e.lat ?? e.center?.lat, let lon = e.lon ?? e.center?.lon else { return nil }
        let id = "osm_\(e.type)_\(e.id)"
        let u = Double(stableHash(id) % 1000) / 1000
        let coins = max(5, Int(Double(kind.base) * (0.8 + 0.4 * u)))
        return Chest(id: id, lat: lat, lon: lon, coins: coins, tier: kind.tier,
                     title: tags["name"] ?? kind.title)
    }

    private static func classify(_ t: [String: String]) -> (tier: Int, base: Int, title: String)? {
        switch t["natural"] {
        case "peak":
            let ele = Double(t["ele"] ?? "") ?? 0
            return (2, min(2000, 700 + Int(ele / 2)), "Вершина")
        case "cave_entrance": return (2, 900, "Пещера")
        case "waterfall": return (2, 800, "Водопад")
        case "spring": return (1, 250, "Родник")
        case "wood", "scrub", "heath", "beach": return (1, 120, "Дикое место")
        default: break
        }
        if t["tourism"] == "viewpoint" { return (1, 250, "Смотровая") }
        if t["historic"] == "ruins" || t["historic"] == "castle" { return (1, 250, "Старые руины") }
        switch t["leisure"] {
        case "nature_reserve": return (1, 150, "Заповедник")
        case "park", "garden": return (0, 40, "Парк")
        case "playground": return (0, 25, "Детская площадка")
        default: break
        }
        switch t["landuse"] {
        case "forest": return (1, 120, "Лес")
        case "meadow", "allotments": return (0, 40, "Луг")
        case "cemetery": return (0, 40, "Тихий уголок")
        case "residential": return (0, 20, "Двор")
        default: return nil
        }
    }

    private static func stableHash(_ s: String) -> UInt64 {
        var h: UInt64 = 14695981039346656037
        for b in s.utf8 { h ^= UInt64(b); h = h &* 1099511628211 }
        return h
    }

    // MARK: Кэш на диске (чтобы сундуки были видны без сети)

    private static var cacheURL: URL? {
        guard let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
        else { return nil }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("chests.json")
    }

    static func loadCache() -> [String: Chest] {
        guard let url = cacheURL, let data = try? Data(contentsOf: url),
              let list = try? JSONDecoder().decode([Chest].self, from: data) else { return [:] }
        return Dictionary(list.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
    }

    static func saveCache(_ known: [String: Chest]) {
        guard let url = cacheURL, let data = try? JSONEncoder().encode(Array(known.values)) else { return }
        try? data.write(to: url, options: .atomic)
    }
}
