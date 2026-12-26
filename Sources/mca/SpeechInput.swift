import AVFoundation
import Foundation
import MCACore
import MCAPerception
import MCASensing

/// Sound on this Mac, turned into finished pieces of speech.
@MainActor
enum SpeechInput {
    enum Source: Sendable {
        case microphone
        /// Everything the Mac plays, except by this app.
        case speakers
    }

    struct NotAllowed: Error {}

    /// Hands over what is said, until the task is cancelled. Starts over by itself when the
    /// device goes away, as it does when headphones are put on.
    ///
    /// - Parameter onPreparing: what the user has to wait for, `nil` once they can speak.
    static func listen(
        to source: Source, locale: Locale = Localization.shared.speechLocale, silence: Double = 0.32,
        onPreparing: @escaping @MainActor (String?) -> Void = { _ in },
        onEvent: @escaping @MainActor (SpeechListener.Event) -> Void
    ) async throws {
        if case .microphone = source, await !AVCaptureDevice.requestAccess(for: .audio) { throw NotAllowed() }
        while !Task.isCancelled {
            let capture = try await open(source)
            // What is said from now on is kept until the recogniser is ready.
            onPreparing(nil)
            let (downloads, download) = AsyncStream<Double>.makeStream(bufferingPolicy: .bufferingNewest(1))
            let showing = Task {
                for await share in downloads {
                    onPreparing(localized(
                        "Getting the language for speech recognition… \(Int(share * 100))%",
                        "音声認識の言語データを取得しています… \(Int(share * 100))%",
                        "음성 인식 언어 데이터를 받는 중… \(Int(share * 100))%"))
                }
            }
            let listener = SpeechListener(
                ringBuffer: capture.sound, sampleRate: capture.sampleRate,
                transcriber: SpeechAnalyzerTranscriber(locale: locale) { download.yield($0) },
                silence: silence)
            var failure: (any Error)?
            do { try await listener.start() } catch { failure = error }
            download.finish()
            await showing.value
            onPreparing(nil)
            if failure == nil {
                for await event in listener.events where event != .lost { onEvent(event) }
                // The device may have gone in the middle of a word.
                if !Task.isCancelled { onEvent(.ended) }
            }
            await listener.stop()
            try? await withBlockingTimeout(seconds: 5) { capture.stop() }
            if let failure { throw failure }
        }
    }

    /// Loads the recogniser once, so that the first words do not have to wait for it. Leaves
    /// a language that is not on this Mac yet alone: fetching it is for the user to start.
    static func warmUp() async {
        let locale = Localization.shared.speechLocale
        guard await SpeechAnalyzerTranscriber.availability(of: locale) == .installed else { return }
        let transcriber = SpeechAnalyzerTranscriber(locale: locale)
        try? await transcriber.start()
        await transcriber.finish()
    }

    private struct Capture: Sendable {
        var sound: AudioRingBuffer
        var sampleRate: Double
        var stop: @Sendable () -> Void
    }

    private static func open(_ source: Source) async throws -> Capture {
        // CoreAudio takes its time now and then, and must not take the interface with it.
        try await withBlockingTimeout(seconds: 10) {
            switch source {
            case .microphone:
                let microphone = MicrophoneCapture()
                try microphone.start()
                return Capture(sound: microphone.ringBuffer, sampleRate: microphone.sampleRate) { microphone.stop() }
            case .speakers:
                let tap = SystemAudioTap(excludedPIDs: [getpid()])
                do { try tap.start() } catch {
                    try? tap.stop()
                    throw error
                }
                return Capture(sound: tap.ringBuffer, sampleRate: tap.sampleRate) { try? tap.stop() }
            }
        }
    }
}
