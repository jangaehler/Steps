import SwiftUI

/// Seite „Ernährung“. Hält Konto und Daten, damit sie nur einmal erzeugt werden.
struct NutritionView: View {
    /// Nachbarseiten werden vorab geladen; Rechte erst abfragen, wenn die Seite wirklich sichtbar ist.
    let isActive: Bool
    @StateObject private var services = Services()

    @MainActor private final class Services: ObservableObject {
        let account: ChatGPTAccount
        let model: NutritionViewModel

        init() {
            let account = ChatGPTAccount()
            let client = ChatGPTClient { try await account.accessToken() }
            self.account = account
            model = NutritionViewModel(store: NutritionStore()) { text in
                try await account.perform { try await MealAnalyzer(model: client).analyze(text) }
            }
        }
    }

    var body: some View { NutritionPage(isActive: isActive, account: services.account, model: services.model) }
}

/// Tagesübersicht und Mahlzeiten.
private struct NutritionPage: View {
    let isActive: Bool
    @ObservedObject var account: ChatGPTAccount
    @ObservedObject var model: NutritionViewModel
    @AppStorage("nutritionGoalKcal") private var goal = 0
    @Environment(\.scenePhase) private var phase
    @State private var wasInBackground = false
    @State private var opened = false
    @State private var showsEditor = false
    @State private var showsSettings = false
    @State private var mealToDelete: LoggedMeal?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    Text("nutrition_title").font(.largeTitle).bold().foregroundStyle(.white)
                    Spacer()
                    Button { showsSettings = true } label: { Image(systemName: "gearshape.fill").font(.title2) }
                        .tint(.white)
                        .accessibilityLabel(Text("nutrition_settings"))
                }
                if model.needsPermission { Text("nutrition_permission_hint").modifier(FieldStyle()) }
                if let error = model.error, !showsEditor { ErrorText(error: error) }
                summary
                meals
                Button { showsEditor = true } label: {
                    Label("nutrition_add_meal", systemImage: "plus").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
            }
            .padding(.bottom, 40)
        }
        .sheet(isPresented: $showsEditor) { MealEditorView(model: model, account: account) }
        .sheet(isPresented: $showsSettings) { NutritionSettingsView(account: account, goal: $goal) }
        .confirmationDialog("nutrition_delete_question", isPresented: .init(get: { mealToDelete != nil }, set: { if !$0 { mealToDelete = nil } }),
                            titleVisibility: .visible, presenting: mealToDelete) { meal in
            Button("nutrition_delete", role: .destructive) { Task { await model.delete(meal) } }
        }
        .onChange(of: isActive, initial: true) { _, active in
            guard active else { return }
            Task {
                if opened { await model.refresh() } else {
                    opened = true
                    Task.detached(priority: .utility) { _ = BLS.shared }
                    await model.open()
                }
            }
        }
        .onChange(of: phase) { _, new in
            if new == .background { wasInBackground = true }
            guard new == .active, wasInBackground else { return }
            wasInBackground = false
            account.returnedFromBackground()
            if opened { Task { await model.refresh() } }
        }
    }

    private var summary: some View {
        let totals = model.day?.totals ?? Nutrients()
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text(format(totals.kcal)).font(.title).bold()
                Text(goal > 0 ? "/ \(format(Double(goal))) kcal" : "kcal")
                Spacer()
                Text("today").foregroundStyle(.secondary)
            }
            if goal > 0 { ProgressView(value: min(totals.kcal ?? 0, Double(goal)), total: Double(goal)) }
            MacroText(nutrients: totals)
        }
        .modifier(FieldStyle())
    }

    @ViewBuilder private var meals: some View {
        if let day = model.day, !day.meals.isEmpty || day.otherKcal > 0 {
            VStack(spacing: 12) {
                ForEach(day.meals) { meal in
                    HStack(alignment: .firstTextBaseline) {
                        Text(meal.date, style: .time).foregroundStyle(.secondary).monospacedDigit()
                        Text(meal.title).lineLimit(2)
                        Spacer()
                        Text("\(format(meal.nutrients.kcal)) kcal").bold()
                        Menu {
                            if !meal.items.isEmpty {
                                Button("nutrition_repeat", systemImage: "arrow.counterclockwise") { model.reuse(meal); showsEditor = true }
                            }
                            Button("nutrition_delete", systemImage: "trash", role: .destructive) { mealToDelete = meal }
                        } label: { Image(systemName: "ellipsis.circle") }
                            .accessibilityLabel(Text("nutrition_meal_actions"))
                    }
                }
                if day.otherKcal > 0 {
                    HStack {
                        Text("nutrition_other_apps").foregroundStyle(.secondary)
                        Spacer()
                        Text("\(format(day.otherKcal)) kcal").bold()
                    }
                }
            }
            .modifier(FieldStyle())
        } else {
            Text("nutrition_empty").modifier(FieldStyle())
        }
    }
}

// MARK: Gemeinsame Bausteine

/// Unbekannte Werte erscheinen als „?“, nicht als 0.
func format(_ value: Double?) -> String {
    value.map { $0.formatted(.number.precision(.fractionLength(0))) } ?? "?"
}

struct MacroText: View {
    let nutrients: Nutrients
    var body: some View {
        Text(String(format: String(localized: "nutrition_macros"), format(nutrients.protein), format(nutrients.carbs), format(nutrients.fat)))
            .font(.subheadline)
    }
}

struct FieldStyle: ViewModifier {
    func body(content: Content) -> some View {
        content.frame(maxWidth: .infinity, alignment: .leading).padding()
            .background(RoundedRectangle(cornerRadius: 10).fill(Color.fieldBackground))
    }
}

struct ErrorText: View {
    let error: NutritionError
    var body: some View {
        Text(error.message).foregroundStyle(.white).frame(maxWidth: .infinity, alignment: .leading).padding()
            .background(RoundedRectangle(cornerRadius: 10).fill(Color.red.opacity(0.8)))
    }
}

extension NutritionError {
    var message: String {
        switch self {
        case .signedOut: String(localized: "nutrition_error_signed_out")
        case .planNotAllowed: String(localized: "nutrition_error_plan")
        case .accountMismatch: String(localized: "nutrition_error_account")
        case .usageLimit: String(localized: "nutrition_error_limit")
        case .offline: String(localized: "nutrition_error_offline")
        case .noFoodFound: String(localized: "nutrition_error_no_food")
        case .healthUnavailable: String(localized: "nutrition_error_health")
        case .invalidAnswer, .service, .cancelled: String(localized: "nutrition_error_service")
        }
    }
}
