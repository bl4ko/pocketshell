import XCTest

@MainActor
final class NotificationRoutingUITests: XCTestCase {
    func testHostChoiceDoesNotRequireAReachableServer() {
        let app = launchHost()
        let host = app.staticTexts["notification-host"].firstMatch
        XCTAssertTrue(host.waitForExistence(timeout: 5))
        host.tap()
        let herdr = app.buttons["Herdr"]
        XCTAssertTrue(herdr.waitForExistence(timeout: 2))
        XCTAssertTrue(app.buttons["Shells & tmux"].isEnabled)
        if app.buttons["Cancel"].exists {
            app.buttons["Cancel"].tap()
        } else {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.95)).tap()
        }
        XCTAssertTrue(herdr.waitForNonExistence(timeout: 2))
        host.tap()
        XCTAssertTrue(herdr.waitForExistence(timeout: 2))
        herdr.tap()
        XCTAssertTrue(app.descendants(matching: .any)["host-switcher"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["new-tab"].exists)
    }

    func testHerdrNotificationOpensHerdrOnlyWithWorkspacePreset() {
        let app = launchNotification(backend: "herdr", session: "work", workspaceID: "workspace-7")
        let switcher = app.descendants(matching: .any)["host-switcher"].firstMatch
        XCTAssertTrue(switcher.waitForExistence(timeout: 10))
        let target = NSPredicate(format: "value == %@", "herdr:work:workspace-7:consumed:1")
        expectation(for: target, evaluatedWith: switcher)
        waitForExpectations(timeout: 5)
        XCTAssertFalse(app.buttons["tmux-sessions"].exists)
        XCTAssertFalse(app.buttons["new-tab"].exists)
        XCTAssertFalse(app.buttons["Shells & tmux"].exists)
    }

    func testLegacyTmuxNotificationKeepsShellsView() {
        let app = launchNotification(backend: nil, session: "work", windowIndex: 7)
        let switcher = app.descendants(matching: .any)["host-switcher"].firstMatch
        XCTAssertTrue(switcher.waitForExistence(timeout: 10))
        let target = NSPredicate(format: "value == %@", "tmux:work:7:consumed")
        expectation(for: target, evaluatedWith: switcher)
        waitForExpectations(timeout: 10)
        XCTAssertTrue(app.buttons["tmux-sessions"].exists)
        XCTAssertTrue(app.buttons["new-tab"].exists)
        app.buttons["new-tab"].tap()
        let notice = app.descendants(matching: .any)["session-connection-status"].firstMatch
        XCTAssertTrue(notice.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["session-new-tmux"].isEnabled)
        XCTAssertTrue(app.buttons["session-plain-shell"].isEnabled)
        app.buttons["new-tab-cancel"].tap()
        XCTAssertTrue(notice.waitForNonExistence(timeout: 5))
        app.buttons["tmux-sessions"].tap()
        XCTAssertTrue(notice.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["tmux-new-session"].isEnabled)
        XCTAssertTrue(app.buttons["switcher-new-tab"].isEnabled)
        let card = app.buttons.matching(
            NSPredicate(
                format: "identifier BEGINSWITH 'switcher-tab-' AND label ENDSWITH 'tmux session work, window 7'")
        ).firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 5))
        XCTAssertFalse(card.label.localizedCaseInsensitiveContains("plain shell"))
        XCTAssertEqual(card.value as? String, "No preview yet")
    }

    func testNewTabDimsTheTmuxRowWhileTheHostIsUnreachable() {
        for theme in ["Default", "Pocketshell Light"] {
            let app = launchHost(resetTabs: true, arguments: ["-pocketshell.terminalTheme", theme])
            openHostChoice(app).tap()
            let newTab = app.buttons["new-tab"]
            XCTAssertTrue(newTab.waitForExistence(timeout: 10))
            newTab.tap()
            let shell = app.buttons["session-plain-shell"]
            let tmux = app.buttons["session-new-tmux"]
            XCTAssertTrue(shell.waitForExistence(timeout: 5))
            XCTAssertTrue(app.descendants(matching: .any)["session-connection-status"].firstMatch.exists)
            XCTAssertTrue(shell.isEnabled)
            XCTAssertFalse(tmux.isEnabled)
            XCTAssertEqual(tmux.frame.height, shell.frame.height, accuracy: 0.5)
            let enabled = RowInk(shell)
            let disabled = RowInk(tmux)
            XCTAssertLessThan(RowInk.distance(enabled.icon, enabled.text), 24, "\(theme): \(enabled)")
            XCTAssertLessThan(RowInk.distance(disabled.icon, disabled.text), 24, "\(theme): \(disabled)")
            XCTAssertLessThan(disabled.iconContrast, enabled.iconContrast, "\(theme): \(disabled) \(enabled)")
            XCTAssertLessThan(disabled.textContrast, enabled.textContrast, "\(theme): \(disabled) \(enabled)")
            app.terminate()
        }
    }

    func testRetryDelayCountsDownBetweenAttempts() throws {
        let app = launchNotification(backend: nil, session: "work", windowIndex: 7)
        let status = app.descendants(matching: .any)["connection-status"]
        let retry = app.buttons["reconnect-now"]
        XCTAssertTrue(status.waitForExistence(timeout: 10))
        XCTAssertTrue(waitUntil(timeout: 30) { (self.retrySeconds(status) ?? 0) >= 8 })
        XCTAssertEqual(app.buttons.matching(identifier: "reconnect-now").count, 1)
        XCTAssertEqual(app.descendants(matching: .any).matching(identifier: "connection-status").count, 1)
        let first = try XCTUnwrap(retrySeconds(status))
        let statusFrame = status.frame
        let retryFrame = retry.frame

        XCTAssertTrue(waitUntil(timeout: 5) { (self.retrySeconds(status) ?? first) <= first - 2 })
        XCTAssertEqual(status.frame, statusFrame)
        XCTAssertEqual(retry.frame, retryFrame)

        retry.tap()
        XCTAssertTrue(waitUntil(timeout: 5) { (self.retrySeconds(status) ?? 0) > first })
    }

    private func retrySeconds(_ status: XCUIElement) -> Int? {
        guard status.exists, let match = status.label.firstMatch(of: /retrying in (\d+)s/) else { return nil }
        return Int(match.1)
    }

    private func waitUntil(timeout: TimeInterval, _ condition: () -> Bool) -> Bool {
        let deadline = Date.now + timeout
        while Date.now < deadline {
            if condition() { return true }
            RunLoop.current.run(until: .now + 0.2)
        }
        return condition()
    }

    func testSwitcherHeadersShareTheTrailingMargin() {
        addTeardownBlock { @MainActor in XCUIDevice.shared.orientation = .portrait }
        let app = launchHost(resetTabs: true)
        openHostChoice(app).tap()
        openSwitcher(app)
        let cards = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'switcher-tab-'"))
        XCTAssertTrue(cards.firstMatch.waitForExistence(timeout: 5))
        XCTAssertEqual(cards.count, 1)
        assertHeadersAligned(app)

        app.buttons["toggle-tabs"].tap()
        XCTAssertTrue(cards.firstMatch.waitForNonExistence(timeout: 5))
        assertHeadersAligned(app)
        app.buttons["toggle-tabs"].tap()
        XCTAssertTrue(cards.firstMatch.waitForExistence(timeout: 5))

        app.buttons["switcher-new-tab"].tap()
        let plainShell = app.buttons["session-plain-shell"]
        XCTAssertTrue(plainShell.waitForExistence(timeout: 5))
        plainShell.tap()
        XCTAssertTrue(plainShell.waitForNonExistence(timeout: 5))
        app.buttons["tmux-sessions"].tap()
        XCTAssertTrue(cards.element(boundBy: 1).waitForExistence(timeout: 5))
        assertHeadersAligned(app)

        XCUIDevice.shared.orientation = .landscapeLeft
        let window = app.windows.firstMatch
        let landscape = NSPredicate { _, _ in window.frame.width > window.frame.height }
        wait(for: [expectation(for: landscape, evaluatedWith: nil)], timeout: 10)
        assertHeadersAligned(app)
        XCUIDevice.shared.orientation = .portrait
        let portrait = NSPredicate { _, _ in window.frame.width < window.frame.height }
        wait(for: [expectation(for: portrait, evaluatedWith: nil)], timeout: 10)

        let search = app.searchFields["Search tabs, sessions, windows"]
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        search.tap()
        search.typeText("shell")
        assertHeadersAligned(app)
    }

    private let largestText = [
        "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL",
        "-pocketshell.uiScale", "1.6",
    ]
    private let longName = "notification-host-with-a-much-longer-name"

    func testSwitcherHeadersStayVisibleAtTheLargestText() {
        let app = launchHost(resetTabs: true, arguments: largestText)
        assertWordmarkOnOneLine(app)
        let shells = openHostChoice(app)
        assertHostChoiceVisible(app)
        shells.tap()
        assertTerminalHeaderReadable(app)
        openSwitcher(app)
        assertHeadersAligned(app)
        assertSearchHintInsideTheField(app)
        assertTabDescriptionsComplete(app, count: 1)

        app.buttons["switcher-new-tab"].tap()
        let plainShell = app.buttons["session-plain-shell"]
        XCTAssertTrue(plainShell.waitForExistence(timeout: 5))
        plainShell.tap()
        XCTAssertTrue(plainShell.waitForNonExistence(timeout: 5))
        openSwitcher(app)
        assertHeadersAligned(app)
        assertTabDescriptionsComplete(app, count: 2)
        let status = app.descendants(matching: .any)["session-connection-status"].firstMatch
        XCTAssertTrue(status.waitForExistence(timeout: 5))
        XCTAssertLessThan(glyphs(status.screenshot().image).map(\.height).max() ?? .infinity, 32)
    }

    private func assertSearchHintInsideTheField(_ app: XCUIApplication) {
        let search = app.searchFields["Search tabs, sessions, windows"]
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        let middle = search.frame.height / 2
        let letters = glyphs(search.screenshot().image).filter { $0.minY < middle && $0.maxY > middle }
        let hintEnd = letters.map(\.maxX).max() ?? .infinity
        XCTAssertGreaterThanOrEqual(search.frame.width - hintEnd, 16)
        XCTAssertLessThan(search.frame.height, 60)
    }

    private func assertTabDescriptionsComplete(_ app: XCUIApplication, count: Int) {
        let cards = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'switcher-tab-'"))
        XCTAssertTrue(cards.element(boundBy: count - 1).waitForExistence(timeout: 5))
        XCTAssertEqual(cards.count, count)
        let window = app.windows.firstMatch.frame
        for card in cards.allElementsBoundByIndex {
            XCTAssertTrue(window.contains(card.frame), "\(card.frame) in \(window)")
            let letters = glyphs(card.screenshot().image).filter { $0.height < 20 }
            let name = letters.max { $0.height < $1.height } ?? .null
            let description = letters.filter { $0.minY > name.maxY }
            let dots = 2
            XCTAssertGreaterThanOrEqual(description.count, "plainshellnotmux".count + dots, "\(description)")
        }
    }

    private func glyphs(_ image: UIImage) -> [CGRect] {
        var (inked, width, height) = ink(image)
        var boxes: [CGRect] = []
        for start in inked.indices where inked[start] {
            var box = CGRect.null
            var stack = [start]
            inked[start] = false
            while let pixel = stack.popLast() {
                let (x, y) = (pixel % width, pixel / width)
                box = box.union(CGRect(x: x, y: y, width: 1, height: 1))
                for (nx, ny) in [(x - 1, y), (x + 1, y), (x, y - 1), (x, y + 1)]
                where (0..<width).contains(nx) && (0..<height).contains(ny) && inked[ny * width + nx] {
                    inked[ny * width + nx] = false
                    stack.append(ny * width + nx)
                }
            }
            boxes.append(box.applying(CGAffineTransform(scaleX: 1 / image.scale, y: 1 / image.scale)))
        }
        return boxes
    }

    func testTerminalHeadersShowTheHostNameAtTheDefaultText() {
        let app = launchHost(resetTabs: true, arguments: ["-pocketshell.uiScale", "1"])
        openHostChoice(app).tap()
        assertTerminalHeaderReadable(app)
        app.buttons["Back"].tap()
        openHostChoice(app)
        app.buttons["Herdr"].tap()
        assertTerminalHeaderReadable(app, trailing: ["herdr-switcher", "herdr-focus", "terminal.more"])
    }

    private func assertWordmarkOnOneLine(_ app: XCUIApplication) {
        let wordmark = app.staticTexts["wordmark"]
        XCTAssertTrue(wordmark.waitForExistence(timeout: 5))
        XCTAssertEqual(wordmark.label, "PocketShell")
        XCTAssertGreaterThan(wordmark.frame.width / wordmark.frame.height, 5)
        XCTAssertEqual(inkRuns(wordmark.screenshot().image), "pocketshell".count)
    }

    private func assertTerminalHeaderReadable(
        _ app: XCUIApplication, trailing: [String] = ["tmux-sessions", "terminal.more", "new-tab"]
    ) {
        let title = app.descendants(matching: .any)["host-switcher"].firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 10))
        XCTAssertEqual(title.label, "notification-host")
        XCTAssertTrue(["connecting", "reconnecting", "disconnected"].contains(title.value as? String))
        let row = [app.buttons["Back"], title] + trailing.map { app.buttons[$0] }
        for (left, right) in zip(row, row.dropFirst()) {
            XCTAssertLessThanOrEqual(left.frame.maxX, right.frame.minX, "\(left) \(right)")
        }
        XCTAssertLessThanOrEqual(row.last?.frame.maxX ?? .infinity, app.windows.firstMatch.frame.maxX)
        let ellipsisDotAndChevron = 5
        XCTAssertGreaterThanOrEqual(inkRuns(title.screenshot().image) - ellipsisDotAndChevron, 11)
    }

    private func inkRuns(_ image: UIImage) -> Int {
        let (inked, width, height) = ink(image)
        let columns = (0..<width).map { x in (0..<height).contains { inked[$0 * width + x] } }
        return columns.indices.count { columns[$0] && ($0 == 0 || !columns[$0 - 1]) }
    }

    private func ink(_ image: UIImage) -> (inked: [Bool], width: Int, height: Int) {
        guard let source = image.cgImage else { return ([], 0, 0) }
        let width = source.width
        let height = source.height
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        let context = CGContext(
            data: &bytes, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        context?.draw(source, in: CGRect(x: 0, y: 0, width: width, height: height))
        let inked = (0..<width * height).map { pixel in
            (0..<3).contains { abs(Int(bytes[pixel * 4 + $0]) - Int(bytes[$0])) > 60 }
        }
        return (inked, width, height)
    }

    func testHostChoiceAtTheLargestTextCancelsAndOpensHerdr() {
        let app = launchHost(resetTabs: true, arguments: largestText)
        let shells = openHostChoice(app)
        app.buttons["Cancel"].tap()
        XCTAssertTrue(shells.waitForNonExistence(timeout: 5))
        XCTAssertFalse(app.descendants(matching: .any)["host-switcher"].exists)
        openHostChoice(app)
        app.buttons["Herdr"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["host-switcher"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["new-tab"].exists)
    }

    func testHostChoiceShowsBothChoicesForALongNameAtTheLargestText() {
        let app = launchHost(resetTabs: true, hostName: longName, arguments: largestText)
        openHostChoice(app, name: longName)
        assertHostChoiceVisible(app, name: longName)
    }

    func testHostChoiceHintsAtTheSecondChoiceInLandscapeAtTheLargestText() {
        addTeardownBlock { @MainActor in XCUIDevice.shared.orientation = .portrait }
        let app = launchHost(resetTabs: true, hostName: longName, arguments: largestText)
        let shells = openHostChoice(app, name: longName)
        XCUIDevice.shared.orientation = .landscapeLeft
        let window = app.windows.firstMatch
        let hinted = waitUntil(timeout: 10) {
            window.frame.width > window.frame.height && window.frame.intersection(shells.frame).height >= 20
        }
        XCTAssertTrue(hinted, "\(shells.frame) in \(window.frame)")
    }

    @discardableResult
    private func openHostChoice(_ app: XCUIApplication, name: String = "notification-host") -> XCUIElement {
        let host = app.staticTexts[name].firstMatch
        XCTAssertTrue(host.waitForExistence(timeout: 5))
        host.tap()
        let shells = app.buttons["Shells & tmux"].firstMatch
        XCTAssertTrue(shells.waitForExistence(timeout: 5))
        return shells
    }

    private func assertHostChoiceVisible(
        _ app: XCUIApplication, name: String = "notification-host", file: StaticString = #filePath, line: UInt = #line
    ) {
        let herdr = app.buttons["Herdr"].firstMatch
        let shells = app.buttons["Shells & tmux"].firstMatch
        let dialog = app.scrollViews.containing(.button, identifier: "Shells & tmux").firstMatch
        XCTAssertTrue(dialog.waitForExistence(timeout: 5), file: file, line: line)
        let window = app.windows.firstMatch
        var previous = CGRect.null
        let settled = waitUntil(timeout: 5) {
            defer { previous = shells.frame }
            return shells.frame == previous
        }
        XCTAssertTrue(settled, file: file, line: line)
        for frame in [herdr.frame, shells.frame] {
            XCTAssertTrue(dialog.frame.contains(frame), "\(frame) in \(dialog.frame)", file: file, line: line)
            XCTAssertTrue(window.frame.contains(frame), "\(frame) in \(window.frame)", file: file, line: line)
        }
        let title = app.staticTexts["Open \(name)"].firstMatch
        XCTAssertTrue(title.exists, file: file, line: line)
        XCTAssertLessThanOrEqual(title.frame.maxY, herdr.frame.minY, file: file, line: line)
        XCTAssertLessThanOrEqual(herdr.frame.maxY, shells.frame.minY, file: file, line: line)
    }

    private func openSwitcher(_ app: XCUIApplication) {
        let switcher = app.buttons["tmux-sessions"]
        XCTAssertTrue(switcher.waitForExistence(timeout: 10))
        switcher.tap()
    }

    private func assertHeadersAligned(_ app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        let addTab = app.buttons["switcher-new-tab"]
        let addSession = app.buttons["tmux-new-session"]
        XCTAssertTrue(addTab.waitForExistence(timeout: 5), file: file, line: line)
        XCTAssertTrue(addSession.waitForExistence(timeout: 5), file: file, line: line)
        let window = app.windows.firstMatch.frame
        let tab = addTab.frame
        let session = addSession.frame
        let toggle = app.buttons["toggle-tabs"].frame
        XCTAssertTrue(window.contains(tab), "\(tab) in \(window)", file: file, line: line)
        XCTAssertTrue(window.contains(session), "\(session) in \(window)", file: file, line: line)
        XCTAssertTrue(window.contains(toggle), "\(toggle) in \(window)", file: file, line: line)
        XCTAssertEqual(tab.maxX, session.maxX, accuracy: 1, file: file, line: line)
        XCTAssertGreaterThanOrEqual(window.maxX - tab.maxX, 15, file: file, line: line)
        XCTAssertLessThanOrEqual(toggle.maxX, tab.minX, file: file, line: line)
        for frame in [tab, toggle] {
            XCTAssertGreaterThanOrEqual(frame.width, 43.5, file: file, line: line)
            XCTAssertGreaterThanOrEqual(frame.height, 43.5, file: file, line: line)
        }
    }

    private func launchNotification(
        backend: String?, session: String, workspaceID: String? = nil, windowIndex: Int? = nil
    ) -> XCUIApplication {
        var target: [String: Any] = ["session": session]
        target["backend"] = backend
        target["workspaceID"] = workspaceID
        target["windowIndex"] = windowIndex
        return launchHost(notification: target)
    }

    private func launchHost(
        notification: [String: Any]? = nil, resetTabs: Bool = false, hostName: String = "notification-host",
        arguments: [String] = []
    ) -> XCUIApplication {
        continueAfterFailure = false
        let hostID = "00000000-0000-0000-0000-000000000007"
        let toolbarKeysJSON =
            "["
            + [
                ("tab", #"{"tab":{}}"#), ("^C", #"{"sequence":{"_0":"\u0003"}}"#),
                ("^D", #"{"sequence":{"_0":"\u0004"}}"#),
                ("^Z", #"{"sequence":{"_0":"\u001a"}}"#), ("/", #"{"sequence":{"_0":"/"}}"#),
                ("-", #"{"sequence":{"_0":"-"}}"#),
            ]
            .enumerated().map { index, key in
                #"{"id":"00000000-0000-0000-0000-00000000010\#(index)","label":"\#(key.0)","action":\#(key.1)}"#
            }.joined(separator: ",") + "]"
        let config =
            #"{"version":1,"hosts":[{"id":"\#(hostID)","name":"\#(hostName)","hostname":"127.0.0.1","port":1,"username":"test","keyTag":"pocketshell-device-key"}],"vncHosts":[],"snippets":[],"toolbarKeys":\#(toolbarKeysJSON),"knownHosts":{}}"#
        let app = XCUIApplication()
        app.launchArguments = arguments
        app.launchEnvironment["PS_UI_TEST"] = "1"
        if resetTabs { app.launchEnvironment["PS_UI_TEST_RESET_TABS"] = "1" }
        app.launchEnvironment["PS_UI_TEST_LOCAL_CONFIG"] = Data(config.utf8).base64EncodedString()
        app.launchEnvironment["PS_UI_TEST_CLOUD_CONFIG"] = Data(config.utf8).base64EncodedString()
        if var target = notification {
            target["hostID"] = hostID
            app.launchEnvironment["PS_UI_TEST_NOTIFICATION_TARGET"] = String(
                data: try! JSONSerialization.data(withJSONObject: target), encoding: .utf8)
        }
        app.launch()
        return app
    }
}
