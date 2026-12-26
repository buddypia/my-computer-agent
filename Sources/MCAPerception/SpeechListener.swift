import Foundation
import MCACore
import MCASensing

/// Turns a stream of sound into finished pieces of speech, as soon as each one is over.
///
/// The recogniser on its own takes more than a second to decide that a sentence has
/// ended. Here a voice detector decides, after a short silence, and the recogniser is
/// told to settle what it has: words arrive about half a second after the last one.
///
/// Pausing mid-sentence therefore yields two pieces. Whoever listens has to be able to go
/// on where the first one left off.
public actor SpeechListener {
    public enum Event: Sendable, Equatable {
        /// Someone began to speak.
        case began
        /// What has been understood so far. It will still change.
        case hearing(String)
        /// A finished piece of speech.
        case said(String)
        /// It has been quiet for a moment and nothing more is on its way.
        case ended
        /// How loud it is, 0...1.
        case level(Double)
        /// No sound arrives any more, not even silence: the device is gone, as when headphones
        /// are put on. This is the last event.
        case lost
    }

    /// Words whose time lies further than this from any detected voice were made up: out of
    /// silence the recogniser produces a "はい。" that nobody said.
    private static let margin = 0.35
    private static let interval: Duration = .milliseconds(40)
    private static let patience: Duration = .seconds(2)
    /// Between the recogniser being done and its last words reaching us.
    private static let delivery: Duration = .milliseconds(150)

    private let ringBuffer: AudioRingBuffer
    private let sampleRate: Double
    private let transcriber: any Transcribing
    private let silence: Double
    private var detector: VoiceActivityDetector
    private let continuation: AsyncStream<Event>.Continuation
    public nonisolated let events: AsyncStream<Event>

    private var tasks: [Task<Void, Never>] = []
    private var residue: [Float] = []
    private var lastArrival = ContinuousClock.now
    /// Seconds of sound handled so far: the clock the recogniser's time ranges use.
    private var clock = 0.0
    private var voices: [(start: Double, end: Double)] = []
    /// Settled while the speaker had not finished yet.
    private var settled = ""
    /// Counts silences, so that a slow end of one is not taken for the end of the next.
    private var silences = 0

    /// - Parameter silence: how long a pause ends a piece of speech.
    public init(
        ringBuffer: AudioRingBuffer, sampleRate: Double, transcriber: any Transcribing, silence: Double = 0.32
    ) {
        self.ringBuffer = ringBuffer
        self.sampleRate = sampleRate
        self.transcriber = transcriber
        self.silence = silence
        var configuration = VoiceActivityDetector.Configuration()
        configuration.hangoverDuration = silence
        detector = VoiceActivityDetector(sampleRate: sampleRate, configuration: configuration)
        (events, continuation) = AsyncStream.makeStream()
    }

    /// Returns when the recogniser is ready. Sound that arrived before that is not lost, as
    /// long as the ring buffer holds it.
    public func start() async throws {
        try await transcriber.start()
        lastArrival = .now
        let results = await transcriber.results
        tasks.append(Task { [weak self] in
            for await chunk in results { await self?.received(chunk) }
        })
        tasks.append(Task { [weak self] in
            while !Task.isCancelled {
                await self?.drain()
                try? await Task.sleep(for: Self.interval)
            }
        })
    }

    public func stop() async {
        tasks.forEach { $0.cancel() }
        tasks = []
        await transcriber.finish()
        continuation.finish()
    }

    // MARK: - Sound

    private func drain() async {
        let samples = ringBuffer.read(maxFrames: ringBuffer.availableToRead)
        guard !samples.isEmpty else {
            if ContinuousClock.now - lastArrival > Self.patience { lose() }
            return
        }
        lastArrival = .now
        residue += samples
        let size = detector.frameSampleCount
        var offset = 0
        var fellSilent = false
        while offset + size <= residue.count {
            let wasSpeaking = detector.isSpeaking
            _ = detector.process(frame: residue[offset..<(offset + size)])
            offset += size
            clock += Double(size) / sampleRate
            switch (wasSpeaking, detector.isSpeaking) {
            case (false, true):
                voices.append((clock, .infinity))
                if voices.count > 20 { voices.removeFirst() }
                fellSilent = false
                silences += 1
                continuation.yield(.began)
            case (true, false):
                voices[voices.count - 1].end = clock - silence
                fellSilent = true
            default: break
            }
        }
        residue.removeFirst(offset)
        continuation.yield(.level(level))
        await transcriber.append(samples: samples, sampleRate: sampleRate)
        if fellSilent { settle(silences) }
    }

    private func lose() {
        tasks.forEach { $0.cancel() }
        tasks = []
        continuation.yield(.lost)
        continuation.finish()
    }

    /// Off the pump: settling takes a moment, and the sound must keep flowing meanwhile.
    private func settle(_ silence: Int) {
        Task { [weak self, transcriber] in
            await transcriber.flush()
            await self?.finishSilence(silence, after: Self.delivery)
        }
    }

    private func finishSilence(_ silence: Int, after delay: Duration) async {
        guard silence == silences else { return }
        say()
        try? await Task.sleep(for: delay)
        guard silence == silences else { return }
        say()
        continuation.yield(.ended)
    }

    private var level: Double {
        min(max(Double(detector.currentLevelDB - detector.noiseFloorDB) / 40, 0), 1)
    }

    // MARK: - Words

    private func received(_ chunk: TranscriptChunk) {
        guard wasSpoken(chunk) else { return }
        guard chunk.isFinal else {
            continuation.yield(.hearing((settled + chunk.text).trimmingCharacters(in: .whitespacesAndNewlines)))
            return
        }
        settled += chunk.text
        if !detector.isSpeaking { say() }
    }

    private func say() {
        let text = settled.trimmingCharacters(in: .whitespacesAndNewlines)
        settled = ""
        if !text.isEmpty { continuation.yield(.said(text)) }
    }

    private func wasSpoken(_ chunk: TranscriptChunk) -> Bool {
        let end = chunk.start + chunk.duration
        return voices.contains { $0.start - Self.margin <= end && chunk.start <= $0.end + Self.margin }
    }
}
