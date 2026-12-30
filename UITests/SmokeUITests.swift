import XCTest
import UIKit

@MainActor
final class SmokeUITests: XCTestCase {
    var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = false
        HostTunnel.startIfNeeded()
        app = XCUIApplication()
        app.launchEnvironment["PS_UI_TEST"] = "1"
        app.launchEnvironment["PS_UI_TEST_RESET_TABS"] = "1"
        var environmentKeys = ["PS_TEST_KEY"]
        if name.contains("testTabStatuses") {
            environmentKeys += ["PS_TEST_STATUS_STABLE", "PS_TEST_STATUS_CHURN", "PS_TEST_STATUS_GAP"]
        }
        if name.contains("testTmuxRepaints") {
            app.launchEnvironment["PS_UI_TEST_TMUX_TAB"] = ProcessInfo.processInfo.environment["PS_TEST_FLICKER"]
        }
        if name.contains("testKeyboardSlidesTmux") {
            app.launchEnvironment["PS_UI_TEST_TMUX_TAB"] = ProcessInfo.processInfo.environment["PS_TEST_KBSLIDE"]
        }
        for key in environmentKeys {
            if let value = ProcessInfo.processInfo.environment[key] {
                app.launchEnvironment[key] = value
            }
        }
        if name.contains("testKeyboardToggle") {
            app.launchEnvironment["PS_UI_TEST_KEYBOARD_RESIZE"] = "1"
        }
        if name.contains("testKeyboard") {
            app.launchEnvironment["PS_UI_TEST_RESIZE_COUNT"] = "1"
        }
        if name.contains("testTerminalAttachment") {
            app.launchEnvironment["PS_UI_TEST_ATTACHMENT"] = "pocketshell-file-attachment\n"
        }
        if name.contains("testVoiceBrain") || name.contains("testSettingsBrainModel") {
            let env = ProcessInfo.processInfo.environment
            app.launchEnvironment["PS_UI_TEST_BRAIN_URL"] = env["PS_TEST_BRAIN_URL"]
            app.launchEnvironment["PS_UI_TEST_BRAIN_KEY"] = env["PS_TEST_BRAIN_KEY"]
        }
        if name.contains("testVoiceBrainMicMode") {
            app.launchEnvironment["PS_UI_TEST_MIC_HINT"] = "1"
        }
        if name.contains("testSettingsExportFailures") {
            app.launchEnvironment["PS_UI_TEST_VOICE_DATA"] = "ui-test-voice-\(UUID().uuidString)"
        }
        if name.contains("testSettingsVoicePicker") {
            app.launchEnvironment["PS_UI_TEST_VOICES"] = Self.voiceCatalog
        }
        if name.contains("testSettingsVoicePickerStaysStillAtTheLargestText") {
            app.launchArguments = [
                "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL",
                "-pocketshell.uiScale", "1.6",
            ]
        }
        if name.contains("testTerminalCamera") {
            app.launchEnvironment["PS_UI_TEST_CAMERA"] = "1"
        }
        if name.contains("testHerdrHostChoice") {
            app.launchEnvironment["PS_UI_TEST_HERDR_SESSIONS"] =
                #"{"sessions":[{"name":"psh-uitest-default","default":true,"running":true}]}"#
        }
        if name.contains("testHerdrUnavailable") {
            app.launchEnvironment["PS_UI_TEST_HERDR_SESSIONS"] = #"{"sessions":[]}"#
        }
        if name.contains("testHerdrUnavailableAtTheLargestText") {
            app.launchArguments = [
                "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL",
                "-pocketshell.uiScale", "1.6",
            ]
        }
        if name.contains("testHerdrSessionSwitch") {
            app.launchEnvironment["PS_UI_TEST_HERDR_SESSIONS"] =
                #"{"sessions":[{"name":"psh-uitest-kbd","default":false,"running":true}]}"#
        }
        if name.contains("testHerdrSelectDrag") || name.contains("testHerdrLongPress")
            || name.contains("testKeyboardKeepsHerdr") || name.contains("testVoiceBrainShowsHerdr")
            || name.contains("testZHerdrNative") || name.contains("testTmuxNewSession"),
            let session = ProcessInfo.processInfo.environment["PS_TEST_HERDR_SELECT"]
        {
            app.launchEnvironment["PS_UI_TEST_HERDR_SESSIONS"] =
                #"{"sessions":[{"name":"\#(session)","default":false,"running":true}]}"#
        }
        if name.contains("testTabGroupNames") {
            app.launchArguments = ["-pocketshell.uiScale", "1", "-pocketshell.terminalTheme", "Default"]
        }
        if name.contains("testFormHints") {
            app.launchArguments = ["-pocketshell.terminalTheme", "Default"]
        }
        if name.contains("testZZCloudRefresh") {
            app.launchEnvironment["PS_UI_TEST_LOCAL_CONFIG"] = configFixture(
                hosts: [
                    ("00000000-0000-0000-0000-000000000001", "bl4ot"),
                    ("00000000-0000-0000-0000-000000000002", "bl4ot-tailscale"),
                ])
            app.launchEnvironment["PS_UI_TEST_CLOUD_CONFIG"] = configFixture(
                hosts: [("00000000-0000-0000-0000-000000000001", "bl4ot")])
        }
        if name.contains("testZZHostMenu") {
            let many = "00000000-0000-0000-0000-000000000001"
            let config = configFixture(
                hosts: [(many, "many"), ("00000000-0000-0000-0000-000000000002", "none")],
                snippets: [
                    "one", "two", "three",
                    "restart every worker and clean the shared build cache on the staging cluster tonight",
                ].map { (many, $0, "true") })
            app.launchEnvironment["PS_UI_TEST_LOCAL_CONFIG"] = config
            app.launchEnvironment["PS_UI_TEST_CLOUD_CONFIG"] = config
        }
        if name.contains("testZZSnippetRow") {
            let host = "00000000-0000-0000-0000-000000000001"
            let config = configFixture(
                hosts: [(host, "box")],
                snippets: [
                    (host, "short", "uptime"),
                    (host, "long", String(repeating: "journalctl --since today --no-pager ", count: 6)),
                ])
            app.launchEnvironment["PS_UI_TEST_LOCAL_CONFIG"] = config
            app.launchEnvironment["PS_UI_TEST_CLOUD_CONFIG"] = config
        }
        if name.contains("testZZCloudVoice") {
            app.launchEnvironment["PS_UI_TEST_CLOUD_CONFIG"] = configFixture(
                hosts: [], voice: ["pocketshell.brainBaseURL": cloudEndpoint, "pocketshell.speechMouth": "soniox"])
        }
        app.launch()
    }

    override func tearDown() async throws {
        if testRun?.totalFailureCount != 0 { attachScreenshot("failure") }
    }

    func testAddHostAndRunExecSnippet() throws {
        let env = ProcessInfo.processInfo.environment
        guard let port = env["PS_TEST_PORT"], let user = env["PS_TEST_USER"] else {
            throw XCTSkip("PS_TEST_PORT/PS_TEST_USER not set; sshd-backed smoke skipped")
        }

        addHost(named: "localbox", port: port, user: user)

        XCTAssertTrue(app.staticTexts["localbox"].firstMatch.waitForExistence(timeout: 5))

        app.buttons["plus"].firstMatch.tap()
        app.buttons["Snippets"].tap()
        app.buttons["plus"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["New Snippet"].waitForExistence(timeout: 5))
        let snippetName = app.textFields["Name"]
        XCTAssertTrue(snippetName.waitForExistence(timeout: 5))
        snippetName.tap()
        snippetName.typeText("smoke")
        app.textFields["Command"].tap()
        app.textFields["Command"].typeText("echo pocketshell-ok")
        XCTAssertTrue(app.keyboards.element.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Save"].isHittable)
        assertFieldNames(["Name", "Command"])
        let runModePicker = app.buttons.matching(
            NSPredicate(format: "label BEGINSWITH 'Run mode'")
        ).firstMatch
        runModePicker.tap()
        app.buttons["Exec, show output"].firstMatch.tap()
        app.buttons["Save"].tap()
        let snippetRow = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'smoke'")).firstMatch
        XCTAssertTrue(snippetRow.waitForExistence(timeout: 5))
        snippetRow.tap()
        let editSnippet = app.navigationBars["Edit Snippet"]
        XCTAssertTrue(editSnippet.waitForExistence(timeout: 5))
        assertFieldNames(["Name", "Command"])
        app.buttons["Cancel"].tap()
        XCTAssertTrue(editSnippet.waitForNonExistence(timeout: 5))
        app.navigationBars.buttons.firstMatch.tap()

        let hostRow = app.staticTexts["localbox"].firstMatch
        XCTAssertTrue(hostRow.waitForExistence(timeout: 5))
        hostRow.press(forDuration: 1.5)
        let editButton = app.buttons["Edit"].firstMatch
        XCTAssertTrue(editButton.waitForExistence(timeout: 5))
        editButton.tap()
        let editHost = app.navigationBars["Edit SSH Host"]
        XCTAssertTrue(editHost.waitForExistence(timeout: 5))
        assertFieldNames(hostFieldNames)
        app.buttons["Cancel"].tap()
        XCTAssertTrue(editHost.waitForNonExistence(timeout: 5))
        hostRow.press(forDuration: 1.5)
        let runButton = app.buttons["Run smoke"].firstMatch
        XCTAssertTrue(runButton.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["smoke"].exists)
        assertDivided([app.buttons["Edit"].firstMatch, runButton, app.buttons["Delete"].firstMatch])
        runButton.tap()

        let output = app.staticTexts.matching(
            NSPredicate(format: "label CONTAINS 'pocketshell-ok'")
        ).firstMatch
        XCTAssertTrue(output.waitForExistence(timeout: 45))
    }

    private func assertDivided(_ entries: [XCUIElement], file: StaticString = #filePath, line: UInt = #line) {
        for (upper, lower) in zip(entries, entries.dropFirst()) {
            XCTAssertGreaterThan(lower.frame.minY - upper.frame.maxY, 4, file: file, line: line)
        }
    }

    func testZZHostMenuGroupsManySnippetsAndOmitsAnEmptySection() {
        let longName = "restart every worker and clean the shared build cache on the staging cluster tonight"
        let manyHost = app.staticTexts["many"].firstMatch
        XCTAssertTrue(manyHost.waitForExistence(timeout: 5))
        manyHost.press(forDuration: 1.5)
        let submenu = app.buttons["Run Snippet"].firstMatch
        XCTAssertTrue(submenu.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Run one"].exists)
        assertDivided([app.buttons["Edit"].firstMatch, submenu, app.buttons["Delete"].firstMatch])
        submenu.tap()
        for name in ["one", "two", "three", longName] {
            XCTAssertTrue(app.buttons["Run \(name)"].firstMatch.waitForExistence(timeout: 5), name)
            XCTAssertFalse(app.buttons[name].exists, name)
        }
        app.terminate()
        app.launch()

        let emptyHost = app.staticTexts["none"].firstMatch
        XCTAssertTrue(emptyHost.waitForExistence(timeout: 5))
        emptyHost.press(forDuration: 1.5)
        XCTAssertTrue(app.buttons["Edit"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Delete"].firstMatch.exists)
        XCTAssertFalse(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Run'")).firstMatch.exists)
    }

    func testZZSnippetRowKeepsALongCommandOnOneLineAndOpensTheEditorAnywhere() {
        XCTAssertTrue(app.staticTexts["box"].firstMatch.waitForExistence(timeout: 5))
        app.buttons["plus"].firstMatch.tap()
        app.buttons["Snippets"].tap()
        let short = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'short'")).firstMatch
        let long = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'long'")).firstMatch
        XCTAssertTrue(short.waitForExistence(timeout: 5))
        XCTAssertTrue(long.exists)
        XCTAssertEqual(long.frame.height, short.frame.height, accuracy: 1)
        XCTAssertEqual(long.frame.maxX, short.frame.maxX, accuracy: 1)
        let editor = app.navigationBars["Edit Snippet"]
        for point in [CGVector(dx: 0.05, dy: 0.2), CGVector(dx: 0.5, dy: 0.2), CGVector(dx: 0.95, dy: 0.8)] {
            short.coordinate(withNormalizedOffset: point).tap()
            XCTAssertTrue(editor.waitForExistence(timeout: 5), "\(point)")
            app.buttons["Cancel"].tap()
            XCTAssertTrue(editor.waitForNonExistence(timeout: 5))
        }
    }

    func testHostFormsKeepFieldNamesWhenFilled() {
        app.buttons["plus"].firstMatch.tap()
        app.buttons["SSH Host"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["New SSH Host"].waitForExistence(timeout: 5))
        assertFieldNames(hostFieldNames)
        let hostname = "build-agent-17.compute.eu-central-1.internal.example.com"
        // Bottom to top, so the next field is never scrolled out of the lazy form.
        for (field, value) in [
            ("Group", "lab"), ("Username", "deploy"), ("Port", "22"), ("Alternate hostnames", "192.0.2.10, 192.0.2.11"),
            ("Hostname", hostname), ("Name", "builder"),
        ] {
            app.textFields[field].tap()
            app.textFields[field].typeText(value)
        }
        XCTAssertTrue(app.keyboards.element.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Save"].isHittable)
        XCTAssertTrue(app.buttons["Save"].isEnabled)
        app.textFields["Name"].typeText("\n")
        XCTAssertTrue(app.keyboards.element.waitForNonExistence(timeout: 5))
        assertFieldNames(hostFieldNames)
        XCTAssertEqual(app.textFields["Hostname"].value as? String, hostname)
        app.buttons["Cancel"].tap()

        app.buttons["plus"].firstMatch.tap()
        app.buttons["VNC Desktop"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["New VNC Desktop"].waitForExistence(timeout: 5))
        assertFieldNames(["Name", "Hostname", "Port", "Group", "Username"])
        XCTAssertTrue(app.staticTexts["Password"].exists)
        app.buttons["Cancel"].tap()
    }

    func testHostFormRowsStayStillWhileTyping() {
        app.buttons["plus"].firstMatch.tap()
        app.buttons["SSH Host"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["New SSH Host"].waitForExistence(timeout: 5))
        for name in ["Name", "Hostname", "Username", "Group"] {
            let field = app.textFields[name]
            field.tap()
            XCTAssertTrue(app.keyboards.element.waitForExistence(timeout: 5))
            let before = hostFieldNames.map { app.staticTexts[$0].firstMatch.frame.minY }
            for (key, action) in [("a", "typing in"), (XCUIKeyboardKey.delete.rawValue, "clearing")] {
                field.typeText(key)
                for (row, minY) in zip(hostFieldNames, before) {
                    XCTAssertEqual(
                        app.staticTexts[row].firstMatch.frame.minY, minY, accuracy: 0.5,
                        "\(action) \(name) moved \(row)")
                }
            }
        }
        app.buttons["Cancel"].tap()
    }

    func testImportKeyFormKeepsItsTitleAndFieldNames() {
        app.buttons["Keys"].tap()
        let importKey = app.buttons["Import Private Key"]
        for _ in 0..<4 where !(importKey.exists && importKey.isHittable) {
            app.swipeUp()
        }
        importKey.tap()
        let bar = app.navigationBars["Import Private Key"]
        XCTAssertTrue(bar.waitForExistence(timeout: 5))
        XCTAssertTrue(bar.staticTexts["Import Private Key"].isHittable)
        let name = app.textFields["Name"]
        let passphrase = app.secureTextFields["Passphrase"]
        name.tap()
        name.typeText("laptop\n")
        for _ in 0..<4 where !(passphrase.exists && passphrase.isHittable) {
            app.swipeUp()
        }
        passphrase.tap()
        passphrase.typeText("secret")
        assertLabel("Passphrase", beside: passphrase)
        for _ in 0..<4 where !(name.exists && name.isHittable) {
            app.swipeDown()
        }
        XCTAssertEqual(name.value as? String, "laptop")
        assertLabel("Name", beside: name)
        app.buttons["Cancel"].tap()
    }

    func testFormHintsAreReadableAndUnlikeTypedValues() {
        app.buttons["plus"].firstMatch.tap()
        app.buttons["SSH Host"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["New SSH Host"].waitForExistence(timeout: 5))
        for (field, hint) in [
            ("Name", "Required"), ("Hostname", "Hostname or IP"), ("Alternate hostnames", "Optional hostnames or IPs"),
            ("Username", "Required"), ("Group", "Optional"),
        ] {
            assertReadableHint(hint, in: app.textFields[field])
        }
        let name = app.textFields["Name"]
        let hint = textContrast(name)
        name.tap()
        name.typeText("builder")
        XCTAssertGreaterThan(textContrast(name), hint * 1.5, "a typed value looks like a hint")
        app.buttons["Cancel"].tap()

        app.buttons["Keys"].tap()
        let importKey = app.buttons["Import Private Key"]
        for _ in 0..<4 where !(importKey.exists && importKey.isHittable) {
            app.swipeUp()
        }
        importKey.tap()
        XCTAssertTrue(app.navigationBars["Import Private Key"].waitForExistence(timeout: 5))
        assertReadableHint("Required", in: name)
        let passphrase = app.secureTextFields["Passphrase"]
        for _ in 0..<4 where !(passphrase.exists && passphrase.isHittable) {
            app.swipeUp()
        }
        assertReadableHint("If protected", in: passphrase)
        app.buttons["Cancel"].tap()
        app.navigationBars.buttons.firstMatch.tap()

        app.buttons["plus"].firstMatch.tap()
        app.buttons["Snippets"].tap()
        XCTAssertTrue(app.navigationBars["Snippets"].waitForExistence(timeout: 5))
        app.navigationBars["Snippets"].buttons["plus"].tap()
        XCTAssertTrue(app.navigationBars["New Snippet"].waitForExistence(timeout: 5))
        assertReadableHint("Required", in: name)
        assertReadableHint("Required", in: app.textFields["Command"])
        app.buttons["Cancel"].tap()
    }

    private func assertReadableHint(
        _ hint: String, in field: XCUIElement, from leading: CGFloat = 0,
        file: StaticString = #filePath, line: UInt = #line
    ) {
        XCTAssertTrue(field.waitForExistence(timeout: 5), hint, file: file, line: line)
        XCTAssertEqual(field.placeholderValue, hint, file: file, line: line)
        XCTAssertGreaterThanOrEqual(
            textContrast(field, from: leading), 4.5, "\(field.label): \(hint)", file: file, line: line)
    }

    private func textContrast(_ field: XCUIElement, from leading: CGFloat = 0) -> Double {
        let shot = field.screenshot().image.cgImage
        let width = CGFloat(shot?.width ?? 0)
        let area = CGRect(x: width * leading, y: 0, width: width * (1 - leading), height: CGFloat(shot?.height ?? 0))
        guard let source = shot?.cropping(to: area) else {
            XCTFail("could not read the field screenshot")
            return 0
        }
        var bytes = [UInt8](repeating: 0, count: source.width * source.height * 4)
        let context = CGContext(
            data: &bytes, width: source.width, height: source.height, bitsPerComponent: 8,
            bytesPerRow: source.width * 4, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        context?.draw(source, in: CGRect(x: 0, y: 0, width: source.width, height: source.height))
        var counts: [[UInt8]: Int] = [:]
        for index in stride(from: 0, to: bytes.count, by: 4) {
            counts[Array(bytes[index..<index + 3]), default: 0] += 1
        }
        func luminance(_ color: [UInt8]) -> Double {
            let linear = color.map { channel in
                let value = Double(channel) / 255
                return value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
            }
            return 0.2126 * linear[0] + 0.7152 * linear[1] + 0.0722 * linear[2]
        }
        let row = luminance(counts.max { $0.value < $1.value }?.key ?? [0, 0, 0])
        // The caret has the accent colour; hints and values are close to grey.
        return counts.keys.filter { $0.max()! - $0.min()! < 40 }.map { color in
            let text = luminance(color)
            return (max(text, row) + 0.05) / (min(text, row) + 0.05)
        }.max() ?? 0
    }

    private let hostFieldNames = ["Name", "Hostname", "Alternate hostnames", "Port", "Username", "Group"]

    private func assertFieldNames(_ names: [String]) {
        for name in names {
            assertLabel(name, beside: app.textFields[name].firstMatch)
        }
    }

    private func assertLabel(_ name: String, beside field: XCUIElement) {
        let label = app.staticTexts[name].firstMatch
        XCTAssertTrue(label.waitForExistence(timeout: 5), "\(name) has no visible label")
        XCTAssertTrue(field.exists, "\(name) has no field")
        XCTAssertFalse(label.frame.intersects(field.frame), "\(name) overlaps its value")
    }

    func testGroupDropdownOffersExistingGroup() {
        app.buttons["plus"].firstMatch.tap()
        app.buttons["SSH Host"].firstMatch.tap()
        let picker = app.buttons["group-picker"]
        XCTAssertTrue(picker.waitForExistence(timeout: 5))
        picker.tap()
        XCTAssertTrue(app.buttons["lab"].waitForExistence(timeout: 3))
        app.buttons["Cancel"].tap()
    }

    func testHerdrHostChoiceSurvivesRestoredTabsAndOpensWithoutTabChrome() throws {
        guard ProcessInfo.processInfo.environment["PS_TEST_PORT"] != nil else {
            throw XCTSkip("PS_TEST_PORT not set; Herdr host choice skipped")
        }

        let host = app.staticTexts["localbox"].firstMatch
        XCTAssertTrue(host.waitForExistence(timeout: 5))
        host.tap()
        XCTAssertTrue(app.buttons["Herdr"].waitForExistence(timeout: 5))
        app.buttons["Shells & tmux"].tap()
        dismissSessionPicker()
        XCTAssertTrue(app.descendants(matching: .any)["host-switcher"].waitForExistence(timeout: 10))
        app.buttons["Back"].tap()

        XCTAssertTrue(host.waitForExistence(timeout: 5))
        host.tap()
        XCTAssertTrue(app.buttons["Herdr"].waitForExistence(timeout: 5))
        app.buttons["Herdr"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["host-switcher"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["new-tab"].exists)
        XCTAssertFalse(app.buttons["tmux-sessions"].exists)
    }

    func testHerdrUnavailableAtTheLargestTextKeepsFullSizeActions() throws {
        try openEmptyHerdrHost()
        assertEmptyHerdrPage()
    }

    private func openEmptyHerdrHost() throws {
        guard ProcessInfo.processInfo.environment["PS_TEST_PORT"] != nil else {
            throw XCTSkip("PS_TEST_PORT not set; Herdr fallback skipped")
        }
        let host = app.staticTexts["localbox"].firstMatch
        XCTAssertTrue(host.waitForExistence(timeout: 5))
        host.tap()
        app.buttons["Herdr"].tap()
    }

    private func assertEmptyHerdrPage() {
        let retry = app.buttons["herdr-retry"]
        let shells = app.buttons["herdr-open-shells"]
        XCTAssertTrue(retry.waitForExistence(timeout: 10))
        XCTAssertTrue(shells.exists)
        XCTAssertTrue(app.staticTexts["This host has no Herdr sessions."].exists)
        let title = app.descendants(matching: .any)["host-switcher"].firstMatch
        XCTAssertEqual(title.value as? String, "no Herdr sessions")
        for button in [retry, shells] {
            XCTAssertGreaterThanOrEqual(button.frame.width, 43.99)
            XCTAssertGreaterThanOrEqual(button.frame.height, 43.99)
        }
        XCTAssertFalse(retry.frame.intersects(shells.frame), "\(retry.frame) \(shells.frame)")
    }

    func testHerdrUnavailableOffersShellsAndRemembersAbsence() throws {
        try openEmptyHerdrHost()
        assertEmptyHerdrPage()
        let host = app.staticTexts["localbox"].firstMatch
        app.buttons["herdr-retry"].tap()
        let shells = app.buttons["herdr-open-shells"]
        XCTAssertTrue(shells.waitForExistence(timeout: 10))
        assertEmptyHerdrPage()
        shells.tap()
        let tabs = app.buttons["new-tab"]
        XCTAssertTrue(tabs.waitForExistence(timeout: 5))
        app.buttons["Back"].tap()
        XCTAssertTrue(host.waitForExistence(timeout: 5))
        host.tap()
        XCTAssertTrue(tabs.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Herdr"].exists)
    }

    func testHerdrSessionSwitchKeepsKeyboardHidden() throws {
        guard ProcessInfo.processInfo.environment["PS_TEST_PORT"] != nil else {
            throw XCTSkip("PS_TEST_PORT not set; Herdr keyboard test skipped")
        }
        let host = app.staticTexts["localbox"].firstMatch
        XCTAssertTrue(host.waitForExistence(timeout: 5))
        host.tap()
        let shellMode = app.buttons["Shells & tmux"].firstMatch
        XCTAssertTrue(shellMode.waitForExistence(timeout: 5))
        shellMode.tap()
        let session = app.buttons["psh-uitest-kbd"].firstMatch
        XCTAssertTrue(session.waitForExistence(timeout: 10))
        XCTAssertFalse(app.keyboards.element.exists)
        session.tap()
        XCTAssertTrue(app.buttons["terminal.shortcutsToggle"].waitForExistence(timeout: 20))
        sleep(4)
        XCTAssertFalse(app.keyboards.element.exists)
    }

    private func openHerdrSelectionFixture() throws -> XCUIElement {
        guard let session = ProcessInfo.processInfo.environment["PS_TEST_HERDR_SELECT"], !session.isEmpty else {
            throw XCTSkip("PS_TEST_HERDR_SELECT not set; Herdr select test skipped")
        }
        let host = app.staticTexts["localbox"].firstMatch
        XCTAssertTrue(host.waitForExistence(timeout: 5))
        host.tap()
        let shellMode = app.buttons["Shells & tmux"].firstMatch
        XCTAssertTrue(shellMode.waitForExistence(timeout: 5))
        shellMode.tap()
        let row = app.buttons[session].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        row.tap()
        let terminal = app.textViews["terminal.view"]
        XCTAssertTrue(terminal.waitForExistence(timeout: 20))
        sleep(3)
        return terminal
    }

    func testHerdrSelectDragCopiesOnlyThePane() throws {
        let terminal = try openHerdrSelectionFixture()
        withPasteboard { $0.string = "" }
        let clipboard = app.buttons["terminal.clipboard"]
        XCTAssertTrue(clipboard.waitForExistence(timeout: 5))
        clipboard.press(forDuration: 1)
        app.buttons["Select text"].firstMatch.tap()
        terminal.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.3))
            .press(
                forDuration: 0.05, thenDragTo: terminal.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.4)))
        sleep(2)
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = "herdr-select-drag"
        shot.lifetime = .keepAlways
        add(shot)
        let copied = readPasteboardAllowingPaste()
        XCTAssertTrue(copied.contains("LEFTPANE"), copied)
        XCTAssertFalse(copied.contains("RIGHTPANE"), copied)
    }

    func testHerdrLongPressSelectsOneWordAndCopies() throws {
        let terminal = try openHerdrSelectionFixture()
        withPasteboard { $0.string = "" }
        terminal.coordinate(withNormalizedOffset: CGVector(dx: 0.08, dy: 0.3)).press(forDuration: 0.8)
        let copied = readPasteboardAllowingPaste()
        XCTAssertNotNil(copied.wholeMatch(of: /LEFTPANE[0-9]+/), copied)
        XCTAssertFalse(app.keyboards.element.exists)
        terminal.coordinate(withNormalizedOffset: CGVector(dx: 0.08, dy: 0.35)).doubleTap()
        let next = readPasteboardAllowingPaste()
        XCTAssertNotNil(next.wholeMatch(of: /LEFTPANE[0-9]+/), next)
        XCTAssertNotEqual(next, copied)
        XCTAssertFalse(app.keyboards.element.exists)

        // Extend the local start handle, which uses a different path from Herdr's mouse drag.
        let handle = terminal.coordinate(withNormalizedOffset: CGVector(dx: 0.035, dy: 0.35))
        handle.press(forDuration: 0.05, thenDragTo: handle.withOffset(CGVector(dx: 0, dy: -55)))
        let lines = readPasteboardAllowingPaste().components(separatedBy: "\n")
        XCTAssertGreaterThan(lines.count, 1)
        XCTAssertEqual(lines.last, next)
        for line in lines {
            XCTAssertNotNil(line.wholeMatch(of: /LEFTPANE[0-9]+/), line)
        }
    }

    func testHerdrLongPressAndDragCopiesOnlyTheStartingPane() throws {
        let terminal = try openHerdrSelectionFixture()
        withPasteboard { $0.string = "" }
        let word = terminal.coordinate(withNormalizedOffset: CGVector(dx: 0.08, dy: 0.30))
        let end = terminal.coordinate(withNormalizedOffset: CGVector(dx: 0.75, dy: 0.40))
        word.press(forDuration: 0.8, thenDragTo: end)
        let lines = readPasteboardAllowingPaste().components(separatedBy: "\n")
        XCTAssertGreaterThan(lines.count, 1)
        for line in lines {
            XCTAssertNotNil(line.wholeMatch(of: /LEFTPANE[0-9]+/), line)
        }
    }

    func testKeyboardKeepsHerdrTerminalSize() throws {
        guard let session = ProcessInfo.processInfo.environment["PS_TEST_HERDR_SELECT"], !session.isEmpty else {
            throw XCTSkip("PS_TEST_HERDR_SELECT not set; Herdr keyboard test skipped")
        }
        let host = app.staticTexts["localbox"].firstMatch
        XCTAssertTrue(host.waitForExistence(timeout: 5))
        host.tap()
        let shellMode = app.buttons["Shells & tmux"].firstMatch
        XCTAssertTrue(shellMode.waitForExistence(timeout: 5))
        shellMode.tap()
        let row = app.buttons[session].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        row.tap()
        let terminal = app.textViews["terminal.view"]
        XCTAssertTrue(terminal.waitForExistence(timeout: 20))
        sleep(3)
        let keyboardButton = app.buttons["terminal.keyboard"]
        let keyboard = app.keyboards.element
        let contentMotion = app.otherElements["keyboard.content"]
        let resizes = terminal.label
        let terminalTop = terminal.frame.minY
        keyboardButton.tap()
        type(" ", into: terminal)
        for cycle in 0..<3 {
            if cycle > 0 { keyboardButton.tap() }
            XCTAssertTrue(keyboard.waitForExistence(timeout: 5))
            sleep(1)
            XCTAssertGreaterThan(keyboard.frame.height, 200, "the software keyboard is not on screen")
            XCTAssertEqual(terminal.label, resizes, "the keyboard resized the Herdr terminal")
            XCTAssertEqual(terminal.frame.minY, terminalTop, accuracy: 1, "the keyboard moved the terminal view")
            if cycle == 0 { keepScreenshot("herdr-keyboard") }
            keyboardButton.tap()
            XCTAssertTrue(keyboard.waitForNonExistence(timeout: 5))
            sleep(1)
        }
        XCTAssertEqual(terminal.label, resizes, "the keyboard resized the Herdr terminal")
        XCTAssertGreaterThan(Int(contentMotion.label) ?? 0, 100, "Herdr content must slide above the keyboard")

        app.buttons["new-tab"].tap()
        dismissSessionPicker()
        let first = app.descendants(matching: .any)["terminal-tab-1"]
        let second = app.descendants(matching: .any)["terminal-tab-2"]
        XCTAssertTrue(second.waitForExistence(timeout: 10))
        first.tap()
        XCTAssertTrue(first.isSelected)
        if !keyboard.exists {
            app.buttons.matching(identifier: "terminal.keyboard").allElementsBoundByIndex.first { $0.isHittable }?.tap()
        }
        XCTAssertTrue(keyboard.waitForExistence(timeout: 5))
        sleep(1)
        XCTAssertGreaterThan(keyboard.frame.height, 200, "the software keyboard is not on screen")
        second.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertEqual(
            XCTWaiter.wait(
                for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "isSelected == true"), object: second)],
                timeout: 3),
            .completed, "the slid terminal took the tab strip tap")
    }

    func testKeyboardKeepsHerdrToShellSwitchUnscaled() throws {
        _ = try openHerdrSelectionFixture()
        app.buttons["new-tab"].tap()
        dismissSessionPicker()
        let herdr = app.descendants(matching: .any)["terminal-tab-1"]
        let shell = app.descendants(matching: .any)["terminal-tab-2"]
        XCTAssertTrue(shell.waitForExistence(timeout: 10))
        sleep(3)
        let keyboard = app.keyboards.element
        setKeyboard(shown: true)
        app.typeText("clear; printf '\\033[48;2;255;0;0m\\033[K\\n\\033[K\\n\\033[K\\n\\033[0m'\n")
        sleep(1)
        let header = redHeight()
        XCTAssertGreaterThan(header, 0, "the shell drew no header rows")
        setKeyboard(shown: false)
        XCTAssertEqual(redHeight(), header, accuracy: 2)
        for shown in [true, false, true] {
            herdr.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            sleep(1)
            setKeyboard(shown: shown)
            shell.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            let heights = (0..<12).map { _ in redHeight() }
            XCTAssertEqual(keyboard.exists, shown)
            XCTAssertEqual(heights.last ?? 0, header, accuracy: 2, "keyboard \(shown): \(heights)")
            for height in heights where height > 0 {
                XCTAssertEqual(height, header, accuracy: 2, "keyboard \(shown), scaled header rows: \(heights)")
            }
        }
    }

    private func setKeyboard(shown: Bool) {
        let keyboard = app.keyboards.element
        if keyboard.exists != shown {
            // isHittable is false here: XCUITest still sees the hidden tab's terminal over the active toolbar.
            app.buttons.matching(identifier: "terminal.keyboard").allElementsBoundByIndex
                .min { $0.frame.minY < $1.frame.minY }?
                .coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        }
        XCTAssertTrue(
            shown ? keyboard.waitForExistence(timeout: 5) : keyboard.waitForNonExistence(timeout: 5),
            "the keyboard did not \(shown ? "open" : "close")")
        sleep(1)
    }

    private func redHeight() -> Int {
        guard let image = XCUIScreen.main.screenshot().image.cgImage else { return -1 }
        let height = image.height
        var column = [UInt8](repeating: 0, count: height * 4)
        let context = CGContext(
            data: &column, width: 1, height: height, bitsPerComponent: 8, bytesPerRow: 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        context?.draw(image, in: CGRect(x: -image.width / 2, y: 0, width: image.width, height: height))
        return (0..<height).count { column[$0 * 4] > 200 && column[$0 * 4 + 1] < 80 && column[$0 * 4 + 2] < 80 }
    }

    func testKeyboardSlidesTmuxOnlyAsFarAsTheCaret() throws {
        let env = ProcessInfo.processInfo.environment
        guard let port = env["PS_TEST_PORT"], let user = env["PS_TEST_USER"], env["PS_TEST_KBSLIDE"] != nil else {
            throw XCTSkip("PS_TEST_KBSLIDE not set; tmux keyboard slide test skipped")
        }
        addHost(named: "slidebox", port: port, user: user)
        app.staticTexts["slidebox"].firstMatch.tap()
        let shellMode = app.buttons["Shells & tmux"].firstMatch
        if shellMode.waitForExistence(timeout: 3) { shellMode.tap() }
        XCTAssertTrue(app.buttons["esc"].firstMatch.waitForExistence(timeout: 10))
        let terminal = app.textViews["terminal.view"]
        XCTAssertTrue(terminal.waitForExistence(timeout: 10))
        sleep(3)
        let keyboardButton = app.buttons["terminal.keyboard"]
        let keyboard = app.keyboards.element
        let contentMotion = app.otherElements["keyboard.content"]
        let resizes = terminal.label
        keyboardButton.tap()
        XCTAssertTrue(keyboard.waitForExistence(timeout: 5))
        sleep(1)
        XCTAssertGreaterThan(keyboard.frame.height, 200, "the software keyboard is not on screen")
        let toolbarOnKeyboard = NSPredicate { _, _ in keyboardButton.frame.maxY <= keyboard.frame.minY + 2 }
        XCTAssertEqual(
            XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: toolbarOnKeyboard, object: nil)], timeout: 5),
            .completed, "the toolbar never rode up with the keyboard")
        XCTAssertEqual(contentMotion.label, "0", "a caret near the top slid the tmux content off screen")

        type("seq 1 200\n", into: terminal)
        sleep(2)
        XCTAssertGreaterThan(
            Int(contentMotion.value as? String ?? "") ?? 0, 100, "a caret near the bottom must slide above the keyboard"
        )

        type("clear\n", into: terminal)
        sleep(2)
        XCTAssertEqual(contentMotion.value as? String, "0", "the slide must give the top back once the caret moves up")
        keyboardButton.tap()
        XCTAssertTrue(keyboard.waitForNonExistence(timeout: 5))
        XCTAssertEqual(terminal.label, resizes, "the keyboard resized the tmux terminal")
    }

    func testTerminalKeyboardButtonShowsKeyboardState() throws {
        guard ProcessInfo.processInfo.environment["PS_TEST_PORT"] != nil else {
            throw XCTSkip("PS_TEST_PORT not set; keyboard button test skipped")
        }
        openHost("localbox")
        let terminal = app.textViews["terminal.view"]
        XCTAssertTrue(terminal.waitForExistence(timeout: 10))
        let keyboardButton = app.buttons["terminal.keyboard"]
        let keyboard = app.keyboards.element
        if keyboard.exists {
            keyboardButton.tap()
            XCTAssertTrue(keyboard.waitForNonExistence(timeout: 5))
        }
        let labelled = { (label: String) in
            XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", label), object: keyboardButton)
        }
        XCTAssertEqual(XCTWaiter.wait(for: [labelled("Show keyboard")], timeout: 5), .completed)
        keyboardButton.tap()
        XCTAssertTrue(keyboard.waitForExistence(timeout: 5))
        XCTAssertEqual(XCTWaiter.wait(for: [labelled("Hide keyboard")], timeout: 5), .completed)
        keyboardButton.tap()
        XCTAssertTrue(keyboard.waitForNonExistence(timeout: 5))
        XCTAssertEqual(XCTWaiter.wait(for: [labelled("Show keyboard")], timeout: 5), .completed)
    }

    func testTerminalTapInMouseReportingAppKeepsKeyboardHidden() throws {
        guard ProcessInfo.processInfo.environment["PS_TEST_PORT"] != nil else {
            throw XCTSkip("PS_TEST_PORT not set; mouse tap test skipped")
        }
        openHost("localbox")
        let terminal = app.textViews["terminal.view"]
        XCTAssertTrue(terminal.waitForExistence(timeout: 10))
        terminal.tap()
        waitForShownKeyboard(terminal)
        type("printf '\\033[?1000h'; sleep 12; printf '\\033[?1000l'\n", into: terminal)
        sleep(1)
        app.buttons["terminal.keyboard"].tap()
        XCTAssertTrue(app.keyboards.element.waitForNonExistence(timeout: 5))
        terminal.tap()
        sleep(2)
        XCTAssertFalse(app.keyboards.element.exists)
        sleep(12)
        terminal.tap()
        XCTAssertTrue(app.keyboards.element.waitForExistence(timeout: 5))
    }

    func testTerminalOpensShellWithToolbar() throws {
        let env = ProcessInfo.processInfo.environment
        guard env["PS_TEST_PORT"] != nil else {
            throw XCTSkip("PS_TEST_PORT not set; sshd-backed smoke skipped")
        }

        XCTAssertTrue(app.staticTexts["localbox"].firstMatch.waitForExistence(timeout: 5))
        openHost("localbox")

        let escKey = app.buttons["esc"].firstMatch
        XCTAssertTrue(escKey.waitForExistence(timeout: 10))
        sleep(3)

        XCTAssertFalse(
            app.staticTexts.matching(
                NSPredicate(format: "label CONTAINS 'HOST KEY'")
            ).firstMatch.exists)
        XCTAssertFalse(
            app.staticTexts.matching(
                NSPredicate(format: "label CONTAINS 'retrying'")
            ).firstMatch.exists)

        let screenshot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        screenshot.name = "terminal-screen"
        screenshot.lifetime = .keepAlways
        add(screenshot)
    }

    func testTerminalArrowPanelReplacesKeyboardAndClearsShift() throws {
        guard ProcessInfo.processInfo.environment["PS_TEST_PORT"] != nil else {
            throw XCTSkip("PS_TEST_PORT not set; toolbar test skipped")
        }
        openHost("localbox")
        let toggle = app.buttons["terminal.shortcutsToggle"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["terminal.dpad"].exists)
        let terminal = app.textViews["terminal.view"]
        let fullHeight = terminal.frame.height
        terminal.tap()
        type(" ", into: terminal)
        waitForShownKeyboard(terminal)
        let typingHeight = terminal.frame.height
        let shift = app.buttons["terminal.arrowShift"]
        toggle.tap()
        let arrows = app.buttons["shortcuts.arrows"]
        XCTAssertTrue(arrows.waitForExistence(timeout: 5))
        arrows.tap()
        XCTAssertTrue(shift.waitForExistence(timeout: 5))
        XCTAssertTrue(app.keyboards.element.waitForNonExistence(timeout: 5))
        XCTAssertEqual(terminal.frame.height, typingHeight, accuracy: 0.5)
        XCTAssertGreaterThan(shift.frame.minY, toggle.frame.maxY)
        XCTAssertEqual(shift.value as? String, "off")
        shift.tap()
        XCTAssertEqual(shift.value as? String, "on")
        app.buttons["terminal.arrow.←"].tap()
        XCTAssertTrue(shift.exists)
        XCTAssertEqual(shift.value as? String, "off")

        for arrow in ["←", "↓", "↑", "→"] {
            app.buttons["terminal.arrow.\(arrow)"].tap()
            XCTAssertTrue(shift.exists)
            XCTAssertEqual(shift.value as? String, "off")
        }

        let screenshot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        screenshot.name = "terminal-arrows-in-keyboard"
        screenshot.lifetime = .keepAlways
        add(screenshot)
        app.buttons["shortcuts.close"].tap()
        XCTAssertTrue(shift.waitForNonExistence(timeout: 5))
        waitForShownKeyboard(terminal)
        XCTAssertEqual(terminal.frame.height, typingHeight, accuracy: 0.5)
        app.buttons["terminal.keyboard"].tap()
        XCTAssertTrue(app.keyboards.element.waitForNonExistence(timeout: 5))
        let restored = NSPredicate { _, _ in abs(terminal.frame.height - fullHeight) < 0.5 }
        XCTAssertEqual(
            XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: restored, object: nil)], timeout: 5), .completed)
    }

    func testTerminalAutomaticallyShowsArrowsForSelectionPrompt() throws {
        guard let fixture = ProcessInfo.processInfo.environment["PS_TEST_ARROW_PROMPT"] else {
            throw XCTSkip("PS_TEST_ARROW_PROMPT not set; automatic arrow test skipped")
        }
        openHost("localbox")
        let terminal = app.textViews["terminal.view"]
        XCTAssertTrue(terminal.waitForExistence(timeout: 10))
        terminal.tap()
        type("\u{03}", into: terminal)
        waitForShownKeyboard(terminal)

        type("'\(fixture)'\n", into: terminal)
        let arrows = app.buttons["terminal.arrowShift"]
        XCTAssertTrue(arrows.waitForExistence(timeout: 10))
        XCTAssertTrue(app.keyboards.element.waitForNonExistence(timeout: 5))
        app.buttons["terminal.arrow.↓"].tap()
        XCTAssertTrue(arrows.exists)
        app.buttons["terminal.enter"].tap()
        XCTAssertTrue(arrows.waitForNonExistence(timeout: 5))
        waitForShownKeyboard(terminal)

        type("'\(fixture)'\n", into: terminal)
        XCTAssertTrue(arrows.waitForExistence(timeout: 10))
        app.buttons["shortcuts.close"].tap()
        XCTAssertTrue(app.keyboards.element.waitForExistence(timeout: 5))
        sleep(2)
        XCTAssertFalse(arrows.exists)
        app.buttons["terminal.enter"].tap()
        XCTAssertTrue(app.keyboards.element.exists)
    }

    func testTerminalArrowsStayWhenThePanelGrowsTheTerminal() throws {
        guard let fixture = ProcessInfo.processInfo.environment["PS_TEST_ARROW_PROMPT"] else {
            throw XCTSkip("PS_TEST_ARROW_PROMPT not set; automatic arrow test skipped")
        }
        openHost("localbox")
        let terminal = app.textViews["terminal.view"]
        XCTAssertTrue(terminal.waitForExistence(timeout: 10))
        terminal.tap()
        type("\u{03}", into: terminal)
        waitForShownKeyboard(terminal)

        // The fixture reads its size once, so it starts after the typed text's keyboard motion.
        type("sleep 2; '\(fixture)' pinned\n", into: terminal)
        let arrows = app.buttons["terminal.arrowShift"]
        XCTAssertTrue(arrows.waitForExistence(timeout: 10))
        for _ in 0..<20 {
            XCTAssertTrue(arrows.exists)
            XCTAssertFalse(app.keyboards.element.exists)
            usleep(150_000)
        }
        app.buttons["terminal.enter"].tap()
        XCTAssertTrue(arrows.waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.keyboards.element.waitForExistence(timeout: 5))
    }

    func testTerminalAttachmentUploadsFileAndInsertsPath() throws {
        guard ProcessInfo.processInfo.environment["PS_TEST_PORT"] != nil else {
            throw XCTSkip("PS_TEST_PORT not set; file attachment test skipped")
        }
        openHost("localbox")
        let attach = app.buttons["terminal.attach"]
        XCTAssertTrue(attach.waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["terminal.dpad"].exists)
        let chooseFile = app.buttons["terminal.chooseFile"]
        attach.tap()
        XCTAssertTrue(chooseFile.waitForExistence(timeout: 5), app.debugDescription)
        chooseFile.tap()
        let cancel = app.buttons["Cancel"].firstMatch
        XCTAssertTrue(cancel.waitForExistence(timeout: 30), app.debugDescription)
        defer { if cancel.exists && cancel.isHittable { cancel.tap() } }
        cancel.tap()
        XCTAssertTrue(cancel.waitForNonExistence(timeout: 5))
        XCTAssertFalse(app.alerts["File upload failed"].exists)
        XCTAssertTrue(attach.isEnabled)

        let capture = "/tmp/psh-attachment-path-\(UUID().uuidString)"
        defer { HostFiles.remove(capture) }
        let terminal = app.textViews["terminal.view"]
        terminal.tap()
        XCTAssertTrue(app.keyboards.element.waitForExistence(timeout: 5))
        type("printf '%s' ", into: terminal)
        attach.tap()
        XCTAssertTrue(chooseFile.waitForExistence(timeout: 5), app.debugDescription)
        chooseFile.tap()
        XCTAssertTrue(cancel.waitForExistence(timeout: 30), app.debugDescription)
        let file = app.cells["pocketshell-attachment-test, txt"]
        if !file.waitForExistence(timeout: 3) {
            let browse = app.buttons["Browse"].firstMatch
            if browse.exists && !browse.isSelected { browse.tap() }
            let local = app.cells["DOC.sidebar.item.On My iPhone"]
            if local.exists { local.tap() }
            if !file.waitForExistence(timeout: 3) {
                let folder = app.cells.matching(NSPredicate(format: "label BEGINSWITH 'pocketshell,'")).firstMatch
                XCTAssertTrue(folder.waitForExistence(timeout: 5), app.debugDescription)
                folder.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.25)).tap()
            }
        }
        XCTAssertTrue(file.waitForExistence(timeout: 5), app.debugDescription)
        file.tap()
        let imported = NSPredicate { _, _ in
            attach.exists && attach.isEnabled && attach.value as? String == "Ready" && !cancel.exists
        }
        XCTAssertEqual(
            XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: imported, object: nil)], timeout: 15), .completed)
        terminal.tap()
        type(" > '\(capture)'\n", into: terminal)
        let captured = NSPredicate { _, _ in
            HostFiles.contents(capture)?.isEmpty == false
        }
        XCTAssertEqual(
            XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: captured, object: nil)], timeout: 5), .completed)
        let path = try XCTUnwrap(HostFiles.text(capture))
        XCTAssertTrue(path.hasPrefix("/tmp/psh-"))
        XCTAssertEqual(URL(fileURLWithPath: path).lastPathComponent, "pocketshell-attachment-test.txt")
        XCTAssertEqual(HostFiles.text(path), "pocketshell-file-attachment\n")
        HostFiles.remove(URL(fileURLWithPath: path).deletingLastPathComponent().path)
    }

    func testSkipPermissionsResumesTheSameClaudeSession() throws {
        guard let fake = ProcessInfo.processInfo.environment["PS_TEST_FAKE_AGENT"], !fake.isEmpty else {
            throw XCTSkip("PS_TEST_FAKE_AGENT not set; skip permissions test skipped")
        }
        openHost("localbox")
        let terminal = app.textViews["terminal.view"]
        XCTAssertTrue(terminal.waitForExistence(timeout: 10))
        let session = "11111111-2222-3333-4444-555555555555"
        let log = "/tmp/psh-fake-claude-\(UUID().uuidString)"
        defer { HostFiles.remove(log) }
        terminal.tap()
        XCTAssertTrue(app.keyboards.element.waitForExistence(timeout: 5))
        type(
            "export PATH=\(fake):$PATH PSH_FAKE_CLAUDE_LOG=\(log); cd \(fake) && claude --session-id \(session) --model opus\n",
            into: terminal)
        let lines = {
            HostFiles.text(log)?.split(separator: "\n").map(String.init) ?? []
        }
        let started = NSPredicate { _, _ in lines().count == 1 }
        XCTAssertEqual(
            XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: started, object: nil)], timeout: 10), .completed)
        defer { terminal.typeText("\u{03}\u{03}") }

        let more = app.buttons["terminal.more"]
        let skip = app.buttons["menu-skip-permissions"]
        var offered = false
        for _ in 0..<8 where !offered {
            more.tap()
            offered = skip.waitForExistence(timeout: 2)
            if !offered { more.tap() }
        }
        XCTAssertTrue(offered, "an idle Claude tab must offer Skip Permissions")
        skip.tap()
        let confirm = app.buttons["skip-permissions-confirm"].firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(
            app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "--resume \(session)")).firstMatch.exists)
        confirm.tap()

        let resumed = NSPredicate { _, _ in lines().count == 2 }
        XCTAssertEqual(
            XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: resumed, object: nil)], timeout: 20), .completed,
            "Claude was not resumed: \(lines())")
        let directory = lines()[0].split(separator: " ").first.map(String.init) ?? ""
        XCTAssertEqual(lines()[0], "\(directory) --session-id \(session) --model opus")
        XCTAssertEqual(lines()[1], "\(directory) --resume \(session) --dangerously-skip-permissions --model opus")
        XCTAssertFalse(app.alerts["Skip Permissions"].exists)

        app.buttons["terminal.shortcutsToggle"].tap()
        let agent = app.buttons["shortcuts.agent"]
        XCTAssertTrue(agent.waitForExistence(timeout: 5))
        if !agent.isHittable { app.buttons["shortcuts.shell"].swipeLeft() }
        agent.tap()
        app.buttons["shortcuts.skipPermissions"].tap()
        let notice = app.alerts["Skip Permissions"]
        XCTAssertTrue(notice.waitForExistence(timeout: 10))
        XCTAssertTrue(
            notice.staticTexts.matching(NSPredicate(format: "label CONTAINS 'already runs without'")).firstMatch.exists,
            notice.debugDescription)
        notice.buttons["OK"].tap()
        app.buttons["shortcuts.close"].tap()
    }

    func testTerminalCameraPhotoUploadsAndInsertsPath() throws {
        guard ProcessInfo.processInfo.environment["PS_TEST_PORT"] != nil else {
            throw XCTSkip("PS_TEST_PORT not set; camera paste test skipped")
        }
        openHost("localbox")
        let attach = app.buttons["terminal.attach"]
        XCTAssertTrue(attach.waitForExistence(timeout: 10))
        let capture = "/tmp/psh-camera-path-\(UUID().uuidString)"
        defer { HostFiles.remove(capture) }
        let terminal = app.textViews["terminal.view"]
        terminal.tap()
        XCTAssertTrue(app.keyboards.element.waitForExistence(timeout: 5))
        type("printf '%s' '", into: terminal)
        attach.tap()
        let takePhoto = app.buttons["terminal.camera"]
        XCTAssertTrue(takePhoto.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(app.buttons["terminal.chooseFile"].exists)
        let before = HostFiles.names(in: "/tmp")
        takePhoto.tap()
        let uploaded = NSPredicate { _, _ in
            HostFiles.names(in: "/tmp").contains {
                $0.hasPrefix("psh-") && $0.hasSuffix(".jpg") && !before.contains($0)
            }
        }
        XCTAssertEqual(
            XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: uploaded, object: nil)], timeout: 15), .completed)
        terminal.tap()
        type("' > '\(capture)'\n", into: terminal)
        let captured = NSPredicate { _, _ in
            HostFiles.contents(capture)?.isEmpty == false
        }
        XCTAssertEqual(
            XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: captured, object: nil)], timeout: 10), .completed)
        let path = try XCTUnwrap(HostFiles.text(capture))
        defer { HostFiles.remove(path) }
        XCTAssertTrue(path.hasPrefix("/tmp/psh-") && path.hasSuffix(".jpg"), path)
        let jpeg = try XCTUnwrap(HostFiles.contents(path))
        XCTAssertTrue(jpeg.starts(with: [0xFF, 0xD8, 0xFF]))
    }

    func testTerminalPhotoLibraryUploadsPhotosAndInsertsPaths() throws {
        guard ProcessInfo.processInfo.environment["PS_TEST_PORT"] != nil else {
            throw XCTSkip("PS_TEST_PORT not set; photo library test skipped")
        }
        openHost("localbox")
        let attach = app.buttons["terminal.attach"]
        XCTAssertTrue(attach.waitForExistence(timeout: 10))
        let capture = "/tmp/psh-library-path-\(UUID().uuidString)"
        defer { HostFiles.remove(capture) }
        let terminal = app.textViews["terminal.view"]
        terminal.tap()
        XCTAssertTrue(app.keyboards.element.waitForExistence(timeout: 5))
        type("printf '%s' '", into: terminal)
        attach.tap()
        let library = app.buttons["terminal.photoLibrary"]
        XCTAssertTrue(library.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(app.buttons["terminal.chooseFile"].exists)
        library.tap()
        let photos = app.images.matching(identifier: "PXGGridLayout-Info")
        if !photos.element(boundBy: 1).waitForExistence(timeout: 5) {
            app.buttons["Cancel"].firstMatch.tap()
            try savePhotos()
            attach.tap()
            library.tap()
        }
        XCTAssertTrue(photos.element(boundBy: 1).waitForExistence(timeout: 15), app.debugDescription)
        let before = HostFiles.names(in: "/tmp")
        for index in 0..<2 {
            photos.element(boundBy: index).coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        }
        app.buttons["Done"].firstMatch.tap()
        var uploads: [String] = []
        let uploaded = NSPredicate { _, _ in
            uploads = HostFiles.names(in: "/tmp").filter {
                $0.hasPrefix("psh-") && $0.hasSuffix(".jpg") && !before.contains($0)
            }
            return uploads.count == 2
        }
        XCTAssertEqual(
            XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: uploaded, object: nil)], timeout: 20), .completed)
        defer { for name in uploads { HostFiles.remove("/tmp/" + name) } }
        terminal.tap()
        type("' > '\(capture)'\n", into: terminal)
        let captured = NSPredicate { _, _ in
            HostFiles.contents(capture)?.isEmpty == false
        }
        XCTAssertEqual(
            XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: captured, object: nil)], timeout: 10), .completed)
        let paths = try XCTUnwrap(HostFiles.text(capture)).components(separatedBy: " ")
        XCTAssertEqual(paths.count, uploads.count)
        XCTAssertEqual(Set(paths), Set(uploads.map { "/tmp/" + $0 }))
        for path in paths {
            XCTAssertTrue(try XCTUnwrap(HostFiles.contents(path)).starts(with: [0xFF, 0xD8, 0xFF]), path)
        }
    }

    /// The simulator comes with photos; a phone can have none.
    private func savePhotos() throws {
        let environment = ProcessInfo.processInfo.environment
        let server = try XCTUnwrap(environment["PS_TEST_FILES_URL"].flatMap(URL.init(string:)))
        let safari = XCUIApplication(bundleIdentifier: "com.apple.mobilesafari")
        for name in ["orange", "blue"] {
            safari.open(server.appending(path: "photo/\(name).png"))
            let image = safari.images.firstMatch
            XCTAssertTrue(image.waitForExistence(timeout: 10), safari.debugDescription)
            image.press(forDuration: 1.2)
            let save = safari.buttons["Save to Photos"].firstMatch
            XCTAssertTrue(save.waitForExistence(timeout: 5), safari.debugDescription)
            save.tap()
        }
        returnToApp()
    }

    func testTopBarButtonsHaveNoAdaptiveGlass() throws {
        guard ProcessInfo.processInfo.environment["PS_TEST_PORT"] != nil else {
            throw XCTSkip("PS_TEST_PORT not set; top bar test skipped")
        }
        openHost("localbox")
        let tmux = app.buttons["tmux-sessions"]
        let more = app.buttons["terminal.more"]
        XCTAssertTrue(more.waitForExistence(timeout: 10))
        XCTAssertTrue(tmux.exists)
        let y = more.frame.midY
        let between = luminance(at: CGPoint(x: (tmux.frame.maxX + more.frame.minX) / 2, y: y))
        let bar = luminance(at: CGPoint(x: tmux.frame.minX - 20, y: y))
        XCTAssertEqual(between, bar, accuracy: 6, "trailing buttons sit on a glass capsule")
    }

    private func luminance(at point: CGPoint) -> Double {
        let image = XCUIScreen.main.screenshot().image
        guard let cg = image.cgImage else { return -1 }
        let scale = CGFloat(cg.width) / app.frame.width
        var pixel = [UInt8](repeating: 0, count: 4)
        let context = CGContext(
            data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        context?.draw(
            cg,
            in: CGRect(
                x: -point.x * scale, y: -(CGFloat(cg.height) - point.y * scale), width: CGFloat(cg.width),
                height: CGFloat(cg.height)))
        return 0.2126 * Double(pixel[0]) + 0.7152 * Double(pixel[1]) + 0.0722 * Double(pixel[2])
    }

    func testTerminalShortcutsReplaceKeyboardAndRememberCategory() throws {
        guard ProcessInfo.processInfo.environment["PS_TEST_PORT"] != nil else {
            throw XCTSkip("PS_TEST_PORT not set; shortcut keyboard test skipped")
        }
        openHost("localbox")
        let toggle = app.buttons["terminal.shortcutsToggle"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 10))
        let terminal = app.textViews["terminal.view"]
        terminal.tap()
        type(" ", into: terminal)
        waitForShownKeyboard(terminal)
        let typingHeight = terminal.frame.height

        let enter = app.buttons["terminal.enter"]
        XCTAssertTrue(enter.isHittable)
        XCTAssertFalse(app.buttons["terminal.prefix"].exists)
        let path = "/tmp/psh-enter-\(UUID().uuidString)"
        defer { HostFiles.remove(path) }
        type("\u{03}printf toolbar-enter > \(path)", into: terminal)
        XCTAssertNil(HostFiles.contents(path))
        enter.tap()
        let entered = NSPredicate { _, _ in
            HostFiles.text(path) == "toolbar-enter"
        }
        XCTAssertEqual(
            XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: entered, object: nil)], timeout: 10), .completed)

        toggle.tap()
        let shell = app.buttons["shortcuts.shell"]
        let opened = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        opened.name = "shortcut-keyboard-opened"
        opened.lifetime = .keepAlways
        add(opened)
        XCTAssertTrue(shell.waitForExistence(timeout: 5))
        XCTAssertTrue(app.keyboards.element.waitForNonExistence(timeout: 5))
        XCTAssertEqual(terminal.frame.height, typingHeight, accuracy: 0.5)
        XCTAssertGreaterThan(shell.frame.minY, toggle.frame.maxY)
        app.buttons["shortcuts.favorites"].tap()
        let keyQuery = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'shortcuts.key.'"))
        XCTAssertTrue(keyQuery.firstMatch.waitForExistence(timeout: 5), app.debugDescription)
        let keys = keyQuery.allElementsBoundByIndex
        XCTAssertGreaterThan(keys.count, 5)
        let keySize = try XCTUnwrap(keys.first?.frame.size)
        XCTAssertGreaterThanOrEqual(keySize.height, 44)
        for key in keys {
            XCTAssertEqual(key.frame.height, keySize.height, accuracy: 1, key.identifier)
            XCTAssertEqual(key.frame.width, keySize.width, accuracy: 1, key.identifier)
        }
        let uniformGrid = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        uniformGrid.name = "uniform-special-keys"
        uniformGrid.lifetime = .keepAlways
        add(uniformGrid)
        shell.tap()
        XCTAssertEqual(shell.value as? String, "selected")
        app.buttons["shortcuts.key.^C"].tap()
        XCTAssertTrue(shell.exists)

        let herdr = app.buttons["shortcuts.herdr"]
        XCTAssertTrue(herdr.exists)
        if !herdr.isHittable { shell.swipeLeft() }
        XCTAssertTrue(herdr.isHittable)
        herdr.tap()
        XCTAssertEqual(herdr.value as? String, "selected")
        XCTAssertTrue(app.buttons["shortcuts.key.^b,w"].isHittable)
        XCTAssertTrue(app.buttons["shortcuts.key.^b,v"].exists)
        XCTAssertTrue(app.buttons["shortcuts.key.^b,-"].exists)
        let close = app.buttons["shortcuts.close"]
        XCTAssertGreaterThan(herdr.frame.maxY, toggle.frame.maxY)
        XCTAssertLessThanOrEqual(herdr.frame.maxX, close.frame.minX)
        let herdrPanel = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        herdrPanel.name = "terminal-herdr-shortcuts"
        herdrPanel.lifetime = .keepAlways
        add(herdrPanel)
        if !shell.isHittable { herdr.swipeRight() }
        shell.tap()

        app.buttons["shortcuts.close"].tap()
        XCTAssertTrue(shell.waitForNonExistence(timeout: 5))
        waitForShownKeyboard(terminal)
        let restored = NSPredicate { _, _ in
            toggle.isHittable && toggle.frame.maxY <= self.app.keyboards.element.frame.minY + 5
        }
        XCTAssertEqual(
            XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: restored, object: nil)], timeout: 5), .completed)
        toggle.tap()
        XCTAssertTrue(shell.waitForExistence(timeout: 5))
        XCTAssertEqual(shell.value as? String, "selected")

        let screenshot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        screenshot.name = "terminal-shortcuts-in-keyboard"
        screenshot.lifetime = .keepAlways
        add(screenshot)
        app.buttons["shortcuts.close"].tap()
    }

    func testTerminalHoldAndDragSendsArrowsAndStopsOnRelease() throws {
        guard ProcessInfo.processInfo.environment["PS_TEST_PORT"] != nil else {
            throw XCTSkip("PS_TEST_PORT not set; cursor gesture test skipped")
        }
        openHost("localbox")
        let terminal = app.textViews["terminal.view"]
        XCTAssertTrue(terminal.waitForExistence(timeout: 10))
        terminal.tap()
        let path = "/tmp/psh-cursor-\(UUID().uuidString)"
        defer { HostFiles.remove(path) }
        type(
            "stty -icanon -echo; /usr/bin/perl -e '$SIG{ALRM}=sub{exit}; alarm 8; "
                + "open my $f, \">\", \"\(path)\"; while (sysread STDIN, my $b, 256) { print $f $b; }'; stty sane\n",
            into: terminal)
        sleep(2)
        let start = terminal.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.4))
        let end = terminal.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.4))
        start.press(forDuration: 0.6, thenDragTo: end, withVelocity: .fast, thenHoldForDuration: 0)

        let finished = NSPredicate { _, _ in
            HostFiles.contents(path)?.isEmpty == false
        }
        XCTAssertEqual(
            XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: finished, object: nil)], timeout: 10), .completed)
        let bytes = try XCTUnwrap(HostFiles.contents(path))
        XCTAssertTrue(bytes == Data("\u{1b}[C".utf8) || bytes == Data("\u{1b}OC".utf8))
        let indicator = app.staticTexts["terminal.cursorGesture"]
        XCTAssertFalse(indicator.isHittable)
    }

    func testTerminalUsesSelectedTheme() throws {
        guard ProcessInfo.processInfo.environment["PS_TEST_PORT"] != nil else {
            throw XCTSkip("PS_TEST_PORT not set; sshd-backed theme test skipped")
        }

        app.buttons["Settings"].tap()
        let theme = app.buttons["settings.theme.Solarized Dark"]
        for _ in 0..<6 where !theme.exists {
            app.swipeUp()
        }
        XCTAssertTrue(theme.waitForExistence(timeout: 5))
        theme.tap()
        XCTAssertTrue(theme.isSelected)
        app.navigationBars.buttons.firstMatch.tap()

        openHost("localbox")
        XCTAssertTrue(app.buttons["esc"].firstMatch.waitForExistence(timeout: 10))
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        app.typeText("printf '\\033]11;#000000\\007'\n")
        sleep(2)

        let capture = XCUIScreen.main.screenshot()
        let pixel = pixel(capture.image)
        XCTAssertLessThan(pixel.red, 20)
        XCTAssertGreaterThan(pixel.green, 25)
        XCTAssertGreaterThan(pixel.blue, 35)

        let screenshot = XCTAttachment(screenshot: capture)
        screenshot.name = "solarized-terminal"
        screenshot.lifetime = .keepAlways
        add(screenshot)
    }

    private func pixel(_ image: UIImage, x: CGFloat = 0.5, y: CGFloat = 0.5)
        -> (red: UInt8, green: UInt8, blue: UInt8)
    {
        guard let source = image.cgImage,
            let crop = source.cropping(
                to: CGRect(
                    x: Int(CGFloat(source.width) * x),
                    y: Int(CGFloat(source.height) * y),
                    width: 1,
                    height: 1
                )
            )
        else {
            XCTFail("could not read terminal screenshot")
            return (0, 0, 0)
        }
        var pixel = [UInt8](repeating: 0, count: 4)
        let context = CGContext(
            data: &pixel,
            width: 1,
            height: 1,
            bitsPerComponent: 8,
            bytesPerRow: 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )
        context?.draw(crop, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return (pixel[0], pixel[1], pixel[2])
    }

    func testTabStatusesStayIdleAcrossUpdatesAndRedraws() throws {
        let env = ProcessInfo.processInfo.environment
        guard
            env["PS_TEST_STATUS_STABLE"] != nil,
            env["PS_TEST_STATUS_CHURN"] != nil,
            env["PS_TEST_STATUS_GAP"] != nil
        else {
            throw XCTSkip("status fixtures not set; tmux status e2e skipped")
        }

        XCTAssertTrue(app.staticTexts["localbox"].firstMatch.waitForExistence(timeout: 5))
        openHost("localbox")
        XCTAssertTrue(app.buttons["esc"].firstMatch.waitForExistence(timeout: 10))

        let tabs = (1...3).map { app.descendants(matching: .any)["terminal-tab-\($0)"] }
        let sessions = [env["PS_TEST_STATUS_STABLE"]!, env["PS_TEST_STATUS_CHURN"]!, env["PS_TEST_STATUS_GAP"]!]
        for tab in tabs {
            XCTAssertTrue(tab.waitForExistence(timeout: 10))
            expectation(
                for: NSPredicate(format: "label CONTAINS 'idle'"),
                evaluatedWith: tab
            )
        }
        waitForExpectations(timeout: 25)
        for (tab, name) in zip(tabs, ["stable", "churn", "gap"]) {
            XCTAssertTrue(tab.label.hasPrefix("\(name),"), "tab omits window name: \(tab.label)")
        }

        let firstGroup = app.buttons["tab-strip-group-\(sessions[0])"]
        XCTAssertTrue(firstGroup.waitForExistence(timeout: 3))
        firstGroup.tap()
        XCTAssertTrue(tabs[0].waitForNonExistence(timeout: 2))
        XCTAssertTrue(firstGroup.label.contains("collapsed"))
        firstGroup.tap()
        XCTAssertTrue(tabs[0].waitForExistence(timeout: 2))

        XCUIDevice.shared.press(.home)
        app.activate()

        for _ in 0..<25 {
            for tab in tabs {
                XCTAssertTrue(tab.label.contains("idle"), "unexpected tab status: \(tab.label)")
            }
            sleep(1)
        }

        firstGroup.tap()
        app.buttons["Back"].tap()
        XCTAssertTrue(app.staticTexts["localbox"].firstMatch.waitForExistence(timeout: 5))
        openHost("localbox")
        XCTAssertTrue(app.buttons["esc"].firstMatch.waitForExistence(timeout: 10))
        XCTAssertTrue(firstGroup.waitForExistence(timeout: 3))
        XCTAssertTrue(firstGroup.label.contains("collapsed"))
        XCTAssertFalse(tabs[0].exists)

        app.buttons["tmux-sessions"].tap()
        for session in sessions {
            XCTAssertTrue(app.descendants(matching: .any)["tab-group-\(session)"].waitForExistence(timeout: 3))
        }
    }

    func testTabGroupNamesAreLargeAndTheStripKeepsTheTerminalHeight() throws {
        guard ProcessInfo.processInfo.environment["PS_TEST_TMUX"] != nil else {
            throw XCTSkip("PS_TEST_TMUX not set; tab group test skipped")
        }
        openHost("localbox")
        let host = app.descendants(matching: .any)["host-switcher"].firstMatch
        let connected = NSPredicate(format: "value == 'connected'")
        expectation(for: connected, evaluatedWith: host)
        waitForExpectations(timeout: 15)
        let terminal = app.textViews["terminal.view"].firstMatch
        let height = terminal.frame.height
        let stripHeight = 42.0

        app.buttons["new-tab"].tap()
        dismissSessionPicker()
        let shells = app.buttons["tab-strip-group-Shells"]
        XCTAssertTrue(shells.waitForExistence(timeout: 5))
        expectation(for: connected, evaluatedWith: host)
        waitForExpectations(timeout: 15)
        assertGroupName(shells)
        XCTAssertEqual(terminal.frame.height, height - stripHeight, accuracy: 0.5)

        let session = "work_created"
        app.buttons["new-tab"].tap()
        let newSession = app.buttons["session-new-tmux"]
        XCTAssertTrue(newSession.waitForExistence(timeout: 10))
        newSession.tap()
        let name = app.textFields["tmux-create-name"]
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        name.tap()
        name.typeText(session)
        app.buttons["tmux-create-confirm"].tap()
        let work = app.buttons["tab-strip-group-\(session)"]
        XCTAssertTrue(work.waitForExistence(timeout: 10))
        XCTAssertTrue(work.label.hasPrefix("\(session) tab group"), work.label)
        expectation(for: connected, evaluatedWith: host)
        waitForExpectations(timeout: 15)
        assertGroupName(shells)
        assertGroupName(work)
        XCTAssertEqual(terminal.frame.height, height - stripHeight, accuracy: 0.5)
        for number in 1...3 {
            let tab = app.descendants(matching: .any)["terminal-tab-\(number)"].frame
            XCTAssertTrue(app.windows.firstMatch.frame.contains(tab), "\(tab)")
        }

        app.buttons["tmux-sessions"].tap()
        for group in ["Shells", session] {
            let heading = app.staticTexts["tab-group-\(group)"]
            XCTAssertTrue(heading.waitForExistence(timeout: 5))
            XCTAssertGreaterThanOrEqual(RowInk.glyphHeights(heading).first ?? 0, 7.5, group)
        }
    }

    private func assertGroupName(_ button: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        let glyphs = RowInk.glyphHeights(button, from: 0.5)
        XCTAssertGreaterThanOrEqual(glyphs.last ?? 0, 7.5, "\(glyphs)", file: file, line: line)
        XCTAssertEqual(button.frame.height, 30, accuracy: 0.5, file: file, line: line)
    }

    func testTmuxSessionListedAndAttaches() throws {
        let env = ProcessInfo.processInfo.environment
        guard let port = env["PS_TEST_PORT"], let user = env["PS_TEST_USER"],
            let session = env["PS_TEST_TMUX"]
        else {
            throw XCTSkip("PS_TEST_TMUX not set; tmux e2e skipped")
        }

        let alternateHost = "backupbox-with-a-very-long-name"
        addHost(named: alternateHost, port: port, user: user)
        XCTAssertTrue(app.staticTexts["localbox"].firstMatch.waitForExistence(timeout: 5))
        openHost("localbox")

        XCTAssertTrue(app.buttons["esc"].firstMatch.waitForExistence(timeout: 10))
        let hostSwitcher = app.descendants(matching: .any)["host-switcher"]
        XCTAssertTrue(hostSwitcher.isHittable)
        hostSwitcher.tap()
        XCTAssertTrue(app.buttons[alternateHost].waitForExistence(timeout: 2))
        app.buttons[alternateHost].tap()
        let switchedHost = app.descendants(matching: .any)["host-switcher"]
        XCTAssertTrue(switchedHost.waitForExistence(timeout: 10))
        XCTAssertTrue(switchedHost.label.contains(alternateHost))
        let back = app.buttons["Back"]
        XCTAssertTrue(back.isHittable)
        XCTAssertLessThan(back.frame.maxX, switchedHost.frame.minX)
        for _ in 0..<7 {
            app.buttons["new-tab"].tap()
            dismissSessionPicker()
        }
        XCTAssertTrue(hostSwitcher.isHittable)
        let hostTitleScreenshot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        hostTitleScreenshot.name = "host-title-visible-with-tabs"
        hostTitleScreenshot.lifetime = .keepAlways
        add(hostTitleScreenshot)
        let firstTab = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH 'terminal-tab-'"))
            .firstMatch
        XCTAssertTrue(firstTab.waitForExistence(timeout: 10))
        firstTab.press(forDuration: 1)
        XCTAssertTrue(app.buttons["Close Tab"].waitForExistence(timeout: 2))
        app.buttons["Close Tab"].tap()
        app.buttons["new-tab"].tap()
        dismissSessionPicker()
        app.buttons["tmux-sessions"].firstMatch.tap()

        let sessionRow = app.descendants(matching: .any)["tmux-session-\(session)"]
        XCTAssertTrue(app.navigationBars["Switcher"].firstMatch.waitForExistence(timeout: 10))
        XCTAssertTrue(app.searchFields["Search tabs, sessions, windows"].waitForExistence(timeout: 5))
        XCTAssertLessThan(
            app.navigationBars["Switcher"].firstMatch.frame.minY, app.frame.height * 0.25,
            "the switcher opens expanded")
        let cards = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH 'switcher-tab-'"))
        let secondCard = cards.element(boundBy: 1)
        XCTAssertTrue(secondCard.waitForExistence(timeout: 5))
        let closedCardID = secondCard.identifier
        let retainedCardID = cards.element(boundBy: 2).identifier
        secondCard.press(forDuration: 1)
        app.buttons["Close"].tap()
        XCTAssertTrue(app.descendants(matching: .any)[closedCardID].waitForNonExistence(timeout: 2))
        XCTAssertTrue(app.descendants(matching: .any)[retainedCardID].exists)
        app.buttons["toggle-tabs"].tap()
        XCTAssertTrue(app.navigationBars["Switcher"].firstMatch.exists)
        app.buttons["toggle-tabs"].tap()
        var swipes = 0
        while !sessionRow.exists && swipes < 8 {
            app.swipeUp()
            swipes += 1
        }
        if !sessionRow.waitForExistence(timeout: 5) {
            let screenshot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            screenshot.name = "tmux-sheet"
            screenshot.lifetime = .keepAlways
            add(screenshot)
            XCTFail("tmux session \(session) not listed")
        }

        let windowRow = app.buttons.matching(
            NSPredicate(
                format: "identifier == %@ AND label CONTAINS 'pshwin'",
                "tmux-session-\(session)"
            )
        ).firstMatch
        if !windowRow.waitForExistence(timeout: 2) {
            sessionRow.tap()
        }
        swipes = 0
        while !windowRow.waitForExistence(timeout: 2) && swipes < 4 {
            app.swipeUp()
            swipes += 1
        }
        XCTAssertTrue(windowRow.exists)
        if !windowRow.isHittable {
            app.swipeUp()
        }
        XCTAssertTrue(windowRow.label.contains("OPEN IN NEW TAB"))
        let tabLetters = RowInk.glyphHeights(windowRow, from: 0.6).max() ?? 0
        XCTAssertGreaterThanOrEqual(tabLetters, 7.5, "OPEN IN NEW TAB is too small")
        let tabButtons = app.descendants(matching: .any).matching(
            NSPredicate(format: "identifier BEGINSWITH 'terminal-tab-'")
        )
        let tabCount = tabButtons.count
        windowRow.tap()

        XCTAssertTrue(app.navigationBars["Switcher"].firstMatch.waitForNonExistence(timeout: 2))
        XCTAssertTrue(app.buttons["esc"].firstMatch.waitForExistence(timeout: 10))
        XCTAssertEqual(tabButtons.count, tabCount + 1)
        let windowTab = tabButtons.element(boundBy: tabCount)
        XCTAssertTrue(windowTab.isSelected)
        XCTAssertTrue(windowTab.label.contains("pshwin"))
        XCTAssertFalse(windowTab.label.contains("\(session):"))
        firstTab.tap()
        XCTAssertTrue(firstTab.isSelected)

        app.buttons["tmux-sessions"].firstMatch.tap()
        let search = app.searchFields["Search tabs, sessions, windows"]
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        search.tap()
        search.typeText(session)
        if !windowRow.waitForExistence(timeout: 2) {
            sessionRow.tap()
        }
        XCTAssertTrue(windowRow.waitForExistence(timeout: 5))
        windowRow.tap()
        XCTAssertTrue(windowTab.isSelected)
        XCTAssertEqual(tabButtons.count, tabCount + 1)
        XCTAssertFalse(
            app.staticTexts.matching(
                NSPredicate(format: "label CONTAINS 'HOST KEY'")
            ).firstMatch.exists)
    }

    func testTmuxNewSessionFromNewTabValidatesNameAndOpensSession() throws {
        guard let session = ProcessInfo.processInfo.environment["PS_TEST_TMUX"] else {
            throw XCTSkip("PS_TEST_TMUX not set; tmux creation skipped")
        }
        openHost("localbox")
        app.buttons["new-tab"].tap()
        let newSession = app.buttons["session-new-tmux"]
        XCTAssertTrue(newSession.waitForExistence(timeout: 10))
        let window = app.buttons["session-window-\(session)-0"]
        XCTAssertTrue(window.waitForExistence(timeout: 10))
        XCTAssertTrue(window.label.contains("0: pshwin"), window.label)
        let shellInk = RowInk(app.buttons["session-plain-shell"])
        let newSessionInk = RowInk(newSession)
        XCTAssertTrue(newSession.isEnabled)
        XCTAssertLessThan(RowInk.distance(shellInk.text, newSessionInk.text), 24, "\(shellInk) \(newSessionInk)")
        XCTAssertLessThan(RowInk.distance(shellInk.icon, newSessionInk.icon), 24, "\(shellInk) \(newSessionInk)")
        keepScreenshot("new-tab-sessions")
        app.buttons["new-tab-cancel"].tap()
        XCTAssertTrue(newSession.waitForNonExistence(timeout: 5))
        XCTAssertFalse(app.descendants(matching: .any)["terminal-tab-2"].exists)
        app.buttons["tmux-sessions"].tap()
        let add = app.buttons["switcher-new-tab"]
        XCTAssertTrue(add.waitForExistence(timeout: 5))
        add.tap()
        XCTAssertTrue(newSession.waitForExistence(timeout: 5))
        newSession.tap()
        let name = app.textFields["tmux-create-name"]
        let create = app.buttons["tmux-create-confirm"]
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        XCTAssertFalse(create.isEnabled)
        // The frame of a LabeledContent field includes its label.
        assertReadableHint("Required", in: name, from: 0.5)
        assertReadableHint("Default", in: app.textFields["tmux-create-folder"], from: 0.5)
        name.tap()
        name.typeText(session)
        let duplicate = app.staticTexts["tmux-create-duplicate"]
        XCTAssertTrue(duplicate.waitForExistence(timeout: 10))
        XCTAssertFalse(create.isEnabled)
        let errorFrame = duplicate.frame
        XCTAssertGreaterThan(errorFrame.height, 28, "the error wraps to two lines")
        XCTAssertLessThanOrEqual(errorFrame.maxX, app.frame.maxX - errorFrame.minX + 1)
        let error = duplicate.screenshot().image
        XCTAssertEqual(
            textLeadingEdge(error, rows: 0..<0.5), textLeadingEdge(error, rows: 0.5..<1), accuracy: 3,
            "both error lines share one leading edge")
        keepScreenshot("tmux-create-duplicate")
        name.typeText(".created")
        let normalized = app.staticTexts["tmux-create-normalized"]
        XCTAssertTrue(normalized.waitForExistence(timeout: 5))
        XCTAssertTrue(normalized.label.contains("\(session)_created"))
        XCTAssertEqual(normalized.frame.minX, errorFrame.minX, accuracy: 1)
        XCTAssertTrue(create.isEnabled)
        XCTAssertTrue(create.isHittable)
        keepScreenshot("tmux-create")
        create.tap()
        XCTAssertTrue(name.waitForNonExistence(timeout: 10))
        XCTAssertTrue(newSession.waitForNonExistence(timeout: 5))
        app.buttons["tmux-sessions"].tap()
        let created = app.descendants(matching: .any)["tmux-session-\(session)_created"].firstMatch
        let search = app.searchFields["Search tabs, sessions, windows"]
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        search.tap()
        search.typeText("\(session)_created")
        XCTAssertTrue(created.waitForExistence(timeout: 10))
        let rows = app.descendants(matching: .any).matching(identifier: "tmux-session-\(session)_created")
        XCTAssertTrue(
            rows.matching(NSPredicate(format: "label CONTAINS '1 window'")).firstMatch.waitForExistence(timeout: 5))
        XCTAssertFalse(rows.matching(NSPredicate(format: "label CONTAINS '1 windows'")).firstMatch.exists)
    }

    private func textLeadingEdge(_ image: UIImage, rows: Range<CGFloat>) -> CGFloat {
        guard let source = image.cgImage else {
            XCTFail("could not read the text screenshot")
            return -1
        }
        let width = source.width
        let height = source.height
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        let context = CGContext(
            data: &bytes, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        context?.draw(source, in: CGRect(x: 0, y: 0, width: width, height: height))
        let lines = Int(CGFloat(height) * rows.lowerBound)..<Int(CGFloat(height) * rows.upperBound)
        let edge = (0..<width).first { x in
            lines.contains { y in
                (0..<3).contains { abs(Int(bytes[(y * width + x) * 4 + $0]) - Int(bytes[$0])) > 60 }
            }
        }
        guard let edge else {
            XCTFail("no text in the screenshot")
            return -1
        }
        return CGFloat(edge) / image.scale
    }

    func testTmuxNewWindowButtonCreatesWindow() throws {
        let env = ProcessInfo.processInfo.environment
        guard let port = env["PS_TEST_PORT"], let user = env["PS_TEST_USER"],
            let session = env["PS_TEST_TMUX"]
        else {
            throw XCTSkip("PS_TEST_TMUX not set; tmux e2e skipped")
        }

        addHost(named: "windowbox", port: port, user: user)
        openHost("windowbox")
        XCTAssertTrue(app.buttons["esc"].firstMatch.waitForExistence(timeout: 10))
        app.buttons["tmux-sessions"].firstMatch.tap()

        let sessionRow = app.descendants(matching: .any)["tmux-session-\(session)"]
        XCTAssertTrue(app.navigationBars["Switcher"].firstMatch.waitForExistence(timeout: 5))
        sleep(2)
        for _ in 0..<20 where !sessionRow.exists {
            app.swipeUp()
        }
        XCTAssertTrue(sessionRow.waitForExistence(timeout: 10))
        let newWindow = app.buttons["new window in \(session)"]
        if !newWindow.waitForExistence(timeout: 2) {
            app.buttons.matching(
                NSPredicate(format: "identifier == %@ AND label CONTAINS ' window'", "tmux-session-\(session)")
            ).firstMatch.tap()
        }
        for _ in 0..<4 where !newWindow.exists {
            app.swipeUp()
        }
        XCTAssertTrue(newWindow.waitForExistence(timeout: 2))
        newWindow.tap()
        let updatedSession = app.buttons.matching(
            NSPredicate(
                format: "identifier == %@ AND label CONTAINS '2 windows'", "tmux-session-\(session)"
            )
        ).firstMatch
        XCTAssertTrue(updatedSession.waitForExistence(timeout: 5))
        let createdWindow = app.buttons.matching(
            NSPredicate(format: "identifier == %@ AND label CONTAINS '1:'", "tmux-session-\(session)")
        ).firstMatch
        XCTAssertTrue(createdWindow.waitForExistence(timeout: 5))
        createdWindow.press(forDuration: 1)
        app.buttons["Delete"].tap()
        let alert = app.alerts.firstMatch
        XCTAssertTrue(alert.waitForExistence(timeout: 2))
        XCTAssertLessThan(abs(alert.frame.midX - app.frame.midX), 2)
        app.buttons["Cancel"].tap()
    }

    func testTmuxRepaintsKeepCaretParked() throws {
        let env = ProcessInfo.processInfo.environment
        guard let port = env["PS_TEST_PORT"], let user = env["PS_TEST_USER"],
            env["PS_TEST_FLICKER"] != nil
        else {
            throw XCTSkip("PS_TEST_FLICKER not set; tmux repaint e2e skipped")
        }

        addHost(named: "flickerbox", port: port, user: user)
        app.staticTexts["flickerbox"].firstMatch.tap()
        let shellMode = app.buttons["Shells & tmux"].firstMatch
        if shellMode.waitForExistence(timeout: 3) { shellMode.tap() }
        XCTAssertTrue(app.buttons["esc"].firstMatch.waitForExistence(timeout: 10))
        let terminal = app.descendants(matching: .any)["terminal.view"].firstMatch
        XCTAssertTrue(terminal.waitForExistence(timeout: 5))
        sleep(2)
        terminal.coordinate(withNormalizedOffset: CGVector(dx: 0.25, dy: 0.25)).tap()
        sleep(2)
        XCTAssertFalse(app.keyboards.firstMatch.exists, "a pane tap raised the keyboard and slid the caret off screen")

        for frame in 0..<40 {
            app.buttons["esc"].firstMatch.tap()
            let capture = XCUIScreen.main.screenshot()
            if !caretVisible(capture.image, terminal: terminal.frame) {
                let attachment = XCTAttachment(screenshot: capture)
                attachment.name = "missing-parked-caret-\(frame)"
                attachment.lifetime = .keepAlways
                add(attachment)
                XCTFail("tmux repaint hid the parked caret")
                return
            }
        }
    }

    func testKeysScreenShowsDevicePublicKey() {
        app.buttons["Keys"].tap()
        let installSection = app.staticTexts.matching(
            NSPredicate(format: "label CONTAINS 'authorized_keys'")
        ).firstMatch
        XCTAssertTrue(installSection.waitForExistence(timeout: 10))
        let keyLine = app.staticTexts.matching(
            NSPredicate(format: "label BEGINSWITH 'ecdsa-sha2-nistp256'")
        ).firstMatch
        XCTAssertTrue(keyLine.exists)
        XCTAssertTrue(app.buttons["Copy"].exists)
        let copyCommand = app.buttons["Copy Command"]
        XCTAssertTrue(copyCommand.exists)
        let command = installSection.label
        copyCommand.tap()
        XCTAssertTrue(app.buttons["Command Copied"].waitForExistence(timeout: 5))
        // iOS denies the background UI test runner access to the clipboard.
        app.buttons["Import Private Key"].tap()
        let paste = app.buttons["Paste from clipboard"]
        XCTAssertTrue(paste.waitForExistence(timeout: 5))
        paste.tap()
        let editor = app.textViews.firstMatch
        let pasted = NSPredicate(format: "value == %@", command)
        wait(for: [expectation(for: pasted, evaluatedWith: editor)], timeout: 5)
        app.buttons["Cancel"].tap()
    }

    func testKeyboardToggleWithLongScrollback() throws {
        guard ProcessInfo.processInfo.environment["PS_TEST_PORT"] != nil else {
            throw XCTSkip("PS_TEST_PORT not set; sshd-backed keyboard test skipped")
        }

        openHost("localbox")
        let keyboardButton = app.buttons["terminal.keyboard"]
        XCTAssertTrue(keyboardButton.waitForExistence(timeout: 10))
        let terminal = app.textViews["terminal.view"]
        XCTAssertTrue(terminal.waitForExistence(timeout: 5))
        terminal.tap()
        type("i=0; while [ $i -lt 600 ]; do echo history-$i; i=$((i+1)); done\n", into: terminal)
        sleep(2)
        let compactHeight = terminal.frame.height
        XCTAssertEqual(terminal.value as? String, "bottom")
        for _ in 0..<3 where terminal.value as? String != "history" {
            terminal.swipeDown()
        }
        XCTAssertEqual(terminal.value as? String, "history")
        terminal.swipeUp()
        for _ in 0..<4 where terminal.value as? String != "bottom" {
            terminal.swipeUp()
        }
        XCTAssertEqual(terminal.value as? String, "bottom")

        for _ in 0..<3 {
            let beforeHide = terminal.label
            let motionBeforeHide = keyboardMotionFrames()
            keyboardButton.tap()
            waitForKeyboardLayout(terminal, button: keyboardButton)
            XCTAssertGreaterThan(terminal.frame.height, compactHeight + 200)
            XCTAssertEqual(terminal.value as? String, "bottom")
            assertSingleTerminalResize(terminal, from: beforeHide)
            XCTAssertGreaterThan(keyboardMotionFrames(), motionBeforeHide + 3)
            XCTAssertEqual(terminal.frame.maxY, keyboardButton.frame.minY, accuracy: 20)
            let beforeShow = terminal.label
            let motionBeforeShow = keyboardMotionFrames()
            keyboardButton.tap()
            assertTerminalHeightCommitsOnce(terminal, button: keyboardButton)
            XCTAssertEqual(terminal.frame.height, compactHeight, accuracy: 2)
            XCTAssertEqual(terminal.value as? String, "bottom")
            assertSingleTerminalResize(terminal, from: beforeShow)
            XCTAssertGreaterThan(keyboardMotionFrames(), motionBeforeShow + 3)
        }

        let screenshot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        screenshot.name = "terminal-long-scrollback-after-keyboard-toggle"
        screenshot.lifetime = .keepAlways
        add(screenshot)
    }

    func testKeyboardShortcutPanelSwapKeepsTheTerminalSize() throws {
        guard ProcessInfo.processInfo.environment["PS_TEST_PORT"] != nil else {
            throw XCTSkip("PS_TEST_PORT not set; shortcut panel swap test skipped")
        }
        openHost("localbox")
        let toggle = app.buttons["terminal.shortcutsToggle"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 10))
        let terminal = app.textViews["terminal.view"]
        let close = app.buttons["shortcuts.close"]
        terminal.tap()
        type(" ", into: terminal)
        XCTAssertTrue(app.keyboards.element.waitForExistence(timeout: 5))
        sleep(1)
        let toolbarY = toggle.frame.minY
        let resizes = terminal.label
        for _ in 0..<2 {
            toggle.tap()
            XCTAssertTrue(close.waitForExistence(timeout: 5))
            XCTAssertTrue(app.keyboards.element.waitForNonExistence(timeout: 5))
            sleep(1)
            XCTAssertEqual(toggle.frame.minY, toolbarY, accuracy: 0.5, "the panel is not the keyboard's height")
            XCTAssertEqual(terminal.label, resizes, "swapping to the panel resized the terminal")
            close.tap()
            XCTAssertTrue(app.keyboards.element.waitForExistence(timeout: 5))
            sleep(1)
            XCTAssertEqual(toggle.frame.minY, toolbarY, accuracy: 0.5, "the keyboard is not the panel's height")
            XCTAssertEqual(terminal.label, resizes, "swapping to the keyboard resized the terminal")
        }

        app.terminate()
        app.launch()
        openHost("localbox")
        XCTAssertTrue(toggle.waitForExistence(timeout: 10))
        toggle.tap()
        XCTAssertTrue(close.waitForExistence(timeout: 5))
        sleep(1)
        XCTAssertEqual(
            toggle.frame.minY, toolbarY, accuracy: 0.5, "a panel opened before the keyboard has the wrong height")
        let panelResizes = terminal.label
        close.tap()
        XCTAssertTrue(app.keyboards.element.waitForExistence(timeout: 5))
        sleep(1)
        XCTAssertEqual(toggle.frame.minY, toolbarY, accuracy: 0.5)
        XCTAssertEqual(terminal.label, panelResizes, "the first keyboard after a launch resized the terminal")
    }

    func testKeyboardShortcutPanelTakesTheThemeKeyboardColor() throws {
        guard ProcessInfo.processInfo.environment["PS_TEST_PORT"] != nil else {
            throw XCTSkip("PS_TEST_PORT not set; keyboard colour test skipped")
        }
        for (theme, background) in [("Tokyo Night", 27.6), ("Pocketshell Light", nil)] {
            app.terminate()
            app.launchArguments = ["-pocketshell.terminalTheme", theme]
            app.launch()
            openHost("localbox")
            let toggle = app.buttons["terminal.shortcutsToggle"]
            XCTAssertTrue(toggle.waitForExistence(timeout: 10))
            let terminal = app.textViews["terminal.view"]
            terminal.tap()
            XCTAssertTrue(app.keyboards.element.waitForExistence(timeout: 5))
            sleep(1)
            let bottom = CGPoint(x: app.frame.midX, y: app.frame.maxY - 20)
            let keyboard = luminance(at: bottom)
            attachScreenshot("keyboard-\(theme)")
            toggle.tap()
            XCTAssertTrue(app.buttons["shortcuts.close"].waitForExistence(timeout: 5))
            sleep(1)
            let panel = luminance(at: bottom)
            attachScreenshot("shortcut-panel-\(theme)")
            XCTAssertEqual(panel, keyboard, accuracy: 12, "\(theme): the panel and the keyboard differ in colour")
            if let background {
                XCTAssertEqual(keyboard, background, accuracy: 4, "\(theme): the keyboard is not the theme colour")
            }
        }
    }

    private func attachScreenshot(_ name: String) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    func testKeyboardToggleKeepsToolbarColorBehindKeyboard() throws {
        guard ProcessInfo.processInfo.environment["PS_TEST_PORT"] != nil else {
            throw XCTSkip("PS_TEST_PORT not set; sshd-backed keyboard test skipped")
        }
        openHost("localbox")
        let keyboardButton = app.buttons["terminal.keyboard"]
        XCTAssertTrue(keyboardButton.waitForExistence(timeout: 10))
        let terminal = app.textViews["terminal.view"]
        XCTAssertTrue(terminal.waitForExistence(timeout: 5))
        waitForKeyboardLayout(terminal, button: keyboardButton)
        let background = luminance(at: CGPoint(x: terminal.frame.maxX - 3, y: terminal.frame.maxY - 3))
        let behindKeyboard = luminance(at: CGPoint(x: keyboardButton.frame.midX, y: keyboardButton.frame.maxY + 60))
        XCTAssertEqual(behindKeyboard, background, accuracy: 3, "keyboard glass re-tints when the layout settles")
    }

    func testKeyboardToggleKeepsFullScreenAppStill() throws {
        guard ProcessInfo.processInfo.environment["PS_TEST_PORT"] != nil else {
            throw XCTSkip("PS_TEST_PORT not set; sshd-backed keyboard test skipped")
        }
        openHost("localbox")
        let keyboardButton = app.buttons["terminal.keyboard"]
        XCTAssertTrue(keyboardButton.waitForExistence(timeout: 10))
        let terminal = app.textViews["terminal.view"]
        XCTAssertTrue(terminal.waitForExistence(timeout: 5))
        let contentMotion = app.otherElements["keyboard.content"]
        terminal.tap()
        type("tput smcup; clear; echo FULLSCREEN; read x; tput rmcup\n", into: terminal)
        sleep(1)
        for _ in 0..<2 {
            keyboardButton.tap()
            waitForKeyboardLayout(terminal, button: keyboardButton)
        }
        XCTAssertEqual(contentMotion.label, "0", "full-screen app content moved with the keyboard")

        type("\n", into: terminal)
        sleep(1)
        for _ in 0..<2 {
            keyboardButton.tap()
            waitForKeyboardLayout(terminal, button: keyboardButton)
        }
        XCTAssertGreaterThan(Int(contentMotion.label) ?? 0, 100, "shell content must still slide with the keyboard")
    }

    private func assertSingleTerminalResize(_ terminal: XCUIElement, from previousLabel: String) {
        let previous = Int(previousLabel.split(separator: " ").last ?? "")
        let current = Int(terminal.label.split(separator: " ").last ?? "")
        XCTAssertNotNil(previous)
        XCTAssertNotNil(current)
        if let previous, let current { XCTAssertEqual(current - previous, 1) }
    }

    private func keyboardMotionFrames() -> Int {
        let probe = app.otherElements["keyboard.motion"]
        XCTAssertTrue(probe.exists)
        return Int(probe.label.split(separator: " ").last ?? "") ?? 0
    }

    private func keyboardLayoutCommits() -> (commits: Int, before: Int, after: Int) {
        let label = app.otherElements["keyboard.motion"].label
        let numbers = label.split { !$0.isNumber }.compactMap { Int($0) }
        XCTAssertEqual(numbers.count, 4, "unexpected probe label: \(label)")
        return numbers.count == 4 ? (numbers[0], numbers[1], numbers[2]) : (-1, -1, -1)
    }

    private func assertTerminalHeightCommitsOnce(_ terminal: XCUIElement, button: XCUIElement) {
        var heights: [CGFloat] = []
        let deadline = Date().addingTimeInterval(5)
        repeat {
            heights.append(terminal.frame.height)
            if abs(terminal.frame.maxY - button.frame.minY) < 20 { break }
        } while Date() < deadline
        XCTAssertLessThan(abs(terminal.frame.maxY - button.frame.minY), 20, "keyboard layout never settled")
        XCTAssertLessThanOrEqual(Set(heights).count, 2, "terminal resized gradually: \(heights)")
    }

    /// The keyboard exists while it still slides in, and a tap on a moving toolbar key misses.
    private func waitForShownKeyboard(_ terminal: XCUIElement) {
        let keyboard = app.keyboards.element
        XCTAssertTrue(keyboard.waitForExistence(timeout: 5))
        let button = app.buttons["terminal.keyboard"]
        let settled = NSPredicate { _, _ in
            terminal.frame.minY > 0 && abs(terminal.frame.maxY - button.frame.minY) < 20
                && button.frame.maxY <= keyboard.frame.minY + 5
        }
        XCTAssertEqual(
            XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: settled, object: nil)], timeout: 5), .completed)
    }

    /// A phone takes typed text for a hardware keyboard and moves its own off screen for about a second.
    private func type(_ text: String, into terminal: XCUIElement) {
        terminal.typeText(text)
        #if !targetEnvironment(simulator)
            sleep(1)
            for _ in 0..<15 {
                guard let frame = try? app.keyboards.element.snapshot().frame, frame.maxY > app.frame.maxY else {
                    break
                }
                usleep(200_000)
            }
            let key = app.buttons["terminal.keyboard"]
            if key.exists { waitUntilStill(key) }
        #endif
    }

    private func waitUntilStill(_ element: XCUIElement) {
        var last = CGRect.null
        for _ in 0..<50 where element.frame != last {
            last = element.frame
            usleep(100_000)
        }
    }

    private func waitForKeyboardLayout(_ terminal: XCUIElement, button: XCUIElement) {
        let settled = NSPredicate { _, _ in abs(terminal.frame.maxY - button.frame.minY) < 20 }
        let wait = XCTNSPredicateExpectation(predicate: settled, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [wait], timeout: 5), .completed)
    }

    func testKeyboardLayoutCommitsOnlyOutsideShowMotion() throws {
        guard ProcessInfo.processInfo.environment["PS_TEST_PORT"] != nil else {
            throw XCTSkip("PS_TEST_PORT not set; sshd-backed keyboard test skipped")
        }
        openHost("localbox")
        let keyboardButton = app.buttons["terminal.keyboard"]
        XCTAssertTrue(keyboardButton.waitForExistence(timeout: 10))
        let terminal = app.textViews["terminal.view"]
        XCTAssertTrue(terminal.waitForExistence(timeout: 5))
        terminal.tap()
        type(" ", into: terminal)
        XCTAssertTrue(app.keyboards.element.waitForExistence(timeout: 5))
        sleep(1)
        for _ in 0..<3 {
            let beforeHide = keyboardLayoutCommits()
            keyboardButton.tap()
            waitForKeyboardLayout(terminal, button: keyboardButton)
            let afterHide = keyboardLayoutCommits()
            XCTAssertEqual(afterHide.commits - beforeHide.commits, 1, "hide: \(afterHide)")
            XCTAssertEqual(afterHide.before, 0, "hide: \(beforeHide) \(afterHide)")
            XCTAssertGreaterThan(afterHide.after, 3, "hide must animate after the layout grew")

            keyboardButton.tap()
            let shown = NSPredicate { _, _ in self.keyboardLayoutCommits().commits > afterHide.commits }
            XCTAssertEqual(
                XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: shown, object: nil)], timeout: 5),
                .completed)
            let afterShow = keyboardLayoutCommits()
            XCTAssertEqual(afterShow.commits - afterHide.commits, 1, "show: \(afterShow)")
            XCTAssertGreaterThan(afterShow.before, 3, "show must commit the layout only after the motion frames")
            XCTAssertEqual(afterShow.after, 0, "show must not animate after the layout shrank")
        }
    }

    func testKeyboardTracksSoftwareKeyboard() throws {
        guard ProcessInfo.processInfo.environment["PS_TEST_PORT"] != nil else {
            throw XCTSkip("PS_TEST_PORT not set; keyboard layout test skipped")
        }
        openHost("localbox")
        let keyboardButton = app.buttons["terminal.keyboard"]
        XCTAssertTrue(keyboardButton.waitForExistence(timeout: 10))
        let terminal = app.textViews["terminal.view"]
        XCTAssertTrue(terminal.waitForExistence(timeout: 5))
        let fullHeight = terminal.frame.height
        terminal.tap()
        type(" ", into: terminal)
        let visibleKeyboard = NSPredicate { _, _ in
            self.app.keyboards.element.exists && self.app.keyboards.element.isHittable
        }
        guard
            XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: visibleKeyboard, object: nil)], timeout: 5)
                == .completed
        else {
            throw XCTSkip("no software keyboard on this simulator")
        }
        waitForShownKeyboard(terminal)
        let shown = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shown.name = "terminal-with-software-keyboard"
        shown.lifetime = .keepAlways
        add(shown)
        XCTAssertLessThan(terminal.frame.height, fullHeight - 200)
        let beforeHide = terminal.label
        let motionBeforeHide = keyboardMotionFrames()
        keyboardButton.tap()
        expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: app.keyboards.element)
        waitForExpectations(timeout: 5)
        waitForKeyboardLayout(terminal, button: keyboardButton)
        XCTAssertEqual(terminal.frame.height, fullHeight, accuracy: 2)
        assertSingleTerminalResize(terminal, from: beforeHide)
        XCTAssertGreaterThan(keyboardMotionFrames(), motionBeforeHide + 3)
        XCTAssertEqual(terminal.frame.maxY, keyboardButton.frame.minY, accuracy: 20)
    }

    func testDiffSheetListsTheWorkingTree() throws {
        guard ProcessInfo.processInfo.environment["PS_TEST_PORT"] != nil else {
            throw XCTSkip("PS_TEST_PORT not set; sshd-backed diff test skipped")
        }

        openHost("localbox")
        XCTAssertTrue(app.buttons["terminal.voice"].waitForExistence(timeout: 10))
        app.buttons["terminal.more"].firstMatch.tap()
        let diffItem = app.buttons["menu-diff"].firstMatch
        XCTAssertTrue(diffItem.waitForExistence(timeout: 5))
        diffItem.tap()
        XCTAssertTrue(app.buttons["diff.reload"].waitForExistence(timeout: 15))
        app.buttons["Close"].firstMatch.tap()
        XCTAssertTrue(app.buttons["terminal.voice"].waitForExistence(timeout: 10))
    }

    func testComposerPrefillsFromTheAgentBoxAndClearsItOnSend() throws {
        guard ProcessInfo.processInfo.environment["PS_TEST_PORT"] != nil else {
            throw XCTSkip("PS_TEST_PORT not set; sshd-backed composer test skipped")
        }
        openHost("localbox")
        let terminal = app.textViews["terminal.view"]
        XCTAssertTrue(terminal.waitForExistence(timeout: 10))
        let log = "/tmp/psh-unsent-\(UUID().uuidString)"
        defer { HostFiles.remove(log) }
        terminal.tap()
        XCTAssertTrue(app.keyboards.element.waitForExistence(timeout: 5))
        type(
            #"r=$(printf '\342\224\200%.0s' $(seq 1 30)); clear; printf '%s\n\342\235\257 half written prompt\n%s\n' $r $r; cat > "#
                + log + "\n", into: terminal)
        type("stale", into: terminal)

        let field = openComposer()
        expectation(for: NSPredicate(format: "value == 'half written prompt'"), evaluatedWith: field)
        waitForExpectations(timeout: 10)

        app.buttons["composer.send"].tap()
        let written = NSPredicate { _, _ in
            HostFiles.text(log) == "half written prompt\n"
        }
        let result = XCTWaiter.wait(
            for: [XCTNSPredicateExpectation(predicate: written, object: nil)], timeout: 10)
        XCTAssertEqual(
            result, .completed,
            "the box must be cleared before the draft: \(HostFiles.text(log) ?? "nil")")
        app.buttons["composer.close"].tap()
        type("\u{03}", into: terminal)
    }

    func testComposerSendsAPromptAndKeepsTheDraftAcrossNavigation() throws {
        guard ProcessInfo.processInfo.environment["PS_TEST_PORT"] != nil else {
            throw XCTSkip("PS_TEST_PORT not set; sshd-backed composer test skipped")
        }

        openHost("localbox")
        let field = openComposer()
        XCTAssertTrue(app.buttons["composer.voice"].isHittable)
        XCTAssertFalse(app.buttons["voice.brain"].exists)
        field.tap()
        field.typeText("echo composed-ok")

        app.navigationBars.buttons.firstMatch.tap()
        openHost("localbox")
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        XCTAssertEqual(field.value as? String, "echo composed-ok")

        app.buttons["composer.send"].tap()
        let empty = NSPredicate(format: "value == 'message…' OR value == ''")
        expectation(for: empty, evaluatedWith: field)
        waitForExpectations(timeout: 5)
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'error'")).firstMatch.exists)

        app.buttons["composer.close"].tap()
        XCTAssertTrue(field.waitForNonExistence(timeout: 5))
    }

    func testComposerCloseDiscardsTheDraft() throws {
        guard ProcessInfo.processInfo.environment["PS_TEST_PORT"] != nil else {
            throw XCTSkip("PS_TEST_PORT not set; sshd-backed composer test skipped")
        }
        openHost("localbox")
        let field = openComposer()
        field.tap()
        field.typeText("old dictated draft")
        app.buttons["composer.close"].tap()
        XCTAssertTrue(field.waitForNonExistence(timeout: 5))

        app.navigationBars.buttons.firstMatch.tap()
        openHost("localbox")
        XCTAssertFalse(field.waitForExistence(timeout: 3))
        let reopened = openComposer()
        expectation(for: NSPredicate(format: "value == 'message…' OR value == ''"), evaluatedWith: reopened)
        waitForExpectations(timeout: 5)
        app.buttons["composer.close"].tap()
    }

    @discardableResult
    private func openComposer() -> XCUIElement {
        let voice = app.buttons["terminal.voice"]
        XCTAssertTrue(voice.waitForExistence(timeout: 10))
        let field = app.descendants(matching: .any).matching(identifier: "composer.field").firstMatch
        for _ in 0..<3 where !field.exists {
            voice.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).press(forDuration: 1)
            _ = field.waitForExistence(timeout: 3)
        }
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        XCTAssertFalse(app.descendants(matching: .any)["voice.bar"].exists, "a hold must not start voice mode")
        return field
    }

    private func tapVoiceToggle() {
        let voice = app.buttons["terminal.voice"]
        XCTAssertTrue(voice.waitForExistence(timeout: 10))
        waitUntilStill(voice)
        voice.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
    }

    func testVoiceBrainAsksAWaitingAgentsQuestionAndATapAnswersIt() throws {
        let env = ProcessInfo.processInfo.environment
        guard env["PS_TEST_BRAIN_URL"] != nil, let fake = env["PS_TEST_FAKE_AGENT"], !fake.isEmpty else {
            throw XCTSkip("PS_TEST_BRAIN_URL or PS_TEST_FAKE_AGENT not set; voice prompt test skipped")
        }
        openHost("localbox")
        let terminal = app.textViews["terminal.view"]
        XCTAssertTrue(terminal.waitForExistence(timeout: 10))
        let session = "psh-ask-\(UUID().uuidString.prefix(8))"
        let log = "\(fake)/psh-ask-\(UUID().uuidString).log"
        defer { HostFiles.remove(log) }
        let tmux = "PATH=$PATH:/opt/homebrew/bin:/usr/local/bin tmux"
        terminal.tap()
        XCTAssertTrue(app.keyboards.element.waitForExistence(timeout: 5))
        type(
            "\(tmux) new-session -d -s \(session) -x 100 -y 30 'PSH_FAKE_CLAUDE_LOG=\(log) \(fake)/claude --psh-ask'\n",
            into: terminal)
        let lines = {
            HostFiles.text(log)?.split(separator: "\n").map(String.init) ?? []
        }
        let started = NSPredicate { _, _ in lines().count == 1 }
        XCTAssertEqual(
            XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: started, object: nil)], timeout: 10), .completed)
        defer {
            terminal.tap()
            type("\(tmux) kill-session -t \(session)\n", into: terminal)
        }

        tapVoiceToggle()
        let prompt = app.descendants(matching: .any)["voice.prompt"]
        XCTAssertTrue(prompt.waitForExistence(timeout: 15), app.debugDescription)
        let question = app.staticTexts["voice.prompt.question"]
        XCTAssertTrue(waitForLabel(question, containing: "site-wide for psh-uitest?"))
        guard question.label.contains("psh-uitest") else {
            return XCTFail("the first card is another host agent; never answer it: \(question.label)")
        }
        let first = app.buttons["voice.prompt.option.1"]
        XCTAssertTrue(first.exists)
        XCTAssertTrue(first.label.contains("Off site-wide"))
        XCTAssertTrue(app.buttons["voice.prompt.option.2"].label.contains("Keep on"))
        XCTAssertTrue(app.buttons["voice.prompt.option.3"].exists, "free text stays available")
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "voice-prompt-bar"
        shot.lifetime = .keepAlways
        add(shot)

        app.descendants(matching: .any)["voice.orb"].tap()
        let card = app.descendants(matching: .any)["voice.prompt.full"]
        XCTAssertTrue(card.waitForExistence(timeout: 5))
        XCTAssertTrue(waitForLabel(app.staticTexts["voice.prompt.full.question"], containing: "site-wide"))
        XCTAssertTrue(app.buttons["voice.prompt.full.option.2"].exists)
        let full = XCTAttachment(screenshot: app.screenshot())
        full.name = "voice-prompt-full"
        full.lifetime = .keepAlways
        add(full)
        app.buttons["voice.collapse"].tap()

        XCTAssertTrue(app.buttons["voice.prompt.option.2"].waitForExistence(timeout: 5))
        guard question.label.contains("psh-uitest") else {
            return XCTFail("the card changed to another host agent; never answer it: \(question.label)")
        }
        app.buttons["voice.prompt.option.2"].tap()
        let answered = NSPredicate { _, _ in lines().contains("answer 2") }
        XCTAssertEqual(
            XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: answered, object: nil)], timeout: 10),
            .completed, "the tap must send the option: \(lines())")
        let gone = NSPredicate { _, _ in !(question.exists && question.label.contains("psh-uitest")) }
        XCTAssertEqual(
            XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: gone, object: nil)], timeout: 10), .completed,
            "the answered card must go away")

        app.buttons["voice.end"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["voice.bar"].waitForNonExistence(timeout: 5))
    }

    func testVoiceBrainBarShowsTheBrainReplyAndEnds() throws {
        guard ProcessInfo.processInfo.environment["PS_TEST_BRAIN_URL"] != nil else {
            throw XCTSkip("PS_TEST_BRAIN_URL not set; mock brain test skipped")
        }

        openHost("localbox")
        tapVoiceToggle()

        let bar = app.descendants(matching: .any)["voice.bar"]
        XCTAssertTrue(bar.waitForExistence(timeout: 5))
        XCTAssertTrue(app.descendants(matching: .any)["voice.orb"].exists)
        XCTAssertTrue(app.buttons["voice.mute"].exists)
        let input = app.textFields["voice.testInput"]
        XCTAssertTrue(input.waitForExistence(timeout: 5))
        input.tap()
        input.typeText("what are my agents doing\n")

        let caption = app.staticTexts["voice.caption"]
        XCTAssertTrue(waitForLabel(caption, containing: "All quiet on localbox"))

        app.buttons["voice.end"].tap()
        let gone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: bar)
        XCTAssertEqual(XCTWaiter().wait(for: [gone], timeout: 5), .completed)

        if let logs = ProcessInfo.processInfo.environment["PS_TEST_VOICE_LOGS"] {
            let mirrored = NSPredicate { _, _ in
                HostFiles.names(in: logs).filter { $0.hasSuffix(".jsonl") }.contains { file in
                    let text = HostFiles.text(logs + "/" + file) ?? ""
                    return text.contains(#""type":"session_start""#) && text.contains("what are my agents doing")
                        && text.contains(#""type":"session_end""#)
                }
            }
            XCTAssertEqual(
                XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: mirrored, object: nil)], timeout: 20),
                .completed, "the conversation log reaches the test host's temp dir, never the real home")
        }
    }

    func testVoiceBrainOpensAndClosesTabsByVoice() throws {
        guard ProcessInfo.processInfo.environment["PS_TEST_BRAIN_URL"] != nil else {
            throw XCTSkip("PS_TEST_BRAIN_URL not set; mock brain test skipped")
        }

        openHost("localbox")
        tapVoiceToggle()
        let input = app.textFields["voice.testInput"]
        let caption = app.staticTexts["voice.caption"]
        func say(_ text: String) {
            XCTAssertTrue(input.waitForExistence(timeout: 5))
            input.tap()
            input.typeText(text + "\n")
        }
        func tab(_ name: String) -> XCUIElement {
            app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@", name + ",")).firstMatch
        }

        let question = app.staticTexts["voice.confirm.question"]
        func open(_ name: String) {
            say("open a shell tab called \(name)")
            XCTAssertTrue(waitForLabel(caption, containing: "Opened"))
            XCTAssertTrue(tab(name).waitForExistence(timeout: 10))
            XCTAssertFalse(question.exists, "an order to open is not asked again")
        }

        open("voiceone")
        open("voicetwo")

        say("go to the previous tab")
        XCTAssertTrue(waitForLabel(caption, containing: "Switched to voiceone"))
        let selected = NSPredicate(format: "isSelected == true")
        XCTAssertEqual(
            XCTWaiter.wait(
                for: [XCTNSPredicateExpectation(predicate: selected, object: tab("voiceone"))], timeout: 10),
            .completed, "the previous tab in the strip is shown")

        say("close the voicetwo tab")
        XCTAssertTrue(waitForLabel(question, containing: "Closing the voicetwo tab."))
        XCTAssertTrue(tab("voicetwo").exists, "the user can still say stop")
        XCTAssertTrue(tab("voicetwo").waitForNonExistence(timeout: 15), "no yes is needed")
        XCTAssertTrue(tab("voiceone").exists)

        say("close the voiceone tab")
        XCTAssertTrue(waitForLabel(question, containing: "Closing the voiceone tab."))
        XCTAssertTrue(tab("voiceone").waitForNonExistence(timeout: 15))

        say("go to the tmux window pshwin")
        XCTAssertTrue(waitForLabel(caption, containing: "Switched to pshwin"), caption.label)
        let window = app.descendants(matching: .any).matching(
            NSPredicate(format: "identifier BEGINSWITH 'terminal-tab-' AND label CONTAINS 'pshwin'")
        ).firstMatch
        XCTAssertTrue(window.waitForExistence(timeout: 15))
        XCTAssertTrue(window.isSelected)
        say("scroll down to the input")
        XCTAssertTrue(waitForLabel(caption, containing: "At the bottom."), caption.label)
        app.buttons["voice.end"].tap()
    }

    func testVoiceBrainScrollsBackToTheInputAndShowsTheKeyboard() throws {
        guard ProcessInfo.processInfo.environment["PS_TEST_BRAIN_URL"] != nil else {
            throw XCTSkip("PS_TEST_BRAIN_URL not set; mock brain test skipped")
        }
        openHost("localbox")
        let terminal = app.textViews["terminal.view"]
        XCTAssertTrue(terminal.waitForExistence(timeout: 10))
        terminal.tap()
        XCTAssertTrue(app.keyboards.element.waitForExistence(timeout: 5))
        type("i=0; while [ $i -lt 400 ]; do echo brain-view-$i; i=$((i+1)); done\n", into: terminal)
        XCTAssertTrue(waitForValue(terminal, "bottom"))

        tapVoiceToggle()
        let input = app.textFields["voice.testInput"]
        let caption = app.staticTexts["voice.caption"]
        func say(_ text: String) {
            XCTAssertTrue(input.waitForExistence(timeout: 5))
            input.tap()
            input.typeText(text + "\n")
        }

        say("scroll up a page")
        XCTAssertTrue(waitForValue(terminal, "history"), "the brain must scroll the tab back")
        XCTAssertTrue(waitForLabel(caption, containing: "Scrolled up."))
        say("scroll down to the input")
        XCTAssertTrue(waitForValue(terminal, "bottom"), "the brain must scroll back to the input")
        XCTAssertTrue(waitForLabel(caption, containing: "At the bottom."))
        say("show the keyboard")
        let focused = NSPredicate(format: "hasKeyboardFocus == true")
        XCTAssertEqual(
            XCTWaiter().wait(for: [expectation(for: focused, evaluatedWith: terminal)], timeout: 10), .completed,
            "the brain must give the terminal the keyboard")
        XCTAssertTrue(waitForLabel(caption, containing: "Keyboard's up."))
        XCTAssertEqual(terminal.value as? String, "bottom")

        app.buttons["voice.end"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["voice.bar"].waitForNonExistence(timeout: 5))
    }

    func testVoiceBrainShowsHerdrAndReadsThePhonesScrollPosition() throws {
        guard ProcessInfo.processInfo.environment["PS_TEST_BRAIN_URL"] != nil else {
            throw XCTSkip("PS_TEST_BRAIN_URL not set; mock brain test skipped")
        }
        let terminal = try openHerdrSelectionFixture()
        let farMachine = try XCTUnwrap(ProcessInfo.processInfo.environment["PS_TEST_HERDR_FAR"])
        app.buttons["terminal.keyboard"].tap()
        type("sh '\(farMachine)'\n", into: terminal)
        app.buttons["herdr-switcher"].tap()
        XCTAssertTrue(app.navigationBars.staticTexts["psh-uitest-far"].waitForExistence(timeout: 20))
        let done = app.buttons["herdr-switcher-done"]
        done.tap()
        XCTAssertTrue(done.waitForNonExistence(timeout: 5))

        tapVoiceToggle()
        let input = app.textFields["voice.testInput"]
        let caption = app.staticTexts["voice.caption"]
        func say(_ text: String, expect reply: String, timeout: TimeInterval = 10) {
            XCTAssertTrue(input.waitForExistence(timeout: 5))
            input.tap()
            input.typeText(text + "\n")
            XCTAssertTrue(
                waitForLabel(caption, containing: reply, timeout: timeout), "\(text) returned \(caption.label)")
        }

        say("go to the second tab", expect: "Switched to second")
        say("read this screen", expect: "Phone shows the last row.")
        say("scroll up a page", expect: "Scrolled up.")
        say("read this screen", expect: "Phone shows history.")
        say("scroll down to the input", expect: "At the bottom.")
        say("read this screen", expect: "Phone shows the last row.")
        keepScreenshot("voice-herdr-bottom")
        say("open a new codex session", expect: "Started Codex.", timeout: 40)
        say("read this screen", expect: "Phone shows the new Codex.")
        keepScreenshot("voice-herdr-codex")
        say("go to the first tab", expect: "Switched to")
        say("read this screen", expect: "Phone shows another tab.")
        say("go to the last tab", expect: "Switched to")
        say("scroll down to the input", expect: "At the bottom.")
        say("read this screen", expect: "Phone shows the new Codex.")
        keepScreenshot("voice-herdr-codex-return")
        say("go to the first tab", expect: "Switched to")
        app.buttons["voice.end"].tap()
    }

    func testVoiceBrainFullViewShowsTheTranscript() throws {
        guard ProcessInfo.processInfo.environment["PS_TEST_BRAIN_URL"] != nil else {
            throw XCTSkip("PS_TEST_BRAIN_URL not set; mock brain test skipped")
        }

        openHost("localbox")
        tapVoiceToggle()

        let bar = app.descendants(matching: .any)["voice.bar"]
        XCTAssertTrue(bar.waitForExistence(timeout: 5))
        let input = app.textFields["voice.testInput"]
        XCTAssertTrue(input.waitForExistence(timeout: 5))
        input.tap()
        input.typeText("what are my agents doing\n")
        XCTAssertTrue(waitForLabel(app.staticTexts["voice.caption"], containing: "All quiet on localbox"))

        app.descendants(matching: .any)["voice.orb"].tap()
        let caption = app.staticTexts["voice.caption.full"]
        XCTAssertTrue(caption.waitForExistence(timeout: 5))
        XCTAssertTrue(waitForLabel(caption, containing: "All quiet on localbox"))
        XCTAssertTrue(app.descendants(matching: .any)["voice.orb.large"].exists)
        let fullEnd = app.buttons["voice.end.full"]
        let compactEnd = app.buttons["voice.end"]
        XCTAssertTrue(fullEnd.isHittable)
        XCTAssertTrue(app.buttons["voice.mute.full"].isHittable)
        XCTAssertFalse(compactEnd.exists && compactEnd.isHittable, "the covered End button must not be tappable")
        let lines = app.staticTexts.matching(identifier: "voice.transcript.line")
        XCTAssertGreaterThanOrEqual(lines.count, 2)
        XCTAssertEqual(lines.element(boundBy: lines.count - 2).label, "You: what are my agents doing")
        XCTAssertEqual(lines.element(boundBy: lines.count - 1).label, "Assistant: Hmm, let me check.")
        XCTAssertTrue(lines.element(boundBy: lines.count - 1).isHittable, "the newest turn is scrolled into view")
        XCTAssertTrue(caption.isHittable)
        XCTAssertFalse(
            app.staticTexts.matching(NSPredicate(format: "label CONTAINS '\"agents\"' OR label CONTAINS '[app:'"))
                .firstMatch.exists, "tool results and app notes stay out of the transcript")

        app.buttons["voice.collapse"].tap()
        XCTAssertTrue(caption.waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["voice.caption"].waitForExistence(timeout: 5))
        app.descendants(matching: .any)["voice.orb"].tap()
        XCTAssertTrue(caption.waitForExistence(timeout: 5))
        fullEnd.tap()
        XCTAssertTrue(caption.waitForNonExistence(timeout: 5))
        tapVoiceToggle()
        XCTAssertTrue(input.waitForExistence(timeout: 5))
        XCTAssertTrue(input.isHittable, "a new call should leave the terminal visible")
        compactEnd.tap()
        let gone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: bar)
        XCTAssertEqual(XCTWaiter().wait(for: [gone], timeout: 5), .completed)
    }

    func testVoiceBrainToolbarToggleStartsAndEndsVoiceMode() throws {
        guard ProcessInfo.processInfo.environment["PS_TEST_BRAIN_URL"] != nil else {
            throw XCTSkip("PS_TEST_BRAIN_URL not set; mock brain test skipped")
        }
        openHost("localbox")
        let voice = app.buttons["terminal.voice"]
        XCTAssertTrue(voice.waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["terminal.compose"].exists)
        XCTAssertEqual(voice.value as? String, "Off")

        tapVoiceToggle()
        let bar = app.descendants(matching: .any)["voice.bar"]
        XCTAssertTrue(bar.waitForExistence(timeout: 5))
        XCTAssertTrue(waitForValue(voice, "On"))
        let field = app.descendants(matching: .any).matching(identifier: "composer.field").firstMatch
        XCTAssertFalse(field.exists)

        tapVoiceToggle()
        XCTAssertTrue(bar.waitForNonExistence(timeout: 5))
        XCTAssertTrue(waitForValue(voice, "Off"))
    }

    func testVoiceBrainHidesTheComposeRow() throws {
        guard ProcessInfo.processInfo.environment["PS_TEST_BRAIN_URL"] != nil else {
            throw XCTSkip("PS_TEST_BRAIN_URL not set; mock brain test skipped")
        }
        openHost("localbox")
        let field = openComposer()
        field.tap()
        field.typeText("typed before voice")

        tapVoiceToggle()
        let bar = app.descendants(matching: .any)["voice.bar"]
        XCTAssertTrue(bar.waitForExistence(timeout: 5))
        XCTAssertTrue(field.waitForNonExistence(timeout: 5))
        XCTAssertFalse(app.buttons["composer.voice"].exists)
        XCTAssertFalse(app.buttons["composer.send"].exists)
        XCTAssertFalse(app.buttons["composer.close"].exists)
        XCTAssertTrue(app.buttons["voice.mute"].exists)
        XCTAssertTrue(app.buttons["voice.end"].exists)

        app.buttons["voice.end"].tap()
        XCTAssertTrue(bar.waitForNonExistence(timeout: 5))
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        XCTAssertEqual(field.value as? String, "typed before voice")
        app.buttons["composer.close"].tap()
    }

    func testVoiceBrainKeepsAnsweringAfterTheAppWasInTheBackground() throws {
        guard ProcessInfo.processInfo.environment["PS_TEST_BRAIN_URL"] != nil else {
            throw XCTSkip("PS_TEST_BRAIN_URL not set; mock brain test skipped")
        }
        openHost("localbox")
        tapVoiceToggle()
        let bar = app.descendants(matching: .any)["voice.bar"]
        XCTAssertTrue(bar.waitForExistence(timeout: 5))
        XCTAssertTrue(waitForLabel(app.staticTexts["voice.caption"], containing: "Listening"))

        XCUIDevice.shared.press(.home)
        XCTAssertTrue(app.wait(for: .runningBackground, timeout: 10))
        let hold = ProcessInfo.processInfo.environment["PS_TEST_BACKGROUND_HOLD"].flatMap(Double.init) ?? 3
        Thread.sleep(forTimeInterval: hold)
        let island = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        island.name = "voice-mode-in-background"
        island.lifetime = .keepAlways
        add(island)
        app.activate()

        XCTAssertTrue(bar.waitForExistence(timeout: 10), "going to the background must not end voice mode")
        XCTAssertTrue(waitForValue(app.buttons["terminal.voice"], "On"))
        let input = app.textFields["voice.testInput"]
        XCTAssertTrue(input.waitForExistence(timeout: 5))
        input.tap()
        input.typeText("what are my agents doing\n")
        XCTAssertTrue(waitForLabel(app.staticTexts["voice.caption"], containing: "All quiet on localbox"))

        app.buttons["voice.end"].tap()
        XCTAssertTrue(bar.waitForNonExistence(timeout: 5))
    }

    func testVoiceBrainMicModeHintIsShownOnceAndTheFullViewOpensThePicker() throws {
        guard ProcessInfo.processInfo.environment["PS_TEST_BRAIN_URL"] != nil else {
            throw XCTSkip("PS_TEST_BRAIN_URL not set; mock brain test skipped")
        }
        openHost("localbox")
        tapVoiceToggle()
        let bar = app.descendants(matching: .any)["voice.bar"]
        XCTAssertTrue(bar.waitForExistence(timeout: 5))
        let hint = app.staticTexts["voice.micHint.text"]
        XCTAssertTrue(hint.waitForExistence(timeout: 5))
        XCTAssertTrue(hint.label.contains("Voice Isolation"))
        XCTAssertTrue(app.buttons["voice.micHint.open"].exists)
        app.buttons["voice.micHint.dismiss"].tap()
        XCTAssertTrue(hint.waitForNonExistence(timeout: 5))

        app.buttons["voice.end"].tap()
        XCTAssertTrue(bar.waitForNonExistence(timeout: 5))
        tapVoiceToggle()
        XCTAssertTrue(bar.waitForExistence(timeout: 5))
        XCTAssertTrue(waitForLabel(app.staticTexts["voice.caption"], containing: "Listening"))
        XCTAssertFalse(hint.exists, "a dismissed hint never comes back")
        XCTAssertFalse(app.descendants(matching: .any)["voice.micMode.compact"].exists)

        app.descendants(matching: .any)["voice.orb"].tap()
        let mode = app.buttons["voice.micMode"]
        XCTAssertTrue(mode.waitForExistence(timeout: 5))
        XCTAssertEqual(mode.label, "Microphone mode: Standard")
        mode.tap()
        XCTAssertTrue(waitForLabel(mode, containing: "Voice Isolation"))

        app.buttons["voice.collapse"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["voice.micMode.compact"].waitForExistence(timeout: 5))
        app.buttons["voice.end"].tap()
        XCTAssertTrue(bar.waitForNonExistence(timeout: 5))
    }

    func testJapaneseImeComposesInlineAtTheCaret() throws {
        guard ProcessInfo.processInfo.environment["PS_TEST_PORT"] != nil else {
            throw XCTSkip("PS_TEST_PORT not set; sshd-backed IME test skipped")
        }

        openHost("localbox")
        let terminal = app.textViews["terminal.view"]
        XCTAssertTrue(terminal.waitForExistence(timeout: 15))
        terminal.tap()
        waitForShownKeyboard(terminal)
        let capture = "/tmp/psh-ime-\(UUID().uuidString)"
        defer { HostFiles.remove(capture) }
        type("IFS= read -r line; printf '%s' \"$line\" > '\(capture)'\n", into: terminal)

        selectKeyboard("日本語ローマ字")
        addTeardownBlock { @MainActor [self] in selectKeyboard("English (US)") }
        XCTAssertTrue(app.keys["n"].waitForExistence(timeout: 5))
        app.keys["n"].tap()
        app.keys["i"].tap()
        let composition = app.otherElements["terminal.composition"]
        XCTAssertTrue(waitForValue(composition, "に"), "the terminal must show the uncommitted kana")
        XCTAssertTrue(terminal.frame.intersects(composition.frame))
        let commit = app.keyboards.element.buttons["Return"]
        XCTAssertTrue(commit.waitForExistence(timeout: 3), app.keyboards.element.debugDescription)
        commit.tap()
        let cleared = NSPredicate(format: "exists == false OR value == ''")
        wait(for: [expectation(for: cleared, evaluatedWith: composition)], timeout: 3)
        app.buttons["terminal.enter"].tap()
        let received = NSPredicate { _, _ in HostFiles.text(capture) == "に" }
        XCTAssertEqual(
            XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: received, object: nil)], timeout: 5), .completed)
    }

    private func selectKeyboard(_ language: String) {
        let globe = app.buttons["Next keyboard"]
        XCTAssertTrue(globe.waitForExistence(timeout: 5))
        globe.press(forDuration: 1)
        let item = app.staticTexts[language]
        XCTAssertTrue(item.waitForExistence(timeout: 3), app.tables.debugDescription)
        item.tap()
    }

    func testSettingsVoiceRowsSwitchSpeechProviders() {
        app.buttons["Settings"].tap()
        let endpoint = app.textFields["settings.brain.endpoint"]
        for _ in 0..<4 where !endpoint.exists {
            app.swipeUp()
        }
        XCTAssertTrue(endpoint.waitForExistence(timeout: 5))
        let brainKey = app.descendants(matching: .any)
        XCTAssertTrue(brainKey["settings.brain.model"].exists)
        XCTAssertTrue(brainKey["settings.brain.key"].exists || brainKey["settings.brain.key.saved"].exists)

        let mouth = app.descendants(matching: .any)["settings.speech.mouth"]
        let ears = app.descendants(matching: .any)["settings.speech.ears"]
        let sonioxKey = app.descendants(matching: .any)["settings.speech.sonioxKey"]
        for _ in 0..<4 where !(sonioxKey.exists && sonioxKey.isHittable) {
            app.swipeUp()
        }
        XCTAssertTrue(sonioxKey.waitForExistence(timeout: 5))
        XCTAssertTrue(mouth.exists)
        XCTAssertTrue(ears.exists)

        choose("Soniox", in: mouth)
        XCTAssertTrue(waitForSetting(mouth, showing: "Soniox"))
        XCTAssertTrue(waitForSetting(app.descendants(matching: .any)["settings.speech.voice"], showing: "Hazel"))
        choose("On device", in: mouth)
        XCTAssertTrue(waitForSetting(mouth, showing: "On device"))
        XCTAssertTrue(
            waitForSetting(app.descendants(matching: .any)["settings.speech.voice"], showing: "Best installed"))

        choose("Soniox", in: ears)
        XCTAssertTrue(waitForSetting(ears, showing: "Soniox"))
        choose("On device", in: ears)
        XCTAssertTrue(waitForSetting(ears, showing: "On device"))

        let liveKey = app.descendants(matching: .any)["settings.live.key"]
        for _ in 0..<4 where !(liveKey.exists && liveKey.isHittable) {
            app.swipeUp(velocity: .slow)
        }
        XCTAssertTrue(liveKey.waitForExistence(timeout: 5))
        XCTAssertEqual(app.switches["settings.live.on"].value as? String, "0", "the beta is off by default")

        let exportAudio = app.buttons["settings.benchmark.exportAudio"]
        for _ in 0..<4 where !(exportAudio.exists && exportAudio.isHittable) {
            app.swipeUp()
        }
        XCTAssertTrue(exportAudio.waitForExistence(timeout: 5))
        XCTAssertTrue(app.switches["settings.benchmark.saveAudio"].exists)
        XCTAssertTrue(app.buttons["settings.benchmark.exportTimings"].exists)
    }

    func testSettingsVoiceBrainDividerStartsAtTheTextEdge() {
        for endpoint in ["", "http://127.0.0.1:9/v1"] {
            app.terminate()
            app.launchArguments = ["-pocketshell.brainBaseURL", endpoint]
            app.launch()
            app.buttons["Settings"].tap()
            let note = app.staticTexts["settings.brain.model.list"]
            let test = app.buttons["settings.brain.model.test"]
            let readReplies = app.switches["settings.brain.readReplies"]
            for _ in 0..<8 where !(readReplies.exists && readReplies.isHittable) {
                app.swipeUp(velocity: .slow)
            }
            XCTAssertTrue(readReplies.waitForExistence(timeout: 5))
            XCTAssertTrue(note.waitForExistence(timeout: 5))
            XCTAssertTrue(waitForLabel(note, containing: "Loading", present: false))
            let check = app.staticTexts["settings.brain.model.check"]
            let top = ([test, note, check].filter(\.exists).map(\.frame.maxY).max() ?? 0) + 1
            let columns = [note.frame.minX + 2, note.frame.midX, test.frame.midX]
            let image = XCUIScreen.main.screenshot().image
            let divided = stride(from: top, to: readReplies.frame.minY + 2, by: 1 / image.scale).contains { y in
                columns.allSatisfy { luminance(image, $0, y) != luminance(image, $0, top) }
            }
            XCTAssertTrue(divided, "no divider from the text edge with endpoint '\(endpoint)'")
        }
    }

    private func luminance(_ image: UIImage, _ x: CGFloat, _ y: CGFloat) -> Int {
        let color = pixel(image, x: x / image.size.width, y: y / image.size.height)
        return Int(color.red) + Int(color.green) + Int(color.blue)
    }

    func testSettingsExportFailuresShowNextToTheirButton() {
        app.buttons["Settings"].tap()
        let share = app.buttons["settings.logs.share"]
        for _ in 0..<8 where !(share.exists && share.isHittable) {
            app.swipeUp()
        }
        XCTAssertTrue(share.waitForExistence(timeout: 5))
        share.tap()
        let logsError = app.descendants(matching: .any)["settings.logs.share.error"]
        XCTAssertTrue(logsError.waitForExistence(timeout: 5))
        XCTAssertTrue(logsError.isHittable)
        XCTAssertEqual(logsError.label, "Nothing recorded yet")
        XCTAssertTrue(share.isHittable)

        let timings = app.buttons["settings.benchmark.exportTimings"]
        for _ in 0..<4 where !(timings.exists && timings.isHittable) {
            app.swipeUp()
        }
        let guidance = app.staticTexts["Times each voice turn. Saved audio stays on this device until you export it."]
        XCTAssertTrue(guidance.waitForExistence(timeout: 5))
        XCTAssertFalse(app.descendants(matching: .any)["settings.benchmark.exportTimings.error"].exists)

        timings.tap()
        let timingsError = app.descendants(matching: .any)["settings.benchmark.exportTimings.error"]
        XCTAssertTrue(timingsError.waitForExistence(timeout: 5))
        XCTAssertTrue(timingsError.isHittable)
        XCTAssertTrue(guidance.exists)
        XCTAssertFalse(logsError.exists)

        let clear = app.buttons["settings.benchmark.clear"]
        for _ in 0..<2 where !(clear.exists && clear.isHittable) {
            app.swipeUp()
        }
        XCTAssertTrue(timingsError.exists)
        clear.tap()
        XCTAssertTrue(timingsError.waitForNonExistence(timeout: 5))
    }

    func testSettingsBrainModelListsAndChecksModels() throws {
        guard ProcessInfo.processInfo.environment["PS_TEST_BRAIN_URL"] != nil else {
            throw XCTSkip("PS_TEST_BRAIN_URL not set; mock brain test skipped")
        }
        app.buttons["Settings"].tap()
        let model = app.descendants(matching: .any)["settings.brain.model"]
        let check = app.staticTexts["settings.brain.model.check"]
        for _ in 0..<4 where !check.exists {
            app.swipeUp()
        }
        XCTAssertTrue(check.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["settings.brain.model.list"].waitForNonExistence(timeout: 10))
        XCTAssertTrue(waitForSetting(model, showing: "claude-opus-5-5"))
        XCTAssertTrue(waitForLabel(check, containing: "Not tested"))
        app.buttons["settings.brain.model.test"].tap()
        XCTAssertTrue(waitForLabel(check, containing: "Not tested", present: false))

        model.tap()
        let denied = app.buttons["mock-denied"]
        XCTAssertTrue(denied.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Custom…"].exists)
        XCTAssertFalse(app.buttons["mock-embedding"].exists)
        denied.tap()
        XCTAssertTrue(waitForSetting(model, showing: "mock-denied"))
        XCTAssertTrue(waitForLabel(check, containing: "HTTP 403: this client key cannot use this model"))

        choose("Custom…", in: model)
        let custom = app.textFields["settings.brain.model.custom"]
        XCTAssertTrue(custom.waitForExistence(timeout: 5))
        custom.tap()
        custom.typeText("mock-custom\n")
        XCTAssertTrue(waitForSetting(model, showing: "mock-custom"))
        XCTAssertTrue(waitForLabel(check, containing: "Works, answered in"))

        choose("claude-opus-5-5", in: model)
        XCTAssertTrue(waitForSetting(model, showing: "claude-opus-5-5"))
        XCTAssertTrue(waitForLabel(check, containing: "Works, answered in"))
    }

    private static let voiceCatalog = """
        {"voices":[
        {"id":"Daniel","description":"Low British baritone that sits still and lets the facts do the work.",
        "gender":"male","age":"middle_aged","accent":"british","use_case":["narration"],"style":["calm","deep"]},
        {"id":"Kenji","description":"Measured Japanese male speech, polite without stiffness.",
        "gender":"male","age":"middle_aged","accent":"japanese","use_case":["conversational"],"style":["calm"]},
        {"id":"Grace","description":"Unhurried American guide voice, quiet and sure of itself.",
        "gender":"female","age":"middle_aged","accent":"american","use_case":["conversational"],
        "style":["calm","soft"]},
        {"id":"Owen","description":"Dry Australian male register, low and unhurried.",
        "gender":"male","age":"young","accent":"australian","use_case":["conversational"],
        "style":["deep","confident"]},
        {"id":"Hazel","description":"Low-key American conversation, smooth and unforced.",
        "gender":"female","age":"young","accent":"american","use_case":["conversational"],
        "style":["warm","smooth"]}
        ],"next_page_cursor":null}
        """

    func testSettingsVoicePickerSelectsAndPreviewsAVoice() {
        app.buttons["Settings"].tap()
        let mouth = app.descendants(matching: .any)["settings.speech.mouth"]
        let voice = app.descendants(matching: .any)["settings.speech.voice"]
        for _ in 0..<8 {
            if mouth.exists && mouth.isHittable && voice.exists && voice.isHittable { break }
            app.swipeUp(velocity: .slow)
        }
        XCTAssertTrue(mouth.waitForExistence(timeout: 5))
        choose("Soniox", in: mouth)
        XCTAssertTrue(waitForSetting(voice, showing: "Hazel"))

        voice.tap()
        let hazel = app.buttons["voices.row.Hazel"]
        let grace = app.buttons["voices.row.Grace"]
        let kenji = app.buttons["voices.row.Kenji"]
        XCTAssertTrue(hazel.waitForExistence(timeout: 5))
        XCTAssertTrue(app.images["voices.selected.Hazel"].exists)
        XCTAssertTrue(waitForLabel(grace, containing: "Unhurried American guide voice"))
        XCTAssertTrue(waitForLabel(grace, containing: "Female"))
        XCTAssertFalse(kenji.exists, "the default filter shows English accents only")

        let playGrace = app.buttons["voices.play.Grace"]
        XCTAssertEqual(playGrace.value as? String, "Stopped")
        let hazelFrame = hazel.frame
        let graceFrame = grace.frame
        grace.tap()
        XCTAssertTrue(app.images["voices.selected.Grace"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.images["voices.selected.Hazel"].exists)
        XCTAssertTrue(waitForValue(playGrace, "Playing"), "selecting a voice plays its preview")
        XCTAssertEqual(hazel.frame, hazelFrame, "the text of the old voice stays still")
        XCTAssertEqual(grace.frame, graceFrame, "the text of the new voice stays still")

        let playOwen = app.buttons["voices.play.Owen"]
        playOwen.tap()
        XCTAssertTrue(waitForValue(playOwen, "Playing"))
        XCTAssertTrue(waitForValue(playGrace, "Stopped"), "only one preview plays at a time")
        XCTAssertTrue(app.images["voices.selected.Grace"].exists, "the play button does not select")
        playOwen.tap()
        XCTAssertTrue(waitForValue(playOwen, "Stopped"))

        app.segmentedControls["voices.filter.gender"].buttons["Male"].tap()
        let hidden = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: grace)
        XCTAssertEqual(XCTWaiter().wait(for: [hidden], timeout: 5), .completed)
        XCTAssertTrue(app.buttons["voices.row.Daniel"].exists)
        app.segmentedControls["voices.filter.gender"].buttons["All"].tap()
        XCTAssertTrue(grace.waitForExistence(timeout: 5))
        choose("All accents", in: app.descendants(matching: .any)["voices.filter.accent"])
        XCTAssertTrue(kenji.waitForExistence(timeout: 5))

        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(waitForSetting(voice, showing: "Grace"))

        voice.tap()
        XCTAssertTrue(hazel.waitForExistence(timeout: 5))
        hazel.tap()
        XCTAssertTrue(app.images["voices.selected.Hazel"].waitForExistence(timeout: 5))
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(waitForSetting(voice, showing: "Hazel"))

        choose("On device", in: mouth)
        XCTAssertTrue(waitForSetting(voice, showing: "Best installed"))
        voice.tap()
        let best = app.buttons["voices.row.best"]
        XCTAssertTrue(best.waitForExistence(timeout: 5))
        XCTAssertTrue(app.images["voices.selected.best"].exists)
        best.tap()
        XCTAssertTrue(waitForValue(app.buttons["voices.play.best"], "Playing"))
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(waitForSetting(voice, showing: "Best installed"))
    }

    func testSettingsVoicePickerStaysStillAtTheLargestText() {
        app.buttons["Settings"].tap()
        let mouth = app.descendants(matching: .any)["settings.speech.mouth"]
        let voice = app.descendants(matching: .any)["settings.speech.voice"]
        for _ in 0..<16 {
            if mouth.exists && mouth.isHittable && voice.exists && voice.isHittable { break }
            app.swipeUp(velocity: .slow)
        }
        choose("Soniox", in: mouth)
        voice.tap()

        let hazel = app.buttons["voices.row.Hazel"]
        let grace = app.buttons["voices.row.Grace"]
        XCTAssertTrue(hazel.waitForExistence(timeout: 5))
        for _ in 0..<4 where !(grace.exists && grace.isHittable) {
            app.swipeUp(velocity: .slow)
        }
        hazel.tap()
        XCTAssertTrue(app.images["voices.selected.Hazel"].waitForExistence(timeout: 5))
        let hazelFrame = hazel.frame
        let graceFrame = grace.frame
        for (row, name) in [(grace, "Grace"), (hazel, "Hazel")] {
            row.tap()
            XCTAssertTrue(app.images["voices.selected.\(name)"].waitForExistence(timeout: 5))
            XCTAssertEqual(hazel.frame.size, hazelFrame.size, "Hazel, with \(name) selected")
            XCTAssertEqual(grace.frame.size, graceFrame.size, "Grace, with \(name) selected")
        }

        app.navigationBars.buttons.firstMatch.tap()
        choose("On device", in: mouth)
        XCTAssertTrue(waitForSetting(voice, showing: "Best installed"))
    }

    private func choose(_ option: String, in picker: XCUIElement) {
        moveBelowTitleBar(picker)
        picker.tap()
        let item = app.buttons.matching(
            NSPredicate(format: "label == %@ AND identifier != %@", option, picker.identifier)
        )
        .firstMatch
        XCTAssertTrue(item.waitForExistence(timeout: 5))
        item.tap()
    }

    private func moveBelowTitleBar(_ element: XCUIElement) {
        let bar = app.navigationBars.firstMatch
        for _ in 0..<3 where element.frame.minY < bar.frame.maxY + 8 {
            let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            start.press(forDuration: 0.1, thenDragTo: start.withOffset(CGVector(dx: 0, dy: 160)))
        }
    }

    private func waitForSetting(_ element: XCUIElement, showing text: String) -> Bool {
        let predicate = NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", text, text)
        return XCTWaiter().wait(for: [expectation(for: predicate, evaluatedWith: element)], timeout: 5) == .completed
    }

    func testSettingsFieldsKeepTheirLabelAndAReadableHint() {
        let secret = "synthetic-pairing-secret"
        for (theme, scale) in [("Default", "1"), ("Pocketshell", "1.6")] {
            app.terminate()
            app.launchArguments = [
                "-pocketshell.terminalTheme", theme, "-pocketshell.uiScale", scale,
                "-pocketshell.brainBaseURL", "",
            ]
            app.launch()
            app.buttons["Settings"].tap()
            let endpoint = settingsField("settings.brain.endpoint")
            assertLabel("Endpoint", beside: endpoint)
            assertReadableHint("https://…/v1", in: endpoint)
            for (id, label, hint, text) in [
                ("settings.brain.key", "API key", "Paste key", secret),
                ("settings.speech.sonioxKey", "Soniox key", "Paste key", secret),
                ("settings.push.url", "Worker URL", "https://….workers.dev", "https://push.example.com"),
                ("settings.push.secret", "Pairing secret", "Required", secret),
            ] {
                let field = settingsElement(text == secret ? app.secureTextFields[label] : app.textFields[label])
                assertLabel(label, beside: field)
                assertReadableHint(hint, in: field)
                let row = app.cells.containing(.any, identifier: id).firstMatch
                let height = row.frame.height
                field.tap()
                field.typeText(text)
                XCTAssertEqual(row.frame.height, height, accuracy: 0.1, label)
                XCTAssertEqual(field.label, label)
                assertLabel(label, beside: field)
            }
            XCTAssertFalse(app.debugDescription.contains(secret), "a secret is readable")
        }
    }

    func testSettingsHintsFollowAThemeChange() {
        app.buttons["Settings"].tap()
        for theme in ["Default", "Pocketshell"] {
            settingsElement(app.buttons["settings.theme.\(theme)"]).tap()
            for id in ["settings.push.secret", "settings.speech.sonioxKey", "settings.brain.endpoint"] {
                let field = settingsField(id, up: false)
                XCTAssertGreaterThanOrEqual(textContrast(field), 4.5, "\(id) after \(theme)")
            }
        }
        settingsElement(app.buttons["settings.theme.Default"]).tap()
    }

    func testSettingsTitlesAndNotesAreReadableAfterAThemeChange() {
        app.buttons["Settings"].tap()
        settingsElement(app.buttons["settings.theme.Default"]).tap()
        settingsElement(app.buttons["settings.theme.Pocketshell"], up: false).tap()
        for text in [
            "App + terminal theme", "Credential sync uses", "Push notifications", "The pairing secret stays",
            "Times each voice turn", "Each voice session", "Speech", "Voice brain", "Locks the app",
            "Security",
        ] {
            assertReadableNote(settingsElement(note(text), up: false), text)
        }
        let voice = settingsField("settings.speech.voice")
        let mouth = settingsField("settings.speech.mouth", up: false)
        choose("Soniox", in: mouth)
        XCTAssertTrue(waitForSetting(voice, showing: "Hazel"))
        voice.tap()
        assertReadableNote(settingsElement(note("voices.note")), "voices.note")
        app.navigationBars.buttons.firstMatch.tap()
        choose("On device", in: mouth)
        settingsElement(app.buttons["settings.theme.Default"]).tap()
    }

    private func note(_ text: String) -> XCUIElement {
        app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@ OR identifier == %@", text, text)).firstMatch
    }

    private func assertReadableNote(
        _ note: XCUIElement, _ text: String, file: StaticString = #filePath, line: UInt = #line
    ) {
        let contrast = textContrast(note)
        XCTAssertGreaterThanOrEqual(contrast, 4.5, text, file: file, line: line)
        XCTAssertLessThan(contrast, 12, "\(text) looks like main text", file: file, line: line)
    }

    private func settingsField(_ id: String, up: Bool = true) -> XCUIElement {
        settingsElement(app.descendants(matching: .any)[id], up: up)
    }

    private func settingsElement(_ element: XCUIElement, up: Bool = true) -> XCUIElement {
        for _ in 0..<16 {
            if element.exists && element.isHittable { break }
            if up { app.swipeUp(velocity: .slow) } else { app.swipeDown(velocity: .slow) }
        }
        XCTAssertTrue(element.waitForExistence(timeout: 5))
        // A field behind the navigation bar can be hittable while its screenshot contains only the bar.
        moveBelowTitleBar(element)
        XCTAssertTrue(element.isHittable)
        return element
    }

    func testSettingsThemeSelection() {
        app.buttons["Settings"].tap()
        let dracula = app.buttons["settings.theme.Dracula"]
        for _ in 0..<4 where !dracula.exists {
            app.swipeUp()
        }
        XCTAssertTrue(dracula.waitForExistence(timeout: 5))
        let defaultTheme = app.buttons["settings.theme.Default"]
        XCTAssertEqual(dracula.label, "Dracula, dark app")
        dracula.tap()
        XCTAssertTrue(dracula.isSelected)
        defaultTheme.tap()
        XCTAssertTrue(defaultTheme.isSelected)

        let solarized = app.buttons["settings.theme.Solarized Dark"]
        for _ in 0..<4 where !solarized.exists {
            app.swipeUp()
        }
        solarized.tap()
        XCTAssertTrue(solarized.isSelected)
        app.navigationBars.buttons.firstMatch.tap()

        let background = pixel(XCUIScreen.main.screenshot().image, x: 0.01, y: 0.5)
        XCTAssertLessThan(background.red, 20)
        XCTAssertGreaterThan(background.green, 25)
        XCTAssertGreaterThan(background.blue, 35)

        app.buttons["Settings"].tap()
        let pocketshellAgain = app.buttons["settings.theme.Pocketshell"]
        for _ in 0..<4 where !pocketshellAgain.exists {
            app.swipeUp()
        }
        XCTAssertEqual(pocketshellAgain.label, "Pocketshell, light app")
        XCTAssertFalse(pocketshellAgain.isSelected)
        pocketshellAgain.tap()
        XCTAssertTrue(pocketshellAgain.isSelected)
        app.navigationBars.buttons.firstMatch.tap()

        let addHost = app.buttons["plus"].firstMatch
        XCTAssertTrue(addHost.waitForExistence(timeout: 5))
        let accent = pixel(addHost.screenshot().image, x: 0.25, y: 0.25)
        XCTAssertGreaterThan(accent.red, 150)
        XCTAssertLessThan(accent.blue, 100)
    }

    func testFindBarIsEmptyWhenReopened() throws {
        guard ProcessInfo.processInfo.environment["PS_TEST_PORT"] != nil else {
            throw XCTSkip("PS_TEST_PORT not set; sshd-backed find test skipped")
        }
        openHost("localbox")
        XCTAssertTrue(app.buttons["terminal.voice"].waitForExistence(timeout: 10))
        let field = app.descendants(matching: .any).matching(identifier: "find-field").firstMatch
        let close = app.buttons["find-close"]

        func openFind() {
            for _ in 0..<3 where !field.exists {
                app.typeKey("f", modifierFlags: .command)
                _ = field.waitForExistence(timeout: 3)
            }
            XCTAssertTrue(field.waitForExistence(timeout: 5))
        }

        openFind()
        field.tap()
        field.typeText("needle")
        XCTAssertEqual(field.value as? String, "needle")
        close.tap()
        XCTAssertTrue(field.waitForNonExistence(timeout: 5))

        openFind()
        let empty = NSPredicate(format: "value == 'find in scrollback' OR value == ''")
        expectation(for: empty, evaluatedWith: field)
        waitForExpectations(timeout: 5)
    }

    func testTabStripReordersByDragAndHoldShowsActions() throws {
        guard ProcessInfo.processInfo.environment["PS_TEST_PORT"] != nil else {
            throw XCTSkip("PS_TEST_PORT not set; sshd-backed tab strip test skipped")
        }
        openHost("localbox")
        let newTab = app.buttons["new-tab"]
        XCTAssertTrue(newTab.waitForExistence(timeout: 10))
        newTab.tap()
        dismissSessionPicker()
        let first = app.descendants(matching: .any)["terminal-tab-1"]
        let second = app.descendants(matching: .any)["terminal-tab-2"]
        XCTAssertTrue(first.waitForExistence(timeout: 10))
        XCTAssertTrue(second.waitForExistence(timeout: 10))
        XCTAssertLessThan(first.frame.minX, second.frame.minX)

        first.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).press(
            forDuration: 0.4,
            thenDragTo: second.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5)),
            withVelocity: .slow,
            thenHoldForDuration: 0.2)
        let reordered = NSPredicate { _, _ in first.frame.minX > second.frame.minX }
        XCTAssertEqual(
            XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: reordered, object: nil)], timeout: 5), .completed)
        XCTAssertFalse(app.buttons["Close Tab"].exists)

        app.buttons["Back"].tap()
        openHost("localbox")
        XCTAssertTrue(first.waitForExistence(timeout: 10))
        XCTAssertTrue(second.waitForExistence(timeout: 10))
        XCTAssertGreaterThan(first.frame.minX, second.frame.minX)

        let before = first.frame.minX
        first.press(forDuration: 1)
        XCTAssertTrue(app.buttons["Close Tab"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.buttons["Rename Tab"].exists)
        let cancel = app.buttons["Cancel"]
        if cancel.exists {
            cancel.tap()
        } else {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.95)).tap()
        }
        XCTAssertTrue(app.buttons["Close Tab"].waitForNonExistence(timeout: 3))
        XCTAssertEqual(first.frame.minX, before, accuracy: 1)
        XCTAssertGreaterThan(first.frame.minX, second.frame.minX)
    }

    func testZHerdrNativeSwitcherFocusModeAndQuickCreate() throws {
        guard let session = ProcessInfo.processInfo.environment["PS_TEST_HERDR_SELECT"], !session.isEmpty else {
            throw XCTSkip("PS_TEST_HERDR_SELECT not set; Herdr native controls skipped")
        }
        let host = app.staticTexts["localbox"].firstMatch
        XCTAssertTrue(host.waitForExistence(timeout: 5))
        host.tap()
        let herdrMode = app.buttons["Herdr"].firstMatch
        XCTAssertTrue(herdrMode.waitForExistence(timeout: 10))
        herdrMode.tap()
        XCTAssertTrue(app.textViews["terminal.view"].waitForExistence(timeout: 20))
        sleep(3)

        let switcher = app.buttons["herdr-switcher"]
        XCTAssertTrue(switcher.waitForExistence(timeout: 5))
        switcher.tap()
        XCTAssertTrue(app.buttons["herdr-pane-w1:p4"].waitForExistence(timeout: 10))
        XCTAssertLessThan(
            app.buttons["herdr-switcher-done"].frame.minY, app.frame.height * 0.25, "the switcher opens expanded")
        XCTAssertFalse(app.buttons["herdr-pane-w1:p1"].exists, "shell panes are hidden by default")
        XCTAssertFalse(app.buttons["herdr-pane-w1:p3"].exists, "shell panes are hidden by default")
        keepScreenshot("herdr-switcher-agents")
        app.buttons["herdr-create"].tap()
        app.descendants(matching: .any)["herdr-show-shells"].firstMatch.tap()
        let rightPane = app.buttons["herdr-pane-w1:p2"]
        XCTAssertTrue(rightPane.waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["herdr-pane-w1:p1"].exists)
        XCTAssertTrue(app.buttons["herdr-pane-w1:p3"].exists, "single-pane tab rows must be listed")
        XCTAssertNotEqual(rightPane.value as? String, "focused")
        keepScreenshot("herdr-switcher")
        rightPane.tap()
        let done = app.buttons["herdr-switcher-done"]
        XCTAssertTrue(done.waitForNonExistence(timeout: 10), "jumping to a pane closes the switcher")
        switcher.tap()
        XCTAssertTrue(waitForValue(app.buttons["herdr-pane-w1:p2"], "focused"), "Herdr did not focus the pane")
        XCTAssertFalse(
            app.buttons["herdr-tab-w1:t1"].label.contains("zoomed"), "a plain jump must not leave the tab zoomed")
        done.tap()

        app.buttons["herdr-focus"].tap()
        let exit = app.buttons["herdr-focus-exit"]
        XCTAssertTrue(exit.waitForExistence(timeout: 5))
        XCTAssertTrue(app.descendants(matching: .any)["host-switcher"].waitForNonExistence(timeout: 5))
        XCTAssertTrue(exit.isHittable)
        sleep(2)
        keepScreenshot("herdr-focus-mode")
        app.buttons["herdr-focus-switcher"].tap()
        let splitTab = app.buttons["herdr-tab-w1:t1"]
        XCTAssertTrue(splitTab.waitForExistence(timeout: 10))
        XCTAssertTrue(waitForLabel(splitTab, containing: "zoomed"), "focus mode must zoom the focused pane")
        done.tap()
        XCTAssertTrue(done.waitForNonExistence(timeout: 5))
        exit.tap()
        XCTAssertTrue(app.descendants(matching: .any)["host-switcher"].waitForExistence(timeout: 5))
        switcher.tap()
        XCTAssertTrue(splitTab.waitForExistence(timeout: 10))
        XCTAssertTrue(waitForLabel(splitTab, containing: "zoomed", present: false), "leaving focus mode unzooms")

        app.buttons["herdr-create"].tap()
        app.buttons["New Tab"].firstMatch.tap()
        let name = app.textFields["herdr-create-name"]
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        name.tap()
        name.typeText("native")
        XCTAssertTrue(app.buttons["herdr-create-confirm"].isHittable)
        XCTAssertTrue(app.buttons["herdr-create-folders"].isHittable)
        keepScreenshot("herdr-quick-create")
        app.buttons["herdr-create-confirm"].tap()
        XCTAssertTrue(name.waitForNonExistence(timeout: 15), "creating a tab closes the form")
        XCTAssertTrue(done.waitForNonExistence(timeout: 5))
        switcher.tap()
        let created = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'native'")).firstMatch
        XCTAssertTrue(created.waitForExistence(timeout: 10))
        XCTAssertTrue(waitForValue(created, "focused"), "the new tab must take Herdr focus")

        let search = app.searchFields["Workspace, tab, agent, folder"]
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        search.tap()
        search.typeText("SECOND")
        XCTAssertTrue(app.buttons["herdr-pane-w1:p3"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["herdr-pane-w1:p1"].waitForNonExistence(timeout: 5), "search hides other panes")
        XCTAssertFalse(app.buttons["herdr-tab-w1:t1"].exists)
        keepScreenshot("herdr-search")
        search.typeText("-nothing")
        XCTAssertTrue(
            app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'No Results'")).firstMatch
                .waitForExistence(timeout: 5))
    }

    func testZHerdrNativeWorkspaceAndSplitForms() throws {
        guard ProcessInfo.processInfo.environment["PS_TEST_HERDR_SELECT"] != nil else {
            throw XCTSkip("PS_TEST_HERDR_SELECT not set; Herdr creation skipped")
        }
        app.staticTexts["localbox"].firstMatch.tap()
        app.buttons["Herdr"].tap()
        let switcher = app.buttons["herdr-switcher"]
        XCTAssertTrue(switcher.waitForExistence(timeout: 10))
        switcher.tap()
        let plus = app.buttons["herdr-create"]
        XCTAssertTrue(app.buttons["herdr-pane-w1:p4"].waitForExistence(timeout: 15))
        plus.tap()
        app.buttons["New Workspace"].firstMatch.tap()
        let name = app.textFields["herdr-create-name"]
        assertReadableHint("Optional", in: name, from: 0.5)
        name.tap()
        name.typeText("scratch")
        app.buttons["herdr-create-folders"].tap()
        app.buttons["Herdr default"].firstMatch.tap()
        assertReadableHint("Herdr default", in: app.textFields["herdr-create-folder"])
        let create = app.buttons["herdr-create-confirm"]
        XCTAssertTrue(create.isHittable)
        keepScreenshot("herdr-new-workspace")
        create.tap()
        XCTAssertTrue(name.waitForNonExistence(timeout: 10))
        XCTAssertTrue(plus.waitForNonExistence(timeout: 5))
        switcher.tap()
        XCTAssertTrue(plus.waitForExistence(timeout: 5))
        plus.tap()
        app.buttons["New Tab"].firstMatch.tap()
        let workspace = app.buttons["herdr-create-workspace"].firstMatch
        XCTAssertTrue(workspace.waitForExistence(timeout: 5))
        XCTAssertTrue(waitForSetting(workspace, showing: "scratch"))
        workspace.tap()
        app.buttons["sel"].firstMatch.tap()
        XCTAssertTrue(waitForSetting(workspace, showing: "sel"))
        app.buttons["herdr-create-cancel"].tap()
        XCTAssertTrue(name.waitForNonExistence(timeout: 5))
        plus.tap()
        app.buttons["Split Down"].firstMatch.tap()
        assertReadableHint("Optional", in: name, from: 0.5)
        XCTAssertTrue(app.textFields["herdr-create-folder"].exists)
        XCTAssertTrue(create.isHittable)
        keepScreenshot("herdr-split-down")
        app.buttons["herdr-create-cancel"].tap()
        XCTAssertTrue(plus.waitForExistence(timeout: 5))
    }

    /// The Herdr client of a tab can switch to a saved machine by itself. Picking the tab's own session again has to
    /// bring it back, not only focus something behind it.
    func testZHerdrTabComesBackFromAnotherMachine() throws {
        let environment = ProcessInfo.processInfo.environment
        guard let session = environment["PS_TEST_HERDR_SELECT"], !session.isEmpty,
            let farMachine = environment["PS_TEST_HERDR_FAR"]
        else {
            throw XCTSkip("PS_TEST_HERDR_SELECT not set; Herdr machine test skipped")
        }
        let terminal = try openHerdrSelectionFixture()
        let switcher = app.buttons["herdr-switcher"]
        let done = app.buttons["herdr-switcher-done"]
        let far = app.navigationBars.staticTexts["psh-uitest-far"]
        switcher.tap()
        XCTAssertTrue(app.buttons["herdr-pane-w1:p4"].waitForExistence(timeout: 10))
        XCTAssertFalse(far.exists)
        done.tap()
        XCTAssertTrue(done.waitForNonExistence(timeout: 5))

        app.buttons["terminal.keyboard"].tap()
        type("sh '\(farMachine)'\n", into: terminal)
        sleep(2)
        switcher.tap()
        XCTAssertTrue(far.waitForExistence(timeout: 20), "the controls must follow the machine on screen")
        XCTAssertFalse(app.buttons["herdr-pane-w1:p4"].exists)
        keepScreenshot("herdr-far-machine")
        done.tap()
        XCTAssertTrue(done.waitForNonExistence(timeout: 5))

        app.buttons["new-tab"].tap()
        let row = app.buttons[session].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        row.tap()
        XCTAssertTrue(row.waitForNonExistence(timeout: 10))
        sleep(3)
        XCTAssertFalse(app.descendants(matching: .any)["terminal-tab-2"].exists, "the same tab must come back")
        switcher.tap()
        XCTAssertTrue(app.buttons["herdr-pane-w1:p4"].waitForExistence(timeout: 20), "the tab did not come back")
        XCTAssertFalse(far.exists)
        keepScreenshot("herdr-own-machine")
    }

    private func keepScreenshot(_ name: String) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    private func waitForValue(_ element: XCUIElement, _ value: String) -> Bool {
        let predicate = NSPredicate(format: "value == %@", value)
        let match = XCTNSPredicateExpectation(predicate: predicate, object: element)
        return XCTWaiter.wait(for: [match], timeout: 10) == .completed
    }

    private func waitForLabel(
        _ element: XCUIElement, containing text: String, present: Bool = true, timeout: TimeInterval = 10
    ) -> Bool {
        let predicate = NSPredicate(format: present ? "label CONTAINS %@" : "NOT (label CONTAINS %@)", text)
        return XCTWaiter().wait(for: [expectation(for: predicate, evaluatedWith: element)], timeout: timeout)
            == .completed
    }

    func testZZCloudRefreshKeepsRemoteDeletion() {
        XCTAssertTrue(app.staticTexts["bl4ot"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["bl4ot-tailscale"].firstMatch.exists)
    }

    private let cloudEndpoint = "https://example.com/\(UUID().uuidString.prefix(8))/v1"

    func testZZCloudVoiceSettingsArriveOnADeviceWithoutThem() {
        app.buttons["Settings"].tap()
        let endpoint = app.textFields["settings.brain.endpoint"]
        for _ in 0..<4 where !endpoint.exists {
            app.swipeUp()
        }
        XCTAssertTrue(endpoint.waitForExistence(timeout: 5))
        XCTAssertEqual(endpoint.value as? String, cloudEndpoint)
        let list = app.staticTexts["settings.brain.model.list"]
        for _ in 0..<4 where !list.exists {
            app.swipeUp()
        }
        XCTAssertTrue(list.waitForExistence(timeout: 5))
        XCTAssertTrue(waitForLabel(list, containing: "Loading", present: false))
        XCTAssertFalse(list.label.contains("<"), list.label)
        XCTAssertLessThan(list.frame.height, 40, "the model list error takes more than two lines")
        let mouth = app.descendants(matching: .any)["settings.speech.mouth"]
        for _ in 0..<4 where !mouth.exists {
            app.swipeUp()
        }
        XCTAssertTrue(waitForSetting(mouth, showing: "Soniox"))
    }

    private func caretVisible(_ image: UIImage, terminal: CGRect) -> Bool {
        for x in stride(from: terminal.minX + 1, through: terminal.minX + 50, by: 2) {
            for y in stride(from: terminal.minY + 1, through: terminal.minY + 18, by: 2) {
                let color = pixel(image, x: x / image.size.width, y: y / image.size.height)
                if color.red > 100, color.green > 100, color.blue > 100 {
                    return true
                }
            }
        }
        return false
    }

    func testTerminalClipboardButtonPastesTextAndImages() throws {
        guard ProcessInfo.processInfo.environment["PS_TEST_PORT"] != nil else {
            throw XCTSkip("PS_TEST_PORT not set; clipboard paste test skipped")
        }
        openHost("localbox")
        let clipboard = app.buttons["terminal.clipboard"]
        XCTAssertTrue(clipboard.waitForExistence(timeout: 10))
        let terminal = app.textViews["terminal.view"]
        terminal.tap()
        type("\u{03}", into: terminal)
        waitForShownKeyboard(terminal)
        keepScreenshot("toolbar-paste-button")

        let textPath = "/tmp/psh-paste-\(UUID().uuidString)"
        defer { HostFiles.remove(textPath) }
        withPasteboard { $0.string = "printf toolbar-paste > \(textPath)" }
        clipboard.press(forDuration: 0.25)
        assertNoPastePrompt()
        app.buttons["terminal.enter"].tap()
        let pasted = NSPredicate { _, _ in
            HostFiles.text(textPath) == "toolbar-paste"
        }
        XCTAssertEqual(
            XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: pasted, object: nil)], timeout: 10), .completed)

        let capture = "/tmp/psh-paste-path-\(UUID().uuidString)"
        defer { HostFiles.remove(capture) }
        let orange = UIGraphicsImageRenderer(size: CGSize(width: 32, height: 32)).image { context in
            UIColor.orange.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 32, height: 32))
        }
        withPasteboard { $0.image = orange }
        type("printf '%s' '", into: terminal)
        let before = HostFiles.names(in: "/tmp")
        clipboard.press(forDuration: 0.25)
        assertNoPastePrompt()
        let uploaded = NSPredicate { _, _ in
            HostFiles.names(in: "/tmp").contains {
                $0.hasPrefix("psh-") && $0.hasSuffix(".jpg") && !before.contains($0)
            }
        }
        XCTAssertEqual(
            XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: uploaded, object: nil)], timeout: 15), .completed)
        type("' > '\(capture)'\n", into: terminal)
        let captured = NSPredicate { _, _ in
            HostFiles.contents(capture)?.isEmpty == false
        }
        XCTAssertEqual(
            XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: captured, object: nil)], timeout: 10), .completed)
        let path = try XCTUnwrap(HostFiles.text(capture))
        defer { HostFiles.remove(path) }
        XCTAssertTrue(path.hasPrefix("/tmp/psh-") && path.hasSuffix(".jpg"), path)

        let uploads = HostFiles.names(in: "/tmp")
        clipboard.press(forDuration: 1)
        XCTAssertTrue(app.buttons["Select text"].waitForExistence(timeout: 5))
        assertNoPastePrompt()
        app.buttons["Copy selection"].tap()
        sleep(2)
        XCTAssertEqual(
            HostFiles.names(in: "/tmp").filter {
                $0.hasPrefix("psh-") && $0.hasSuffix(".jpg")
            },
            uploads.filter { $0.hasPrefix("psh-") && $0.hasSuffix(".jpg") },
            "a long press must open the menu without pasting")
    }

    func testTerminalToolbarPasteKeyMatchesItsNeighboursAndEnterSitsRightmost() throws {
        guard ProcessInfo.processInfo.environment["PS_TEST_PORT"] != nil else {
            throw XCTSkip("PS_TEST_PORT not set; toolbar layout test skipped")
        }
        for theme in ["Tokyo Night", "Pocketshell Light"] {
            app.terminate()
            app.launchArguments = ["-pocketshell.terminalTheme", theme]
            app.launch()
            openHost("localbox")
            let clipboard = app.buttons["terminal.clipboard"]
            XCTAssertTrue(clipboard.waitForExistence(timeout: 10))
            let attach = app.buttons["terminal.attach"]
            let voice = app.buttons["terminal.voice"]
            let enter = app.buttons["terminal.enter"]
            let keyboard = app.buttons["terminal.keyboard"]
            XCTAssertGreaterThan(enter.frame.minX, keyboard.frame.maxX, "\(theme): Enter is not the rightmost key")
            XCTAssertEqual(enter.frame.maxX, app.frame.maxX - 6, accuracy: 2, "\(theme): Enter is not at the edge")
            for pasteboard in ["empty", "text"] {
                withPasteboard {
                    if pasteboard == "empty" { $0.items = [] } else { $0.string = "toolbar-paste-key" }
                }
                sleep(1)
                let shot = XCUIScreen.main.screenshot()
                let attachment = XCTAttachment(screenshot: shot)
                attachment.name = "toolbar-\(theme)-\(pasteboard)-pasteboard"
                attachment.lifetime = .keepAlways
                add(attachment)
                let reference = voice.frame
                let pitch = keyboard.frame.minX - voice.frame.minX
                let key = reference.offsetBy(dx: -pitch, dy: 0)
                let attachKey = reference.offsetBy(dx: -2 * pitch, dy: 0)
                XCTAssertEqual(attach.frame.midX, attachKey.midX, accuracy: 1, theme)
                for other in [attach, enter, keyboard, app.buttons["terminal.shortcutsToggle"]] {
                    XCTAssertEqual(other.frame.height, reference.height, accuracy: 1, "\(theme): \(other)")
                    XCTAssertEqual(other.frame.midY, reference.midY, accuracy: 0.5, "\(theme): \(other)")
                }
                XCTAssertTrue(
                    clipboard.frame.contains(key.insetBy(dx: 1.5, dy: 1.5)),
                    "\(theme): the paste control \(clipboard.frame) does not fill its key \(key)")
                XCTAssertTrue(
                    key.insetBy(dx: -1, dy: -1).contains(clipboard.frame),
                    "\(theme): the paste control \(clipboard.frame) spills out of its key \(key)")
                XCTAssertEqual(clipboard.frame.midX, key.midX, accuracy: 1, theme)
                XCTAssertEqual(clipboard.frame.midY, key.midY, accuracy: 1, theme)
                let width = reference.width
                let height = reference.height
                for (name, dx, dy, along) in [
                    ("fill", 4.0, height - 5, CGVector(dx: 1, dy: 0)),
                    ("left border and gap", -2, height / 2, CGVector(dx: 1, dy: 0)),
                    ("right border and gap", width - 3, height / 2, CGVector(dx: 1, dy: 0)),
                    ("top border", width / 2, -2, CGVector(dx: 0, dy: 1)),
                    ("bottom border and bar", width / 2, height - 3, CGVector(dx: 0, dy: 1)),
                ] {
                    let expected = strip(
                        shot.image, from: CGPoint(x: reference.minX + dx, y: reference.minY + dy), along)
                    for (label, rect) in [("paste", key), ("attach", attachKey)] {
                        let actual = strip(shot.image, from: CGPoint(x: rect.minX + dx, y: rect.minY + dy), along)
                        XCTAssertLessThanOrEqual(
                            misfit(expected, actual), 12,
                            "\(theme), \(pasteboard) pasteboard: the \(label) key \(name) differs from the voice key")
                    }
                }
            }
        }
    }

    private func strip(_ image: UIImage, from start: CGPoint, _ along: CGVector) -> [[UInt8]] {
        let scale = CGFloat(image.cgImage?.width ?? 1) / app.frame.width
        let origin = CGPoint(x: (floor(start.x * scale) + 0.5) / scale, y: (floor(start.y * scale) + 0.5) / scale)
        return (0..<Int(5 * scale)).map { step in
            let offset = CGFloat(step) / scale
            return color(image, at: CGPoint(x: origin.x + along.dx * offset, y: origin.y + along.dy * offset))
        }
    }

    private func misfit(_ expected: [[UInt8]], _ actual: [[UInt8]]) -> Int {
        (-3...3).map { shift in
            (3..<(expected.count - 3)).map { index in
                zip(expected[index], actual[index + shift]).map { abs(Int($0) - Int($1)) }.max() ?? 0
            }.max() ?? 0
        }.min() ?? .max
    }

    private func color(_ image: UIImage, at point: CGPoint) -> [UInt8] {
        let sample = pixel(image, x: point.x / app.frame.width, y: point.y / app.frame.height)
        return [sample.red, sample.green, sample.blue]
    }

    func testTerminalEditMenuPasteDoesNotPrompt() throws {
        guard ProcessInfo.processInfo.environment["PS_TEST_PORT"] != nil else {
            throw XCTSkip("PS_TEST_PORT not set; edit menu paste test skipped")
        }
        openHost("localbox")
        let terminal = app.textViews["terminal.view"]
        XCTAssertTrue(terminal.waitForExistence(timeout: 10))
        terminal.tap()
        waitForShownKeyboard(terminal)
        // A single tap at the focused caret opens Paste without copying a prompt word.
        type("clear; PS1='$ ' /bin/sh -i\n", into: terminal)
        sleep(1)
        let path = "/tmp/psh-edit-paste-\(UUID().uuidString)"
        defer { HostFiles.remove(path) }
        withPasteboard { $0.string = "printf edit-paste > \(path)" }
        terminal.coordinate(withNormalizedOffset: CGVector(dx: 0.05, dy: 0.02)).tap()
        let paste = app.menuItems["Paste"].firstMatch
        XCTAssertTrue(paste.waitForExistence(timeout: 5))
        paste.tap()
        assertNoPastePrompt()
        app.buttons["terminal.enter"].tap()
        let pasted = NSPredicate { _, _ in
            HostFiles.text(path) == "edit-paste"
        }
        XCTAssertEqual(
            XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: pasted, object: nil)], timeout: 10), .completed)
    }

    private func assertNoPastePrompt() {
        let allow = XCUIApplication(bundleIdentifier: "com.apple.springboard").buttons["Allow Paste"]
        XCTAssertFalse(allow.waitForExistence(timeout: 2), "toolbar paste must not ask for paste permission")
    }

    private func openHost(_ name: String) {
        app.staticTexts[name].firstMatch.tap()
        let shellMode = app.buttons["Shells & tmux"].firstMatch
        if shellMode.waitForExistence(timeout: 3) { shellMode.tap() }
        dismissSessionPicker()
    }

    private func readPasteboardAllowingPaste() -> String {
        nonisolated(unsafe) var text = ""
        withPasteboard { _ in
            let read = expectation(description: "pasteboard read")
            DispatchQueue.global().async {
                text = UIPasteboard.general.string ?? ""
                read.fulfill()
            }
            let allow = XCUIApplication(bundleIdentifier: "com.apple.springboard").buttons["Allow Paste"]
            if allow.waitForExistence(timeout: 5) { allow.tap() }
            wait(for: [read], timeout: 10)
        }
        return text
    }

    /// A phone gives the pasteboard only to the app in front, and the test runner normally is not.
    private func withPasteboard(_ use: (UIPasteboard) -> Void) {
        #if targetEnvironment(simulator)
            use(.general)
        #else
            XCUIApplication(bundleIdentifier: Bundle.main.bundleIdentifier!).activate()
            use(.general)
            returnToApp()
        #endif
    }

    /// `activate` returns while iOS still slides the app in, so a tap lands on moving content.
    private func returnToApp() {
        app.activate()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10))
        sleep(1)
    }

    private func dismissSessionPicker() {
        let plainShell = app.buttons["Plain shell"].firstMatch
        if plainShell.waitForExistence(timeout: 5) {
            plainShell.tap()
        }
    }

    private func addHost(named name: String, port: String, user: String) {
        app.buttons["plus"].firstMatch.tap()
        let sshHostItem = app.buttons["SSH Host"].firstMatch
        XCTAssertTrue(sshHostItem.waitForExistence(timeout: 5))
        sshHostItem.tap()
        let nameField = app.textFields["Name"]
        XCTAssertTrue(nameField.waitForExistence(timeout: 5))
        nameField.tap()
        nameField.typeText(name)
        app.textFields["Hostname"].tap()
        app.textFields["Hostname"].typeText("127.0.0.1")
        let portField = app.textFields["Port"]
        portField.tap()
        portField.press(forDuration: 1.0)
        if app.menuItems["Select All"].waitForExistence(timeout: 2) {
            app.menuItems["Select All"].tap()
        }
        portField.typeText(port)
        app.textFields["Username"].tap()
        app.textFields["Username"].typeText(user)
        app.textFields["Group"].tap()
        app.textFields["Group"].typeText("lab")
        app.buttons["Save"].tap()
    }

    private func configFixture(
        hosts: [(id: String, name: String)], snippets: [(hostID: String, name: String, command: String)] = [],
        voice: [String: String] = [:]
    ) -> String {
        let hostsJSON = hosts.map { host in
            #"{"id":"\#(host.id)","name":"\#(host.name)","hostname":"127.0.0.1","port":22,"username":"test","keyTag":"pocketshell-device-key"}"#
        }.joined(separator: ",")
        let snippetsJSON = snippets.map { snippet in
            #"{"id":"\#(UUID().uuidString)","name":"\#(snippet.name)","command":"\#(snippet.command)","hostID":"\#(snippet.hostID)","runMode":"execAndShowOutput","sortOrder":0}"#
        }.joined(separator: ",")
        let now = Date().timeIntervalSinceReferenceDate
        let voiceJSON = voice.map { #""\#($0)":{"value":"\#($1)","updatedAt":\#(now)}"# }.joined(separator: ",")
        let json =
            #"{"version":1,"hosts":[\#(hostsJSON)],"vncHosts":[],"snippets":[\#(snippetsJSON)],"toolbarKeys":[],"knownHosts":{}"#
            + (voice.isEmpty ? "}" : #","voice":{"fields":{\#(voiceJSON)}}}"#)
        return Data(json.utf8).base64EncodedString()
    }

}
