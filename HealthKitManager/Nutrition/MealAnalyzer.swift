import Foundation

/// Die KI erkennt Lebensmittel und Mengen und wählt aus BLS-Treffern. Nährwerte liefert sie nicht.
struct MealAnalyzer {
    private let model: JSONModel
    private let bls: BLS

    init(model: JSONModel, bls: BLS = .shared) {
        self.model = model
        self.bls = bls
    }

    private struct Found: Decodable {
        struct Item: Decodable { let text: String; let suche: [String]; let gramm: Double }
        let items: [Item]
    }
    private struct Picks: Decodable { let codes: [String] }

    func analyze(_ text: String) async throws -> [MealItem] {
        do {
            let found = try JSONDecoder().decode(Found.self, from: try await model.ask(
                instructions: Self.splitInstructions, input: text, schema: Self.foundSchema)).items
            guard !found.isEmpty else { throw NutritionError.noFoodFound }

            let candidates = found.map { bls.search($0.suche) }
            let list = zip(found, candidates).enumerated().map { index, pair in
                (["\(index + 1). \(pair.0.text)"] + pair.1.map { "\($0.id) \($0.name)" }).joined(separator: "\n")
            }.joined(separator: "\n\n")
            let codes = try JSONDecoder().decode(Picks.self, from: try await model.ask(
                instructions: Self.pickInstructions, input: "Mahlzeit: \(text)\n\n\(list)", schema: Self.picksSchema)).codes
            guard codes.count == found.count else { throw NutritionError.invalidAnswer }

            return found.indices.map { i in
                MealItem(id: UUID(), label: found[i].text, grams: min(max(found[i].gramm, 0), Grams.maximum),
                         food: candidates[i].first { $0.id == codes[i] })
            }
        } catch { throw NutritionError(error) }
    }

    private static let splitInstructions = """
        Zerlege die Mahlzeit in einzelne Lebensmittel. text: kurze Bezeichnung in der Sprache der Eingabe. \
        gramm: geschätzte verzehrte Gesamtmenge des essbaren Anteils in Gramm. suche: 2 bis 4 verschiedene deutsche \
        Suchanfragen für den Bundeslebensmittelschlüssel mit Synonymen und Oberbegriffen, samt Zubereitung, ohne \
        Marken, z. B. "Hühnerei gekocht" oder für Nudeln auch "Teigwaren gekocht". Enthält die Eingabe kein \
        Lebensmittel, gib eine leere Liste zurück.
        """
    private static let pickInstructions = """
        Wähle je nummeriertem Lebensmittel den am besten passenden Code aus seiner Kandidatenliste. Ohne genaue \
        Angabe nimm die übliche verzehrfertige Form. Passt keiner, gib "" zurück. codes hat genau einen Eintrag je \
        Lebensmittel, in derselben Reihenfolge.
        """

    private static func object(_ properties: [String: Any]) -> [String: Any] {
        ["type": "object", "properties": properties, "required": properties.keys.sorted(), "additionalProperties": false]
    }
    private static func array(_ items: [String: Any]) -> [String: Any] { ["type": "array", "items": items] }
    private static let foundSchema = object(["items": array(object([
        "text": ["type": "string"], "suche": array(["type": "string"]), "gramm": ["type": "number"]]))])
    private static let picksSchema = object(["codes": array(["type": "string"])])
}
