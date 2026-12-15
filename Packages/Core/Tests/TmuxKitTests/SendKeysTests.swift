import Testing

@testable import TmuxKit

@Test func sendKeysTypesLiteralText() {
    let cmd = Tmux.sendKeysCommand(session: "claude", windowIndex: 2, text: "y", pressEnter: false)
    #expect(cmd == "PATH=\"$PATH:/opt/homebrew/bin:/usr/local/bin\" tmux send-keys -t 'claude:2' -l -- 'y'")
}

@Test func sendKeysWithEnterAppendsEnterKey() {
    let cmd = Tmux.sendKeysCommand(session: "claude", windowIndex: 0, text: "proceed", pressEnter: true)
    #expect(
        cmd
            == "PATH=\"$PATH:/opt/homebrew/bin:/usr/local/bin\" tmux send-keys -t 'claude:0' -l -- 'proceed' \\; send-keys -t 'claude:0' Enter"
    )
}

@Test func sendKeysEscapesSingleQuotes() {
    let cmd = Tmux.sendKeysCommand(session: "a'b", windowIndex: 1, text: "it's", pressEnter: false)
    #expect(cmd.contains("'a'\\''b:1'"))
    #expect(cmd.contains("-l -- 'it'\\''s'"))
}

@Test func sendKeysTreatsDashLeadingTextAsLiteral() {
    let cmd = Tmux.sendKeysCommand(target: "claude:1", text: "-f", pressEnter: false)
    #expect(cmd.hasSuffix("send-keys -t 'claude:1' -l -- '-f'"))
}

@Test func sendKeysShellQuotesMetacharactersInRawTarget() {
    let cmd = Tmux.sendKeysCommand(target: "$(id);echo:0", text: "\u{1b}", pressEnter: true)
    #expect(cmd.contains("-t '$(id);echo:0' -l --"))
    #expect(cmd.hasSuffix("send-keys -t '$(id);echo:0' Enter"))
}

@Test func panePIDCommandTargetsTheClone() {
    #expect(
        Tmux.panePIDCommand(target: "work-psh-1234abcd")
            == "PATH=\"$PATH:/opt/homebrew/bin:/usr/local/bin\" tmux display-message -p -t 'work-psh-1234abcd' '#{pane_pid}'"
    )
}
