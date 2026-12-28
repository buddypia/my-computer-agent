import AppKit
import MCACore
import MCAPerception
import MCAPresentation
import MCAReasoning

/// `mca meeting` — runs the meeting assistant on a written transcript, on recordings, or on what can be heard.
@MainActor
enum MeetingCommand {
    struct Options {
        /// More than one reuses the connection, as a running meeting does.
        var transcripts: [String] = []
        var ask = "reply"
        var picture: String?
        var about = ""
        /// Recordings: what the user says, and what the Mac plays.
        var mine: String?
        var theirs: String?
        /// Everybody through one microphone.
        var room: String?
        /// For this many seconds, whatever there is no recording of is heard for real.
        var live: Double?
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
                case "--me": mine = value
                case "--them": theirs = value
                case "--room": room = value
                case "--live": live = Double(value)
                default: return nil
                }
            }
            let known = ["reply", "auto", "terms", "explain", "catchup", "questions", "notes", "minutes"]
            guard !transcripts.isEmpty || theirs != nil || room != nil || live != nil, known.contains(ask) || ask.hasPrefix("explain:") else { return nil }
        }
    }

    static func run(_ arguments: [String]) {
        guard let options = Options(arguments) else {
            print("""
                usage: mca meeting --transcript <file> [--ask reply|auto|terms|explain[:<term>]|catchup|questions|notes|minutes]
                                   [--picture <jpg>] [--about <text>] [--key-from-stdin]
                       mca meeting --them <recording> [--me <recording>] [--about <text>] [--key-from-stdin]
                       mca meeting --room <recording> [--about <text>] [--key-from-stdin]
                       mca meeting --live <seconds> [--me <recording>] [--about <text>] [--key-from-stdin]
                """)
            exit(2)
        }
        let key = options.keyFromStandardInput ? readLine(strippingNewline: true) : nil
        guard let engine = OperatorEngine.forCommand(key: key) else {
            print(MeetingWords.noKey.text)
            exit(1)
        }
        // A meeting lives on the main actor, which has to be free for it.
        let application = NSApplication.shared
        application.setActivationPolicy(.prohibited)
        Task {
            if options.transcripts.isEmpty { await attend(options, engine) } else { await read(options, engine) }
            exit(0)
        }
        application.run()
    }

    /// Goes through a whole meeting, and prints what the panel would show.
    private static func attend(_ options: Options, _ engine: OperatorEngine) async {
        do {
            func recording(_ path: String?) throws -> Recording? { try path.map { try Recording(URL(filePath: $0)) } }
            var recordings: [SpeechInput.Source: Recording] = [:]
            recordings[.speakers] = try recording(options.theirs)
            recordings[.microphone] = try recording(options.room ?? options.mine)
            let start = ContinuousClock.now
            func log(_ text: String) {
                let elapsed = (ContinuousClock.now - start).components
                print("[\(elapsed.seconds).\(String(format: "%02d", elapsed.attoseconds / 10_000_000_000_000_000))] \(text)")
                fflush(stdout)
            }
            let panel = MeetingPanelModel()
            panel.about = options.about
            panel.isInPerson = options.room != nil
            panel.language = Localization.shared.speechLanguage ?? .english
            // Both begin when both can be heard, as they do in a meeting that is already going on.
            var ready = 0
            let meeting = Meeting(model: panel, engine: engine, environment: .init(
                listen: { source, locale, onPreparing, onEvent in
                    guard let recording = recordings[source] else {
                        guard options.live != nil else { return }
                        var isHeard = false
                        return try await SpeechInput.listen(
                            to: source, locale: locale, silence: Meeting.silence, onPreparing: onPreparing,
                            onEvent: { event in
                                if !isHeard { log("hearing \(source) at \(Date().timeIntervalSince1970)") }
                                isHeard = true
                                onEvent(event)
                            })
                    }
                    let listener = SpeechListener(
                        ringBuffer: recording.sound, sampleRate: recording.sampleRate,
                        transcriber: SpeechAnalyzerTranscriber(locale: locale), silence: Meeting.silence)
                    try await listener.start()
                    ready += 1
                    while ready < recordings.count { try await Task.sleep(for: .milliseconds(20)) }
                    log("hearing \(source)")
                    let playing = Task { await recording.play() }
                    for await event in listener.events { onEvent(event) }
                    playing.cancel()
                    await listener.stop()
                },
                takePicture: { nil }, borrowMicrophone: {}, returnMicrophone: {}, report: { log("! \($0.text)") }))
            meeting.begin()
            var said = 0
            var cards: [MeetingPanelModel.Card] = []
            func show() {
                for line in panel.lines.filter(\.isFinal).sorted(by: { $0.id < $1.id }) where line.id > said {
                    said = line.id
                    log("\(line.speaker): \(line.text)")
                }
                for card in panel.cards where !cards.contains(card) {
                    let known = cards.first { $0.id == card.id }
                    if known == nil { log("\(card.ask) appears, to: \(card.subject)") }
                    if !card.isWriting || card.text.filter(\.isNewline).count > (known?.text.filter(\.isNewline).count ?? 0) {
                        log("\(card.ask)\(card.isWriting ? " …" : "")\n\(card.text)")
                    }
                }
                cards = panel.cards
            }
            while ready < recordings.count { try await Task.sleep(for: .milliseconds(20)) }
            let over = ContinuousClock.now + .seconds(options.live ?? (recordings.values.map(\.duration).max() ?? 0) + 6)
            while ContinuousClock.now < over {
                show()
                try await Task.sleep(for: .milliseconds(20))
            }
            log("the end")
            await meeting.end()
            show()
            log("notes\n\(panel.minutes)")
        } catch {
            print("cannot attend: \(error)")
        }
    }

    private static func read(_ options: Options, _ engine: OperatorEngine) async {
        var profile = MeetingProfile()
        profile.about = options.about
        let advisor = MeetingAdvisor(
            model: engine.model,
            profile: profile,
            language: LanguagePreference.automatic.resolved(),
            decisionClient: engine.decisionClient)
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
        await engine.model.close()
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
