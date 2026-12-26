import Foundation
import MCACore
import MCAReasoning

/// `mca meeting` — runs the meeting assistant on a written transcript.
enum MeetingCommand {
    struct Options {
        /// More than one reuses the connection, as a running meeting does.
        var transcripts: [String] = []
        var ask = "reply"
        var picture: String?
        var about = ""
        var keyFromStandardInput = false

        init?(_ arguments: [String]) {
            var rest = arguments[...]
            while let argument = rest.popFirst() {
                if argument == "--key-from-stdin" {
                    keyFromStandardInput = true
                    continue
                }
                guard let value = rest.popFirst() else { return nil }
                switch argument {
                case "--transcript": transcripts.append(value)
                case "--ask": ask = value
                case "--picture": picture = value
                case "--about": about = value
                default: return nil
                }
            }
            let known = ["reply", "auto", "terms", "explain", "catchup", "questions", "notes", "minutes"]
            guard !transcripts.isEmpty, known.contains(ask) || ask.hasPrefix("explain:") else { return nil }
        }
    }

    static func run(_ arguments: [String]) async {
        guard let options = Options(arguments) else {
            print("usage: mca meeting --transcript <file> [--ask reply|auto|terms|explain[:<term>]|catchup|questions|notes|minutes] [--picture <jpg>] [--about <text>] [--key-from-stdin]")
            exit(2)
        }
        let key = options.keyFromStandardInput ? readLine(strippingNewline: true) : nil
        let credential: @Sendable () -> String? = { key ?? CredentialStore().key(for: "openai-compatible") }
        let model = OpenAIResponsesSocket(key: credential)
        var profile = MeetingProfile()
        profile.about = options.about
        let advisor = MeetingAdvisor(model: model, profile: profile, language: LanguagePreference.automatic.resolved())
        do {
            let picture = try options.picture.map { try Data(contentsOf: URL(filePath: $0)) }
            for path in options.transcripts {
                if options.transcripts.count > 1 { print("== \(path)") }
                let text = try String(contentsOf: URL(filePath: path), encoding: .utf8)
                try await ask(options.ask, advisor, read(text, now: Date()), picture: picture)
                fflush(stdout)
            }
        } catch {
            FileHandle.standardError.write(Data("\(error)\n".utf8))
            exit(1)
        }
        await model.close()
    }

    /// Lines are `them: …` or `me: …`. They are spaced out so that none counts as another's echo.
    static func read(_ text: String, now: Date) -> MeetingTranscript {
        let rows = text.split(whereSeparator: \.isNewline).compactMap { row -> (MeetingSpeaker, String)? in
            let parts = row.split(separator: ":", maxSplits: 1)
            guard parts.count == 2,
                  let speaker = MeetingSpeaker(rawValue: parts[0].trimmingCharacters(in: .whitespaces)) else { return nil }
            return (speaker, String(parts[1]))
        }
        var transcript = MeetingTranscript()
        for (index, row) in rows.enumerated() {
            transcript.hear(row.1, from: row.0, isFinal: true, at: now.addingTimeInterval(Double(index - rows.count) * 6))
        }
        return transcript
    }

    private static func ask(
        _ what: String, _ advisor: MeetingAdvisor, _ transcript: MeetingTranscript, picture: Data?
    ) async throws {
        let start = ContinuousClock.now
        func elapsed() -> String {
            let spent = (ContinuousClock.now - start).components
            return String(format: "%.2f", Double(spent.seconds) + Double(spent.attoseconds) / 1e18)
        }
        var firstText: String?
        var firstLine: String?
        let now = Date()

        func follow(_ stream: AsyncThrowingStream<String, any Error>) async throws {
            // `explain` ends every unchecked answer with a note, and drops it when it replaces the answer.
            let notedLines = what.hasPrefix("explain") ? 1 : 0
            var text = ""
            for try await next in stream {
                if firstText == nil { firstText = elapsed() }
                if firstLine == nil, next.split(separator: "\n").count > 1 + notedLines { firstLine = elapsed() }
                if notedLines > 0, let note = text.split(separator: "\n").last, !next.hasSuffix(note) {
                    print(text + "\n-- checked --")
                }
                text = next
            }
            if !text.isEmpty { print(text) }
            if firstLine == nil, !text.isEmpty { firstLine = elapsed() }
        }

        switch what {
        case "terms":
            let term = try await advisor.unfamiliarTerm(in: transcript, excluding: [], now: now)
            print(term.map { "\($0.term): \($0.explanation)" } ?? "(no term)")
        case "notes":
            try show(await advisor.updated(MeetingNotes(), with: Array(transcript.lines(after: 0))))
        case "minutes":
            try show(await advisor.minutes(of: transcript, notes: MeetingNotes()))
        case "reply", "auto", "catchup", "questions":
            let request: MeetingAdvisor.Request = switch what {
            case "auto": .replyIfNeeded
            case "catchup": .catchUp
            case "questions": .nextQuestions
            default: .reply
            }
            try await follow(advisor.advise(request, transcript: transcript, notes: MeetingNotes(), picture: picture, now: now))
        default:
            let term = what.hasPrefix("explain:") ? String(what.dropFirst("explain:".count)) : nil
            try await follow(advisor.explain(term, transcript: transcript, now: now))
        }
        fflush(stdout)
        FileHandle.standardError.write(Data("first text: \(firstText ?? "-") s, first line: \(firstLine ?? "-") s, total: \(elapsed()) s\n".utf8))
    }

    private static func show(_ notes: MeetingNotes) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        print(String(decoding: try encoder.encode(notes), as: UTF8.self))
    }
}
