import AVFoundation
import MCACore

/// A recording that stands in for a microphone: it plays at the speed it was spoken, and is
/// quiet after that.
struct Recording: Sendable {
    let sound: AudioRingBuffer
    let sampleRate: Double
    private let samples: [Float]

    var duration: Double { Double(samples.count) / sampleRate }

    init(_ url: URL) throws {
        let file = try AVAudioFile(forReading: url)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        try file.read(into: buffer)
        guard let channel = buffer.floatChannelData?[0] else { throw CocoaError(.fileReadCorruptFile) }
        samples = Array(UnsafeBufferPointer(start: channel, count: Int(buffer.frameLength)))
        sampleRate = file.processingFormat.sampleRate
        sound = AudioRingBuffer(capacity: Int(sampleRate) * 4)
    }

    /// Goes on until the task is cancelled.
    func play() async {
        let size = Int(sampleRate / 50)
        let begin = ContinuousClock.now
        var step = 0
        while !Task.isCancelled {
            let start = min(step * size, samples.count)
            let voice = samples[start..<min(start + size, samples.count)]
            _ = (voice + repeatElement(0, count: size - voice.count)).withUnsafeBufferPointer { sound.write($0) }
            step += 1
            try? await Task.sleep(until: begin + .milliseconds(20 * step))
        }
    }
}
