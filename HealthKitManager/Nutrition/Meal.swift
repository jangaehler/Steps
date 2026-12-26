import Foundation

struct MealItem: Identifiable, Equatable {
    let id: UUID
    var label: String
    var grams: Double
    var food: Food?
}

/// Summen einer Mahlzeit. Fehlt ein Wert bei einem Lebensmittel, ist die Summe unbekannt (`nil`).
struct Nutrients: Equatable {
    var kcal, protein, carbs, fat: Double?
}

extension Nutrients {
    init(items: [MealItem]) {
        func sum(_ value: (Food) -> Double?) -> Double? {
            var total = 0.0
            for item in items {
                guard let food = item.food, let per100 = value(food) else { return nil }
                total += per100 * item.grams / 100
            }
            return total
        }
        self.init(kcal: sum(\.kcal), protein: sum(\.protein), carbs: sum(\.carbs), fat: sum(\.fat))
    }
}

enum Grams {
    static let maximum = 5000.0

    static func isValid(_ grams: Double) -> Bool { grams > 0 && grams <= maximum }

    /// Akzeptiert Komma und Punkt als Dezimalzeichen.
    static func parse(_ text: String) -> Double? {
        let number = text.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")
        return Double(number).flatMap { isValid($0) ? $0 : nil }
    }
}
