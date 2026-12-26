import Foundation

@MainActor
final class NutritionViewModel: ObservableObject {
    @Published var text = ""
    @Published var draft: [MealItem] = []
    @Published private(set) var day: NutritionDay?
    @Published private(set) var recent: [LoggedMeal] = []
    @Published private(set) var error: NutritionError?
    @Published private(set) var isBusy = false
    @Published private(set) var needsPermission = false

    private let store: NutritionStoring
    private let analyze: (String) async throws -> [MealItem]
    private let now: () -> Date

    init(store: NutritionStoring, analyze: @escaping (String) async throws -> [MealItem], now: @escaping () -> Date = Date.init) {
        self.store = store
        self.analyze = analyze
        self.now = now
    }

    var canSave: Bool {
        !draft.isEmpty && draft.allSatisfy { $0.food != nil && Grams.isValid($0.grams) } && store.canWrite
    }

    func open() async {
        do { try await store.authorize() } catch { show(error) }
        needsPermission = !store.canWrite
        await refresh()
    }

    func refresh() async {
        do { day = try await store.day(now()) } catch { show(error) }
    }

    func loadRecent() async {
        var titles = Set<String>()
        let meals = (try? await store.recent(days: 30)) ?? []
        recent = Array(meals.filter { !$0.items.isEmpty && titles.insert($0.title).inserted }.prefix(10))
    }

    func analyzeText() async {
        let meal = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !meal.isEmpty else { return }
        await run { self.draft = try await self.analyze(meal) }
    }

    func addFood(_ food: Food) {
        draft.append(MealItem(id: UUID(), label: food.name, grams: 100, food: food))
    }

    func reuse(_ meal: LoggedMeal) {
        error = nil
        text = meal.title
        draft = meal.items.map { MealItem(id: UUID(), label: $0.label, grams: $0.grams, food: $0.food) }
    }

    /// `true`, wenn die Mahlzeit gespeichert wurde.
    func save() async -> Bool {
        guard canSave else { return false }
        let title = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let done = await run {
            try await self.store.save(self.draft, title: title.isEmpty ? self.draft.map(\.label).joined(separator: ", ") : title, date: self.now())
            self.draft = []
            self.text = ""
        }
        if done { await refresh() }
        return done
    }

    func delete(_ meal: LoggedMeal) async {
        await run { try await self.store.delete(meal.id) }
        await refresh()
    }

    /// Lässt nur einen Vorgang gleichzeitig zu.
    @discardableResult
    private func run(_ work: () async throws -> Void) async -> Bool {
        guard !isBusy else { return false }
        isBusy = true
        error = nil
        defer { isBusy = false }
        do { try await work(); return true } catch { show(error); return false }
    }

    private func show(_ error: Error) {
        let known = NutritionError(error)
        self.error = known == .cancelled ? nil : known
    }
}
