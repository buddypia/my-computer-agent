import AppKit
import ApplicationServices
import AVFoundation
import Foundation
import MCACore
import MCAPerception
import MCAPresentation
import MCAReasoning
import MCASensing
import os

/// `mca operate` — runs the operator from the command line.
///
/// Started through the signed bundle (`open -n -W … --args operate …`) it has the
/// app's own permissions, so the real thing can be exercised without the menu bar.
@MainActor
enum OperateCommand {
    struct Options {
        var instructions: [String] = []
        /// Everything except this app is left out of the pictures and refuses input.
        var onlyBundleID: String?
        var keyFromStandardInput = false
        /// Agrees to everything that would be asked about, except to spend money.
        var agrees = false
        /// Writes down every step, and every picture as the model saw it.
        var traceFolder: URL?
        /// Plays a recording into the speech listener, in real time and without a sound.
        var recording: URL?
        var check = false

        init(_ arguments: [String]) {
            var rest = arguments[...]
            while let argument = rest.popFirst() {
                switch argument {
                case "--check": check = true
                case "--only": onlyBundleID = rest.popFirst()
                case "--key-from-stdin": keyFromStandardInput = true
                case "--yes": agrees = true
                case "--trace": traceFolder = rest.popFirst().map { URL(filePath: $0) }
                case "--hear": recording = rest.popFirst().map { URL(filePath: $0) }
                default: instructions.append(argument)
                }
            }
        }
    }

    static func run(_ arguments: [String]) {
        let options = Options(arguments)
        if options.check { return check(options.instructions) }
        if let recording = options.recording, options.instructions.isEmpty {
            Task {
                await hear(recording)
                exit(0)
            }
            return RunLoop.main.run()
        }
        guard !options.instructions.isEmpty else {
            print("""
                usage: mca operate --check [<x>,<y> …]
                       mca operate --hear <recording>
                       mca operate [--yes] [--only <bundle id>] [--trace <folder>] [--key-from-stdin] <instruction> [<instruction> …]

                Asks here before it sends, deletes, installs, allows or runs something. --yes agrees to all of that,
                and not to spending money. Escape twice, or the mouse, stops it. --key-from-stdin takes a Gemini or an
                OpenAI key.
                """)
            exit(2)
        }
        let key = options.keyFromStandardInput ? readLine(strippingNewline: true) : nil
        if let only = options.onlyBundleID {
            let excluded = ScreenCapturer.processWideExclusion
            ScreenCapturer.processWideExclusion = { bundleID, title in
                bundleID != only || excluded?(bundleID, title) == true
            }
        }
        // A real application rather than a blocked main thread: entering text and noticing
        // the user both depend on the main run loop.
        let application = NSApplication.shared
        application.setActivationPolicy(.accessory)
        Task {
            await operate(options, key: key)
            exit(0)
        }
        application.run()
    }

    /// Prints each line with the seconds since it was made.
    private static func stopwatch() -> @Sendable (String) -> Void {
        let start = ContinuousClock.now
        return { text in
            let elapsed = (ContinuousClock.now - start).components
            print("[\(elapsed.seconds).\(String(format: "%03d", elapsed.attoseconds / 1_000_000_000_000_000))] \(text)")
            fflush(stdout)
        }
    }

    private static func hear(_ file: URL) async {
        do {
            let recording = try Recording(file)
            let starting = stopwatch()
            let listener = SpeechListener(
                ringBuffer: recording.sound, sampleRate: recording.sampleRate,
                transcriber: SpeechAnalyzerTranscriber(locale: Localization.shared.speechLocale))
            try await listener.start()
            starting("ready")
            let log = stopwatch()
            let printing = Task {
                for await event in listener.events {
                    if case .level = event { continue }
                    log("\(event)")
                }
            }
            let playing = Task { await recording.play() }
            try await Task.sleep(for: .seconds(recording.duration + 1.5))
            playing.cancel()
            await listener.stop()
            await printing.value
        } catch {
            print("cannot listen: \(error)")
        }
    }

    private static func operate(_ options: Options, key: String?) async {
        let log = stopwatch()
        guard let engine = OperatorEngine.forCommand(key: key) else { return print(OperatorWords.problem(.noKey, with: nil).text) }
        log("model: \(engine.provider)")
        let monitor = HumanInputMonitor()
        let session = OperatorSession(
            model: options.traceFolder.map { TracingModel(model: engine.model, folder: $0, log: log) } ?? engine.model,
            desktop: MacDesktop(), settings: .init(actsWithoutAsking: false),
            confirm: { @MainActor request in
                log("confirm: \(request.effect) \(request.action)")
                if options.agrees, request.effect != .pay { return true }
                // Going to the terminal to answer is not taking over.
                monitor.watch(.nothing)
                defer { monitor.watch(.everything) }
                return await ask(OperatorWords.question(request))
            },
            emit: { log("\($0)") })
        // Lets go of the mouse and the keyboard first, unless that takes too long.
        let end: @MainActor (String) -> Void = { why in
            log(why)
            Task {
                await session.close()
                exit(3)
            }
            Task {
                try? await Task.sleep(for: .seconds(1))
                exit(3)
            }
        }
        monitor.onTakeover = { end("the user took over") }
        monitor.onDoubleEscape = { end("stopped") }
        monitor.start()
        await session.getReady()
        for instruction in options.instructions {
            log("> \(instruction)")
            monitor.watch(.everything)
            await session.submit(instruction)
            await session.finish()
            monitor.watch(.nothing)
        }
        await session.close()
        try? await Task.sleep(for: .milliseconds(100))
    }

    /// Without a terminal there is nobody to say yes.
    private static func ask(_ question: OperatorPillModel.Question) async -> Bool {
        let front = NSWorkspace.shared.frontmostApplication
        print("\(question.title)\n\(question.detail)\n[y/N] ", terminator: "")
        fflush(stdout)
        guard isatty(STDIN_FILENO) == 1 else {
            print("no")
            return false
        }
        let answer = await withCheckedContinuation { reply in
            DispatchQueue.global().async { reply.resume(returning: readLine()) }
        }
        guard answer?.lowercased().hasPrefix("y") == true else { return false }
        // What they agreed to is for the app that was in front before they came here.
        if let front, front != NSWorkspace.shared.frontmostApplication {
            AXUIElementSetAttributeValue(
                AXUIElementCreateApplication(front.processIdentifier), kAXFrontmostAttribute as CFString, kCFBooleanTrue)
            try? await Task.sleep(for: .milliseconds(300))
        }
        return true
    }

    /// The permissions and the key, read without raising a single dialog, and what is at some points.
    ///
    /// `Permissions.check()` asks ScreenCaptureKit and the audio tap, and both of
    /// those prompt when the answer is "not decided yet".
    private static func check(_ points: [String]) {
        let microphone = switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: "granted"
        case .denied: "denied"
        case .restricted: "restricted"
        case .notDetermined: "not determined"
        @unknown default: "unknown"
        }
        print("screen recording: \(CGPreflightScreenCaptureAccess() ? "granted" : "missing")")
        print("accessibility:    \(AXIsProcessTrusted() ? "granted" : "missing")")
        print("microphone:       \(microphone)")
        print("model:            \(OperatorEngine.forCommand(key: nil)?.provider ?? "no key")")
        print("idle seconds:     \(Int(CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .init(rawValue: ~0)!)))")
        points.forEach(describe)
    }

    /// What the app at a point on the screen says is there, and how long it took to say so.
    private static func describe(_ place: String) {
        let numbers = place.split(separator: ",").compactMap { Double($0) }
        guard numbers.count == 2 else { return print("\(place): not a point") }
        let point = CGPoint(x: numbers[0], y: numbers[1]), start = ContinuousClock.now
        let element = AccessibilityProbe().element(at: point)
        let time = (ContinuousClock.now - start).formatted(.units(allowed: [.milliseconds], width: .narrow))
        print("\(place): \(DesktopWindows().window(at: point)?.appName ?? "no window"), \(element?.summary ?? "says nothing"), \(time)")
    }
}

/// Passes everything on, and writes down what the model was shown and what it was told.
private final class TracingModel: OperatorModel {
    private let model: any OperatorModel
    private let folder: URL
    private let log: @Sendable (String) -> Void
    private let count = OSAllocatedUnfairLock(initialState: 0)

    init(model: any OperatorModel, folder: URL, log: @escaping @Sendable (String) -> Void) {
        self.model = model
        self.folder = folder
        self.log = log
    }

    var coordinates: OperatorCoordinateSpace { model.coordinates }

    func prepare(_ request: OperatorRequest) async {
        note(request, as: "prepare")
        await model.prepare(request)
        log("prepared")
    }

    func respond(to request: OperatorRequest) -> AsyncThrowingStream<OperatorModelEvent, any Error> {
        note(request, as: "respond \(request.effort)")
        return model.respond(to: request)
    }

    func search(_ query: String) async throws -> String {
        let found = try await model.search(query)
        log("search “\(query)”: \(found)")
        return found
    }

    func close() async { await model.close() }

    private func note(_ request: OperatorRequest, as title: String) {
        let number = count.withLock { $0 += 1; return $0 }
        let (text, picture): (String, Data?) = switch request.items.last {
        case .user(let text, let picture): (text, picture)
        case .toolResult(_, _, let text, let picture): (text, picture)
        default: ("", nil)
        }
        try? picture?.write(to: folder.appending(path: "\(number).jpg"))
        log("\(title) #\(number): \(text)")
    }
}
