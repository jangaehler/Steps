import Foundation
import Testing
@testable import HealthKitManager

private final class FakeModel: JSONModel {
    var answers: [String]
    var inputs: [String] = []
    init(_ answers: String...) { self.answers = answers }
    func ask(instructions: String, input: String, schema: [String: Any]) async throws -> Data {
        inputs.append(input)
        return Data(answers.removeFirst().utf8)
    }
}

struct MealAnalyzerTests {
    private let bls = BLS(tsv: "E1\tHühnerei gekocht\t137\t13\t9\t0\nB1\tMischbrot\t220\t7\t1\t44\nX1\tButter\t740\t1\t83\t1\n")
    private let two = #"{"items":[{"text":"Ei","suche":["Hühnerei"],"gramm":120},{"text":"Brot","suche":["Mischbrot"],"gramm":50}]}"#

    private func analyze(_ model: FakeModel, _ text: String = "2 Eier und Brot") async throws -> [MealItem] {
        try await MealAnalyzer(model: model, bls: bls).analyze(text)
    }

    @Test func mapsItemsInOrder() async throws {
        let items = try await analyze(FakeModel(two, #"{"codes":["E1","B1"]}"#))
        #expect(items.map(\.label) == ["Ei", "Brot"])
        #expect(items.map(\.grams) == [120, 50])
        #expect(items.map { $0.food?.id } == ["E1", "B1"])
    }

    @Test func usesOnlyOfferedCodes() async throws {
        // X1 existiert im BLS, stand aber nicht zur Auswahl.
        let items = try await analyze(FakeModel(two, #"{"codes":["ZZZ","X1"]}"#))
        #expect(items.map { $0.food?.id } == [nil, nil])
        #expect(items.map(\.grams) == [120, 50])
    }

    @Test func countMismatchIsInvalid() async {
        await #expect(throws: NutritionError.invalidAnswer) { try await analyze(FakeModel(two, #"{"codes":["E1"]}"#)) }
    }

    @Test func malformedJSONIsInvalid() async {
        await #expect(throws: NutritionError.invalidAnswer) { try await analyze(FakeModel("Hallo")) }
    }

    @Test func emptyItemsIsNoFood() async {
        let model = FakeModel(#"{"items":[]}"#)
        await #expect(throws: NutritionError.noFoodFound) { try await analyze(model) }
        #expect(model.inputs.count == 1)
    }

    @Test func invalidGramsAreClamped() async throws {
        let answer = two.replacingOccurrences(of: "120", with: "-5").replacingOccurrences(of: "50", with: "99999")
        let items = try await analyze(FakeModel(answer, #"{"codes":["E1","B1"]}"#))
        #expect(items.map(\.grams) == [0, 5000])
    }

    @Test func promptContainsOnlyMealAndCandidates() async throws {
        let model = FakeModel(two, #"{"codes":["E1","B1"]}"#)
        _ = try await analyze(model)
        #expect(model.inputs == ["2 Eier und Brot",
                                 "Mahlzeit: 2 Eier und Brot\n\n1. Ei\nE1 Hühnerei gekocht\n\n2. Brot\nB1 Mischbrot"])
    }
}

struct ResponseStreamTests {
    private let delta = #"data: {"type":"response.output_text.delta","delta":"{}"}"#

    @Test func completedStreamReturnsText() throws {
        var s = ResponseStream()
        #expect(try s.feed("event: x") == false)
        #expect(try s.feed(delta) == false)
        #expect(try s.feed(delta) == false)
        #expect(try s.feed(#"data: {"type":"response.completed"}"#))
        #expect(try s.result() == "{}{}")
    }

    @Test func streamNeedsCompletedEvent() throws {
        var s = ResponseStream()
        _ = try s.feed(delta)
        #expect(throws: NutritionError.invalidAnswer) { try s.result() }
    }

    @Test func streamLimitError() {
        var s = ResponseStream()
        #expect(throws: NutritionError.usageLimit) {
            try s.feed(#"data: {"type":"response.failed","response":{"error":{"code":"subscription_sharing_usage_limit_exceeded"}}}"#)
        }
    }

    @Test(arguments: [(401, NutritionError.signedOut), (429, .usageLimit), (403, .planNotAllowed), (500, .service(500))])
    func statusMapping(status: Int, expected: NutritionError) {
        #expect(ChatGPTClient.error(status: status) == expected)
    }

    @Test func connectionErrorsAreOffline() {
        #expect(NutritionError(URLError(.notConnectedToInternet)) == .offline)
        #expect(NutritionError(URLError(.networkConnectionLost)) == .offline)
        #expect(NutritionError(URLError(.cancelled)) == .cancelled)
        #expect(NutritionError(NutritionError.usageLimit) == .usageLimit)
    }
}
