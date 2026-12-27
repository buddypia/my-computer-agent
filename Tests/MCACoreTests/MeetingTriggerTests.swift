import Foundation
import Testing
@testable import MCACore

@Suite("Meeting trigger")
struct MeetingTriggerTests {
    private func line(_ id: Int, _ text: String, _ speaker: MeetingSpeaker = .them, began: TimeInterval = 0) -> MeetingLine {
        MeetingLine(id: id, speaker: speaker, text: text, startedAt: Date(timeIntervalSince1970: began), isFinal: true)
    }

    /// They say a line from `start` for two seconds.
    private func say(_ trigger: inout MeetingTrigger, _ line: MeetingLine, from start: TimeInterval) {
        trigger.speech(by: .them, isActive: true, at: start)
        trigger.speech(by: .them, isActive: false, at: start + 2)
        trigger.heard(line, at: start + 2.3)
    }

    @Test("A question is answered after half a second of quiet, anything else after longer")
    func pauses() {
        var trigger = MeetingTrigger()
        let question = line(1, "いつ出せますか")
        say(&trigger, question, from: 0)
        let early = trigger.next(at: 2.4)
        let due = trigger.next(at: 2.6)
        let again = trigger.next(at: 2.7)
        #expect(early == nil && due == .reply(to: question) && again == nil)

        let remark = line(2, "そのあたりが少し気になっています")
        say(&trigger, remark, from: 10)
        let tooSoon = trigger.next(at: 13)
        let later = trigger.next(at: 13.3)
        #expect(tooSoon == nil && later == .reply(to: remark))
    }

    @Test("Nothing while either side is talking, and nothing for small talk")
    func quiet() {
        var trigger = MeetingTrigger()
        say(&trigger, line(1, "いつ出せますか"), from: 0)
        trigger.speech(by: .them, isActive: true, at: 2.4)
        let whileThey = trigger.next(at: 4)
        trigger.speech(by: .them, isActive: false, at: 4)
        trigger.speech(by: .me, isActive: true, at: 4.1)
        let whileMe = trigger.next(at: 4.8)
        trigger.speech(by: .me, isActive: false, at: 4.9)
        let after = trigger.next(at: 5)
        #expect(whileThey == nil && whileMe == nil)
        #expect(after != nil, "a short はい does not take the question away")

        say(&trigger, line(2, "なるほど、よろしくお願いします"), from: 20)
        let smallTalk = trigger.next(at: 30)
        #expect(smallTalk == nil)
    }

    @Test("The user who starts answering gets no card")
    func userAnswers() {
        var speaking = MeetingTrigger()
        say(&speaking, line(1, "いつ出せますか"), from: 0)
        speaking.speech(by: .me, isActive: true, at: 2.4)
        speaking.userIsHeard()
        let during = speaking.next(at: 3.6)
        speaking.speech(by: .me, isActive: false, at: 4.4)
        let after = speaking.next(at: 5.4)
        #expect(during == nil && after == nil)

        var transcribed = MeetingTrigger()
        say(&transcribed, line(1, "いつ出せますか"), from: 0)
        transcribed.heard(line(2, "金曜に出します", .me, began: 3), at: 2.4)
        let cue = transcribed.next(at: 5)
        #expect(cue == nil)
    }

    @Test("A noise on the user's side holds the card back, and does not take the question away")
    func noiseIsNoAnswer() {
        var trigger = MeetingTrigger()
        say(&trigger, line(1, "いつ出せますか"), from: 0)
        trigger.speech(by: .me, isActive: true, at: 2.4)
        let during = trigger.next(at: 4.2)
        trigger.speech(by: .me, isActive: false, at: 4.4)
        let after = trigger.next(at: 4.5)
        #expect(during == nil && after != nil)
    }

    @Test("Replies are three seconds apart and never twice for the same words")
    func cooldown() {
        var trigger = MeetingTrigger()
        let first = line(1, "いつ出せますか")
        say(&trigger, first, from: 0)
        let one = trigger.next(at: 2.6)
        let second = line(2, "担当は誰ですか")
        say(&trigger, second, from: 2.7)
        let held = trigger.next(at: 5.5)
        let two = trigger.next(at: 5.7)
        #expect(one != nil && held == nil && two == .reply(to: second))

        say(&trigger, line(3, "担当は誰ですか？"), from: 10)
        trigger.heard(first, at: 13)
        let repeated = trigger.next(at: 15)
        say(&trigger, line(4, "担当は誰ですか"), from: 100)
        let muchLater = trigger.next(at: 103)
        #expect(repeated == nil)
        #expect(muchLater != nil, "asked again much later, it is a new question")
    }

    @Test("A remark after a question leaves the question standing")
    func remarkAfterQuestion() {
        var trigger = MeetingTrigger()
        let question = line(1, "いつ出せますか")
        say(&trigger, question, from: 0)
        trigger.heard(line(2, "急ぎではないんですが"), at: 2.4)
        let cue = trigger.next(at: 2.6)
        #expect(cue == .reply(to: question))
    }

    @Test("Pressing the button answers what is waiting and what is still being transcribed")
    func byHand() {
        var trigger = MeetingTrigger()
        trigger.speech(by: .them, isActive: true, at: 0)
        trigger.speech(by: .them, isActive: false, at: 2)
        trigger.answeredByHand(at: 2.1)
        trigger.heard(line(1, "いつ出せますか"), at: 2.4)
        let cue = trigger.next(at: 10)
        #expect(cue == nil)
    }

    @Test("Manual mode never cues a reply but still keeps notes")
    func manualAndNotes() {
        var trigger = MeetingTrigger(automation: .manual)
        say(&trigger, line(1, String(repeating: "進捗の話", count: 50) + "ですか"), from: 0)
        let early = trigger.next(at: 80)
        let due = trigger.next(at: 93)
        let after = trigger.next(at: 200)
        #expect(early == nil && due == .notes && after == nil)
        trigger.heard(line(2, String(repeating: "あ", count: 1500), .me), at: 201)
        let long = trigger.next(at: 201)
        #expect(long == .notes)
    }

    @Test("Replies and terms are two switches")
    func switches() {
        for replies in [true, false] {
            for terms in [true, false] {
                let automation = MeetingTrigger.Automation(suggestsReplies: replies, findsTerms: terms)
                #expect(automation.suggestsReplies == replies && automation.findsTerms == terms)
            }
        }
        var trigger = MeetingTrigger(automation: .terms)
        say(&trigger, line(1, String(repeating: "べき等性の担保", count: 6) + "はどうですか"), from: 0)
        let cues = [trigger.next(at: 4), trigger.next(at: 5)]
        #expect(cues == [.terms, nil])
    }

    @Test("Terms: only when asked for, with enough new talk from them, twenty seconds apart")
    func terms() {
        let long = String(repeating: "べき等性の担保", count: 6)
        var plain = MeetingTrigger()
        plain.speech(by: .them, isActive: true, at: 0)
        plain.heard(line(1, long), at: 0)
        let unasked = plain.next(at: 1)
        #expect(unasked == nil)

        var trigger = MeetingTrigger(automation: .questionsAndTerms)
        trigger.speech(by: .them, isActive: true, at: 0)
        trigger.heard(line(1, "短い話"), at: 0)
        let short = trigger.next(at: 1)
        trigger.heard(line(2, long), at: 2)
        let first = trigger.next(at: 2)
        trigger.heard(line(3, long), at: 5)
        let tooSoon = trigger.next(at: 21)
        let second = trigger.next(at: 22)
        #expect(short == nil && first == .terms && tooSoon == nil && second == .terms)
    }
}
