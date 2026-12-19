#if os(iOS) && !targetEnvironment(macCatalyst)

    import UIKit
    import VTKit

    @MainActor
    final class CursorGestureController: NSObject, UIGestureRecognizerDelegate {
        private weak var view: (GhosttyTerminalView)?
        private let bridge: TerminalBridge
        private let onStationaryPress: (CGPoint) -> Void
        private var origin = CGPoint.zero
        private var pressPoint = CGPoint.zero
        private var movement: CursorGesture.Movement?
        private var repeatGate = CursorGesture.RepeatGate()
        private var repeatTask: Task<Void, Never>?
        private var word: VTSelection?
        private var selecting = false
        private var moved = false
        private let indicator = UILabel()
        let press: UILongPressGestureRecognizer

        init(view: GhosttyTerminalView, bridge: TerminalBridge, onStationaryPress: @escaping (CGPoint) -> Void) {
            self.view = view
            self.bridge = bridge
            self.onStationaryPress = onStationaryPress
            press = UILongPressGestureRecognizer()
            super.init()
            press.minimumPressDuration = 0.4
            press.numberOfTouchesRequired = 1
            press.delegate = self
            press.addTarget(self, action: #selector(handlePress(_:)))
            view.addGestureRecognizer(press)
            indicator.font = .monospacedSystemFont(ofSize: 20, weight: .semibold)
            indicator.textAlignment = .center
            indicator.textColor = .white
            indicator.backgroundColor = .black.withAlphaComponent(0.75)
            indicator.layer.cornerRadius = 12
            indicator.clipsToBounds = true
            indicator.isUserInteractionEnabled = false
            indicator.isHidden = true
            indicator.accessibilityIdentifier = "terminal.cursorGesture"
            view.addSubview(indicator)
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool { false }

        @objc func handlePress(_ gesture: UILongPressGestureRecognizer) {
            guard let view else { return }
            let point = gesture.location(in: view)
            let windowPoint = gesture.location(in: view.window)
            switch gesture.state {
            case .began:
                origin = windowPoint
                pressPoint = point
                moved = false
                bridge.userInteracted?()
                word = view.beginWordSelection(at: point)
                selecting = word != nil || bridge.selectMode
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                if selecting {
                    if word == nil { view.startPointerSelection(at: point) }
                    return
                }
                indicator.frame = CGRect(x: view.bounds.minX + 12, y: view.bounds.minY + 12, width: 104, height: 52)
                indicator.text = "← ↑ ↓ →"
                indicator.isHidden = false
                repeatTask = Task { [weak self] in
                    while !Task.isCancelled {
                        try? await Task.sleep(for: .milliseconds(50))
                        guard !Task.isCancelled, let self else { break }
                        guard self.view?.window != nil, self.view?.layer.isHidden == false else {
                            self.stop()
                            break
                        }
                        self.sendPendingKey()
                    }
                }
            case .changed:
                if selecting {
                    // A second hold near a handle is still a word press until the finger drags.
                    updateSelection(in: view, at: point, windowPoint: windowPoint)
                    return
                }
                let next = CursorGesture.movement(
                    x: Double(windowPoint.x - origin.x), y: Double(windowPoint.y - origin.y))
                if let next {
                    moved = true
                    indicator.text = "\(next.symbol)  \(String(repeating: "›", count: next.speed))"
                } else {
                    indicator.text = "← ↑ ↓ →"
                }
                movement = next
                sendPendingKey()
            case .ended:
                stop()
                if selecting, moved { updateSelection(in: view, at: point, windowPoint: windowPoint) }
                if !moved && !bridge.selectMode {
                    onStationaryPress(pressPoint)
                } else if selecting {
                    view.copyFinishedSelection()
                }
                word = nil
                selecting = false
            case .cancelled, .failed:
                stop()
                if selecting { view.clearSelection() }
                word = nil
                selecting = false
            default:
                break
            }
        }

        private func updateSelection(in view: GhosttyTerminalView, at point: CGPoint, windowPoint: CGPoint) {
            let outside = hypot(windowPoint.x - origin.x, windowPoint.y - origin.y) >= 14
            guard outside || moved else { return }
            moved = outside
            let target = outside ? point : pressPoint
            if let word {
                view.extendWordSelection(word, to: target)
            } else {
                view.extendPointerSelection(to: target)
            }
        }

        private func sendPendingKey() {
            if let action = repeatGate.key(for: movement, at: ProcessInfo.processInfo.systemUptime) {
                bridge.handleToolbar(action)
            }
        }

        private func stop() {
            repeatTask?.cancel()
            repeatTask = nil
            movement = nil
            repeatGate = CursorGesture.RepeatGate()
            indicator.isHidden = true
        }
    }
#endif
