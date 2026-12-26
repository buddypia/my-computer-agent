import Foundation

/// Frame-level voice activity detection with an adaptive noise floor.
///
/// Purpose-built for the barge-in path, so it is deliberately cheap and
/// allocation-free: the decision has to be available within one 30 ms frame of
/// the user starting to speak, because that decision is what cancels in-flight
/// TTS. A neural VAD would be more accurate but adds model latency to exactly
/// the path that cannot afford it.
///
/// Hysteresis (separate onset/offset thresholds plus hang-over) is what stops
/// the detector chattering on the gaps between words.
///
/// Sound that begins and then stays, such as a fan, a hiss on the line or a train, is told
/// from speech by its never getting any quieter: speech does, between words.
public struct VoiceActivityDetector: Sendable {
    public struct Configuration: Sendable {
        /// Analysis frame length. 30 ms is the usual VAD granularity.
        public var frameDuration: Double = 0.030
        /// How far above the noise floor counts as speech starting (dB).
        public var onsetMarginDB: Float = 9
        /// How far above the noise floor still counts as speech continuing (dB).
        /// Lower than onset, which is the hysteresis.
        public var offsetMarginDB: Float = 5
        /// Keep the "speaking" state this long after the level drops, so short
        /// pauses between words do not end the utterance.
        public var hangoverDuration: Double = 0.45
        /// Utterances shorter than this are discarded as clicks or coughs.
        public var minimumSpeechDuration: Double = 0.20
        /// How quickly the noise floor tracks the ambient level.
        public var noiseFloorAdaptation: Float = 0.05
        /// Absolute floor so a silent room does not drive the threshold to zero.
        public var minimumNoiseFloorDB: Float = -60
        /// Speech gets as quiet as the room at least once in this time.
        public var backdropWindow: Double = 2.1

        public init() {}
    }

    public enum Transition: Sendable, Equatable {
        case speechStarted
        case speechEnded(duration: Double)
        case none
    }

    public private(set) var isSpeaking = false
    public private(set) var noiseFloorDB: Float
    public private(set) var currentLevelDB: Float = -120

    private let config: Configuration
    private let sampleRate: Double
    private var hangoverRemaining: Double = 0
    private var speechDuration: Double = 0
    /// The power of the latest frames. Single frames of noise go up and down by several decibels.
    private var recent = SIMD4<Float>.zero
    private var backdrop: Backdrop

    public init(sampleRate: Double, configuration: Configuration = Configuration()) {
        self.sampleRate = sampleRate
        self.config = configuration
        self.noiseFloorDB = configuration.minimumNoiseFloorDB
        backdrop = Backdrop(frames: Int(configuration.backdropWindow / configuration.frameDuration))
    }

    public var frameSampleCount: Int {
        Int(config.frameDuration * sampleRate)
    }

    /// Feeds exactly one frame. Returns the state transition, if any.
    public mutating func process(frame: ArraySlice<Float>) -> Transition {
        guard !frame.isEmpty else { return .none }

        var sumSquares: Float = 0
        for sample in frame { sumSquares += sample * sample }
        let power = sumSquares / Float(frame.count)
        let levelDB = Self.decibels(power)
        currentLevelDB = levelDB
        recent = SIMD4(power, recent.x, recent.y, recent.z)

        let frameDuration = Double(frame.count) / sampleRate

        // Only let the noise floor track *downward-ish* levels; adapting it
        // during speech would make the detector deaf to a steady talker.
        if !isSpeaking {
            let target = max(levelDB, config.minimumNoiseFloorDB)
            noiseFloorDB += (target - noiseFloorDB) * config.noiseFloorAdaptation
            noiseFloorDB = max(noiseFloorDB, config.minimumNoiseFloorDB)
        }

        if isSpeaking {
            speechDuration += frameDuration
            let steadyDB = Self.decibels(recent.sum() / 4)
            backdrop.add(steadyDB)
            let isBackdrop = backdrop.level.map { steadyDB <= $0 + config.offsetMarginDB } ?? false
            if levelDB > noiseFloorDB + config.offsetMarginDB, !isBackdrop {
                hangoverRemaining = config.hangoverDuration
            } else {
                hangoverRemaining -= frameDuration
                if hangoverRemaining <= 0 {
                    isSpeaking = false
                    // Or the same sound would count as the next onset.
                    if isBackdrop { noiseFloorDB = max(noiseFloorDB, steadyDB) }
                    let total = speechDuration - config.hangoverDuration
                    speechDuration = 0
                    return total >= config.minimumSpeechDuration
                        ? .speechEnded(duration: total)
                        : .none
                }
            }
            return .none
        }

        if levelDB > noiseFloorDB + config.onsetMarginDB {
            isSpeaking = true
            hangoverRemaining = config.hangoverDuration
            speechDuration = frameDuration
            backdrop.reset()
            return .speechStarted
        }
        return .none
    }

    private static func decibels(_ power: Float) -> Float { power > 0 ? 10 * log10(power) : -120 }

    /// Convenience for a whole buffer; splits into frames internally.
    public mutating func process(buffer: [Float]) -> [Transition] {
        let size = frameSampleCount
        guard size > 0 else { return [] }
        var transitions: [Transition] = []
        var offset = 0
        while offset + size <= buffer.count {
            let t = process(frame: buffer[offset..<(offset + size)])
            if t != .none { transitions.append(t) }
            offset += size
        }
        return transitions
    }
}

/// The lowest level over the last frames. Kept as one low per stretch of them, so that a frame costs next to nothing.
private struct Backdrop: Sendable {
    private var lows = [Float](repeating: .infinity, count: 7)
    private var count = 0
    private let stretch: Int

    init(frames: Int) { stretch = max(frames / 7, 1) }

    /// `nil` until there have been enough frames to tell.
    var level: Float? { count >= stretch * lows.count ? lows.min() : nil }

    mutating func reset() { count = 0 }

    mutating func add(_ level: Float) {
        let index = count / stretch % lows.count
        lows[index] = count % stretch == 0 ? level : min(lows[index], level)
        count += 1
    }
}
