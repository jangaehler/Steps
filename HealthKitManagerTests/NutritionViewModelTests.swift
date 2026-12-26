import Foundation
import Testing
@testable import HealthKitManager

@MainActor private final class FakeStore: @preconcurrency NutritionStoring {
    var canWrite = true
    var saved: [(items: [MealItem], title: String, date: Date)] = []
    var days: [Date] = []
    var failSave = false
    func authorize() async throws {}
    func day(_ date: Date) async throws -> NutritionDay {
        days.append(date)
        return NutritionDay(totals: Nutrients(kcal: Double(days.count)), meals: [], otherKcal: 0)
    }
    func recent(days: Int) async throws -> [LoggedMeal] { [] }
    func save(_ items: [MealItem], title: String, date: Date) async throws {
        try await Task.sleep(for: .milliseconds(30))
        if failSave { throw NutritionError.healthUnavailable }
        saved.append((items, title, date))
    }
    var deleted = 0
    func delete(_ id: UUID) async throws { deleted += 1 }
}

@MainActor struct NutritionViewModelTests {
    private let egg = Food(id: "E1", name: "Ei", kcal: 100, protein: 1, fat: 1, carbs: 1, tokens: [])
    private func item(_ grams: Double = 100, food: Bool = true) -> MealItem {
        MealItem(id: UUID(), label: "Ei", grams: grams, food: food ? egg : nil)
    }
    private func model(_ store: FakeStore, now: @escaping () -> Date = Date.init,
                       analyze: @escaping (String) async throws -> [MealItem] = { _ in [] }) -> NutritionViewModel {
        NutritionViewModel(store: store, analyze: analyze, now: now)
    }

    @Test func doubleSaveStoresOnce() async {
        let store = FakeStore(), vm = model(store)
        vm.draft = [item()]
        async let a = vm.save()
        async let b = vm.save()
        let results = await [a, b]
        #expect(store.saved.count == 1)
        #expect(results.filter { $0 }.count == 1)
    }

    @Test func analysisFillsDraft() async {
        let vm = model(FakeStore()) { text in [MealItem(id: UUID(), label: text, grams: 1, food: nil)] }
        vm.text = "  Ei \n"
        await vm.analyzeText()
        #expect(vm.draft.map(\.label) == ["Ei"])
        #expect(vm.error == nil)
    }

    @Test func failedAnalysisKeepsText() async {
        let vm = model(FakeStore()) { _ in throw NutritionError.signedOut }
        vm.text = "2 Eier"
        await vm.analyzeText()
        #expect(vm.text == "2 Eier")
        #expect(vm.error == .signedOut)
        #expect(!vm.isBusy)
    }

    @Test func failedSaveKeepsDraft() async {
        let store = FakeStore(), vm = model(store)
        store.failSave = true
        vm.text = "Ei"; vm.draft = [item()]
        #expect(await vm.save() == false)
        #expect(vm.draft.count == 1)
        #expect(vm.text == "Ei")
        #expect(vm.error == .healthUnavailable)
    }

    @Test func savedMealClearsDraftAndReloads() async {
        let store = FakeStore(), vm = model(store)
        vm.text = "2 Eier"; vm.draft = [item()]
        #expect(await vm.save())
        #expect(store.saved[0].title == "2 Eier")
        #expect(vm.draft.isEmpty && vm.text.isEmpty)
        #expect(vm.day?.totals.kcal == 1)
    }

    @Test func titleFallsBackToLabels() async {
        let store = FakeStore(), vm = model(store)
        vm.draft = [item(), item()]
        _ = await vm.save()
        #expect(store.saved[0].title == "Ei, Ei")
    }

    @Test func cannotSaveIncompleteDraft() {
        let store = FakeStore(), vm = model(store)
        #expect(!vm.canSave)
        vm.draft = [item(), item(food: false)]
        #expect(!vm.canSave)
        vm.draft = [item(0)]
        #expect(!vm.canSave)
        vm.draft = [item(5001)]
        #expect(!vm.canSave)
        vm.draft = [item()]
        #expect(vm.canSave)
        store.canWrite = false
        #expect(!vm.canSave)
    }

    @Test func refreshUsesNewDayAfterMidnight() async {
        var now = Date(timeIntervalSince1970: 1_800_000_000)
        let store = FakeStore(), vm = model(store, now: { now })
        await vm.refresh()
        now.addTimeInterval(86_400)
        await vm.refresh()
        #expect(store.days == [now.addingTimeInterval(-86_400), now])
    }

    private func meal(_ title: String) -> LoggedMeal {
        LoggedMeal(id: UUID(), date: .now, title: title, nutrients: Nutrients(), items: [item(80)])
    }
    private func slowModel(_ store: FakeStore) -> NutritionViewModel {
        model(store) { _ in
            try? await Task.sleep(for: .milliseconds(150))   // reagiert absichtlich nicht auf Abbruch
            return [MealItem(id: UUID(), label: "alt", grams: 1, food: nil)]
        }
    }

    @Test func deleteWorksDuringAnalysis() async throws {
        let store = FakeStore(), vm = slowModel(store)
        vm.text = "Ei"
        let running = Task { await vm.analyzeText() }
        try await Task.sleep(for: .milliseconds(30))
        await vm.delete(meal("x"))
        #expect(store.deleted == 1)
        await running.value
    }

    @Test func oldAnalysisDoesNotOverwriteRepeatedMeal() async throws {
        let vm = slowModel(FakeStore())
        vm.text = "Ei"
        let running = Task { await vm.analyzeText() }
        try await Task.sleep(for: .milliseconds(30))
        vm.reuse(meal("Frühstück"))
        await running.value
        try await Task.sleep(for: .milliseconds(200))
        #expect(vm.draft.map(\.grams) == [80])
    }

    @Test func permissionHintClearsAfterGrant() async {
        let store = FakeStore(), vm = model(store)
        store.canWrite = false
        await vm.open()
        #expect(vm.needsPermission)
        store.canWrite = true
        await vm.refresh()
        #expect(!vm.needsPermission)
    }

    @Test func signedOutErrorCanBeCleared() async {
        let vm = model(FakeStore()) { _ in throw NutritionError.signedOut }
        vm.text = "Ei"
        await vm.analyzeText()
        vm.clearError()
        #expect(vm.error == nil)
    }

    @Test func replacingFoodRenamesOnlyManualRows() {
        let vm = model(FakeStore())
        let pear = Food(id: "P1", name: "Birne", kcal: 1, protein: 1, fat: 1, carbs: 1, tokens: [])
        vm.addFood(egg)
        vm.draft.append(MealItem(id: UUID(), label: "Omas Ei", grams: 50, food: egg))
        for row in vm.draft { vm.replaceFood(in: row.id, with: pear) }
        #expect(vm.draft.map(\.label) == ["Birne", "Omas Ei"])
        #expect(vm.draft.map { $0.food?.id } == ["P1", "P1"])
        #expect(vm.draft.map(\.grams) == [100, 50])
    }

    @Test func reuseCreatesNewDraft() {
        let vm = model(FakeStore()), old = item(80)
        vm.reuse(LoggedMeal(id: UUID(), date: .now, title: "Frühstück", nutrients: Nutrients(), items: [old]))
        #expect(vm.text == "Frühstück")
        #expect(vm.draft.map(\.grams) == [80])
        #expect(vm.draft.map { $0.food?.id } == ["E1"])
        #expect(vm.draft[0].id != old.id)
    }
}
