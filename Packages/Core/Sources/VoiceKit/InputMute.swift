import AVFAudio
import Foundation

@MainActor
public final class InputMute {
    private let center: NotificationCenter
    private let apply: @MainActor (Bool) -> Void
    private var observer: NSObjectProtocol?

    public init(
        center: NotificationCenter = .default,
        apply: @escaping @MainActor (Bool) -> Void = { try? AVAudioApplication.shared.setInputMuted($0) }
    ) {
        self.center = center
        self.apply = apply
    }

    public func start(muted: Bool, onChange: @escaping @MainActor (Bool) -> Void) {
        stop()
        apply(muted)
        observer = center.addObserver(
            forName: AVAudioApplication.inputMuteStateChangeNotification, object: nil, queue: .main
        ) { note in
            let muted = (note.userInfo?[AVAudioApplication.muteStateKey] as? NSNumber)?.boolValue ?? false
            MainActor.assumeIsolated { onChange(muted) }
        }
    }

    public func set(_ muted: Bool) {
        apply(muted)
    }

    public func stop() {
        if let observer { center.removeObserver(observer) }
        observer = nil
    }
}
