import Foundation

/// When to speak up without being asked. A pure state machine: time comes in as a parameter.
public struct MeetingTrigger: Sendable {
    public enum Automation: String, Sendable, Codable, CaseIterable {
        case manual, questions, terms, questionsAndTerms

        public init(suggestsReplies: Bool, findsTerms: Bool) {
            self = suggestsReplies ? (findsTerms ? .questionsAndTerms : .questions) : (findsTerms ? .terms : .manual)
        }

        public var suggestsReplies: Bool { self == .questions || self == .questionsAndTerms }
        public var findsTerms: Bool { self == .terms || self == .questionsAndTerms }
    }
    public enum Cue: Sendable, Equatable { case reply(to: MeetingLine), terms, notes }

    static let pauseAfterQuestion: TimeInterval = 0.5
    static let pauseAfterOther: TimeInterval = 1.2
    static let betweenReplies: TimeInterval = 3
    /// Talking for longer than this is answering, not "はい". Counts the silence it takes to tell that it is over.
    static let backchannel: TimeInterval = 1.6
    /// A suggestion for something said longer ago than this is noise.
    static let staleAfter: TimeInterval = 10
    /// The same words reported again within this are the same words.
    static let repeatWindow: TimeInterval = 30

    public var automation: Automation

    private struct Pending {
        var line: MeetingLine
        var isQuestion: Bool
        var heardAt: TimeInterval
    }

    private var pending: Pending?
    private var themSince: TimeInterval?
    private var themStoppedAt: TimeInterval?
    /// When the latest stretch of their talk began, kept after it ends.
    private var themBeganAt: TimeInterval?
    private var meSince: TimeInterval?
    /// The user began talking while the others were quiet: an answer rather than an echo or an overlap.
    private var meTookTurn = false
    /// And it is talk, not a chair or a keyboard.
    private var meHasWords = false
    private var cued: [(id: Int, text: String, at: TimeInterval)] = []
    private var lastReply: TimeInterval?
    private var answeredByHandAt: TimeInterval?
    private var lastTerms: TimeInterval?
    private var newFromThem = 0
    private var newForNotes = 0
    private var notesSince: TimeInterval?

    public init(automation: Automation = .questions) {
        self.automation = automation
    }

    public mutating func speech(by speaker: MeetingSpeaker, isActive: Bool, at now: TimeInterval) {
        switch speaker {
        case .them:
            if isActive {
                if themSince == nil { themSince = now; themBeganAt = now }
            } else if themSince != nil {
                themSince = nil
                themStoppedAt = now
            }
        case .me:
            if isActive {
                if meSince == nil { meSince = now; meTookTurn = themSince == nil; meHasWords = false }
            } else {
                dropIfUserAnswers(at: now)
                meSince = nil
            }
        }
    }

    /// Words are being recognised in what the user is saying.
    public mutating func userIsHeard() { meHasWords = true }

    public mutating func heard(_ line: MeetingLine, at now: TimeInterval) {
        newForNotes += line.text.count
        if notesSince == nil { notesSince = now }
        let smallTalk = MeetingQuestion.isSmallTalk(line.text)
        guard line.speaker == .them else {
            if let pending, !smallTalk, line.startedAt > pending.line.startedAt { self.pending = nil }
            return
        }
        newFromThem += line.text.count
        guard !smallTalk else { return }
        // The button was pressed while these words were still being transcribed.
        if let answered = answeredByHandAt, let began = themBeganAt, began <= answered, now - answered < Self.betweenReplies {
            return
        }
        let text = MeetingTranscript.normalized(line.text)
        cued.removeAll { now - $0.at > Self.repeatWindow && $0.id != line.id }
        guard !cued.contains(where: { $0.id == line.id || $0.text == text }) else { return }
        let isQuestion = MeetingQuestion.asks(line.text)
        // A remark tacked on to a question does not replace the question.
        if !isQuestion, pending?.isQuestion == true { return }
        pending = Pending(line: line, isQuestion: isQuestion, heardAt: now)
    }

    public mutating func next(at now: TimeInterval) -> Cue? {
        dropIfUserAnswers(at: now)
        if let cue = reply(at: now) { return cue }
        if newForNotes >= 1500 || (newForNotes >= 200 && now - (notesSince ?? now) >= 90) {
            newForNotes = 0
            notesSince = now
            return .notes
        }
        if automation.findsTerms, newFromThem >= 40, lastTerms.map({ now - $0 >= 20 }) ?? true {
            newFromThem = 0
            lastTerms = now
            return .terms
        }
        return nil
    }

    /// The user pressed "what do I say".
    public mutating func answeredByHand(at now: TimeInterval) {
        if let pending { remember(pending.line, at: now) }
        pending = nil
        lastReply = now
        answeredByHandAt = now
    }

    private mutating func reply(at now: TimeInterval) -> Cue? {
        guard automation.suggestsReplies, let waiting = pending else { return nil }
        let quietSince = themStoppedAt ?? waiting.heardAt
        guard now - max(quietSince, waiting.heardAt) <= Self.staleAfter else {
            pending = nil
            return nil
        }
        let pause = waiting.isQuestion ? Self.pauseAfterQuestion : Self.pauseAfterOther
        guard themSince == nil, meSince == nil, now - quietSince >= pause,
              lastReply.map({ now - $0 >= Self.betweenReplies }) ?? true else { return nil }
        pending = nil
        lastReply = now
        remember(waiting.line, at: now)
        return .reply(to: waiting.line)
    }

    private mutating func remember(_ line: MeetingLine, at now: TimeInterval) {
        cued.append((line.id, MeetingTranscript.normalized(line.text), now))
    }

    private mutating func dropIfUserAnswers(at now: TimeInterval) {
        if meTookTurn, meHasWords, let since = meSince, now - since > Self.backchannel { pending = nil }
    }
}
