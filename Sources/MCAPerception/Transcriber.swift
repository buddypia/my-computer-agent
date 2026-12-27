@preconcurrency import AVFoundation
import Foundation
import MCACore
import OSLog
import Speech

/// A streaming speech-to-text engine.
///
/// Exists as a protocol so the on-device engine can be swapped — for a CoreML
/// Parakeet model, or for `gemini-3.5-transcribe-live` when the user opts into
/// cloud transcription — without anything upstream changing.
public protocol Transcribing: Actor {
    /// Continuous transcripts. Non-final entries are revisions in progress.
    var results: AsyncStream<TranscriptChunk> { get }
    func start() async throws
    func append(samples: [Float], sampleRate: Double) async
    /// Settles the words heard so far without waiting for the engine to decide that the
    /// sentence is over. Returns once they are settled. Sound may go on arriving meanwhile.
    func flush() async
    func finish() async
}

public extension Transcribing {
    func flush() async {}
}

public struct TranscriptChunk: Sendable, Equatable {
    public var text: String
    public var isFinal: Bool
    public var start: TimeInterval
    public var duration: TimeInterval

    public init(text: String, isFinal: Bool, start: TimeInterval, duration: TimeInterval) {
        self.text = text
        self.isFinal = isFinal
        self.start = start
        self.duration = duration
    }
}

/// What a quiet room sounds like, at about -70 dB.
///
/// A Mac that plays nothing delivers exact zeros. After some seconds of those the recogniser
/// swallows the first syllables of whoever speaks next, and turns "ありがとうございます" into
/// "うございます". With this underneath it does not.
struct FaintNoise {
    static let peak: Float = 0.0004
    private var state: UInt32 = 1

    mutating func next() -> Float {
        state = state &* 1_664_525 &+ 1_013_904_223
        return Float(Int32(bitPattern: state)) / Float(Int32.max) * Self.peak
    }
}

/// On-device transcription via Apple's `SpeechAnalyzer` (macOS 26+).
///
/// Chosen over a bundled CoreML model for the default path because the model is
/// downloaded and updated by the OS, costs no app bundle size, runs on the ANE,
/// and — the part that matters for this app — never puts audio on the network.
///
/// Every `flush` ends one analysis and begins the next. An analyzer that goes on after it was
/// told to settle its words leaves out some of the following ones, up to whole sentences.
public actor SpeechAnalyzerTranscriber: Transcribing {
    public enum TranscriberError: Error, CustomStringConvertible {
        case unavailable
        case localeUnsupported(String)
        case assetInstallationFailed(String)
        case formatUnavailable

        public var description: String {
            switch self {
            case .unavailable:
                return "SpeechTranscriber is unavailable on this device"
            case .localeUnsupported(let l):
                return "Locale \(l) is not supported for on-device transcription"
            case .assetInstallationFailed(let m):
                return "Speech model download failed: \(m)"
            case .formatUnavailable:
                return "No compatible audio format for the transcriber"
            }
        }
    }

    private let log = Logger(subsystem: "com.buddypia.mca", category: "Transcriber")
    private let locale: Locale
    /// Told how far the one-time download of the language has come, 0...1.
    private let onDownload: (@Sendable (Double) -> Void)?

    /// The analysis of the sound between two flushes.
    private struct Session {
        let input: AsyncStream<AnalyzerInput>.Continuation
        let prepared: Task<Void, any Error>
        let results: Task<Void, Never>

        /// Returns once its last words are among the results.
        func end() async {
            input.finish()
            await results.value
        }
    }

    private var session: Session?
    private var supportedLocale: Locale?
    /// Seconds of sound that all sessions together got, and those that the current one did not.
    private var clock = 0.0
    private var sessionStart = 0.0
    private var analyzerFormat: AVAudioFormat?
    private var converter: AVAudioConverter?
    private var converterSourceRate: Double = 0
    private var noise = FaintNoise()

    private let stream: AsyncStream<TranscriptChunk>
    private let continuation: AsyncStream<TranscriptChunk>.Continuation

    public nonisolated var results: AsyncStream<TranscriptChunk> { stream }

    public init(locale: Locale = Locale.current, onDownload: (@Sendable (Double) -> Void)? = nil) {
        self.locale = locale
        self.onDownload = onDownload
        (stream, continuation) = AsyncStream<TranscriptChunk>.makeStream()
    }

    public func start() async throws {
        guard SpeechTranscriber.isAvailable else { throw TranscriberError.unavailable }

        guard let supported = await SpeechTranscriber.supportedLocale(equivalentTo: locale) else {
            throw TranscriberError.localeUnsupported(locale.identifier)
        }

        let transcriber = Self.transcriber(for: supported)

        // The locale model is an OS-managed asset; it may need downloading on
        // first run. This is slow but happens once.
        if await AssetInventory.status(forModules: [transcriber]) != .installed {
            do {
                if let request = try await AssetInventory.assetInstallationRequest(
                    supporting: [transcriber]) {
                    log.info("Downloading speech model for \(supported.identifier, privacy: .public)")
                    let reporting = Task { [onDownload, progress = request.progress] in
                        while !Task.isCancelled {
                            onDownload?(progress.fractionCompleted)
                            try? await Task.sleep(for: .milliseconds(300))
                        }
                    }
                    defer { reporting.cancel() }
                    try await request.downloadAndInstall()
                }
            } catch {
                throw TranscriberError.assetInstallationFailed(error.localizedDescription)
            }
        }
        _ = try? await AssetInventory.reserve(locale: supported)

        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(
            compatibleWith: [transcriber]) else {
            throw TranscriberError.formatUnavailable
        }
        analyzerFormat = format
        supportedLocale = supported
        try await begin(supported).prepared.value
        log.info("SpeechAnalyzer started for \(supported.identifier, privacy: .public)")
    }

    /// `.progressiveTranscription` gives revisions as the user speaks, which the HUD needs.
    private static func transcriber(for locale: Locale) -> SpeechTranscriber {
        SpeechTranscriber(locale: locale, preset: .progressiveTranscription)
    }

    /// All sound from now on belongs to a new session.
    @discardableResult
    private func begin(_ locale: Locale) -> Session {
        let transcriber = Self.transcriber(for: locale)
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        let (sound, input) = AsyncStream<AnalyzerInput>.makeStream()
        let prepared = Task { [analyzerFormat] in try await analyzer.prepareToAnalyze(in: analyzerFormat) }
        // Not `start` and `finalizeAndFinishThroughEndOfInput`: that waits forever where the
        // last of the sound has already been taken.
        Task { [log] in
            do {
                try await prepared.value
                if let end = try await analyzer.analyzeSequence(sound) {
                    try await analyzer.finalizeAndFinish(through: end)
                }
            } catch {
                log.error("Analysis failed: \(error.localizedDescription, privacy: .public)")
            }
            // Ends the results in every case, for the next session waits for that.
            await analyzer.cancelAndFinishNow()
        }
        sessionStart = clock
        let session = Session(
            input: input, prepared: prepared,
            results: Task { [log, continuation, sessionStart, before = self.session?.results] in
                await before?.value
                do {
                    for try await result in transcriber.results {
                        // `resultsFinalizationTime` is the point through which the
                        // engine considers results settled. A chunk ending at or
                        // before it will not be revised again.
                        let isFinal = CMTimeCompare(result.range.end, result.resultsFinalizationTime) <= 0

                        let text = String(result.text.characters)
                        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                            continue
                        }
                        continuation.yield(TranscriptChunk(
                            text: text,
                            isFinal: isFinal,
                            start: sessionStart + result.range.start.seconds,
                            duration: result.range.duration.seconds))
                    }
                } catch {
                    log.error("Transcriber result stream ended: \(error.localizedDescription, privacy: .public)")
                }
            })
        self.session = session
        return session
    }

    public func append(samples: [Float], sampleRate: Double) async {
        guard let session, let analyzerFormat, !samples.isEmpty else { return }
        clock += Double(samples.count) / sampleRate

        guard let sourceFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: sampleRate,
            channels: 1,
            interleaved: false),
            let sourceBuffer = AVAudioPCMBuffer(
                pcmFormat: sourceFormat,
                frameCapacity: AVAudioFrameCount(samples.count))
        else { return }

        sourceBuffer.frameLength = AVAudioFrameCount(samples.count)
        let sound = sourceBuffer.floatChannelData![0]
        for index in samples.indices { sound[index] = samples[index] + noise.next() }

        // Fast path: the capture rate already matches what the model wants.
        if sourceFormat.sampleRate == analyzerFormat.sampleRate,
           sourceFormat.channelCount == analyzerFormat.channelCount,
           sourceFormat.commonFormat == analyzerFormat.commonFormat {
            session.input.yield(AnalyzerInput(buffer: sourceBuffer))
            return
        }

        // Otherwise resample. The converter is stateful, so it is reused across
        // calls; recreating it per buffer would introduce clicks at the seams.
        if converter == nil || converterSourceRate != sampleRate {
            converter = AVAudioConverter(from: sourceFormat, to: analyzerFormat)
            converterSourceRate = sampleRate
        }
        guard let converter else { return }

        let ratio = analyzerFormat.sampleRate / sourceFormat.sampleRate
        let capacity = AVAudioFrameCount(Double(samples.count) * ratio) + 1024
        guard let outputBuffer = AVAudioPCMBuffer(
            pcmFormat: analyzerFormat, frameCapacity: capacity) else { return }

        nonisolated(unsafe) var consumed = false
        nonisolated(unsafe) let inputBuffer = sourceBuffer
        var error: NSError?
        converter.convert(to: outputBuffer, error: &error) { _, status in
            if consumed {
                status.pointee = .noDataNow
                return nil
            }
            consumed = true
            status.pointee = .haveData
            return inputBuffer
        }

        if let error {
            log.debug("Resample failed: \(error.localizedDescription, privacy: .public)")
            return
        }
        guard outputBuffer.frameLength > 0 else { return }
        session.input.yield(AnalyzerInput(buffer: outputBuffer))
    }

    /// Whether this Mac can transcribe a given language, and whether it can do
    /// it right now.
    ///
    /// Three answers rather than a boolean because the middle one is the common
    /// case on a fresh install and the only one the user can do something about
    /// by waiting: the locale is supported, but its model has not been
    /// downloaded yet, so the first session in that language stalls while the OS
    /// fetches it. Reported in Settings so the stall is expected rather than
    /// discovered as a voice mode that appears to hang.
    public enum LocaleAvailability: Sendable, Equatable {
        case installed
        case downloadable
        case unsupported
    }

    public static func availability(of locale: Locale) async -> LocaleAvailability {
        guard SpeechTranscriber.isAvailable,
              let supported = await SpeechTranscriber.supportedLocale(equivalentTo: locale)
        else { return .unsupported }

        let transcriber = transcriber(for: supported)
        return await AssetInventory.status(forModules: [transcriber]) == .installed
            ? .installed
            : .downloadable
    }

    public func flush() async {
        guard let session, let supportedLocale, clock > sessionStart else { return }
        begin(supportedLocale)
        await session.end()
    }

    public func finish() async {
        let last = session
        session = nil
        await last?.end()
        continuation.finish()
    }
}
