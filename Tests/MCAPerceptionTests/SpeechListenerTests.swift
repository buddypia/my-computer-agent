import Foundation
import MCACore
import Testing
@testable import MCAPerception

/// Settles the given words when it is told to.
private actor FakeTranscriber: Transcribing {
    nonisolated let results: AsyncStream<TranscriptChunk>
    private let continuation: AsyncStream<TranscriptChunk>.Continuation
    private var chunks: [TranscriptChunk]
    private(set) var sound: [Float] = []

    init(_ chunks: [TranscriptChunk]) {
        self.chunks = chunks
        (results, continuation) = AsyncStream.makeStream()
    }

    func start() async throws {}
    func append(samples: [Float], sampleRate: Double) async { sound += samples }
    func understand(_ chunk: TranscriptChunk) { continuation.yield(chunk) }
    func settleLater(_ chunk: TranscriptChunk) { chunks.append(chunk) }
    func flush() async {
        chunks.forEach { continuation.yield($0) }
        chunks = []
    }
    func finish() async { continuation.finish() }
}

@Suite("Faint noise")
struct FaintNoiseTests {
    @Test("It is never quite silent, never heard, and leans to neither side")
    func isARoom() {
        var noise = FaintNoise()
        let samples = (0..<48_000).map { _ in noise.next() }
        #expect(samples.allSatisfy { abs($0) <= FaintNoise.peak * 1.001 })
        #expect(abs(samples.reduce(0, +) / Float(samples.count)) < FaintNoise.peak / 50)
        #expect(Set(samples).count > 40_000)
    }
}

@Suite("Speech listener")
struct SpeechListenerTests {
    private static let rate = 16_000.0

    private static func add(_ seconds: Double, loudness: Float, to ring: AudioRingBuffer) {
        let samples = (0..<Int(seconds * rate)).map { index in
            loudness * sin(Float(index) * 2 * .pi * 220 / Float(rate))
        }
        _ = samples.withUnsafeBufferPointer { ring.write($0) }
    }

    /// Half a second of a quiet room, a second of voice, and a second of quiet.
    private func room() -> AudioRingBuffer {
        let ring = AudioRingBuffer(capacity: Int(Self.rate) * 4)
        Self.add(0.5, loudness: 0.0005, to: ring)
        Self.add(1, loudness: 0.3, to: ring)
        Self.add(1, loudness: 0.0005, to: ring)
        return ring
    }

    private func hear(_ chunks: [TranscriptChunk]) async throws -> [SpeechListener.Event] {
        let listener = SpeechListener(ringBuffer: room(), sampleRate: Self.rate, transcriber: FakeTranscriber(chunks))
        try await listener.start()
        var events: [SpeechListener.Event] = []
        // Nothing more is written to the buffer, so this ends with the loss of the device.
        for await event in listener.events {
            if case .level = event { continue }
            events.append(event)
        }
        await listener.stop()
        return events
    }

    @Test("The words are there before the end of speech is, and the end of all sound is the last event")
    func order() async throws {
        let events = try await hear([TranscriptChunk(text: "こんにちは", isFinal: true, start: 0.6, duration: 0.8)])
        #expect(events == [.began, .said("こんにちは"), .ended, .lost])
    }

    @Test("Words made up out of silence are not passed on")
    func hallucination() async throws {
        let events = try await hear([TranscriptChunk(text: "はい。", isFinal: true, start: 2.2, duration: 0.2)])
        #expect(events == [.began, .ended, .lost])
    }

    /// A long quiet makes the recogniser leave out words.
    @Test("Of a long quiet the recogniser gets only the ends, and its times still fit the voices")
    func quiet() async throws {
        let ring = AudioRingBuffer(capacity: Int(Self.rate) * 16)
        for (seconds, loudness) in [(6, 0.0005), (1, 0.3), (6, 0.0005), (1, 0.2), (1, 0.0005)] as [(Double, Float)] {
            Self.add(seconds, loudness: loudness, to: ring)
        }
        // Where the second voice is in what the recogniser gets.
        let transcriber = FakeTranscriber([TranscriptChunk(text: "二つ目", isFinal: true, start: 3.8, duration: 0.6)])
        let listener = SpeechListener(ringBuffer: ring, sampleRate: Self.rate, transcriber: transcriber)
        try await listener.start()
        var said: [String] = []
        for await event in listener.events { if case .said(let text) = event { said.append(text) } }
        await listener.stop()
        #expect(said == ["二つ目"])

        let sound = await transcriber.sound
        let seconds = Double(sound.count) / Self.rate
        #expect((4.5...6).contains(seconds))
        // Both voices whole, each with some quiet in front of it.
        let first = try #require(sound.firstIndex { abs($0) > 0.1 })
        #expect(sound.count { abs($0) > 0.1 } > Int(1.4 * Self.rate))
        #expect(Double(first) / Self.rate > 0.5)
    }

    @Test("Several pieces settled together are one sentence")
    func pieces() async throws {
        let events = try await hear([
            TranscriptChunk(text: "明日の", isFinal: true, start: 0.6, duration: 0.3),
            TranscriptChunk(text: "予定は", isFinal: true, start: 0.9, duration: 0.4),
        ])
        let said = events.compactMap { event -> String? in if case .said(let text) = event { text } else { nil } }
        #expect(said.joined() == "明日の予定は")
    }

    /// Loud and soft by turns, so that it is not taken for the noise of the room. A busy machine may
    /// hold it up for seconds, so whoever listens to it needs patience.
    private func play(to ring: AudioRingBuffer) -> Task<Void, Never> {
        Task {
            for beat in 0..<200 where !Task.isCancelled {
                Self.add(0.1, loudness: beat.isMultiple(of: 2) ? 0.3 : 0.03, to: ring)
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
    }

    @Test("A word at the end of a long noise is settled as soon as it is quiet")
    func wordAfterNoise() async throws {
        let ring = AudioRingBuffer(capacity: Int(Self.rate) * 4)
        let transcriber = FakeTranscriber([])
        let listener = SpeechListener(
            ringBuffer: ring, sampleRate: Self.rate, transcriber: transcriber, patience: .seconds(60))
        let noise = play(to: ring)
        try await listener.start()
        var events: [SpeechListener.Event] = []
        for await event in listener.events {
            if case .level = event { continue }
            events.append(event)
            if events.count(where: { $0 == .ended }) == 2 { break }
            guard events == [.began, .ended] else { continue }
            await transcriber.settleLater(TranscriptChunk(text: "止めて", isFinal: true, start: 0, duration: 0.8))
            noise.cancel()
            await noise.value
            Self.add(1, loudness: 0.0005, to: ring)
        }
        await listener.stop()
        #expect(events == [.began, .ended, .said("止めて"), .ended])
    }

    @Test("Where it never gets quiet, speech is over when no more words come, and begins again with the next ones")
    func music() async throws {
        let ring = AudioRingBuffer(capacity: Int(Self.rate) * 4)
        let transcriber = FakeTranscriber([TranscriptChunk(text: "こんにちは", isFinal: true, start: 0, duration: 0.8)])
        let listener = SpeechListener(
            ringBuffer: ring, sampleRate: Self.rate, transcriber: transcriber, patience: .seconds(60))
        let music = play(to: ring)
        try await listener.start()
        var events: [SpeechListener.Event] = []
        for await event in listener.events {
            if case .level = event { continue }
            events.append(event)
            guard event == .ended else { continue }
            if events.count(where: { $0 == .ended }) == 1 {
                await transcriber.understand(TranscriptChunk(text: "次の", isFinal: false, start: 3, duration: 0.5))
            } else {
                break
            }
        }
        music.cancel()
        await listener.stop()
        #expect(events == [.began, .said("こんにちは"), .ended, .began, .hearing("次の"), .ended])
    }
}
