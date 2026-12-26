import Foundation
import MCACore
import Testing
@testable import MCAPerception

/// Settles the given words when it is told to.
private actor FakeTranscriber: Transcribing {
    nonisolated let results: AsyncStream<TranscriptChunk>
    private let continuation: AsyncStream<TranscriptChunk>.Continuation
    private var chunks: [TranscriptChunk]

    init(_ chunks: [TranscriptChunk]) {
        self.chunks = chunks
        (results, continuation) = AsyncStream.makeStream()
    }

    func start() async throws {}
    func append(samples: [Float], sampleRate: Double) async {}
    func flush() async {
        chunks.forEach { continuation.yield($0) }
        chunks = []
    }
    func finish() async { continuation.finish() }
}

@Suite("Speech listener")
struct SpeechListenerTests {
    private static let rate = 16_000.0

    /// Half a second of a quiet room, a second of voice, and a second of quiet.
    private func room() -> AudioRingBuffer {
        let ring = AudioRingBuffer(capacity: Int(Self.rate) * 4)
        func add(_ seconds: Double, loudness: Float) {
            let samples = (0..<Int(seconds * Self.rate)).map { index in
                loudness * sin(Float(index) * 2 * .pi * 220 / Float(Self.rate))
            }
            _ = samples.withUnsafeBufferPointer { ring.write($0) }
        }
        add(0.5, loudness: 0.0005)
        add(1, loudness: 0.3)
        add(1, loudness: 0.0005)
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

    @Test("Several pieces settled together are one sentence")
    func pieces() async throws {
        let events = try await hear([
            TranscriptChunk(text: "明日の", isFinal: true, start: 0.6, duration: 0.3),
            TranscriptChunk(text: "予定は", isFinal: true, start: 0.9, duration: 0.4),
        ])
        let said = events.compactMap { event -> String? in if case .said(let text) = event { text } else { nil } }
        #expect(said.joined() == "明日の予定は")
    }
}
