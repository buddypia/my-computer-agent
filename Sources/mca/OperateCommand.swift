import AppKit
import ApplicationServices
import AVFoundation
import Foundation
import MCACore
import MCAPerception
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
                case "--trace": traceFolder = rest.popFirst().map { URL(filePath: $0) }
                case "--hear": recording = rest.popFirst().map { URL(filePath: $0) }
                default: instructions.append(argument)
                }
            }
        }
    }

    static func run(_ arguments: [String]) {
        let options = Options(arguments)
        if options.check { return check() }
        if let recording = options.recording, options.instructions.isEmpty {
            Task {
                await hear(recording)
                exit(0)
            }
            return RunLoop.main.run()
        }
        guard !options.instructions.isEmpty else {
            print("""
                usage: mca operate --check
                       mca operate --hear <recording>
                       mca operate [--only <bundle id>] [--trace <folder>] [--key-from-stdin] <instruction> [<instruction> …]
                """)
            exit(2)
        }
        let key = options.keyFromStandardInput ? readLine(strippingNewline: true) : nil
        if let only = options.onlyBundleID {
            ScreenCapturer.processWideExclusion = { bundleID, _ in bundleID != only }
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

    private static func hear(_ recording: URL) async {
        do {
            let file = try AVAudioFile(forReading: recording)
            guard let buffer = AVAudioPCMBuffer(
                pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)) else { return }
            try file.read(into: buffer)
            let samples = Array(UnsafeBufferPointer(start: buffer.floatChannelData![0], count: Int(buffer.frameLength)))
            let rate = file.processingFormat.sampleRate
            let ring = AudioRingBuffer(capacity: Int(rate) * 4)
            let starting = stopwatch()
            let listener = SpeechListener(
                ringBuffer: ring, sampleRate: rate,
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
            let chunk = Int(rate / 50)
            let begin = ContinuousClock.now
            for (index, offset) in stride(from: 0, to: samples.count, by: chunk).enumerated() {
                _ = samples[offset..<min(offset + chunk, samples.count)].withUnsafeBufferPointer { ring.write($0) }
                try await Task.sleep(until: begin + .milliseconds(20 * (index + 1)))
            }
            try await Task.sleep(for: .seconds(1.5))
            await listener.stop()
            await printing.value
        } catch {
            print("cannot listen: \(error)")
        }
    }

    private static func operate(_ options: Options, key: String?) async {
        let log = stopwatch()
        let socket = OpenAIResponsesSocket { key ?? CredentialStore().key(for: "openai-compatible") }
        let session = OperatorSession(
            model: options.traceFolder.map { TracingModel(model: socket, folder: $0, log: log) } ?? socket,
            desktop: MacDesktop(), settings: .init(actsWithoutAsking: true),
            confirm: { request in
                print("confirm: \(request.effect) \(request.kind) \(request.action)")
                return true
            },
            emit: { log("\($0)") })
        let monitor = HumanInputMonitor()
        monitor.onTakeover = {
            log("the user took over")
            exit(3)
        }
        monitor.start()
        await session.getReady()
        for instruction in options.instructions {
            log("> \(instruction)")
            monitor.setOperating(true)
            await session.submit(instruction)
            await session.finish()
            monitor.setOperating(false)
        }
        await session.close()
        try? await Task.sleep(for: .milliseconds(100))
    }

    /// The permissions and the key, read without raising a single dialog.
    ///
    /// `Permissions.check()` asks ScreenCaptureKit and the audio tap, and both of
    /// those prompt when the answer is "not decided yet".
    private static func check() {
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
        print("openai key:       \(CredentialStore().key(for: "openai-compatible") == nil ? "missing" : "present")")
        print("idle seconds:     \(Int(CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .init(rawValue: ~0)!)))")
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
