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
///
/// The recogniser gets little of the quiet in between. After half a minute of it, it leaves out
/// the first words of whoever speaks next, and sometimes the rest of the sentence too.
///
/// Where it never becomes quiet, as with music in the background, a sentence is over when
/// no more words come of the sound.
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
    /// Seconds of quiet that the recogniser gets after a voice, and before one.
    private static let quietAfter = 0.6
    private static let quietBefore = 0.6
    private static let interval: Duration = .milliseconds(40)
    /// The recogniser reports about once a second while somebody is talking.
    private static let wordless: Duration = .milliseconds(1800)
    /// Between the recogniser being done and its last words reaching us.
    private static let delivery: Duration = .milliseconds(150)

    private let ringBuffer: AudioRingBuffer
    private let sampleRate: Double
    private let transcriber: any Transcribing
    private let silence: Double
    private let patience: Duration
    private var detector: VoiceActivityDetector
    private let continuation: AsyncStream<Event>.Continuation
    public nonisolated let events: AsyncStream<Event>

    private var tasks: [Task<Void, Never>] = []
    private var residue: [Float] = []
    private var lastArrival = ContinuousClock.now
    /// The latest quiet. The recogniser gets it once a voice follows.
    private var withheld: [Float] = []
    /// Seconds without a voice.
    private var quiet = 0.0
    /// Seconds of sound that the recogniser has or may still get: the clock its time ranges use.
    private var clock = 0.0
    private var voices: [(start: Double, end: Double)] = []
    /// From the first sound, or the first word, until it is taken to be over.
    private var isTalking = false
    /// Counts these, so that a slow end of one is not taken for the end of the next.
    private var turns = 0
    /// Settled while the speaker had not finished yet.
    private var settled = ""
    /// What was understood last, and when: the beginning counts as well.
    private var words = ""
    private var lastWords = ContinuousClock.now

    /// - Parameters:
    ///   - silence: how long a pause ends a piece of speech.
    ///   - patience: how long no sound at all may arrive before the device counts as gone.
    public init(
        ringBuffer: AudioRingBuffer, sampleRate: Double, transcriber: any Transcribing, silence: Double = 0.32,
        patience: Duration = .seconds(2)
    ) {
        self.ringBuffer = ringBuffer
        self.sampleRate = sampleRate
        self.transcriber = transcriber
        self.silence = silence
        self.patience = patience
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
            if ContinuousClock.now - lastArrival > patience { lose() }
            return
        }
        lastArrival = .now
        residue += samples
        let size = detector.frameSampleCount
        let length = Double(size) / sampleRate
        var sound: [Float] = []
        var offset = 0
        var fellSilent = false
        while offset + size <= residue.count {
            let wasSpeaking = detector.isSpeaking
            let frame = residue[offset..<(offset + size)]
            _ = detector.process(frame: frame)
            offset += size
            clock += length
            quiet = detector.isSpeaking ? 0 : quiet + length
            withheld += frame
            if quiet <= Self.quietAfter {
                sound += withheld
                withheld = []
            } else if Double(withheld.count) > Self.quietBefore * sampleRate {
                withheld.removeFirst(size)
                clock -= length
            }
            switch (wasSpeaking, detector.isSpeaking) {
            case (false, true):
                voices.append((clock, .infinity))
                if voices.count > 20 { voices.removeFirst() }
                fellSilent = false
                begin()
            case (true, false):
                voices[voices.count - 1].end = clock - silence
                fellSilent = true
            default: break
            }
        }
        residue.removeFirst(offset)
        continuation.yield(.level(level))
        await transcriber.append(samples: sound, sampleRate: sampleRate)
        // Also where the sound had been given up on: its last words would wait for the next sound.
        if fellSilent || (isTalking && ContinuousClock.now - lastWords > Self.wordless) { settle() }
    }

    private func begin() {
        isTalking = true
        turns += 1
        lastWords = .now
        continuation.yield(.began)
    }

    private func lose() {
        tasks.forEach { $0.cancel() }
        tasks = []
        continuation.yield(.lost)
        continuation.finish()
    }

    /// Off the pump: settling takes a moment, and the sound must keep flowing meanwhile.
    private func settle() {
        isTalking = false
        Task { [weak self, transcriber, turns] in
            await transcriber.flush()
            await self?.finish(turns, after: Self.delivery)
        }
    }

    private func finish(_ turn: Int, after delay: Duration) async {
        guard turn == turns else { return }
        say()
        try? await Task.sleep(for: delay)
        guard turn == turns else { return }
        say()
        continuation.yield(.ended)
    }

    private var level: Double {
        min(max(Double(detector.currentLevelDB - detector.noiseFloorDB) / 40, 0), 1)
    }

    // MARK: - Words

    private func received(_ chunk: TranscriptChunk) {
        guard wasSpoken(chunk) else { return }
        let understood = (settled + chunk.text).trimmingCharacters(in: .whitespacesAndNewlines)
        if understood != words {
            words = understood
            lastWords = .now
        }
        if chunk.isFinal {
            settled += chunk.text
            if !isTalking { say() }
        } else {
            // Over a sound that had been given up on.
            if !isTalking, detector.isSpeaking { begin() }
            continuation.yield(.hearing(understood))
        }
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
