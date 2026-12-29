#if !os(watchOS)
    @preconcurrency import AVFoundation
    import Foundation

    /// A flushed phrase can lose words that its last preview had ("Close billing." came back as "...").
    public struct PhraseRepair: Sendable {
        private let isOn: Bool
        private var preview = ""

        /// Off passes every phrase on as it came.
        public init(isOn: Bool) { self.isOn = isOn }

        @available(iOS 26, macOS 26, *)
        public mutating func event(_ event: SpeechStream.Event) -> EarsEvent {
            switch event {
            case .partial(let text): partial(text)
            case .phrase(let text): phrase(text)
            case .spoken(let start, let end): .spoken(start: start, end: end)
            }
        }

        mutating func partial(_ text: String) -> EarsEvent {
            preview = text
            return .partial(text)
        }

        mutating func phrase(_ phrase: String) -> EarsEvent {
            guard isOn else { return .phrase(phrase) }
            func words(_ text: String) -> Int { text.split { !$0.isLetter && !$0.isNumber }.count }
            let text = words(preview) > words(phrase) ? preview : phrase
            preview = ""
            guard words(text) > 0 else { return .partial("") }
            return .phrase(String(text.drop { $0.isWhitespace || $0 == "." || $0 == "," }))
        }
    }

    /// Tells once when speech has been followed by `after` seconds of quiet, relative to the room's own noise.
    public final class QuietWatch: @unchecked Sendable {
        static let floorLevel: Float = 0.002
        static let minimumSpeech: TimeInterval = 0.12
        private let after: TimeInterval
        private var noise: Float = QuietWatch.floorLevel
        private var speech: TimeInterval = 0
        private var quiet: TimeInterval = 0

        public init(after: TimeInterval) { self.after = after }

        public func append(_ buffer: AVAudioPCMBuffer) -> Bool {
            append(level: PCM.level(buffer) / 5, seconds: Double(buffer.frameLength) / buffer.format.sampleRate)
        }

        func append(level: Float, seconds: TimeInterval) -> Bool {
            let loud = level > max(Self.floorLevel * 3, noise * 3)
            noise = level < noise ? max(Self.floorLevel, level) : min(0.03, noise * Float(1 + 0.05 * seconds))
            if loud {
                speech += seconds
                quiet = 0
                return false
            }
            guard speech >= Self.minimumSpeech else {
                quiet += seconds
                if quiet > after { speech = 0 }
                return false
            }
            quiet += seconds
            guard quiet >= after else { return false }
            speech = 0
            quiet = 0
            return true
        }
    }
#endif
