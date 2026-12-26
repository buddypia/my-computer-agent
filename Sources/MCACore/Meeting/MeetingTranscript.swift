import Foundation

public enum MeetingSpeaker: String, Sendable, Codable { case me, them }

public struct MeetingLine: Sendable, Equatable, Identifiable {
    public let id: Int
    public var speaker: MeetingSpeaker
    public var text: String
    public var startedAt: Date
    /// When the voice stopped, once that is known.
    public var endedAt: Date?
    public var isFinal: Bool

    public init(id: Int, speaker: MeetingSpeaker, text: String, startedAt: Date, endedAt: Date? = nil, isFinal: Bool) {
        self.id = id
        self.speaker = speaker
        self.text = text
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.isFinal = isFinal
    }
}

/// What has been said, in order of when it was begun.
public struct MeetingTranscript: Sendable, Equatable {
    public private(set) var lines: [MeetingLine] = []
    private var lastID = 0
    /// Ids in the order their lines became final, which is not the order they were begun.
    private var finalized: [Int] = []

    public init() {}

    /// Words from one speaker. A non-final text replaces that speaker's previous non-final one.
    /// Returns the line, or nil when it was dropped (empty, or an echo).
    @discardableResult
    public mutating func hear(
        _ text: String, from speaker: MeetingSpeaker, isFinal: Bool, at: Date, endedAt: Date? = nil
    ) -> MeetingLine? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !Self.normalized(text).isEmpty else { return nil }
        let unfinished = lines.lastIndex { $0.speaker == speaker && !$0.isFinal }
        var line: MeetingLine
        if let unfinished {
            line = lines[unfinished]
            line.text = text
            line.endedAt = endedAt
            line.isFinal = isFinal
        } else {
            lastID += 1
            line = MeetingLine(id: lastID, speaker: speaker, text: text, startedAt: at, endedAt: endedAt, isFinal: isFinal)
        }

        if speaker == .me, Self.isEcho(line, of: lines) {
            if let unfinished { lines.remove(at: unfinished) }
            return nil
        }
        if let unfinished {
            lines[unfinished] = line
        } else {
            let index = lines.lastIndex { $0.startedAt <= line.startedAt }.map { $0 + 1 } ?? 0
            lines.insert(line, at: index)
        }
        if isFinal { finalized.append(line.id) }
        // The microphone's copy can be transcribed before the original.
        if speaker == .them {
            let heard = lines
            // Only those begun around now: this runs on every partial, for a meeting of any length.
            lines.removeAll {
                $0.speaker == .me && abs($0.startedAt.timeIntervalSince(line.startedAt)) <= Self.echoWindow
                    && Self.isEcho($0, of: heard)
            }
        }
        return line
    }

    /// Forgets an unfinished text that turned out to be nothing.
    public mutating func forgetUnfinished(from speaker: MeetingSpeaker) {
        lines.removeAll { $0.speaker == speaker && !$0.isFinal }
    }

    /// The most recent talk for a prompt: cut from the OLD end, never from the new one.
    public func tail(seconds: TimeInterval = 120, characters: Int = 3500, now: Date) -> String {
        let clock = Calendar.current
        var kept: [String] = []
        var room = characters
        for line in lines.reversed() where !line.isFinal || now.timeIntervalSince(line.startedAt) <= seconds {
            let time = clock.dateComponents([.hour, .minute, .second], from: line.startedAt)
            let head = String(
                format: "[%@ %02d:%02d:%02d] ", line.speaker.rawValue, time.hour ?? 0, time.minute ?? 0, time.second ?? 0)
            let mark = line.isFinal ? "" : " (still speaking)"
            var row = head + line.text + mark
            if row.count > room {
                // A single monologue longer than the budget keeps its end.
                if kept.isEmpty { row = head + "…" + line.text.suffix(max(room - head.count - mark.count - 1, 0)) + mark }
                else { break }
            }
            kept.append(row)
            room -= row.count + 1
        }
        return kept.reversed().joined(separator: "\n")
    }

    /// Final lines that became final after line `id` did, in that order: pass the last one's id
    /// next time and nothing is missed, however late a line was finished.
    public func lines(after id: Int) -> ArraySlice<MeetingLine> {
        let final = Dictionary(uniqueKeysWithValues: lines.filter(\.isFinal).map { ($0.id, $0) })
        let later = finalized.firstIndex(of: id).map { Array(finalized[($0 + 1)...]) } ?? finalized.filter { $0 > id }
        return ArraySlice(later.compactMap { final[$0] })
    }

    // MARK: - Echo

    private static let echoWindow: TimeInterval = 5
    /// Shorter than this, saying the same as the others is ordinary ("はい", "そうですね").
    private static let shortestEcho = 6

    static func normalized(_ text: String) -> String {
        String(text.precomposedStringWithCompatibilityMapping.lowercased().filter { $0.isLetter || $0.isNumber })
    }

    private static func bigrams(_ text: String) -> Set<String> {
        Set(zip(text, text.dropFirst()).map { String([$0, $1]) })
    }

    private static func isEcho(_ mine: MeetingLine, of lines: [MeetingLine]) -> Bool {
        let said = normalized(mine.text)
        guard said.count >= shortestEcho else { return false }
        let theirs = lines
            .filter { line in
                line.speaker == .them && abs(line.startedAt.timeIntervalSince(mine.startedAt)) <= echoWindow
                    // An echo sounds along with the original. After it, the user is repeating it to confirm.
                    && line.endedAt.map { mine.startedAt.timeIntervalSince($0) < 0.2 } ?? true
            }
            .map { normalized($0.text) }
        let a = bigrams(said)
        // Also against all of them together: the two channels cut sentences in different places.
        return (theirs + [theirs.joined()]).contains { other in
            let b = bigrams(other)
            guard !b.isEmpty else { return false }
            let shared = Double(a.intersection(b).count)
            let contained = shared / Double(a.count)
            // An unfinished echo is the beginning of the original.
            if !mine.isFinal { return contained >= 0.85 }
            return 2 * shared / Double(a.count + b.count) >= 0.7 || (said.count >= 12 && contained >= 0.85)
        }
    }
}
