import Foundation
import MCACore
import os
import Testing
@testable import MCAReasoning

/// Answers each request with the next script, and remembers what it was asked.
private final class ScriptedModel: OperatorModel {
    private struct State {
        var scripts: [[OperatorModelEvent]]
        var requests: [OperatorRequest] = []
        var queries: [String] = []
    }

    private let state: OSAllocatedUnfairLock<State>
    private let found: String?

    init(_ scripts: [[OperatorModelEvent]], found: String? = nil) {
        state = OSAllocatedUnfairLock(initialState: State(scripts: scripts))
        self.found = found
    }

    var requests: [OperatorRequest] { state.withLock { $0.requests } }
    var queries: [String] { state.withLock { $0.queries } }
    var coordinates: OperatorCoordinateSpace { .pixels }
    func prepare(_ request: OperatorRequest) async {}
    func close() async {}

    func respond(to request: OperatorRequest) -> AsyncThrowingStream<OperatorModelEvent, any Error> {
        let script = state.withLock {
            $0.requests.append(request)
            return $0.scripts.isEmpty ? [] : $0.scripts.removeFirst()
        }
        return AsyncThrowingStream { continuation in
            script.forEach { continuation.yield($0) }
            continuation.finish()
        }
    }

    func search(_ query: String) async throws -> String {
        state.withLock { $0.queries.append(query) }
        guard let found else { throw OperatorFailure.offline("no network") }
        return found
    }
}

@Suite("Meeting advisor")
struct MeetingAdvisorTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func transcript(_ text: String = "冪等性は担保されてますか") -> MeetingTranscript {
        var transcript = MeetingTranscript()
        transcript.hear(text, from: .them, isFinal: true, at: now.addingTimeInterval(-3))
        return transcript
    }

    private func advisor(_ model: ScriptedModel, knownTerms: [String] = []) -> MeetingAdvisor {
        var profile = MeetingProfile()
        profile.knownTerms = knownTerms
        return MeetingAdvisor(model: model, profile: profile, language: .japanese)
    }

    private func text(_ deltas: String...) -> [OperatorModelEvent] { deltas.map { .text($0) } }

    private func call(_ name: String, _ json: String) -> [OperatorModelEvent] {
        [.toolCall(ToolCall(id: "1", name: name, arguments: Data(json.utf8)))]
    }

    private func collect(_ stream: AsyncThrowingStream<String, any Error>) async throws -> [String] {
        var all: [String] = []
        for try await next in stream { all.append(next) }
        return all
    }

    private func advise(_ events: [OperatorModelEvent]) async throws -> [String] {
        try await collect(advisor(ScriptedModel([events])).advise(
            .replyIfNeeded, transcript: transcript(), notes: MeetingNotes(), picture: nil, now: now))
    }

    @Test("No part of the nothing-needed marker reaches the caller", arguments: [
        ["[SKIP]"], ["[", "SK", "IP", "]"], ["SKIP"], ["S", "KIP"], ["「[skip]」"], [" [SKIP]\n"],
    ])
    func silent(_ deltas: [String]) async throws {
        #expect(try await advise(deltas.map { .text($0) }) == [])
    }

    @Test("Each element is the whole card so far, and a late marker is cut off")
    func streams() async throws {
        #expect(try await advise(text("確認して", "お返事します。", "\n・[", "SK", "IP]"))
            == ["確認して", "確認してお返事します。", "確認してお返事します。\n・"])
        #expect(try await advise(text("Sure, ", "one moment.")) == ["Sure,", "Sure, one moment."])
    }

    @Test("Effort is quick except for a deeper rewrite, and the material travels with the request")
    func requests() async throws {
        let model = ScriptedModel([text("a"), text("b")])
        let advisor = advisor(model)
        let picture = Data([1, 2])
        _ = try await collect(advisor.advise(
            .revise("前の案", .deeper), transcript: transcript(), notes: MeetingNotes(), picture: picture, now: now))
        _ = try await collect(advisor.advise(
            .reply, transcript: transcript("What is the plan"), notes: MeetingNotes(), picture: nil, now: now))
        #expect(model.requests.map(\.effort) == [.careful, .quick])
        guard case .user(let first, let sent) = model.requests[0].items.first,
              case .user(let second, _) = model.requests[1].items.first else {
            Issue.record("expected user items")
            return
        }
        #expect(sent == picture)
        #expect(first.contains("前の案") && first.contains("冪等性"))
        #expect(second.contains("speaking English"))
    }

    @Test("A term is returned unless the user knows it or there is none")
    func terms() async throws {
        let answer = call("report_term", #"{"term":"冪等性","explanation":"何度しても同じ結果"}"#)
        let found = try await advisor(ScriptedModel([answer])).unfamiliarTerm(in: transcript(), excluding: [], now: now)
        #expect(found == MeetingTerm(term: "冪等性", explanation: "何度しても同じ結果"))
        let known = try await advisor(ScriptedModel([answer]), knownTerms: ["冪等性"])
            .unfamiliarTerm(in: transcript(), excluding: [], now: now)
        let none = try await advisor(ScriptedModel([call("report_term", #"{"term":"","explanation":""}"#)]))
            .unfamiliarTerm(in: transcript(), excluding: [], now: now)
        #expect(known == nil && none == nil)
    }

    @Test("An explanation is marked unchecked until a sourced search replaces it, and the talk is not searched")
    func explainChecked() async throws {
        let model = ScriptedModel(
            [text("冪等性: 何度しても同じ結果\nこの会議の話")],
            found: "冪等性とは…… ([example.com](https://example.com/a?utm_source=openai))")
        let cards = try await collect(advisor(model).explain(nil, transcript: transcript(), now: now))
        #expect(cards.first?.hasSuffix("（AIの知識・未確認）") == true)
        #expect(cards.last == "冪等性とは…… ([example.com](https://example.com/a))")
        #expect(model.queries.count == 1)
        let query = model.queries.first ?? ""
        #expect(query.contains("何度しても同じ結果"))
        #expect(!query.contains("この会議の話") && !query.contains("担保"))
    }

    @Test("The first explanation stays when the search fails or names no source")
    func explainUnchecked() async throws {
        for found in [nil, "たぶんこうです"] {
            let model = ScriptedModel([text("冪等性: 説明")], found: found)
            let cards = try await collect(advisor(model).explain("冪等性", transcript: transcript(), now: now))
            #expect(cards == ["冪等性: 説明\n（AIの知識・未確認）"])
        }
    }

    @Test("Nothing to explain says so and searches nothing")
    func explainNothing() async throws {
        let model = ScriptedModel([text("[SKIP]")])
        let cards = try await collect(advisor(model).explain(nil, transcript: transcript(), now: now))
        #expect(cards.count == 1 && cards.first?.contains("ありません") == true)
        #expect(model.queries.isEmpty)
    }

    @Test("Notes come back through one required tool call")
    func notes() async throws {
        let json = #"{"summary":"移行の話","decisions":["火曜に切替"],"openQuestions":[],"tasks":[{"what":"手順書","who":"佐藤","due":null},{"what":"確認","who":"","due":""}]}"#
        let model = ScriptedModel([call("record_notes", json)])
        let notes = try await advisor(model).updated(MeetingNotes(), with: transcript().lines)
        #expect(notes.decisions == ["火曜に切替"])
        #expect(notes.tasks == [.init(what: "手順書", who: "佐藤"), .init(what: "確認")])
        #expect(model.requests.first?.mustCallTool == true)
        #expect(model.requests.first?.tools.map(\.name) == ["record_notes"])
        #expect(model.requests.first?.effort == .quick)
        let unchanged = try await advisor(model).updated(notes, with: [])
        #expect(unchanged == notes)
        await #expect(throws: OperatorFailure.self) {
            _ = try await advisor(ScriptedModel([text("だめ")])).updated(notes, with: transcript().lines)
        }
    }

    @Test("Minutes read a long meeting in pieces, carefully, each on top of the last")
    func minutes() async throws {
        var long = MeetingTranscript()
        for index in 0..<3 {
            long.hear(
                String(repeating: "あ", count: MeetingAdvisor.pieceSize - 100), from: .them, isFinal: true,
                at: now.addingTimeInterval(Double(index * 10)))
        }
        let replies = (1...3).map { call("record_notes", #"{"summary":"part \#($0)","decisions":[],"openQuestions":[],"tasks":[]}"#) }
        let model = ScriptedModel(replies)
        let notes = try await advisor(model).minutes(of: long, notes: MeetingNotes())
        #expect(notes.summary == "part 3")
        #expect(model.requests.map(\.effort) == [.careful, .careful, .careful])
        guard case .user(let second, _) = model.requests.dropFirst().first?.items.first else {
            Issue.record("expected a second piece")
            return
        }
        #expect(second.contains("part 1"))
    }

    @Test("Decision client gates automatic replies, detects screen references, and skips unfamiliarTerm LLM calls")
    func decisionClientGates() async throws {
        struct MockDecision: TypeSafeEvaluating {
            var handler: @Sendable (TypeSafeClient.EvaluationRequest) async throws -> TypeSafeClient.EvaluationResponse
            func evaluate(request: TypeSafeClient.EvaluationRequest) async throws -> TypeSafeClient.EvaluationResponse {
                try await handler(request)
            }
        }

        // 1. evaluateReplyNeed thresholds and error handling.
        let profile = MeetingProfile()
        let noReply = MeetingAdvisor(
            model: ScriptedModel([text("should not run")]),
            profile: profile,
            language: .japanese,
            decisionClient: MockDecision { _ in
                .init(model: "gemini-decision-2", answers: [
                    "needs_reply": .init(type: "noul", noul: 0.20),
                    "refers_to_screen": .init(type: "noul", noul: 0.10),
                ])
            }
        )
        #expect(try await noReply.evaluateReplyNeed(transcript: transcript(), notes: MeetingNotes(), now: now)
            == MeetingAdvisor.ReplyGate(shouldReply: false, refersToScreen: false))

        let screenModel = ScriptedModel([text("確認してお返事します。")])
        let yesScreen = MeetingAdvisor(
            model: screenModel,
            profile: profile,
            language: .japanese,
            decisionClient: MockDecision { _ in
                .init(model: "gemini-decision-2", answers: [
                    "needs_reply": .init(type: "noul", noul: 0.80),
                    "refers_to_screen": .init(type: "noul", noul: 0.75),
                ])
            }
        )
        #expect(try await yesScreen.evaluateReplyNeed(transcript: transcript(), notes: MeetingNotes(), now: now)
            == MeetingAdvisor.ReplyGate(shouldReply: true, refersToScreen: true))

        let failing = MeetingAdvisor(
            model: ScriptedModel([text("fallback")]),
            profile: profile,
            language: .japanese,
            decisionClient: MockDecision { _ in throw OperatorFailure.offline("down") }
        )
        #expect(try await failing.evaluateReplyNeed(transcript: transcript(), notes: MeetingNotes(), now: now) == nil)

        let missingAnswer = MeetingAdvisor(
            model: ScriptedModel([text("fallback")]),
            profile: profile,
            language: .japanese,
            decisionClient: MockDecision { _ in
                .init(model: "gemini-decision-2", answers: [
                    "refers_to_screen": .init(type: "noul", noul: 0.80),
                ])
            }
        )
        #expect(try await missingAnswer.evaluateReplyNeed(transcript: transcript(), notes: MeetingNotes(), now: now) == nil)

        // 2. advise(.replyIfNeeded) suppresses OperatorModel when gate says false.
        let suppressedModel = ScriptedModel([text("should not run")])
        let suppressedAdvisor = MeetingAdvisor(
            model: suppressedModel,
            profile: profile,
            language: .japanese,
            decisionClient: MockDecision { _ in
                .init(model: "gemini-decision-2", answers: [
                    "needs_reply": .init(type: "noul", noul: 0.10),
                    "refers_to_screen": .init(type: "noul", noul: 0.05),
                ])
            }
        )
        let suppressed = try await collect(suppressedAdvisor.advise(
            .replyIfNeeded, transcript: transcript(), notes: MeetingNotes(), picture: nil, now: now))
        #expect(suppressed.isEmpty)
        #expect(suppressedModel.requests.isEmpty)

        // 3. skipDecisionGate bypasses decision client and calls OperatorModel.
        let bypassedModel = ScriptedModel([text("回答します。")])
        let bypassedAdvisor = MeetingAdvisor(
            model: bypassedModel,
            profile: profile,
            language: .japanese,
            decisionClient: MockDecision { _ in
                .init(model: "gemini-decision-2", answers: [
                    "needs_reply": .init(type: "noul", noul: 0.0),
                    "refers_to_screen": .init(type: "noul", noul: 0.0),
                ])
            }
        )
        let bypassed = try await collect(bypassedAdvisor.advise(
            .replyIfNeeded, transcript: transcript(), notes: MeetingNotes(), picture: nil, now: now,
            skipDecisionGate: true))
        #expect(bypassed == ["回答します。"])
        #expect(bypassedModel.requests.count == 1)

        // 4. unfamiliarTerm gate: low probability skips LLM; high probability and errors call LLM.
        let termSkipModel = ScriptedModel([call("report_term", #"{"term":"冪等性","explanation":"x"}"#)])
        let termSkipAdvisor = MeetingAdvisor(
            model: termSkipModel,
            profile: profile,
            language: .japanese,
            decisionClient: MockDecision { _ in
                .init(model: "gemini-decision-2", answers: [
                    "has_unfamiliar_term": .init(type: "noul", noul: 0.25),
                ])
            }
        )
        #expect(try await termSkipAdvisor.unfamiliarTerm(in: transcript(), excluding: [], now: now) == nil)
        #expect(termSkipModel.requests.isEmpty)

        let termHitModel = ScriptedModel([call("report_term", #"{"term":"冪等性","explanation":"何度しても同じ結果"}"#)])
        let termHitAdvisor = MeetingAdvisor(
            model: termHitModel,
            profile: profile,
            language: .japanese,
            decisionClient: MockDecision { _ in
                .init(model: "gemini-decision-2", answers: [
                    "has_unfamiliar_term": .init(type: "noul", noul: 0.85),
                ])
            }
        )
        #expect(try await termHitAdvisor.unfamiliarTerm(in: transcript(), excluding: [], now: now)
            == MeetingTerm(term: "冪等性", explanation: "何度しても同じ結果"))
        #expect(termHitModel.requests.count == 1)

        let termFallbackModel = ScriptedModel([call("report_term", #"{"term":"冪等性","explanation":"何度しても同じ結果"}"#)])
        let termFallbackAdvisor = MeetingAdvisor(
            model: termFallbackModel,
            profile: profile,
            language: .japanese,
            decisionClient: MockDecision { _ in throw OperatorFailure.offline("down") }
        )
        #expect(try await termFallbackAdvisor.unfamiliarTerm(in: transcript(), excluding: [], now: now)
            == MeetingTerm(term: "冪等性", explanation: "何度しても同じ結果"))
        #expect(termFallbackModel.requests.count == 1)

        let termMissingModel = ScriptedModel([call("report_term", #"{"term":"冪等性","explanation":"何度しても同じ結果"}"#)])
        let termMissingAdvisor = MeetingAdvisor(
            model: termMissingModel,
            profile: profile,
            language: .japanese,
            decisionClient: MockDecision { _ in .init(model: "gemini-decision-2", answers: [:]) }
        )
        #expect(try await termMissingAdvisor.unfamiliarTerm(in: transcript(), excluding: [], now: now)
            == MeetingTerm(term: "冪等性", explanation: "何度しても同じ結果"))
        #expect(termMissingModel.requests.count == 1)

        // 5. CancellationError propagates from evaluateReplyNeed and unfamiliarTerm, and NaN returns nil.
        let cancelReplyAdvisor = MeetingAdvisor(
            model: ScriptedModel([text("should not run")]),
            profile: profile,
            language: .japanese,
            decisionClient: MockDecision { _ in throw CancellationError() }
        )
        await #expect(throws: CancellationError.self) {
            _ = try await cancelReplyAdvisor.evaluateReplyNeed(transcript: transcript(), notes: MeetingNotes(), now: now)
        }

        let nanReplyAdvisor = MeetingAdvisor(
            model: ScriptedModel([text("fallback")]),
            profile: profile,
            language: .japanese,
            decisionClient: MockDecision { _ in
                .init(model: "gemini-decision-2", answers: [
                    "needs_reply": .init(type: "noul", noul: .nan),
                    "refers_to_screen": .init(type: "noul", noul: 0.2),
                ])
            }
        )
        #expect(try await nanReplyAdvisor.evaluateReplyNeed(transcript: transcript(), notes: MeetingNotes(), now: now) == nil)

        let nanScreenAdvisor = MeetingAdvisor(
            model: ScriptedModel([text("fallback")]),
            profile: profile,
            language: .japanese,
            decisionClient: MockDecision { _ in
                .init(model: "gemini-decision-2", answers: [
                    "needs_reply": .init(type: "noul", noul: 0.8),
                    "refers_to_screen": .init(type: "noul", noul: .nan),
                ])
            }
        )
        #expect(try await nanScreenAdvisor.evaluateReplyNeed(transcript: transcript(), notes: MeetingNotes(), now: now) == nil)

        // Non-finite (+/-infinity) probabilities return nil from evaluateReplyNeed and do not suppress unfamiliarTerm.
        for badProb in [Double.infinity, -Double.infinity] {
            let infReplyAdvisor = MeetingAdvisor(
                model: ScriptedModel([text("fallback")]),
                profile: profile,
                language: .japanese,
                decisionClient: MockDecision { _ in
                    .init(model: "gemini-decision-2", answers: [
                        "needs_reply": .init(type: "noul", noul: Float(badProb)),
                        "refers_to_screen": .init(type: "noul", noul: 0.2),
                    ])
                }
            )
            #expect(try await infReplyAdvisor.evaluateReplyNeed(transcript: transcript(), notes: MeetingNotes(), now: now) == nil)

            let infScreenAdvisor = MeetingAdvisor(
                model: ScriptedModel([text("fallback")]),
                profile: profile,
                language: .japanese,
                decisionClient: MockDecision { _ in
                    .init(model: "gemini-decision-2", answers: [
                        "needs_reply": .init(type: "noul", noul: 0.8),
                        "refers_to_screen": .init(type: "noul", noul: Float(badProb)),
                    ])
                }
            )
            #expect(try await infScreenAdvisor.evaluateReplyNeed(transcript: transcript(), notes: MeetingNotes(), now: now) == nil)

            let infTermModel = ScriptedModel([call("report_term", #"{"term":"冪等性","explanation":"何度しても同じ結果"}"#)])
            let infTermAdvisor = MeetingAdvisor(
                model: infTermModel,
                profile: profile,
                language: .japanese,
                decisionClient: MockDecision { _ in
                    .init(model: "gemini-decision-2", answers: [
                        "has_unfamiliar_term": .init(type: "noul", noul: Float(badProb)),
                    ])
                }
            )
            #expect(try await infTermAdvisor.unfamiliarTerm(in: transcript(), excluding: [], now: now)
                == MeetingTerm(term: "冪等性", explanation: "何度しても同じ結果"))
            #expect(infTermModel.requests.count == 1)
        }

        let cancelTermModel = ScriptedModel([call("report_term", #"{"term":"冪等性","explanation":"x"}"#)])
        let cancelTermAdvisor = MeetingAdvisor(
            model: cancelTermModel,
            profile: profile,
            language: .japanese,
            decisionClient: MockDecision { _ in throw CancellationError() }
        )
        await #expect(throws: CancellationError.self) {
            _ = try await cancelTermAdvisor.unfamiliarTerm(in: transcript(), excluding: [], now: now)
        }
        #expect(cancelTermModel.requests.isEmpty)
    }
}
