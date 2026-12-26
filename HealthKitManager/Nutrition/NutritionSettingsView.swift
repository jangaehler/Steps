import SwiftUI

struct NutritionSettingsView: View {
    @ObservedObject var account: ChatGPTAccount
    @Binding var goal: Int
    @Environment(\.dismiss) private var dismiss
    @State private var goalText = ""
    @State private var isBusy = false
    @State private var revokeFailed = false

    var body: some View {
        NavigationStack {
            Form {
                Section("nutrition_goal") {
                    HStack {
                        TextField("nutrition_goal_none", text: $goalText).keyboardType(.numberPad)
                            .onChange(of: goalText) { _, new in goal = min(max(Int(new) ?? 0, 0), 20_000) }
                        Text("kcal")
                    }
                }
                Section {
                    if let email = account.email {
                        LabeledContent("nutrition_using_plan", value: email)
                        Link("nutrition_usage", destination: URL(string: "https://chatgpt.com/settings/usage")!)
                        Button("nutrition_sign_out", role: .destructive) {
                            isBusy = true
                            Task { revokeFailed = !(await account.signOut()); isBusy = false }
                        }
                    } else {
                        SignInButton(account: account)
                        if account.hasKnownAccount { SignInButton(account: account, newAccount: true) }
                        if revokeFailed { Text("nutrition_revoke_failed").foregroundStyle(.orange) }
                    }
                } header: { Text(verbatim: "ChatGPT") } footer: { Text("nutrition_privacy") }
                Section("nutrition_source") {
                    Text(verbatim: "Max Rubner-Institut (2025): Bundeslebensmittelschlüssel (BLS), Version 4.0, CC BY 4.0, DOI 10.25826/Data20251217-134202-0. Auszug.")
                    Link("CC BY 4.0", destination: URL(string: "https://creativecommons.org/licenses/by/4.0/deed.de")!)
                }
                .font(.footnote)
            }
            .disabled(isBusy)
            .navigationTitle("nutrition_settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("nutrition_close") { dismiss() } } }
            .onAppear { goalText = goal > 0 ? String(goal) : "" }
        }
    }
}

struct SignInButton: View {
    @ObservedObject var account: ChatGPTAccount
    var newAccount = false
    @State private var isBusy = false
    @State private var error: NutritionError?

    var body: some View {
        Button {
            isBusy = true
            error = nil
            Task {
                do { try await account.signIn(newAccount: newAccount) } catch {
                    let known = NutritionError(error)
                    self.error = known == .cancelled ? nil : known
                }
                isBusy = false
            }
        } label: {
            HStack {
                if newAccount { Text("nutrition_other_account") } else { Text(verbatim: "Continue with ChatGPT") }
                if isBusy { Spacer(); ProgressView() }
            }
        }
        .disabled(isBusy)
        if let error { Text(error.message).foregroundStyle(.red) }
    }
}
