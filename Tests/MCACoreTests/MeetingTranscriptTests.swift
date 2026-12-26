import Foundation
import Testing
@testable import MCACore

@Suite("Meeting transcript")
struct MeetingTranscriptTests {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)
    private func at(_ seconds: TimeInterval) -> Date { start.addingTimeInterval(seconds) }

    @Test("A non-final text replaces that speaker's previous one, and keeps where it began")
    func replacesUnfinished() {
        var transcript = MeetingTranscript()
        let first = transcript.hear("来週の", from: .them, isFinal: false, at: at(0))
        transcript.hear("はい", from: .me, isFinal: true, at: at(1))
        let last = transcript.hear("来週のリリースですが", from: .them, isFinal: true, at: at(2))
        #expect(transcript.lines.map(\.text) == ["来週のリリースですが", "はい"])
        #expect(last?.id == first?.id)
        #expect(last?.startedAt == at(0))
    }

    @Test("Empty and punctuation-only text is dropped, and an unfinished one can be forgotten")
    func dropsNothing() {
        var transcript = MeetingTranscript()
        #expect(transcript.hear("  。 ", from: .them, isFinal: true, at: at(0)) == nil)
        transcript.hear("あの", from: .them, isFinal: false, at: at(1))
        transcript.forgetUnfinished(from: .them)
        #expect(transcript.lines.isEmpty)
    }

    @Test("The microphone's copy of the others is dropped, in either order")
    func echo() {
        var second = MeetingTranscript()
        second.hear("来週のリリースは予定どおりでしょうか？", from: .them, isFinal: true, at: at(0))
        #expect(second.hear("来週のリリースは予定通りでしょうか", from: .me, isFinal: true, at: at(1)) == nil)
        #expect(second.lines.count == 1)

        var first = MeetingTranscript()
        first.hear("Can you share the ROLLOUT plan", from: .me, isFinal: true, at: at(0))
        first.hear("can you share the rollout plan?", from: .them, isFinal: true, at: at(2))
        #expect(first.lines.map(\.speaker) == [.them])

        var partial = MeetingTranscript()
        partial.hear("負荷試験の結果を共有してもらえますか", from: .them, isFinal: false, at: at(0))
        #expect(partial.hear("負荷試験の結果を", from: .me, isFinal: false, at: at(0.5)) == nil)
    }

    @Test("Backchannels, answers that quote the question and later repetitions are the user's own words")
    func notEcho() {
        var transcript = MeetingTranscript()
        transcript.hear("はい", from: .them, isFinal: true, at: at(0))
        #expect(transcript.hear("はい", from: .me, isFinal: true, at: at(0.5)) != nil)
        transcript.hear("リリースは来週でいいですか", from: .them, isFinal: true, at: at(10))
        #expect(transcript.hear("はい、来週でいいです", from: .me, isFinal: true, at: at(12)) != nil)
        #expect(transcript.hear("リリースは来週でいいですか", from: .me, isFinal: true, at: at(30)) != nil)
    }

    @Test("The user repeating what was just said is no echo, which sounds along with it")
    func repeated() {
        let question = "リリースは来週の金曜日で大丈夫ですか"
        var transcript = MeetingTranscript()
        transcript.hear(question, from: .them, isFinal: true, at: at(0), endedAt: at(2))
        #expect(transcript.hear("リリースは来週の金曜日", from: .me, isFinal: true, at: at(1), endedAt: at(2.2)) == nil)
        #expect(transcript.hear("リリースは来週の金曜日", from: .me, isFinal: true, at: at(2.6), endedAt: at(4)) != nil)
        #expect(transcript.lines.first?.endedAt == at(2))
    }

    @Test("The tail is cut from the old end and marks what is still being said")
    func tail() {
        var transcript = MeetingTranscript()
        transcript.hear("ずっと前の話です", from: .them, isFinal: true, at: at(-500))
        for index in 0..<20 { transcript.hear("発言その\(index)です", from: .them, isFinal: true, at: at(Double(index))) }
        transcript.hear("いま話している", from: .me, isFinal: false, at: at(30))
        let tail = transcript.tail(characters: 120, now: at(31))
        #expect(tail.count <= 120)
        #expect(tail.hasSuffix("いま話している (still speaking)"))
        #expect(tail.contains("発言その19です"))
        #expect(!tail.contains("発言その0です"))
        #expect(!transcript.tail(now: at(31)).contains("ずっと前"))
        #expect(tail.wholeMatch(of: /(?s)\[them \d\d:\d\d:\d\d\] .*/) != nil)

        var monologue = MeetingTranscript()
        monologue.hear(String(repeating: "あ", count: 300) + "最後の一言", from: .them, isFinal: true, at: at(0))
        let cut = monologue.tail(characters: 80, now: at(1))
        #expect(cut.count <= 80 && cut.hasSuffix("最後の一言"))
    }

    @Test("lines(after:) misses nothing when an older line is finished later")
    func linesAfter() {
        var transcript = MeetingTranscript()
        transcript.hear("長い話の途中", from: .me, isFinal: false, at: at(0))
        transcript.hear("短い合いの手ですね", from: .them, isFinal: true, at: at(1))
        let seen = transcript.lines(after: 0)
        #expect(seen.map(\.text) == ["短い合いの手ですね"])
        transcript.hear("長い話の途中でしたが終わりです", from: .me, isFinal: true, at: at(0))
        #expect(transcript.lines(after: seen.last?.id ?? 0).map(\.text) == ["長い話の途中でしたが終わりです"])
    }
}
