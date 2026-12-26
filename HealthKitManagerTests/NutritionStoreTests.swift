import Foundation
import HealthKit
import Testing
@testable import HealthKitManager

struct NutritionStoreTests {
    private let bls = BLS(tsv: "E1\tEi\t100\t10\t8\t1\nK1\tOhne Energie\t\t5\t5\t5\nL1\tLeer\t\t\t\t\n")
    private let date = Date(timeIntervalSince1970: 1_800_000_000)
    private func item(_ code: String, _ grams: Double) -> MealItem { MealItem(id: UUID(), label: "L-" + code, grams: grams, food: bls[code]) }

    @Test func correlationRoundTrip() throws {
        let c = try #require(NutritionStore.correlation(items: [item("E1", 150), item("E1", 50)], title: "Eier", date: date))
        let meal = NutritionStore.meal(from: c, bls: bls)
        #expect(meal.title == "Eier")
        #expect(meal.date == date)
        #expect(meal.nutrients == Nutrients(kcal: 200, protein: 20, carbs: 2, fat: 16))
        #expect(meal.items.map(\.label) == ["L-E1", "L-E1"])
        #expect(meal.items.map(\.grams) == [150, 50])
        #expect(meal.items.map { $0.food?.id } == ["E1", "E1"])
    }

    @Test func unknownNutrientIsNotSaved() throws {
        let c = try #require(NutritionStore.correlation(items: [item("K1", 100)], title: "x", date: date))
        #expect(c.objects.count == 3)
        #expect(c.objects(for: HKQuantityType(.dietaryEnergyConsumed)).isEmpty)
        #expect(NutritionStore.meal(from: c, bls: bls).nutrients.kcal == nil)
    }

    @Test func nothingKnownGivesNil() {
        #expect(NutritionStore.correlation(items: [item("L1", 100)], title: "x", date: date) == nil)
    }

    @Test func brokenMetadataStillShowsMeal() {
        let sample = HKQuantitySample(type: HKQuantityType(.dietaryEnergyConsumed), quantity: .init(unit: .kilocalorie(), doubleValue: 5), start: date, end: date)
        let c = HKCorrelation(type: HKCorrelationType(.food), start: date, end: date, objects: [sample], metadata: ["NutritionItems": "kaputt"])
        let meal = NutritionStore.meal(from: c, bls: bls)
        #expect(meal.items.isEmpty)
        #expect(meal.nutrients.kcal == 5)
        #expect(!meal.title.isEmpty)
    }

    @Test func otherAppsDifference() {
        func own(_ kcal: Double?) -> LoggedMeal { LoggedMeal(id: UUID(), date: date, title: "x", nutrients: Nutrients(kcal: kcal), items: []) }
        #expect(NutritionStore.otherKcal(total: 1000, own: [own(600), own(50), own(nil)]) == 350)
        #expect(NutritionStore.otherKcal(total: 650.3, own: [own(650)]) == 0)
        #expect(NutritionStore.otherKcal(total: 600, own: [own(650)]) == 0)
    }
}
