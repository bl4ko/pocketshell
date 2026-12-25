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

    func testRetryDelayCountsDownBetweenAttempts() throws {
        let app = launchNotification(backend: nil, session: "work", windowIndex: 7)
        let status = app.descendants(matching: .any)["connection-status"].firstMatch
        let retry = app.buttons["reconnect-now"]
        XCTAssertTrue(status.waitForExistence(timeout: 10))
        XCTAssertTrue(waitUntil(timeout: 30) { (self.retrySeconds(status) ?? 0) >= 8 })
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

    private func launchNotification(
        backend: String?, session: String, workspaceID: String? = nil, windowIndex: Int? = nil
    ) -> XCUIApplication {
        var target: [String: Any] = ["session": session]
        target["backend"] = backend
        target["workspaceID"] = workspaceID
        target["windowIndex"] = windowIndex
        return launchHost(notification: target)
    }

    private func launchHost(notification: [String: Any]? = nil) -> XCUIApplication {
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
            #"{"version":1,"hosts":[{"id":"\#(hostID)","name":"notification-host","hostname":"127.0.0.1","port":1,"username":"test","keyTag":"pocketshell-device-key"}],"vncHosts":[],"snippets":[],"toolbarKeys":\#(toolbarKeysJSON),"knownHosts":{}}"#
        let app = XCUIApplication()
        app.launchEnvironment["PS_UI_TEST"] = "1"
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
