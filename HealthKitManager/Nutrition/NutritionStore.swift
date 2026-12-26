import Foundation
import HealthKit

struct LoggedMeal: Identifiable {
    let id: UUID
    let date: Date
    let title: String
    let nutrients: Nutrients
    let items: [MealItem]
}

struct NutritionDay {
    var totals: Nutrients
    var meals: [LoggedMeal]
    /// Energie aus anderen Apps.
    var otherKcal: Double
}

protocol NutritionStoring {
    var canWrite: Bool { get }
    func authorize() async throws
    func day(_ date: Date) async throws -> NutritionDay
    func recent(days: Int) async throws -> [LoggedMeal]
    func save(_ items: [MealItem], title: String, date: Date) async throws
    func delete(_ id: UUID) async throws
}

/// Mahlzeiten liegen ausschließlich in Apple Health.
final class NutritionStore: NutritionStoring {
    private static let itemsKey = "NutritionItems"
    private static let food = HKCorrelationType(.food)
    private static let nutrients: [(path: WritableKeyPath<Nutrients, Double?>, type: HKQuantityType, unit: HKUnit)] = [
        (\.kcal, HKQuantityType(.dietaryEnergyConsumed), .kilocalorie()),
        (\.protein, HKQuantityType(.dietaryProtein), .gram()),
        (\.carbs, HKQuantityType(.dietaryCarbohydrates), .gram()),
        (\.fat, HKQuantityType(.dietaryFatTotal), .gram()),
    ]

    private struct SavedItem: Codable { let code: String?; let label: String; let grams: Double }

    private let store: HKHealthStore
    /// Erst bei Bedarf laden, damit der App-Start schnell bleibt.
    private lazy var bls = BLS.shared

    init(store: HKHealthStore = .init()) { self.store = store }

    // MARK: Umwandlung

    /// `nil`, wenn kein einziger Nährwert bekannt ist.
    static func correlation(items: [MealItem], title: String, date: Date) -> HKCorrelation? {
        let values = Nutrients(items: items)
        let samples = nutrients.compactMap { n in
            values[keyPath: n.path].map {
                HKQuantitySample(type: n.type, quantity: .init(unit: n.unit, doubleValue: $0), start: date, end: date)
            }
        }
        guard !samples.isEmpty else { return nil }
        let saved = items.map { SavedItem(code: $0.food?.id, label: $0.label, grams: $0.grams) }
        let json = (try? JSONEncoder().encode(saved)).map { String(decoding: $0, as: UTF8.self) } ?? "[]"
        return HKCorrelation(type: food, start: date, end: date, objects: Set(samples),
                             metadata: [HKMetadataKeyFoodType: title, itemsKey: json])
    }

    static func meal(from correlation: HKCorrelation, bls: BLS) -> LoggedMeal {
        var values = Nutrients()
        for n in nutrients {
            values[keyPath: n.path] = (correlation.objects(for: n.type).first as? HKQuantitySample)?.quantity.doubleValue(for: n.unit)
        }
        let json = correlation.metadata?[itemsKey] as? String ?? ""
        let saved = (try? JSONDecoder().decode([SavedItem].self, from: Data(json.utf8))) ?? []
        return LoggedMeal(
            id: correlation.uuid, date: correlation.startDate,
            title: correlation.metadata?[HKMetadataKeyFoodType] as? String ?? String(localized: "nutrition_meal"),
            nutrients: values,
            items: saved.map { MealItem(id: UUID(), label: $0.label, grams: $0.grams, food: $0.code.flatMap { bls[$0] }) })
    }

    static func otherKcal(total: Double, own: [LoggedMeal]) -> Double {
        let rest = total - own.compactMap(\.nutrients.kcal).reduce(0, +)
        return rest < 0.5 ? 0 : rest
    }

    // MARK: Apple Health

    var canWrite: Bool { Self.nutrients.allSatisfy { store.authorizationStatus(for: $0.type) == .sharingAuthorized } }

    func authorize() async throws {
        guard HKHealthStore.isHealthDataAvailable() else { throw NutritionError.healthUnavailable }
        // Nur die Mengentypen: Für Korrelationen löst HealthKit sonst eine Ausnahme aus.
        let types = Set(Self.nutrients.map(\.type))
        do { try await store.requestAuthorization(toShare: types, read: types) } catch { throw NutritionError.healthUnavailable }
    }

    func day(_ date: Date) async throws -> NutritionDay {
        let start = Calendar.current.startOfDay(for: date)
        let end = Calendar.current.date(byAdding: .day, value: 1, to: start)!
        var totals = Nutrients()
        for n in Self.nutrients { totals[keyPath: n.path] = try await sum(n.type, n.unit, start, end) }
        let own = try await meals(from: start, to: end)
        return NutritionDay(totals: totals, meals: own.sorted { $0.date < $1.date },
                            otherKcal: Self.otherKcal(total: totals.kcal ?? 0, own: own))
    }

    func recent(days: Int) async throws -> [LoggedMeal] {
        let now = Date()
        return try await meals(from: Calendar.current.date(byAdding: .day, value: -days, to: now)!, to: now)
    }

    func save(_ items: [MealItem], title: String, date: Date) async throws {
        guard let correlation = Self.correlation(items: items, title: title, date: date) else { throw NutritionError.invalidAnswer }
        do { try await store.save(correlation) } catch { throw NutritionError.healthUnavailable }
    }

    func delete(_ id: UUID) async throws {
        do {
            guard let meal = try await own(HKQuery.predicateForObject(with: id)).first else { return }
            // Die enthaltenen Werte bleiben sonst in Apple Health zurück.
            try await store.delete([meal] + Array(meal.objects))
        } catch { throw NutritionError.healthUnavailable }
    }

    private func meals(from start: Date, to end: Date) async throws -> [LoggedMeal] {
        do {
            return try await own(HKQuery.predicateForSamples(withStart: start, end: end, options: .strictStartDate))
                .map { Self.meal(from: $0, bls: bls) }
        } catch { throw NutritionError.healthUnavailable }
    }

    /// Nur Mahlzeiten dieser App, neueste zuerst.
    private func own(_ predicate: NSPredicate) async throws -> [HKCorrelation] {
        let mine = NSCompoundPredicate(andPredicateWithSubpredicates: [predicate, HKQuery.predicateForObjects(from: .default())])
        return try await HKSampleQueryDescriptor(predicates: [.correlation(type: Self.food, predicate: mine)],
                                                 sortDescriptors: [SortDescriptor(\.startDate, order: .reverse)]).result(for: store)
    }

    private func sum(_ type: HKQuantityType, _ unit: HKUnit, _ start: Date, _ end: Date) async throws -> Double {
        let predicate = HKQuery.predicateForSamples(withStart: start, end: end, options: .strictStartDate)
        do {
            return try await HKStatisticsQueryDescriptor(predicate: .quantitySample(type: type, predicate: predicate), options: .cumulativeSum)
                .result(for: store)?.sumQuantity()?.doubleValue(for: unit) ?? 0
        } catch let error as HKError where error.code == .errorNoData { return 0 }
        catch { throw NutritionError.healthUnavailable }
    }
}
