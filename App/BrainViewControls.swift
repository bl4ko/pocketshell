import BrainKit
import Foundation
import HerdrKit
import TerminalUI
import TmuxKit

extension ConnectionController {
    func waitForTerminal(tmuxWindowID: String? = nil) async -> Bool {
        let deadline = ContinuousClock.now.advanced(by: .seconds(4))
        repeat {
            guard !Task.isCancelled else { return false }
            if phase == .attached, bridge.isOnScreen, !isHerdrAttached || bridge.isFullScreenApp {
                guard let tmuxWindowID else { return true }
                if await currentTmuxPaneMetadata()?.windowID == tmuxWindowID {
                    return !Task.isCancelled && phase == .attached && bridge.isOnScreen
                }
            }
            if case .failed = phase { return false }
            try? await Task.sleep(for: .milliseconds(100))
        } while ContinuousClock.now < deadline
        return false
    }

    func showHerdrForVoice(_ target: HerdrTarget) async -> Bool {
        guard let own = herdrTarget?.session, own.machine == nil else { return false }
        let switched: Bool
        switch target {
        case .workspace(let id):
            switched = await jumpHerdr(to: own, Herdr.focusWorkspaceCommand(session: own, workspaceID: id)) == .shown
        case .tab(let id):
            switched = await jumpHerdr(to: own, Herdr.focusTabCommand(session: own, tabID: id)) == .shown
        case .pane(let id):
            switched = await focusOwnHerdrPane(id)
        }
        guard switched, await waitForTerminal(), herdrServer == own else { return false }
        bridge.scrollToBottom()
        guard bridge.renewHostFocus() else { return false }
        return await verifiedViewport(server: own, target: target) != nil
    }

    func scrollForVoice(_ action: ViewAction, pages: Int) async -> Bool {
        if action == .bottom { bridge.scrollToBottom() }
        if isHerdrAttached { return await scrollHerdrPane(action, pages: pages) }
        switch action {
        case .bottom:
            if let clone = tmuxCloneTarget, await run(Tmux.leaveCopyModeCommand(target: clone)) == nil { return false }
            return bridge.isScrolledToBottom
        case .top:
            if let clone = tmuxCloneTarget { return await run(Tmux.historyTopCommand(target: clone)) != nil }
            bridge.scrollToTop()
        case .pageUp, .pageDown:
            bridge.scrollPages(up: action == .pageUp, count: pages)
        default: return false
        }
        return true
    }

    private func scrollHerdrPane(_ action: ViewAction, pages: Int) async -> Bool {
        guard let server = herdrServer, bridge.renewHostFocus(),
            let view = await verifiedViewport(server: server),
            let scroll = view.pane.scroll,
            let offset = action.offset(in: scroll, rows: bridge.currentSize.rows, pages: pages)
        else { return false }
        if scroll.offsetFromBottom == offset { return action == .top || action == .bottom }
        let id = view.pane.paneID
        let expected: Int
        if let probe = Herdr.scrollSocketProbe(session: server), let status = await run(probe),
            let command = Herdr.scrollCommand(serverStatus: status, paneID: id, offset: offset)
        {
            guard !Task.isCancelled, bridge.isOnScreen, herdrServer == server, let output = await run(command),
                Herdr.parseActionResult(output) == .done(paneID: id)
            else { return false }
            expected = offset
        } else {
            guard view.singlePane, let config = await run(Herdr.configCommand()),
                let move = scroll.wheels(to: offset, linesPerWheel: Herdr.mouseScrollLines(config: config)),
                let ready = await verifiedViewport(server: server, target: .pane(id), offset: scroll.offsetFromBottom),
                ready.pane.scroll == scroll, let cell = ready.wheelCell(in: bridge.currentSize),
                !Task.isCancelled, bridge.isOnScreen, bridge.wheelReachesHost, herdrServer == server
            else { return false }
            bridge.sendWheel(up: move.up, count: move.count, at: cell)
            expected = move.offset
        }
        return await verifiedViewport(server: server, target: .pane(id), offset: expected) != nil
    }

    private func verifiedViewport(server: HerdrServer, target: HerdrTarget? = nil, offset: Int? = nil) async
        -> HerdrViewport?
    {
        var previous: HerdrViewport.Comparison?
        for attempt in 0..<4 {
            if attempt > 0 { try? await Task.sleep(for: .milliseconds(120)) }
            guard !Task.isCancelled, bridge.isOnScreen, let snapshot = await currentHerdrSnapshot(force: true),
                herdrServer == server, let viewport = HerdrViewport(snapshot, target: target)
            else { return nil }
            if let offset, viewport.pane.scroll?.offsetFromBottom != offset { continue }
            guard
                let text = await herdrExec({
                    Herdr.paneReadCommand(session: $0, paneID: viewport.pane.paneID, ansi: false)
                }),
                !Task.isCancelled, bridge.isOnScreen, phase == .attached, herdrServer == server
            else { return nil }
            if viewport.matches(
                paneText: text, size: bridge.currentSize, previous: &previous, read: bridge.visibleText(row:columns:))
            {
                return viewport
            }
        }
        return nil
    }
}
