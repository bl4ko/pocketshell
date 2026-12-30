#if os(iOS)
    import Foundation
    import Models
    import ToolbarUI
    import UIKit

    @MainActor
    public final class TerminalBridge: ObservableObject {
        public static var bytesFed = 0
        @Published public var ctrlActive = false
        @Published public var selectMode = false
        @Published public private(set) var shortcutsActive = false
        @Published public internal(set) var keyboardHold: CGFloat?
        @Published public internal(set) var caretPlacement: CaretPlacement?
        @Published var shortcutCategory =
            ShortcutCategory(rawValue: UserDefaults.standard.string(forKey: "pocketshell.shortcuts.category") ?? "")
            ?? .favorites
        var updateShortcutKeyboard: (() -> Void)?
        public private(set) var terminalTitle: String?
        public private(set) var inputEvents = 0
        public private(set) var inputBytes = 0
        public private(set) var lastInputAt: Date?
        public var sendToHost: ((Data) -> Void)?
        public var resizeHost: ((_ cols: Int, _ rows: Int) -> Void)?
        public var imagePaste: (([Data]) -> Void)?
        public var userInteracted: (() -> Void)?
        public var userSentInput: (() -> Void)?
        public var skipPermissions: (() -> Void)?
        weak var view: GhosttyTerminalView? {
            didSet { suspendRendering(!gate.isLive) }
        }
        private var gate = FeedGate()
        private var flushTask: Task<Void, Never>?
        private var feedingView = false
        private var arrowPrompt = ArrowPrompt()
        private var promptTask: Task<Void, Never>?
        private var automaticArrows = false
        private var previousShortcutsActive = false
        private var previousShortcutCategory = ShortcutCategory.favorites

        public init() {}

        func setTerminalTitle(_ title: String) {
            let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
            terminalTitle = trimmed.isEmpty ? nil : trimmed
        }

        public func feed(_ data: Data) {
            if let out = gate.ingest(data) {
                feedView(out)
            } else if flushTask == nil {
                flushTask = Task { [weak self] in
                    try? await Task.sleep(for: .seconds(1))
                    guard !Task.isCancelled else { return }
                    self?.flushPending()
                }
            }
        }

        public func setLive(_ live: Bool) {
            flushTask?.cancel()
            flushTask = nil
            view?.allowRemoteClipboard = live
            if let out = gate.setLive(live) {
                feedView(out)
            }
            suspendRendering(!live)
            if live { schedulePromptCheck() }
        }

        private func suspendRendering(_ suspended: Bool) {
            guard let view, view.layer.isHidden != suspended else { return }
            view.setRenderingSuspended(suspended)
        }

        private func flushPending() {
            flushTask = nil
            if let out = gate.drain() {
                feedView(out)
            }
        }

        private func feedView(_ out: Data) {
            guard let view else { return }
            Self.bytesFed += out.count
            feedingView = true
            defer { feedingView = false }
            view.feed(out)
            schedulePromptCheck()
        }

        private func schedulePromptCheck() {
            #if !targetEnvironment(macCatalyst)
                guard gate.isLive, promptTask == nil else { return }
                promptTask = Task { [weak self] in
                    try? await Task.sleep(for: .milliseconds(150))
                    guard !Task.isCancelled, let self else { return }
                    self.promptTask = nil
                    guard self.gate.isLive, let view = self.view, view.scrolledToBottom else { return }
                    let lines = view.screenLines()
                    let transition = self.arrowPrompt.update(lines: lines)
                    if self.arrowPrompt.needsRecheck { self.schedulePromptCheck() }
                    guard let visible = transition else { return }
                    if visible {
                        self.previousShortcutsActive = self.shortcutsActive
                        self.previousShortcutCategory = self.shortcutCategory
                        self.automaticArrows = true
                        self.shortcutCategory = .arrows
                        self.shortcutsActive = true
                    } else if self.automaticArrows {
                        self.automaticArrows = false
                        self.shortcutCategory = self.previousShortcutCategory
                        self.shortcutsActive = self.previousShortcutsActive
                    } else {
                        return
                    }
                    self.updateShortcutKeyboard?()
                }
            #endif
        }

        func setTheme(_ theme: TerminalTheme) {
            view?.applyTheme(theme)
        }

        public var isFullScreenApp: Bool {
            view?.isAlternateScreen ?? false
        }

        public var isOnScreen: Bool {
            guard gate.isLive, let view, !view.layer.isHidden, let window = view.window, !window.isHidden else {
                return false
            }
            return window.windowScene?.activationState == .foregroundActive
        }

        public func renewHostFocus() -> Bool {
            guard gate.isLive, let view, view.isAlternateScreen, view.terminal.focusReporting, let sendToHost else {
                return false
            }
            // Herdr ignores duplicate focus-in reports. A transition reclaims the shared tab's size for this client.
            sendToHost(Data(view.terminal.encodeFocus(false) + view.terminal.encodeFocus(true)))
            return true
        }

        public func visibleText() -> String {
            flushTask?.cancel()
            flushPending()
            return view?.screenLines().joined(separator: "\n") ?? ""
        }

        public func visibleText(row: Int, columns: Range<Int>) -> String {
            guard let view else { return "" }
            return view.terminal.lineCells(row: row, tag: .viewport)
                .filter { columns.contains($0.col) }.map(\.text).joined()
        }

        public func promptLines() -> [String] {
            flushTask?.cancel()
            flushPending()
            return view?.promptLines() ?? []
        }

        public func paste(_ providers: [NSItemProvider]) {
            if let image = providers.first(where: { $0.canLoadObject(ofClass: UIImage.self) }),
                pasteImage(from: image)
            {
                return
            }
            guard let provider = providers.first(where: { $0.canLoadObject(ofClass: String.self) }) else { return }
            Task { @MainActor in
                let text = await withCheckedContinuation { continuation in
                    _ = provider.loadObject(ofClass: String.self) { text, _ in continuation.resume(returning: text) }
                }
                if let text { view?.pasteText(text) }
            }
        }

        public func sendComposed(_ text: String, clearing clear: [UInt8] = []) {
            let payload = ComposerMessage.payload(
                text,
                bracketedPaste: view?.bracketedPasteMode == true
            )
            guard !payload.isEmpty else { return }
            processOutgoing(Data(clear) + Data(payload.utf8))
        }

        public func sendPasted(_ text: String) {
            sendToHost?(Data(pastePayload(text).utf8))
        }

        public func sendPastedImagePaths(_ paths: [String]) {
            guard !paths.isEmpty else { return }
            let payload = paths.map { pastePayload($0) }.joined(separator: " ")
            sendToHost?(Data(payload.utf8))
        }

        private func pastePayload(_ text: String) -> String {
            guard view?.bracketedPasteMode == true else { return text }
            let safe = ComposerMessage.sanitizeBracketedPaste(text)
            return "\u{1b}[200~\(safe)\u{1b}[201~"
        }

        func pasteImage() -> Bool {
            guard let imagePaste else { return false }
            let pasteboard = UIPasteboard.general
            let image =
                pasteboard.image
                ?? pasteboard.url.flatMap { UIImage(contentsOfFile: $0.path) }
                ?? pasteboard.items.lazy.compactMap { item in
                    item.values.lazy.compactMap(self.image(from:)).first
                }.first
            if let data = image.flatMap(Self.uploadableJPEG) {
                imagePaste([data])
                return true
            }
            guard
                let provider = pasteboard.itemProviders.first(where: { $0.canLoadObject(ofClass: UIImage.self) })
            else { return false }
            return pasteImage(from: provider)
        }

        func pasteImage(from provider: NSItemProvider) -> Bool {
            guard let imagePaste else { return false }
            Task { @MainActor in
                let data = await withCheckedContinuation { continuation in
                    provider.loadObject(ofClass: UIImage.self) { object, _ in
                        continuation.resume(returning: (object as? UIImage).flatMap(Self.uploadableJPEG))
                    }
                }
                if let data { imagePaste([data]) }
            }
            return true
        }

        public func pastePhoto(_ image: UIImage) {
            guard let imagePaste, let data = Self.uploadableJPEG(image) else { return }
            imagePaste([data])
        }

        public nonisolated static func uploadableJPEG(_ image: UIImage) -> Data? {
            let longest = max(image.size.width, image.size.height)
            guard longest > 1568, longest.isFinite else {
                return image.jpegData(compressionQuality: 0.85)
            }
            let size = CGSize(
                width: (image.size.width * 1568 / longest).rounded(),
                height: (image.size.height * 1568 / longest).rounded()
            )
            let format = UIGraphicsImageRendererFormat.default()
            format.scale = 1
            return UIGraphicsImageRenderer(size: size, format: format).jpegData(withCompressionQuality: 0.85) { _ in
                image.draw(in: CGRect(origin: .zero, size: size))
            }
        }

        private func image(from value: Any) -> UIImage? {
            if let image = value as? UIImage {
                return image
            }
            if let url = value as? URL {
                return UIImage(contentsOfFile: url.path)
            }
            if let data = value as? Data {
                return UIImage(data: data) ?? String(data: data, encoding: .utf8).flatMap(image(from:))
            }
            guard let text = value as? String else { return nil }
            switch ClipboardImageSource.parse(text) {
            case .file(let url): return UIImage(contentsOfFile: url.path)
            case .data(let data): return UIImage(data: data)
            case nil: return nil
            }
        }

        public func find(_ term: String, forward: Bool) -> Bool {
            guard let view, !term.isEmpty else { return false }
            return view.find(term, forward: forward)
        }

        public func clearFind() {
            view?.clearFind()
        }

        public func scrollHalfPage(up: Bool) {
            guard let view else { return }
            guard view.mouseReportingActive else {
                view.scrollViewport(up: up ? max(1, view.terminalRows / 2) : -max(1, view.terminalRows / 2))
                return
            }
            view.sendWheel(up: up, count: max(1, view.terminalRows / 6))
        }

        public func scrollPages(up: Bool, count: Int) {
            for _ in 0..<(2 * max(1, count)) { scrollHalfPage(up: up) }
        }

        public func scrollToBottom() {
            view?.scrollToBottom()
        }

        public func scrollToTop() {
            view?.scrollToTop()
        }

        public var isScrolledToBottom: Bool {
            view?.scrolledToBottom ?? true
        }

        public var wheelReachesHost: Bool {
            view?.mouseReportingActive ?? false
        }

        public func sendWheel(up: Bool, count: Int, at cell: (col: Int, row: Int)? = nil) {
            view?.sendWheel(up: up, count: count, at: cell)
        }

        var fontStepper: ((FontZoom.Step) -> Void)?

        public func stepFont(_ step: FontZoom.Step) -> Bool {
            guard let fontStepper else { return false }
            fontStepper(step)
            return true
        }

        public var fontSize: Double? {
            view.map { Double($0.font.pointSize) }
        }

        public func copySelection() {
            guard let view, view.selectionActive else { return }
            view.copySelectionToPasteboard()
            view.clearSelection()
            selectMode = false
        }

        public func toggleSelectMode() {
            selectMode.toggle()
            if !selectMode {
                view?.clearSelection()
            }
        }

        public var isTerminalFocused: Bool {
            view?.isFirstResponder ?? false
        }

        public func setTerminalFocused(_ focused: Bool) {
            guard let view else { return }
            if focused {
                _ = view.becomeFirstResponder()
            } else if view.isFirstResponder {
                _ = view.resignFirstResponder()
            }
        }

        public func toggleKeyboard() {
            guard let view else { return }
            if view.isFirstResponder {
                _ = view.resignFirstResponder()
            } else {
                _ = view.becomeFirstResponder()
            }
        }

        public func closeKeyboard() {
            view?.window?.endEditing(true)
        }

        public func toggleShortcuts(category: ShortcutCategory? = nil) {
            automaticArrows = false
            if let category {
                selectShortcutCategory(category)
                shortcutsActive = true
            } else {
                shortcutsActive.toggle()
            }
            updateShortcutKeyboard?()
            setTerminalFocused(true)
        }

        public func setShortcuts(_ on: Bool) {
            guard shortcutsActive != on else {
                setTerminalFocused(true)
                return
            }
            toggleShortcuts()
        }

        func showTypingKeyboard() {
            automaticArrows = false
            shortcutsActive = false
            updateShortcutKeyboard?()
        }

        func selectShortcutCategory(_ category: ShortcutCategory) {
            automaticArrows = false
            shortcutCategory = category
            UserDefaults.standard.set(category.rawValue, forKey: "pocketshell.shortcuts.category")
        }

        public func handleToolbar(_ action: ToolbarKey.Action) {
            if case .ctrlModifier = action {
                ctrlActive.toggle()
                return
            }
            if let data = ToolbarKeyEncoder.data(
                for: action, applicationCursor: view?.applicationCursorKeys == true)
            {
                processOutgoing(data)
            }
        }

        public func processOutgoing(_ data: Data) {
            if feedingView, AutomaticReplyFilter.shouldSuppress(data) {
                return
            }
            inputEvents += 1
            inputBytes += data.count
            lastInputAt = Date()
            userSentInput?()
            if ctrlActive,
                let text = String(data: data, encoding: .utf8),
                text.count == 1,
                let character = text.first,
                let ctrl = ToolbarKeyEncoder.applyCtrl(to: character)
            {
                ctrlActive = false
                sendToHost?(ctrl)
                return
            }
            sendToHost?(data)
        }

        public var currentSize: (cols: Int, rows: Int) {
            guard let view else { return (80, 24) }
            return (view.terminalCols, view.terminalRows)
        }
    }
#endif
