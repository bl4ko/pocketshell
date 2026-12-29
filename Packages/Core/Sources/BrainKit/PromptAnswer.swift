import Foundation
import MonitorKit
import TmuxKit
import os

extension AgentToolbox {
    func readPrompts(_ listed: [BrainAgent]) async -> [BrainAgent] {
        var agents = listed
        for agent in agents where agent.status != .waiting { queuedPrompts[agent.id] = nil }
        for index in agents.indices where agents[index].status == .waiting && agents[index].prompt == nil {
            if case .tmux = agents[index].location, agents[index].kind != .codex { continue }
            guard let screen = await io.exec(AgentControl.screenCommand(agents[index])) else { continue }
            agents[index].prompt = await prompt(of: agents[index], screen: screen)
        }
        return agents
    }

    private func prompt(of agent: BrainAgent, screen: String) async -> InteractivePrompt? {
        if let shown = InteractivePrompt.read(screen) { return shown }
        guard let count = QueuedQuestions.collapsed(in: screen) else {
            queuedPrompts[agent.id] = nil
            return nil
        }
        if queuedPrompts[agent.id]?.count != count,
            let output = await io.exec(AgentControl.questionsCommand(agent))
        {
            queuedPrompts[agent.id] = (count, AgentTranscript.queuedQuestions(output, count: count)?.first)
        }
        return queuedPrompts[agent.id]?.prompt
    }

    public func answerPrompt(agentID: String, number: Int, expected: InteractivePrompt) async -> String {
        guard let agent = agents.first(where: { $0.id == agentID }) else { return Self.error("That agent is gone.") }
        if expected.queued != nil {
            guard let option = expected.options.first(where: { $0.number == number }) else {
                return Self.error("That option is gone.")
            }
            if option.freeText { return Self.error("Say your own answer for \(agent.spokenName).") }
            let choice = PromptChoice(
                action: .select, numbers: [number], labels: [option.label], question: expected.question)
            let result = await perform(.choose(agentID: agentID, choice: choice))
            handedOver[agentID] = nil
            return result
        }
        guard let screen = await io.exec(AgentControl.screenCommand(agent)) else {
            return Self.error("The host is not connected.")
        }
        guard let current = InteractivePrompt.read(screen), current.asks(expected.question),
            current.sameLabels(expected),
            current.options.contains(where: { $0.number == number })
        else { return Self.error("\(agent.spokenName) no longer asks that question.") }
        return await perform(.answer(agentID: agentID, digit: String(number)))
    }

    func answerQuestion(_ agent: BrainAgent, name asked: String?, _ arguments: [String: Any]) async -> String {
        let name = agent.spokenName
        guard let screen = await io.exec(AgentControl.screenCommand(agent)) else {
            return Self.error("The host is not connected.")
        }
        let parsed = await prompt(of: agent, screen: screen)
        if parsed == nil, QueuedQuestions.collapsed(in: screen) != nil { return await showQueued(agent) }
        if parsed == nil, AgentStatus.classify(screen) == .busy {
            return Self.error("\(name) is working and shows no question. Nothing was pressed.")
        }
        guard var action = PromptChoice.Action(rawValue: (arguments["action"] as? String ?? "select").lowercased())
        else { return Self.error("action must be select, toggle, submit, or cancel") }
        var requests = (arguments["options"] as? [Any])?.map { "\($0)" } ?? []
        if let option = arguments["option"], !(option is NSNull) { requests.insert("\(option)", at: 0) }
        requests = requests.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        let text = ((arguments["text"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines))
            .flatMap { $0.isEmpty ? nil : $0 }
        guard let prompt = parsed else {
            guard action == .select, text == nil, requests.count == 1, AgentStatus.classify(screen) == .waiting,
                let digit = AgentControl.optionDigit(requests[0], screen: screen)
            else { return Self.error("\(name) shows no question or menu the app can read. Nothing was pressed.") }
            let answer = AgentAction.answer(agentID: agent.id, digit: digit)
            if SafetyPolicy.question(for: answer, agent: agent, screen: screen) != nil,
                let unsure = unsure(agent, asked, among: { $0.status == .waiting })
            {
                return unsure
            }
            return await request(answer, agent: agent, screen: screen)
        }
        var options = prompt.options
        if [.select, .toggle].contains(action), prompt.moreAbove || prompt.moreBelow,
            text != nil || requests.contains(where: { PromptMatch.resolve($0, in: options) == .none })
        {
            let menu = MenuDriver(
                agent: agent, exec: io.exec, sleep: io.sleep, parse: InteractivePrompt.read,
                same: { $0.sameQuestion($1) })
            let (items, _) = await menu.collect(prompt)
            options = items + prompt.options.filter(\.isChat)
        }
        var targets: [InteractivePrompt.Option] = []
        for request in requests {
            switch PromptMatch.resolve(request, in: options) {
            case .found(let option): targets.append(option)
            case .none:
                return Self.error(
                    "No option matches «\(request)». Nothing was pressed. Options: "
                        + options.map { "\($0.number) \($0.label)" }.joined(separator: "; "))
            case .ambiguous(let matches):
                return Self.error(
                    "More than one option matches «\(request)»: " + matches.map(\.label).joined(separator: "; ")
                        + ". Nothing was pressed. Ask the user which one.")
            }
        }
        let textRow =
            options.last(where: { $0.isTypeSomething && !$0.isChat })?.number
            ?? (prompt.isMultiSelect ? prompt.items.last?.number : nil)
        if text != nil {
            guard let textRow else { return Self.error("This question has no free-text option. Nothing was pressed.") }
            targets.removeAll { $0.number == textRow }
        } else if targets.contains(where: { $0.isTypeSomething || $0.number == textRow }) {
            return Self.error("Pass the user's own words in text to type a free-text answer.")
        }
        if action == .select, prompt.isReview || prompt.isSubmitConfirmation,
            targets.map(\.label) == ["Submit answers"] || targets.map(\.label) == ["Proceed"]
        {
            action = .submit
        }
        switch action {
        case .select where prompt.isMultiSelect:
            if targets.isEmpty, text == nil { return Self.error("Name the options to check.") }
        case .select:
            guard targets.count + (text == nil ? 0 : 1) == 1 else {
                return Self.error("This question takes exactly one answer. Nothing was pressed.")
            }
        case .toggle:
            guard prompt.isMultiSelect, !targets.isEmpty else {
                return Self.error("toggle works only on the checkboxes of a multi-select question.")
            }
        case .submit, .cancel:
            break
        }
        let choice = PromptChoice(
            action: action, numbers: targets.map(\.number), labels: targets.map(\.label), text: text,
            textRow: textRow, question: prompt.question)
        let held = AgentAction.choose(agentID: agent.id, choice: choice)
        let approval = prompt.queued == nil && SafetyPolicy.isApprovalPrompt(screen)
        let grants = action == .select && SafetyPolicy.grants(choice, prompt: prompt, approval: approval)
        if grants, let unsure = unsure(agent, asked, among: { $0.status == .waiting }) { return unsure }
        if let text, let turns = spokenTurns, !PromptFidelity.isVerbatim(text, turns: turns) {
            return await hold(held, question: PromptFidelity.readBack(text, agent: name))
        }
        if userChose(choice, prompt: prompt, options: options, agent: agent) {
            guard grants else { return await perform(held) }
            let picked = (choice.labels + [choice.text].compactMap { $0 }).map { "«\($0)»" }.joined(separator: " and ")
            let effect = choice.labels.compactMap(SafetyPolicy.effect).first.map { " " + $0 } ?? ""
            return announce(
                held, "Choosing \(picked) for \(name).\(effect)", prompt: prompt.queued == nil ? prompt : nil)
        }
        return await request(held, agent: agent, screen: prompt.queued == nil ? screen : nil)
    }

    // A barge-in cancels the turn, and a cancelled exec returns nil: the keys run in their own task so that no menu
    // stays open and takes the next prompt as its answer.
    func drive(_ agent: BrainAgent, _ body: @escaping @MainActor (PromptDriver) async -> String) async -> String {
        guard !Task.isCancelled, drivenMenus.insert(agent.id).inserted else {
            return Self.error("\(agent.spokenName) is still taking the last answer. Nothing was pressed.")
        }
        let stopped = OSAllocatedUnfairLock(initialState: false)
        let driver = PromptDriver(agent: agent, exec: io.exec, sleep: io.sleep) { stopped.withLock { $0 } }
        let keys = Task { await body(driver) }
        let result = await withTaskCancellationHandler {
            await keys.value
        } onCancel: {
            stopped.withLock { $0 = true }
        }
        drivenMenus.remove(agent.id)
        if Task.isCancelled { handedOver[agent.id] = nil }
        return result
    }

    private func showQueued(_ agent: BrainAgent) async -> String {
        await drive(agent) { await self.showQueued(agent, $0) }
    }

    private func showQueued(_ agent: BrainAgent, _ driver: PromptDriver) async -> String {
        guard let prompt = await driver.peekQueue() else {
            return Self.error("\(agent.spokenName) has a queued question the app cannot read. Nothing was answered.")
        }
        queuedPrompts[agent.id] = (prompt.queued?.total ?? 1, prompt)
        handedOver[agent.id] = prompt
        return Self.json([
            "status": "not_answered", "question": PromptSpeech.summary(prompt),
            "instruction": "Nothing was answered. Ask the user this question and wait for their answer.",
        ])
    }

    func choose(_ agent: BrainAgent, _ choice: PromptChoice) async -> String {
        await drive(agent) { await self.choose(agent, choice, $0) }
    }

    private func choose(_ agent: BrainAgent, _ choice: PromptChoice, _ driver: PromptDriver) async -> String {
        switch await driver.run(choice) {
        case .failure(let failure):
            queuedPrompts[agent.id] = nil
            return Self.error(failure.message)
        case .success(let outcome):
            handedOver[agent.id] = outcome.next
            queuedPrompts[agent.id] = outcome.next.flatMap { next in next.queued.map { ($0.total, next) } }
            var extra: [String: Any] = [:]
            if choice.action == .toggle { extra["checked"] = outcome.answered }
            if let next = outcome.next { extra["next"] = PromptSpeech.summary(next) }
            if !outcome.open.isEmpty { extra["unanswered"] = outcome.open }
            if let note = outcome.note { extra["note"] = note }
            let word =
                outcome.cancelled
                ? "Cancelled."
                : choice.action == .toggle ? "Done." : choice.action == .submit ? "Submitted." : "Answered."
            return Self.done(word, extra)
        }
    }

    public func noteUserTurn() {
        var seen: [String: [InteractivePrompt]] = [:]
        for agent in agents { if let prompt = agent.prompt { seen[agent.id, default: []].append(prompt) } }
        for (id, prompt) in handedOver { seen[id, default: []].append(prompt) }
        promptsAtTurn = seen
    }

    func userChose(
        _ choice: PromptChoice, prompt: InteractivePrompt, options: [InteractivePrompt.Option], agent: BrainAgent
    ) -> Bool {
        guard let turn = spokenTurns?.last,
            promptsAtTurn[agent.id]?.contains(where: { $0.sameContent(prompt) }) == true
        else { return false }
        let key = AgentResolver.normalize(turn)
        let others = agents.filter { $0.id != agent.id && promptsAtTurn[$0.id] != nil }
        if let rival = others.map({ AgentResolver.score(key, $0) }).max(), AgentResolver.score(key, agent) <= rival {
            return false
        }
        return ExplicitChoice.named(choice, by: turn, in: options)
    }

    nonisolated static func acknowledgement(_ result: String) -> String? {
        let object = try? JSONSerialization.jsonObject(with: Data(result.utf8)) as? [String: Any]
        return object?["done"] as? String
    }

    nonisolated public static func failure(_ result: String) -> String? {
        guard let data = result.data(using: .utf8),
            let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return nil }
        return object["error"] as? String
    }
}

extension InteractivePrompt {
    public func sameContent(_ other: InteractivePrompt) -> Bool {
        sameQuestion(other) && context == other.context && sameLabels(other)
    }
}

public enum ExplicitChoice {
    public static func named(
        _ choice: PromptChoice, by turn: String, in options: [InteractivePrompt.Option], plain: Bool = true
    ) -> Bool {
        let said = words(turn)
        guard !said.isEmpty, !delegates(said) else { return false }
        let picked = Set(choice.numbers)
        let typed = choice.text.map { PromptFidelity.isVerbatim($0, turns: [turn]) } ?? true
        switch choice.action {
        case .submit:
            return said.contains("submit")
        case .cancel, .toggle:
            return false
        case .select:
            guard typed else { return false }
            let named = numbers(said, in: options, plain: plain)
            let multi = options.contains { $0.checked != nil }
            if picked.isEmpty { return choice.text != nil }
            return multi ? picked.isSubset(of: named) : named == picked
        }
    }

    public static func numbers(_ said: [String], in options: [InteractivePrompt.Option], plain: Bool = true) -> Set<
        Int
    > {
        let rows = options.filter { !$0.isChat }
        var named = Set<Int>()
        for (index, word) in said.enumerated() {
            if let digit = Int(word), (1...9).contains(digit) { named.insert(digit) }
            if let digit = ordinals[word], !(word == "second" && index > 0 && ["one", "a"].contains(said[index - 1])) {
                named.insert(digit)
            }
            if word == "last", let last = rows.last(where: { !$0.freeText && !$0.isTypeSomething }) {
                named.insert(last.number)
            }
            if let digit = numberWords[word], index > 0, ["option", "number", "choice"].contains(said[index - 1]) {
                named.insert(digit)
            }
        }
        let core = said.filter { !fillers.contains($0) }
        if core.count == 1, let digit = numberWords[core[0]] { named.insert(digit) }
        let labels = rows.map { Set(words($0.label)).subtracting(stopwords) }
        for (index, option) in rows.enumerated() {
            let others = labels.indices.filter { $0 != index }.reduce(into: Set<String>()) { $0.formUnion(labels[$1]) }
            let distinct = labels[index].subtracting(others)
            if !distinct.isEmpty, distinct.intersection(said).count >= min(2, distinct.count) {
                named.insert(option.number)
            }
        }
        if let effect = SafetyPolicy.effect(
            of: said.joined(separator: " ").replacingOccurrences(of: "dont", with: "don't"))
        {
            let matching = rows.filter { SafetyPolicy.effect(of: $0.label) == effect }
            named.formUnion(matching.map(\.number))
        }
        guard named.isEmpty, plain else { return named }
        var phrase = " " + said.joined(separator: " ") + " "
        for effect in effectPhrases { phrase = phrase.replacingOccurrences(of: " \(effect) ", with: " ") }
        let bare = phrase.split(separator: " ").map(String.init)
        let yes = bare.contains(where: yesWords.contains)
        let no = bare.contains(where: noWords.contains)
        let choices = rows.filter { !$0.freeText && !$0.isTypeSomething }
        let plainYes = choices.filter { words($0.label).first == "yes" && SafetyPolicy.effect(of: $0.label) == nil }
        if yes, !no, plainYes.count == 1 { named.insert(plainYes[0].number) }
        if no, !bare.contains(where: ["yes", "yeah", "yep", "yup", "sure", "ok", "okay"].contains),
            let option = choices.first(where: { words($0.label).first == "no" })
        {
            named.insert(option.number)
        }
        return named
    }

    /// "the second one", "option 2", "3", or "the last one", and nothing else. "One second" is no row.
    static func position(_ said: [String], _ prompt: InteractivePrompt?) -> Int? {
        var said = said
        let pointed = said.first == "the"
        if pointed { said.removeFirst() }
        if let first = said.first, said.count > 1, ["option", "number"].contains(first) {
            said.removeFirst()
            return said.count == 1 ? Int(said[0]) ?? numberWords[said[0]] : nil
        }
        guard let word = said.first else { return nil }
        if said.count == 1, let row = Int(word) ?? numberWords[word] { return row }
        guard said.count == 1 ? pointed : said.count == 2 && ["one", "option"].contains(said[1]) else { return nil }
        guard word == "last" else { return ordinals[word] }
        return prompt?.options.last { !$0.isChat && !$0.freeText && !$0.isTypeSomething }?.number
    }

    static func words(_ text: String) -> [String] {
        text.lowercased().replacingOccurrences(of: "’", with: "'").replacing(/\[app:[^\]]*\]/, with: " ")
            .split { !$0.isLetter && !$0.isNumber && $0 != "'" }
            .map { $0.replacingOccurrences(of: "'", with: "") }
            .filter { !$0.isEmpty }
    }

    private static func delegates(_ said: [String]) -> Bool {
        let phrase = " " + said.joined(separator: " ") + " "
        return delegations.contains { phrase.contains(" \($0) ") }
    }

    private static let delegations = [
        "whatever", "whichever", "you think", "up to you", "your call", "you decide", "you choose", "you pick",
        "your choice", "handle it", "doesnt matter", "dont care", "either", "any of them", "best", "instead",
        "rather", "except", "but",
    ]

    private static let effectPhrases = [
        "dont ask again", "do not ask again", "dont ask me again", "always allow", "allow always", "auto mode",
        "auto accept", "accept edits", "bypass permissions", "bypass", "skip permissions", "full access",
    ]

    private static let yesWords: Set<String> = [
        "yes", "yeah", "yep", "yup", "sure", "ok", "okay", "allow", "approve", "approved", "proceed", "accept",
    ]
    private static let noWords: Set<String> = ["no", "nope", "deny", "reject", "decline", "dont", "not", "never"]

    private static let numberWords = [
        "one": 1, "two": 2, "three": 3, "four": 4, "five": 5, "six": 6, "seven": 7, "eight": 8, "nine": 9,
    ]
    private static let ordinals = [
        "first": 1, "second": 2, "third": 3, "fourth": 4, "fifth": 5, "sixth": 6, "seventh": 7, "eighth": 8,
        "ninth": 9, "1st": 1, "2nd": 2, "3rd": 3, "4th": 4, "5th": 5,
    ]
    private static let fillers: Set<String> = [
        "the", "option", "number", "choice", "please", "pick", "choose", "select", "take", "go", "with", "i", "want",
        "lets", "its", "it", "that", "say", "answer", "is",
    ]
    private static let stopwords: Set<String> = [
        "a", "an", "and", "or", "the", "to", "for", "of", "in", "on", "at", "this", "that", "it", "with", "from",
        "what",
        "do", "is", "be", "i", "you", "me", "my", "your", "its", "esc", "tab", "shift", "ctrl", "recommended",
        "claude", "codex",
    ]
}
