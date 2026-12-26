import SwiftUI

/// Mahlzeit eingeben, Vorschlag prüfen und speichern.
struct MealEditorView: View {
    @ObservedObject var model: NutritionViewModel
    @ObservedObject var account: ChatGPTAccount
    @Environment(\.dismiss) private var dismiss
    @State private var picker: Picker?

    private enum Picker: Identifiable {
        case add, replace(UUID)
        var id: String { if case .replace(let id) = self { id.uuidString } else { "add" } }
    }

    var body: some View {
        NavigationStack {
            Form {
                if model.needsPermission { Section { Text("nutrition_permission_hint").foregroundStyle(.orange) } }
                Section {
                    TextField("nutrition_meal_placeholder", text: $model.text, axis: .vertical).lineLimit(2...5)
                    if model.isAnalyzing {
                        Button(role: .cancel) { model.cancelAnalysis() } label: {
                            HStack { Text("nutrition_cancel_analysis"); Spacer(); ProgressView() }
                        }
                    } else if account.isSignedIn {
                        Button("nutrition_analyze") { Task { await model.analyzeText() } }
                        .disabled(model.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    } else { SignInButton(account: account) }
                    Button("nutrition_search_manually") { picker = .add }
                } footer: {
                    if let error = model.error { Text(error.message).foregroundStyle(.red) }
                }
                if !model.draft.isEmpty {
                    Section("nutrition_check") {
                        ForEach($model.draft) { $item in ItemRow(item: $item) { picker = .replace(item.id) } }
                            .onDelete { model.draft.remove(atOffsets: $0) }
                    }
                    Section {
                        let sum = Nutrients(items: model.draft)
                        LabeledContent("nutrition_total", value: "\(format(sum.kcal)) kcal")
                        MacroText(nutrients: sum)
                    } footer: { Text("nutrition_estimate_hint") }
                } else if !model.recent.isEmpty {
                    Section("nutrition_recent") {
                        ForEach(model.recent) { meal in
                            Button { model.reuse(meal) } label: {
                                LabeledContent(meal.title, value: "\(format(meal.nutrients.kcal)) kcal")
                            }
                        }
                    }
                }
            }
            .disabled(model.isBusy)
            .navigationTitle("nutrition_meal")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("nutrition_close") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("nutrition_save") { Task { if await model.save() { dismiss() } } }.disabled(!model.canSave || model.isBusy)
                }
            }
            .sheet(item: $picker) { target in
                FoodSearchView { food in
                    if case .replace(let id) = target { model.replaceFood(in: id, with: food) } else { model.addFood(food) }
                }
            }
        }
        .task { await model.loadRecent() }
        .onChange(of: account.isSignedIn) { _, signedIn in if signedIn { model.clearError() } }
        .onDisappear { model.cancelAnalysis(); model.clearError() }
    }
}

private struct ItemRow: View {
    @Binding var item: MealItem
    let choose: () -> Void
    @State private var grams: String

    init(item: Binding<MealItem>, choose: @escaping () -> Void) {
        _item = item
        self.choose = choose
        let value = item.wrappedValue.grams
        _grams = State(initialValue: value > 0 ? value.formatted(.number.grouping(.never).precision(.fractionLength(0...1))) : "")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(item.label).bold()
                Spacer()
                TextField("0", text: $grams).keyboardType(.decimalPad).multilineTextAlignment(.trailing).frame(width: 70)
                    .foregroundStyle(Grams.parse(grams) == nil ? .red : .primary)
                    .accessibilityLabel(Text("nutrition_grams"))
                Text("g")
            }
            // Ungültige Eingaben werden zu 0 und sperren das Speichern.
            .onChange(of: grams) { _, new in item.grams = Grams.parse(new) ?? 0 }
            Button(action: choose) {
                if let food = item.food { Text(food.name) } else {
                    Label("nutrition_choose_food", systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                }
            }
            .font(.subheadline)
            .buttonStyle(.borderless)
            Text("\(format(Nutrients(items: [item]).kcal)) kcal").font(.caption).foregroundStyle(.secondary)
        }
    }
}

/// Suche im BLS, funktioniert ohne Netz und ohne ChatGPT.
private struct FoodSearchView: View {
    let pick: (Food) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var hits: [Food] = []

    var body: some View {
        NavigationStack {
            List(hits) { food in
                Button { pick(food); dismiss() } label: {
                    LabeledContent(food.name, value: "\(format(food.kcal)) kcal / 100 g")
                }
            }
            .overlay { if hits.isEmpty { ContentUnavailableView("nutrition_search_hint", systemImage: "magnifyingglass") } }
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always))
            .navigationTitle("nutrition_search_title")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("nutrition_close") { dismiss() } } }
            .task(id: query) {
                try? await Task.sleep(for: .milliseconds(200))
                guard !Task.isCancelled else { return }
                let text = query
                let found = await Task.detached { BLS.shared.search(text, limit: 50) }.value
                if !Task.isCancelled { hits = found }
            }
        }
    }
}
