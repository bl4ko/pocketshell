import Testing

@testable import TerminalUI

struct ArrowPromptTests {
    @Test func recognizesClaudeAndCodexSelectionFooters() {
        for footer in [
            "Enter to select · ↑/↓ to navigate · Esc to cancel",
            "enter to submit answer | ←/→ to navigate questions",
            "Use arrow keys to navigate. Enter to confirm.",
            "↑↓ to select, Enter to select",
        ] {
            var prompt = ArrowPrompt()
            #expect(prompt.update(lines: ["› 1. Mitigate", "  2. Upgrade", footer]) == true)
        }
    }

    @Test func supportsHerdrSidebarAndWrappedFooter() {
        var prompt = ArrowPrompt()
        #expect(
            prompt.update(lines: [
                "github │ › 1. Mitigate, keep Pis (Recommended)",
                "       │   2. Buy 16 GB boards",
                "       │ Enter to select · ↑/↓ to navigate",
                "       │ · Esc to cancel",
                "       └─────────────────────────",
                "         infrastructure",
            ]) == true)
    }

    @Test func ignoresNormalOutputAndOldScrollbackInstructions() {
        var prompt = ArrowPrompt()
        #expect(prompt.update(lines: ["1. Run tests", "2. Build", "$ "]) == nil)
        #expect(prompt.update(lines: ["↑/↓ to navigate", "$ "]) == nil)
        #expect(prompt.update(lines: ["Enter to select", "$ "]) == nil)
        #expect(
            prompt.update(lines: ["Enter to select · ↑/↓ to navigate"] + Array(repeating: "output", count: 6)) == nil)
    }

    @Test func emitsOnlyPromptTransitions() {
        var prompt = ArrowPrompt()
        let now = ContinuousClock.now
        let lines = ["Enter to select · ↑/↓ to navigate · Esc to cancel"]
        #expect(prompt.update(lines: lines) == true)
        #expect(prompt.update(lines: lines) == nil)
        #expect(prompt.update(lines: ["Done", "$ "], at: now) == nil)
        #expect(prompt.needsRecheck)
        #expect(prompt.update(lines: ["Done", "$ "], at: now.advanced(by: .milliseconds(500))) == false)
        #expect(!prompt.needsRecheck)
        #expect(prompt.update(lines: ["Done", "$ "], at: now.advanced(by: .seconds(1))) == nil)
        #expect(prompt.update(lines: lines) == true)
    }

    @Test func keepsPromptWhenThePanelGrowsTheTerminalBelowIt() {
        var prompt = ArrowPrompt()
        let now = ContinuousClock.now
        let screen = [
            "github │ 4. we have migrated to bgo fully these legacy",
            "slo    │    gatl",
            "       │ 5. Chat about this",
            "       │",
            "       │ Enter to select · Tab/Arrow keys to navigate ·",
            "       │ ctrl+g to edit in Nvim · Esc to cancel",
        ]
        #expect(prompt.update(lines: screen, at: now) == true)
        let grown = screen + ["slo · 1", "preudarna-wobbly-qui…", "github · travel", "", ""]
        #expect(prompt.update(lines: grown, at: now.advanced(by: .milliseconds(150))) == nil)
        #expect(prompt.update(lines: grown, at: now.advanced(by: .seconds(1))) == nil)
        #expect(!prompt.needsRecheck)
        #expect(
            prompt.update(lines: ["$ "] + Array(repeating: "", count: 10), at: now.advanced(by: .seconds(2))) == nil)
        #expect(prompt.update(lines: [], at: now.advanced(by: .seconds(3))) == false)
    }

    @Test func ignoresFooterGapsDuringResizeAndRepaint() {
        var prompt = ArrowPrompt()
        let now = ContinuousClock.now
        let lines = ["Enter to select · ↑/↓ to navigate · Esc to cancel"]
        #expect(prompt.update(lines: lines, at: now) == true)
        #expect(prompt.update(lines: [], at: now.advanced(by: .milliseconds(100))) == nil)
        #expect(prompt.update(lines: [], at: now.advanced(by: .milliseconds(250))) == nil)
        #expect(prompt.update(lines: lines, at: now.advanced(by: .milliseconds(400))) == nil)
        #expect(!prompt.needsRecheck)
        #expect(prompt.update(lines: [], at: now.advanced(by: .milliseconds(500))) == nil)
        #expect(prompt.update(lines: [], at: now.advanced(by: .seconds(1))) == false)
    }

    @Test func detectsOtherTUISelectionPromptsFromStructureAndHints() {
        let screens: [[String]] = [
            [
                "? Choose a branch: [Use arrows to move, type to filter]",
                "> main",
                "  develop",
                "  release",
            ],
            [
                "◆  Select a framework",
                "│  ● Vanilla",
                "│  ○ Vue",
                "│  ○ React",
                "└  Enter to confirm",
            ],
            [
                "> Small",
                "  Medium",
                "  Large",
                "",
                "↑/↓ up/down • enter submit",
            ],
            [
                "The branch is ready. What next?",
                "❯ 1. Push to origin and open a PR",
                "  2. Keep it local",
                "Enter to select · Esc to cancel",
            ],
            [
                "❯ 1. alpha │ src",
                "  2. beta │ lib",
                "Enter to select",
            ],
            [
                "↑/↓ move · ↵ select"
            ],
        ]
        for screen in screens {
            var prompt = ArrowPrompt()
            #expect(prompt.update(lines: screen) == true)
        }
    }

    @Test func ignoresShellPromptsDiffsAndScrolledAwayStructuredPrompts() {
        let screens: [[String]] = [
            [
                "❯ git status",
                "  modified: ArrowPrompt.swift",
                "Please enter your password:",
            ],
            [
                "❯ git status",
                "  modified: ArrowPrompt.swift",
                "Press Enter to continue",
            ],
            [
                "$ echo /tmp/j/key",
                "Press Enter to continue",
            ],
            [
                "+ Use arrow keys for navigation",
                "- Press enter to continue",
            ],
            [
                "❯ please change the menu so that",
                "  pressing j/k moves the highlight and",
                "  the footer updates",
            ],
            [
                "+ Use arrows to move the cursor."
            ],
            [
                "❯ Please make the TUI use arrows to move between rows"
            ],
            [
                "use the",
                "arrows to navigate between items.",
                "❯ ",
            ],
            [
                "[x] Install dependencies",
                "[ ] Write tests",
                "[ ] Support arrow keys in search",
            ],
            [
                "❯ 1. fix the panel",
                "  2. update tests",
                "  3. make the up/down keys work",
                "  and check the arrow keys still work",
            ],
            [
                "? Choose a branch: [Use arrows to move]",
                "> main",
                "  develop",
            ] + Array(repeating: "output", count: 6),
            [
                "Enter to",
                "select · ↑/↓ to navigate",
            ] + Array(repeating: "output", count: 6),
        ]
        for screen in screens {
            var prompt = ArrowPrompt()
            #expect(prompt.update(lines: screen) == nil)
        }
    }

    @Test func keepsStructuredPromptWhenPanelGrowsTerminalBelowIt() {
        var prompt = ArrowPrompt()
        let now = ContinuousClock.now
        let screen = [
            "◆  Select a framework",
            "│  ● Vanilla",
            "│  ○ Vue",
            "└  Enter to confirm",
        ]
        #expect(prompt.update(lines: screen, at: now) == true)
        let grown = screen + Array(repeating: "", count: 8)
        #expect(prompt.update(lines: grown, at: now.advanced(by: .seconds(1))) == nil)
        #expect(!prompt.needsRecheck)
    }
}
