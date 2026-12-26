import Testing
@testable import HealthKitManager

struct BLSTests {
    private func item(_ food: Food?, _ grams: Double) -> MealItem {
        MealItem(id: .init(), label: "x", grams: grams, food: food)
    }
    private func food(kcal: Double?, protein: Double?) -> Food {
        Food(id: "X", name: "X", kcal: kcal, protein: protein, fat: 1, carbs: 1, tokens: [])
    }

    @Test func bundledDataIsComplete() {
        #expect(BLS.shared.foods.count == 7140)
        #expect(BLS.shared["E111100"]?.kcal == 135)
    }

    @Test(arguments: [("Haferflocken", "Hafer Flocken"), ("Hühnerei gekocht", "Hühnerei gekocht"),
                      ("Apfel roh", "Apfel roh"), ("huhnerei roh", "Hühnerei roh")])
    func bestHit(query: String, name: String) {
        #expect(BLS.shared.search(query).first?.name == name)
    }

    @Test func multiSearchHasNoDuplicates() {
        let hits = BLS.shared.search(["Nudeln gekocht", "Teigwaren gekocht", "Nudeln gekocht"])
        #expect(hits.contains { $0.name == "Teigwaren eifrei, gekocht" })
        #expect(Set(hits.map(\.id)).count == hits.count)
    }

    @Test func emptyQueryFindsNothing() { #expect(BLS.shared.search(" ,").isEmpty) }

    @Test func nutrientsScaleWithGrams() throws {
        let n = Nutrients(items: [item(BLS.shared["E111100"], 200)])
        #expect(abs(try #require(n.kcal) - 270) < 0.01)
        #expect(abs(try #require(n.protein) - 26.35) < 0.01)
    }

    @Test func missingValueMakesTotalUnknown() {
        let n = Nutrients(items: [item(food(kcal: nil, protein: 10), 100), item(food(kcal: 100, protein: 5), 100)])
        #expect(n.kcal == nil)
        #expect(n.protein == 15)
    }

    @Test func itemWithoutFoodMakesTotalsUnknown() {
        let n = Nutrients(items: [item(nil, 100), item(food(kcal: 100, protein: 5), 100)])
        #expect(n == Nutrients(kcal: nil, protein: nil, carbs: nil, fat: nil))
    }

    @Test(arguments: [("12,5", 12.5), ("12.5", 12.5), (" 80 ", 80), ("5000", 5000), ("", nil), ("abc", nil),
                      ("0", nil), ("-3", nil), ("5001", nil), ("nan", nil)] as [(String, Double?)])
    func gramsParsing(text: String, expected: Double?) { #expect(Grams.parse(text) == expected) }
}
