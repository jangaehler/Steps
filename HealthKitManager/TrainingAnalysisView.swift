import FoundationModels
import SwiftUI

struct TrainingAnalysisView: View {
    @ObservedObject var healthKitManager: HealthKitManager
    @StateObject private var viewModel = TrainingAnalysisViewModel()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text(String(localized: "training_analysis_title"))
                    .font(.largeTitle)
                    .bold()
                    .foregroundStyle(.white)

                Text(String(localized: "training_analysis_privacy"))
                    .foregroundStyle(.white.opacity(0.9))

                Button {
                    Task {
                        await viewModel.analyze(healthKitManager)
                    }
                } label: {
                    HStack {
                        if viewModel.isAnalyzing {
                            ProgressView()
                                .tint(.white)
                        }
                        Text(String(localized: "training_analysis_button"))
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .disabled(viewModel.isAnalyzing)

                if let result = viewModel.result {
                    Text(result)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding()
                        .background(
                            RoundedRectangle(cornerRadius: 10)
                                .fill(Color.fieldBackground)
                        )
                }

                if let errorMessage = viewModel.errorMessage {
                    Text(errorMessage)
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding()
                        .background(
                            RoundedRectangle(cornerRadius: 10)
                                .fill(Color.red.opacity(0.8))
                        )
                }
            }
        }
    }
}

@MainActor
private final class TrainingAnalysisViewModel: ObservableObject {
    @Published private(set) var result: String?
    @Published private(set) var errorMessage: String?
    @Published private(set) var isAnalyzing = false

    private let model = SystemLanguageModel.default

    func analyze(_ healthKitManager: HealthKitManager) async {
        result = nil
        errorMessage = nil

        guard case .available = model.availability else {
            errorMessage = unavailableMessage(for: model.availability)
            return
        }

        isAnalyzing = true
        defer { isAnalyzing = false }

        let session = LanguageModelSession(
            model: model,
            instructions: String(localized: "training_analysis_instructions")
        )

        do {
            let response = try await session.respond(
                to: prompt(for: healthKitManager)
            )
            result = response.content
        } catch {
            errorMessage = String(localized: "training_analysis_error")
        }
    }

    private func prompt(for healthKitManager: HealthKitManager) -> String {
        let calendar = Calendar.current
        let dayOfYear = calendar.ordinality(of: .day, in: .year, for: Date()) ?? 1

        return String(
            format: String(localized: "training_analysis_prompt"),
            locale: .current,
            healthKitManager.dailySteps,
            healthKitManager.dailyDistance / 1_000,
            healthKitManager.dailyCyclingDistance / 1_000,
            healthKitManager.yearlySteps,
            healthKitManager.yearlyDistance / 1_000,
            healthKitManager.yearlyCyclingDistance / 1_000,
            dayOfYear
        )
    }

    private func unavailableMessage(
        for availability: SystemLanguageModel.Availability
    ) -> String {
        switch availability {
        case .available:
            return ""
        case .unavailable(let reason):
            switch reason {
            case .deviceNotEligible:
                return String(localized: "training_analysis_device_unavailable")
            case .appleIntelligenceNotEnabled:
                return String(localized: "training_analysis_intelligence_disabled")
            case .modelNotReady:
                return String(localized: "training_analysis_model_unavailable")
            }
        }
    }
}
