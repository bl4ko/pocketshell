import Foundation
import Testing

@testable import MonitorKit

private func screen(_ name: String) throws -> String {
    let url = try #require(Bundle.module.url(forResource: name, withExtension: "txt", subdirectory: "Fixtures"))
    return try String(contentsOf: url, encoding: .utf8)
}

private let title =
    "The nightly job only has read access to the archive. May I use the `deploy` role once to create the two missing "
    + "index files, without overwriting anything, and add a dedicated archive bucket?"
private let labels = [
    "Yes, only those two files and the archive bucket",
    "Keep the read-only role and prepare the change without applying it",
]

@Test func aQueuedCodexQuestionIsCountedOnlyWhenShiftLeftAnswersIt() throws {
    let queued = try screen("codex-queued.screen")
    #expect(QueuedQuestions.collapsed(in: queued) == 3)
    #expect(!QueuedQuestions.isOpen(in: queued))
    #expect(InteractivePrompt.read(queued) == nil)
    let aged = queued.replacingOccurrences(of: "? 3 questions", with: "? 1 question · 3s")
    #expect(QueuedQuestions.collapsed(in: aged) == 1)
    #expect(QueuedQuestions.collapsed(in: try screen("codex-queued-message.screen")) == nil)
    #expect(QueuedQuestions.collapsed(in: "? 1 question\n  ⇧← to answer") == nil)
    #expect(QueuedQuestions.collapsed(in: try screen("codex-question-169.screen")) == nil)
}

@Test func anOpenQueuedQuestionReadsLikeItsSessionFileEntry() throws {
    let open = try screen("codex-queued-open.screen")
    #expect(QueuedQuestions.isOpen(in: open))
    #expect(QueuedQuestions.collapsed(in: open) == nil)
    let prompt = try #require(InteractivePrompt.read(open))
    #expect(prompt.queued == .init(index: 1, total: 3))
    #expect(prompt.options.map(\.label) == labels + ["Other"])
    #expect(prompt.choices.map(\.label) == labels)
    #expect(prompt.options.last?.isTypeSomething == true)
    #expect(prompt.highlighted == 1)
    let filed = QueuedQuestions.prompt(title: title, options: labels, at: .init(index: 1, total: 3))
    #expect(prompt == filed)
    #expect(prompt.asks(title), "Codex drops the Markdown marks on screen")
}

@Test func aQueuedQuestionWithoutOptionsTakesText() throws {
    let empty = try screen("codex-queued-text.screen")
    let prompt = try #require(InteractivePrompt.read(empty))
    #expect(prompt.question == "What should the archive bucket be called?")
    #expect(prompt.queued == .init(index: 2, total: 3))
    #expect(prompt.choices.isEmpty && prompt.options.first?.isTypeSomething == true)
    let typed = try #require(
        InteractivePrompt.read(empty.replacingOccurrences(of: "Type your answer", with: "archive-2026")))
    #expect(typed.sameQuestion(prompt) && typed.options.map(\.label) == ["archive-2026"])
}
