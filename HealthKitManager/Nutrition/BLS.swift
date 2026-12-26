import Foundation

/// Ein Lebensmittel mit Nährwerten je 100 g. `nil` heißt: im BLS nicht angegeben.
struct Food: Identifiable, Equatable {
    let id: String
    let name: String
    let kcal, protein, fat, carbs: Double?
    let tokens: [String]
}

/// Bundeslebensmittelschlüssel 4.0, Max Rubner-Institut (2025), CC BY 4.0, Auszug.
final class BLS {
    static let shared: BLS = {
        guard let url = Bundle.main.url(forResource: "bls", withExtension: "tsv"),
              let tsv = try? String(contentsOf: url, encoding: .utf8)
        else { fatalError("bls.tsv fehlt im App-Paket") }
        return BLS(tsv: tsv)
    }()

    let foods: [Food]
    private let byID: [String: Food]

    init(tsv: String) {
        foods = tsv.split(separator: "\n").compactMap { line in
            let f = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            guard f.count == 6 else { return nil }
            let words = Self.tokens(f[1])
            // "Hafer Flocken" soll auch über "Haferflocken" gefunden werden.
            let joined = zip(words, words.dropFirst()).map { $0 + $1 }
            return Food(id: f[0], name: f[1], kcal: Double(f[2]), protein: Double(f[3]),
                        fat: Double(f[4]), carbs: Double(f[5]), tokens: words + joined)
        }
        byID = Dictionary(foods.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    }

    subscript(id: String) -> Food? { byID[id] }

    private static func tokens(_ s: String) -> [String] {
        s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "de_DE"))
            .components(separatedBy: CharacterSet.alphanumerics.inverted).filter { $0.count > 1 }
    }

    /// Treffer mehrerer Suchanfragen ohne Dopplungen.
    func search(_ queries: [String]) -> [Food] {
        var seen = Set<String>()
        return queries.prefix(4).flatMap { search($0, limit: 12) }.filter { seen.insert($0.id).inserted }
    }

    /// Seltene Wörter zählen mehr; ganze Wörter mehr als Wortanfänge und Wortteile.
    func search(_ query: String, limit: Int = 25) -> [Food] {
        var scores = [Double](repeating: 0, count: foods.count)
        for term in Set(Self.tokens(query)) {
            let hits = foods.map { food in food.tokens.map { Self.similarity($0, term) }.max() ?? 0 }
            let weight = log(Double(foods.count) / Double(1 + hits.filter { $0 > 0 }.count))
            for i in hits.indices { scores[i] += hits[i] * weight }
        }
        return scores.indices.filter { scores[$0] > 0 }
            .sorted { (scores[$0], -foods[$0].tokens.count) > (scores[$1], -foods[$1].tokens.count) }
            .prefix(limit).map { foods[$0] }
    }

    private static func similarity(_ token: String, _ term: String) -> Double {
        if token == term { return 3 }
        if token.hasPrefix(term) { return 2 }
        if term.count > 3, token.contains(term) { return 1.5 }
        if token.count > 3, term.contains(token) { return 1 }
        return 0
    }
}
