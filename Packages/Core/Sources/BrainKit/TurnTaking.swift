import Foundation

public struct TurnTaking: Equatable, Sendable {
    public enum Phase: Equatable, Sendable {
        case listening
        case userSpeaking
        case thinking
        case speaking
    }

    public enum Input: Equatable, Sendable {
        case userPartial(String)
        case userPhrase(String)
        case mouthStarted
        case mouthIdle
        case brainDone
        case eventQueued
        case promptQueued
        case promptClosed
        case promptReleased
        case tick
        case muted(Bool)
        case interrupted(Bool)
    }

    public enum Effect: Equatable, Sendable {
        case stopMouth
        case cancelBrain
        case respond(String)
        case playFiller
        case announce
        case announcePrompt
    }

    public static let fillerDelay: TimeInterval = 2.0
    public static let proactiveSilence: TimeInterval = 1.5
    public static let promptSilence: TimeInterval = 0.5
    public static let offerSilence: TimeInterval = 6

    public private(set) var phase: Phase = .listening
    public private(set) var muted = false
    public private(set) var interrupted = false
    private var lastActivity: TimeInterval
    private var thinkingSince: TimeInterval = 0
    private var audioStarted = false
    private var fillerPlayed = false
    private var brainDone = true
    private var mouthBusy = false
    private var eventsPending = false
    private var promptPending = false
    private var promptDeferred = false
    public private(set) var promptOpen = false
    public private(set) var promptSpeaking = false
    public private(set) var offerOpen = false
    public var holding = false

    func quiet(at now: TimeInterval) -> TimeInterval { now - lastActivity }

    public init(now: TimeInterval) {
        lastActivity = now
    }

    public mutating func handle(_ input: Input, at now: TimeInterval) -> [Effect] {
        switch input {
        case .userPartial(let text):
            guard !muted, !interrupted else { return [] }
            if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                if phase == .userSpeaking { phase = .listening }
                lastActivity = now
                return []
            }
            lastActivity = now
            if promptPending { promptDeferred = true }
            switch phase {
            case .listening:
                phase = .userSpeaking
                return []
            case .userSpeaking:
                return []
            case .thinking, .speaking:
                phase = .userSpeaking
                brainDone = true
                mouthBusy = false
                promptSpeaking = false
                return [.stopMouth, .cancelBrain]
            }
        case .userPhrase(let text):
            guard !muted, !interrupted, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                return []
            }
            var effects: [Effect] = []
            if phase == .thinking || phase == .speaking || mouthBusy { effects = [.stopMouth, .cancelBrain] }
            promptDeferred = promptPending
            promptOpen = false
            offerOpen = false
            promptSpeaking = false
            phase = .thinking
            thinkingSince = now
            audioStarted = false
            fillerPlayed = false
            brainDone = false
            mouthBusy = false
            lastActivity = now
            return effects + [.respond(text)]
        case .mouthStarted:
            mouthBusy = true
            audioStarted = true
            if phase == .thinking || phase == .listening { phase = .speaking }
            return []
        case .mouthIdle:
            mouthBusy = false
            promptSpeaking = false
            lastActivity = now
            if phase == .speaking { phase = brainDone ? .listening : .thinking }
            return []
        case .brainDone:
            brainDone = true
            if phase == .thinking, !mouthBusy {
                phase = .listening
                lastActivity = now
            }
            return []
        case .eventQueued:
            eventsPending = true
            return announceIfQuiet(now)
        case .promptQueued:
            promptPending = true
            if phase == .userSpeaking { promptDeferred = true }
            return askIfPossible(now)
        case .promptClosed:
            promptOpen = false
            return []
        case .promptReleased:
            promptOpen = false
            promptPending = true
            promptDeferred = true
            return askIfPossible(now)
        case .tick:
            let ask = askIfPossible(now)
            if !ask.isEmpty { return ask }
            if phase == .thinking, !audioStarted, !fillerPlayed, !brainDone, now - thinkingSince >= Self.fillerDelay {
                fillerPlayed = true
                return [.playFiller]
            }
            return announceIfQuiet(now)
        case .muted(let on):
            muted = on
            if on, phase == .userSpeaking {
                phase = .listening
                lastActivity = now
            }
            return []
        case .interrupted(let on):
            interrupted = on
            lastActivity = now
            guard on else { return [] }
            let busy = phase == .thinking || phase == .speaking || mouthBusy
            phase = .listening
            brainDone = true
            mouthBusy = false
            promptSpeaking = false
            return busy ? [.stopMouth, .cancelBrain] : []
        }
    }

    public mutating func startTurn(at now: TimeInterval) {
        phase = .thinking
        thinkingSince = now
        audioStarted = false
        fillerPlayed = true
        brainDone = false
    }

    public mutating func openOffer() {
        offerOpen = true
    }

    private mutating func askIfPossible(_ now: TimeInterval) -> [Effect] {
        guard promptPending, !holding, !interrupted, phase != .userSpeaking else { return [] }
        let busy = phase == .thinking || phase == .speaking || mouthBusy
        if busy {
            guard !promptDeferred, !promptSpeaking else { return [] }
        } else {
            guard now - lastActivity >= (promptOpen ? Self.proactiveSilence : Self.promptSilence) else { return [] }
        }
        promptPending = false
        promptDeferred = false
        promptOpen = true
        promptSpeaking = true
        phase = .listening
        brainDone = true
        mouthBusy = false
        lastActivity = now
        return (busy ? [.stopMouth, .cancelBrain] : []) + [.announcePrompt]
    }

    private mutating func announceIfQuiet(_ now: TimeInterval) -> [Effect] {
        guard eventsPending, !holding, !interrupted, !promptOpen, phase == .listening, !mouthBusy,
            now - lastActivity >= (offerOpen ? Self.offerSilence : Self.proactiveSilence)
        else { return [] }
        eventsPending = false
        offerOpen = false
        brainDone = true
        return [.announce]
    }
}
