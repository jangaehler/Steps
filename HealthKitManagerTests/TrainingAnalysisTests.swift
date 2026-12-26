import Foundation
import Testing
@testable import HealthKitManager

struct TrainingAnalysisTests {
    private func day(_ n: Nutrients, meals: Int = 1, other: Double = 0) -> NutritionDay {
        let meal = LoggedMeal(id: UUID(), date: .now, title: "x", nutrients: n, items: [])
        return NutritionDay(totals: n, meals: Array(repeating: meal, count: meals), otherKcal: other)
    }

    @Test func lineContainsTotals() throws {
        let line = try #require(NutritionSummary.promptLine(day(Nutrients(kcal: 450, protein: 82, carbs: 160, fat: 48))))
        for value in ["450 kcal", "82 g", "160 g", "48 g"] { #expect(line.contains(value)) }
    }

    @Test func noMealsGivesNil() {
        #expect(NutritionSummary.promptLine(nil) == nil)
        #expect(NutritionSummary.promptLine(day(Nutrients(kcal: 0, protein: 0, carbs: 0, fat: 0), meals: 0)) == nil)
    }

    @Test func otherAppsCountAsEaten() {
        #expect(NutritionSummary.promptLine(day(Nutrients(kcal: 300), meals: 0, other: 300)) != nil)
    }

    @Test func unknownValuesAreOmitted() throws {
        let line = try #require(NutritionSummary.promptLine(day(Nutrients(kcal: 450, protein: nil, carbs: 160, fat: nil))))
        #expect(line.contains("160 g"))
        #expect(!line.contains("?"))
        #expect(line.components(separatedBy: " g").count == 2)
    }
}
