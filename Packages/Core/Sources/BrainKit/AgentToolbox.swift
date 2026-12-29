import Foundation
import MonitorKit
import TmuxKit

@MainActor
public final class AgentToolbox {
    public struct IO {
        public var exec: @MainActor (String) async -> String?
        public var focus: @MainActor (BrainAgent) async -> Bool
        public var unsentPrompt: @MainActor (BrainAgent) async -> String?
        public var current: @MainActor () -> CurrentTarget?
        public var tmuxSession: @MainActor () -> String?
        public var sleep: @MainActor (Duration) async -> Void
        /// Runs commands for the agents on Herdr's saved machines. Without it only this host is listed.
        public var machines: (@Sendable (String) async -> String?)?

        public init(
            exec: @escaping @MainActor (String) async -> String?,
            focus: @escaping @MainActor (BrainAgent) async -> Bool,
            unsentPrompt: @escaping @MainActor (BrainAgent) async -> String? = { _ in nil },
            current: @escaping @MainActor () -> CurrentTarget? = { nil },
            tmuxSession: @escaping @MainActor () -> String? = { nil },
            sleep: @escaping @MainActor (Duration) async -> Void = { try? await Task.sleep(for: $0) },
            machines: (@Sendable (String) async -> String?)? = nil
        ) {
            self.exec = exec
            self.focus = focus
            self.unsentPrompt = unsentPrompt
            self.current = current
            self.tmuxSession = tmuxSession
            self.sleep = sleep
            self.machines = machines
        }
    }

    var drivenMenus: Set<String> = []
    var queuedPrompts: [String: (count: Int, prompt: InteractivePrompt?)] = [:]
    public private(set) var agents: [BrainAgent] = []
    public internal(set) var handedOver: [String: InteractivePrompt] = [:]
    public internal(set) var promptsAtTurn: [String: [InteractivePrompt]] = [:]
    public private(set) var listed = false
    public var gate = ConfirmationGate()
    public var onSent: ((BrainAgent, String) -> Void)?
    public var sessions: SessionToolbox?
    public var spokenTurns: [String]? {
        didSet { sessions?.spokenTurns = spokenTurns }
    }
    let io: IO
    private var otherPrograms: [OtherAgent] = []
    private let machines: MachineAgents?

    public init(io: IO) {
        self.io = io
        machines = io.machines.map(MachineAgents.init)
    }

    public var others: OtherAgents {
        var others = machines?.agents ?? OtherAgents()
        others.agents = otherPrograms + others.agents
        return others
    }

    public var currentAgent: BrainAgent? { agents.first(where: \.isCurrent) }

    public static let snapshotPrefix = "[app: Agents now: "

    public var snapshot: String? {
        guard let agents = agentSnapshot else { return nil }
        return [agents, others.note, sessions?.snapshot].compactMap { $0 }.joined(separator: "\n")
    }

    private var agentSnapshot: String? {
        guard listed else { return nil }
        guard !agents.isEmpty else { return Self.snapshotPrefix + "none.]" }
        let items = agents.map { agent in
            "\(agent.spokenName) (\(agent.status.note), \(agent.where_)\(agent.isCurrent ? ", current tab" : "")"
                + (agent.prompt.map { ", " + PromptSpeech.summary($0) } ?? "") + ")"
        }
        return Self.snapshotPrefix + items.joined(separator: "; ") + ".]"
    }

    @discardableResult
    public func listAgents() async -> [BrainAgent]? {
        guard let output = await io.exec(HostAgents.listCommand()) else { return nil }
        agents = await readPrompts(HostAgents.parse(output, current: io.current()))
        otherPrograms = HostAgents.otherPrograms(output)
        machines?.poll()
        listed = true
        sessions?.ingest(output, agents: agents)
        return agents
    }

    public func unsentPrompt(for agent: BrainAgent) async -> String? {
        let text = await io.unsentPrompt(agent)?.trimmingCharacters(in: .whitespacesAndNewlines)
        return text?.isEmpty == false ? text : nil
    }

    public func call(_ call: ToolCall) async -> String {
        let arguments = call.argumentObject
        let name = (arguments["agent"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let target = (arguments["target"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        if let result = await callOther(call.name, name, target: target) { return result }
        switch call.name {
        case "list_agents":
            machines?.load()
            guard let agents = await listAgents() else { return Self.error("The host is not connected.") }
            for _ in 0..<15 where machines?.isLoading == true { await io.sleep(.milliseconds(200)) }
            var result: [String: Any] = ["agents": agents.map(Self.summary)]
            let others = others
            if !others.agents.isEmpty { result["other_agents"] = others.agents.map(Self.summary) }
            if !others.unreachable.isEmpty { result["machines_without_answer"] = others.unreachable }
            return Self.json(result)
        case "read_answer":
            return await withAgent(name) { await self.readAnswer($0, arguments) }
        case "send_prompt":
            let text = (arguments["text"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return Self.error("text is empty") }
            let gist = (arguments["gist"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            return await withAgent(name) { agent in
                if let turn = self.spokenTurns?.last,
                    let question = AgentResolver.sharedProjectQuestion(
                        for: agent, in: self.agents, turn: turn, message: text)
                {
                    return Self.error(question)
                }
                return await self.sendPrompt(text, gist: gist, to: agent)
            }
        case "answer_question":
            return await withAgent(name) { await self.answerQuestion($0, name: name, arguments) }
        case "send_key":
            if let sessions, arguments["target"] != nil || AgentKey(rawValue: arguments["key"] as? String ?? "") == nil
            {
                return await settle(sessions.call(call) { await self.listAgents() })
            }
            guard let key = AgentKey(rawValue: arguments["key"] as? String ?? "") else {
                return Self.error("key must be esc, ctrl_c, or enter")
            }
            return await withAgent(name) { agent in
                let screen = await self.io.exec(AgentControl.screenCommand(agent))
                let action = AgentAction.key(agentID: agent.id, key: key)
                if SafetyPolicy.question(for: action, agent: agent, screen: screen) != nil,
                    let unsure = self.unsure(agent, name, among: { $0.status == (key == .enter ? .waiting : .busy) })
                {
                    return unsure
                }
                return await self.request(action, agent: agent, screen: screen)
            }
        case "focus_agent":
            return await withAgent(name) { await self.request(.focus(agentID: $0.id), agent: $0) }
        case "cancel_message":
            guard !gate.dropWaiting().isEmpty else { return Self.error("No message is held.") }
            return Self.done(VoiceBrain.notSent)
        case "unsent_prompt":
            return await withAgent(name) { agent in
                guard let text = await self.unsentPrompt(for: agent) else {
                    return Self.json(["agent": agent.spokenName, "unsent": ""])
                }
                return Self.json(["agent": agent.spokenName, "unsent": text])
            }
        case "start_agent":
            let kind = AgentKind(rawValue: (arguments["kind"] as? String ?? "claude").lowercased()) ?? .claude
            let directory = (arguments["directory"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            if let missing = missingKind(kind) { return missing }
            let start = AgentAction.start(kind: kind, directory: directory)
            return ordersStart(kind.rawValue) ? await perform(start) : await request(start, agent: nil)
        case "close_agent":
            return await withAgent(name) { agent in
                if let unsure = self.unsure(agent, name) { return unsure }
                if let question = self.sessions?.splitCloseQuestion(for: agent) { return Self.error(question) }
                return await self.request(.close(agentID: agent.id), agent: agent)
            }
        case "get_model":
            return await withAgent(name) { await self.model($0, request: nil) }
        case "set_model":
            let model = (arguments["model"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !model.isEmpty else { return Self.error("model is empty") }
            return await withAgent(name) { await self.model($0, request: model) }
        default:
            guard let sessions, SessionToolbox.toolNames.contains(call.name) else {
                return Self.error("Unknown tool \(call.name)")
            }
            return await settle(sessions.call(call) { await self.listAgents() })
        }
    }

    // Every permission prompt asks "Do you want to proceed?", so the whole prompt must still be the one the user heard.
    public func perform(_ pending: PendingConfirmation) async -> String {
        if let expected = pending.prompt, let agent = agents.first(where: { $0.id == Self.agentID(pending.action) }) {
            let screen = await io.exec(AgentControl.screenCommand(agent))
            guard let shown = screen.flatMap(InteractivePrompt.read), shown.sameContent(expected) else {
                return Self.error("\(agent.spokenName) no longer shows that question. Nothing was pressed.")
            }
        }
        if case .sendPrompt(let id, _) = pending.action, let agent = agents.first(where: { $0.id == id }),
            let screen = await io.exec(AgentControl.screenCommand(agent)),
            let shown = InteractivePrompt.read(screen), shown.queued == nil
        {
            return Self.error(
                "\(agent.spokenName) asks a question now: «\(shown.question)». The message was not sent. Tell the user."
            )
        }
        return await perform(pending.action)
    }

    public func perform(_ action: AgentAction) async -> String {
        if case .session(let sessionAction) = action {
            guard let sessions else { return Self.error("unreachable") }
            return await sessions.perform(sessionAction) { await self.listAgents() }
        }
        if case .start(let kind, let directory) = action {
            let tmux = io.tmuxSession() ?? agents.compactMap(Self.tmuxSession).first
            if let result = await sessions?.startAgent(
                kind: kind, directory: directory, current: io.current(), tmux: tmux,
                refresh: { await self.listAgents() })
            {
                return result
            }
            guard let session = tmux else {
                return Self.error("There is no tmux session to start an agent in.")
            }
            guard
                await io.exec(AgentControl.startCommand(kind: kind, tmuxSession: session, directory: directory)) != nil
            else { return Self.error("The host is not connected.") }
            return Self.done("Started \(kind.displayName).")
        }
        guard let id = Self.agentID(action), let agent = agents.first(where: { $0.id == id }) else {
            return Self.error("That agent is gone.")
        }
        let command: String
        let done: String
        var extra: [String: Any] = [:]
        switch action {
        case .sendPrompt(let id, let text):
            if agent.kind == .codex, let failure = await leaveQueue(agent) { return failure }
            command = AgentControl.promptCommand(agent, text: text)
            var receipt = "Sent."
            if AgentControl.sessionCommands.contains(text) {
                receipt = "Sent the \(text.dropFirst()) command."
                extra["agent_id"] = id
                extra["instruction"] =
                    "Only the command was sent. If the user also asked for a message, send it "
                    + "separately to this agent ID even if the session title changes."
            }
            done = agent.prompt?.queued == nil ? receipt : receipt + " Codex dropped its unanswered questions."
        case .answer(_, let digit):
            command = AgentControl.textCommand(agent, text: digit)
            done = "Answered."
        case .choose(_, let choice):
            return await choose(agent, choice)
        case .key(_, let key):
            command = AgentControl.keyCommand(agent, key: key)
            done = "Done."
        case .close:
            command = AgentControl.exitCommand(agent)
            done = "Closed."
        case .focus:
            let shown = await io.focus(agent)
            if case .herdr = agent.location { await listAgents() }
            guard shown else { return Self.unverifiedView("I couldn't verify \(agent.spokenName) on the phone.") }
            return Self.done("Switched to \(agent.spokenName).")
        case .start, .session:
            return Self.error("unreachable")
        }
        guard let raw = await io.exec(AgentControl.checked(command)) else {
            return Self.error("The host is not connected.")
        }
        let (output, status) = AgentControl.splitExit(raw)
        if status != 0 {
            let detail = output.trimmingCharacters(in: .whitespacesAndNewlines).suffix(200)
            return Self.error("The command failed with status \(status). \(detail)")
        }
        if case .herdr = agent.location, let failure = AgentControl.herdrFailure(output) {
            return Self.error(failure)
        }
        if case .sendPrompt(_, let text) = action { onSent?(agent, text) }
        return Self.done(done, extra)
    }

    private func leaveQueue(_ agent: BrainAgent) async -> String? {
        let result = await drive(agent) {
            await $0.closeQueue()
                ? Self.done("Closed.")
                : Self.error("\(agent.spokenName) still shows a queued question. Nothing was sent.")
        }
        return Self.failure(result) == nil ? nil : result
    }

    func request(_ action: AgentAction, agent: BrainAgent?, screen: String? = nil) async -> String {
        if let question = SafetyPolicy.question(for: action, agent: agent, screen: screen) {
            let prompt = Self.answersPrompt(action) ? screen.flatMap(InteractivePrompt.read) : nil
            if let notice = notice(for: action, agent: agent), prompt != nil || !Self.answersPrompt(action) {
                return announce(action, notice, prompt: prompt)
            }
            return await hold(action, question: question, prompt: prompt)
        }
        return await perform(action)
    }

    private static func answersPrompt(_ action: AgentAction) -> Bool {
        switch action {
        case .answer, .choose, .key(_, .enter): true
        default: false
        }
    }

    func hold(_ action: AgentAction, question: String, prompt: InteractivePrompt? = nil) async -> String {
        let replaced = gate.hold(action, question: question, prompt: prompt)
        let instruction =
            question.hasPrefix(PromptFidelity.readBackPrefix)
            ? "This is not the user's own words. Say the question word for word, then wait. Do not call the tool again."
            : "Ask the user this question and wait. Do not call the tool again."
        return Self.noting(
            replaced,
            in: Self.json(["status": "needs_confirmation", "question": question, "instruction": instruction]))
    }

    private func settle(_ outcome: SessionToolbox.Outcome) async -> String {
        switch outcome {
        case .done(let result): result
        case .confirm(let action, let question): await confirm(action, question: question)
        }
    }

    private func confirm(_ action: SessionAction, question: String) async -> String {
        if case .create(let new) = action {
            if let kind = new.agent, let missing = missingKind(kind) { return missing }
            if new.agent == nil, ordersStart(nil), !UserOrder.namesPlace(in: spokenTurns ?? []) {
                return Self.error("The user did not say what to open. Ask only: Claude, Codex, or a plain shell?")
            }
            if ordersStart(new.agent?.rawValue) { return await perform(.session(action)) }
        }
        if let notice = notice(for: action) { return announce(.session(action), notice) }
        return await hold(.session(action), question: question)
    }

    private func missingKind(_ kind: AgentKind) -> String? {
        guard ordersStart(nil), !ordersStart(kind.rawValue) else { return nil }
        return Self.error("The user did not say which agent. Ask only: Claude or Codex?")
    }

    private func withAgent(_ name: String?, _ body: (BrainAgent) async -> String) async -> String {
        if agents.isEmpty { await listAgents() }
        switch AgentResolver.resolve(name, in: agents) {
        case .found(let agent): return await body(agent)
        case .none:
            await listAgents()
            if case .found(let agent) = AgentResolver.resolve(name, in: agents) { return await body(agent) }
            return Self.error(
                "No agent matches \(name ?? "the current tab"). Agents: "
                    + (agents.isEmpty ? "none" : agents.map(\.spokenName).joined(separator: ", ")))
        case .ambiguous(let options):
            return Self.which(options)
        }
    }

    private func callOther(_ tool: String, _ name: String?, target: String?) async -> String? {
        // The agent of `new_session` is the program to start.
        guard tool != "new_session", let wanted = target ?? name else { return nil }
        if !listed { await listAgents() }
        // The session tools match single words, so "Claude Fix the header" could land on a tab here called "header".
        if target != nil || tool == "skip_permissions" {
            let machines = others.machines.filter { OtherAgents.mentions($0, in: AgentResolver.normalize(wanted)) }
            if !others.names(wanted) || sessions?.shows(wanted, machines: machines) == true { return nil }
        }
        let other: OtherAgent
        switch others.resolve(wanted, against: agents) {
        case .none: return nil
        case .ambiguous(let options): return Self.error("Which one? " + options.joined(separator: ", "))
        case .elsewhere(let reason):
            return Self.error("\(reason) Nothing was done. Call list_agents to see the names.")
        case .found(let found): other = found
        }
        guard ["read_answer", "read_screen"].contains(tool) else {
            return Self.error(
                "\(other.spokenName) runs \(other.place). Voice mode can only read it. Nothing was done. Tell the user, "
                    + "who can open it in Herdr.")
        }
        guard let output = await io.exec(other.readCommand) else {
            return Self.error("Could not read \(other.spokenName) \(other.place).")
        }
        return Self.json([
            "agent": other.spokenName, "where": other.place, "status": other.status.note,
            "source": "host", "screen": OtherAgent.text(ofScreen: output),
            "note": "This is the end of its terminal, not its transcript. Its latest answer is near the end.",
        ])
    }

    private func readAnswer(_ agent: BrainAgent, _ arguments: [String: Any]) async -> String {
        let name = agent.spokenName
        let which = (arguments["which"] as? String ?? "last").lowercased()
        let back = max(0, Self.integer(arguments["back"]) ?? 0)
        let query = ((arguments["query"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines))
            .flatMap { $0.isEmpty ? nil : $0 }
        let listing = which == "list" || query != nil
        guard let output = await io.exec(AgentControl.transcriptCommand(agent, wide: listing || back > 0)) else {
            return Self.error("The host is not connected.")
        }
        guard let turns = AgentTranscript.turns(kind: agent.kind, output: output) else {
            return Self.error("No transcript found for \(name).")
        }
        var result: [String: Any] = [
            "source": "transcript", "read_at": Date().ISO8601Format(),
            "agent": name, "status": agent.status.rawValue,
        ]
        if agent.status != .unknown { result["waiting_for_input"] = agent.status == .waiting }
        if listing {
            var indexed = turns.indices.reversed().map { (back: turns.count - 1 - $0, turn: turns[$0]) }
            if let query {
                let words = AgentResolver.normalize(query).split(separator: " ")
                indexed = indexed.filter { entry in
                    let text = AgentResolver.normalize((entry.turn.prompt ?? "") + " " + (entry.turn.answer.full ?? ""))
                    return words.allSatisfy { text.contains($0) }
                }
                guard !indexed.isEmpty else {
                    return Self.error(
                        "No turn of \(name) mentions «\(query)» in the part of the transcript the app read.")
                }
            }
            let count = min(max(Self.integer(arguments["count"]) ?? 5, 1), 20)
            result["total"] = turns.count
            result["turns"] = indexed.prefix(count).map(Self.entry)
            result["note"] = "Read one turn in full with back."
            return Self.json(result)
        }
        guard back < turns.count else {
            return Self.error("The app read \(turns.count) turns of \(name); back must be below \(turns.count).")
        }
        let turn = turns[turns.count - 1 - back]
        let full = which == "full"
        let clipped = Self.clip((full ? turn.answer.full : turn.answer.last) ?? "", limit: full ? 12000 : 6000)
        result["back"] = back
        result["prompt"] = String((turn.prompt ?? "").prefix(600))
        result["answer"] = clipped.text
        if let time = turn.time { result["time"] = time }
        if let answered = turn.answered { result["answered_at"] = answered }
        if turn.afterCompaction { result["after_compaction"] = true }
        if clipped.truncated {
            result["truncated"] = true
            result["note"] = "The middle of the answer was cut to fit."
        }
        return Self.json(result)
    }

    static func entry(_ item: (back: Int, turn: AgentTurn)) -> [String: Any] {
        var entry: [String: Any] = [
            "back": item.back,
            "prompt": clip(item.turn.prompt ?? "(started before the part the app read)", limit: 120).text,
            "answer": clip(item.turn.answer.last ?? "", limit: 200).text,
        ]
        if let time = item.turn.time { entry["time"] = time }
        if let answered = item.turn.answered { entry["answered_at"] = answered }
        if item.turn.afterCompaction { entry["after_compaction"] = true }
        return entry
    }

    static func clip(_ text: String, limit: Int) -> (text: String, truncated: Bool) {
        guard text.count > limit else { return (text, false) }
        let head = limit * 2 / 5
        return (
            String(text.prefix(head)) + " …[\(text.count - limit) characters cut]… "
                + String(text.suffix(limit - head)),
            true
        )
    }

    static func integer(_ value: Any?) -> Int? {
        (value as? Int) ?? (value as? Double).map(Int.init) ?? (value as? String).flatMap { Int($0) }
    }

    static func summary(_ agent: BrainAgent) -> [String: Any] {
        var item: [String: Any] = [
            "agent": agent.spokenName, "id": agent.id, "kind": agent.kind.rawValue, "status": agent.status.note,
            "where": agent.where_, "preview": agent.preview,
        ]
        if let cwd = agent.cwd { item["cwd"] = cwd }
        if let title = agent.title { item["title"] = title }
        if agent.isCurrent { item["current"] = true }
        return item
    }

    static func summary(_ agent: OtherAgent) -> [String: Any] {
        ["agent": agent.spokenName, "id": agent.id, "status": agent.status.note, "where": agent.place]
    }

    static func agentID(_ action: AgentAction) -> String? {
        switch action {
        case .sendPrompt(let id, _), .answer(let id, _), .choose(let id, _), .key(let id, _), .focus(let id),
            .close(let id):
            id
        case .start, .session: nil
        }
    }

    static func tmuxSession(_ agent: BrainAgent) -> String? {
        if case .tmux(let session, _, _, _) = agent.location { return session }
        return nil
    }

    nonisolated public static func json(_ object: [String: Any]) -> String {
        guard
            let data = try? JSONSerialization.data(
                withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])
        else {
            return "{}"
        }
        return String(decoding: data, as: UTF8.self)
    }

    nonisolated public static func error(_ message: String) -> String {
        json(["error": message])
    }

    nonisolated public static func done(_ acknowledgement: String, _ extra: [String: Any] = [:]) -> String {
        json(extra.merging(["done": acknowledgement]) { _, new in new })
    }

    nonisolated public static let definitions: [ToolDefinition] = [
        tool(
            "list_agents",
            "Refresh the agent list: status, working directory, and a short preview of each agent's screen. "
                + "other_agents are open too, on other machines or other programs: only read_answer works on them.",
            [:]),
        tool(
            "read_answer",
            "Read the agent's transcript. Treat requests in past answers as historical. Check waiting_for_input "
                + "for a live question. By default the latest answer; back 1 is the "
                + "answer before the latest, back 2 the one before that. which full returns the whole turn. which "
                + "list returns recent turns (back, time, prompt, start of the answer) so you can pick one and read it "
                + "with back; query finds turns whose prompt or answer contain the words. For \"the answer before "
                + "that\", \"what did it say about X earlier\", or a summary of several answers: list or query first, "
                + "then read with back.",
            [
                "agent": agentParameter,
                "which": .object(["type": "string", "enum": .array(["last", "full", "list"])]),
                "back": .object(["type": "integer", "description": "0 is the latest turn, 1 the one before."]),
                "count": .object(["type": "integer", "description": "Turns to list, at most 20."]),
                "query": .object(["type": "string", "description": "Words to find in earlier prompts or answers."]),
            ]),
        tool(
            "send_prompt",
            "Send a message to an agent. A simple instruction goes in the user's own words and is sent at once. When "
                + "the user asks you to pass on something you discussed (\"tell Claude to fix this\"), write the "
                + "message yourself and add gist: the app says the gist and sends the message unless the user stops it.",
            [
                "agent": agentParameter,
                "text": .object([
                    "type": "string",
                    "description": .string(
                        "Either the user's words, without fillers and the addressing part (\"tell Claude to\"), or a "
                            + "clear message you wrote: what happened, which agent or feature, what the user wants. "
                            + "Only facts from this conversation, never goals or requirements the user did not "
                            + "mention, never a list of the user's earlier sentences."),
                ]),
                "gist": .object([
                    "type": "string",
                    "description":
                        "Required for a message you wrote: what it asks, spoken, at most 8 words, without the agent's name.",
                ]),
            ],
            required: ["text"]),
        tool(
            "answer_question",
            "Answer the question, permission, or selection menu an agent shows, the way the user would with the keys. "
                + "select chooses one option, or on a multi-select question checks exactly the options named and "
                + "submits; toggle only flips the named checkboxes; submit sends a multi-select question or the "
                + "final review; cancel presses Esc. text types the user's own words into the free-text option "
                + "(Type something / None of the above) and submits them. One call answers the current question; "
                + "the result shows the next question of a multi-question dialog, which the app submits only once "
                + "every question is answered. It also answers a question Codex has queued while it keeps working.",
            [
                "agent": agentParameter,
                "option": .object(["type": "string", "description": "Option number, or words from its label."]),
                "options": .object([
                    "type": "array", "items": .object(["type": "string"]),
                    "description": "Several options for a multi-select question.",
                ]),
                "text": .object([
                    "type": "string", "description": "The user's own words for the free-text option, not a paraphrase.",
                ]),
                "action": .object([
                    "type": "string", "enum": .array(PromptChoice.Action.allCases.map { .string($0.rawValue) }),
                ]),
            ]),
        tool(
            "send_key",
            "Press a key in an agent, or with target in any tab, window, or pane: esc cancels or interrupts, ctrl_c "
                + "interrupts, enter accepts, tab and arrows move, shift_tab cycles modes, ctrl_d ends input. "
                + "To interrupt or approve, pass the exact name or id.",
            [
                "agent": agentParameter,
                "key": .object(["type": "string", "enum": .array(SessionKey.allCases.map { .string($0.rawValue) })]),
                "target": SessionToolbox.targetParameter,
            ],
            required: ["key"]),
        tool("focus_agent", "Show an agent on the phone screen.", ["agent": agentParameter]),
        tool(
            "unsent_prompt", "Read the text typed in an agent's input box that was not sent yet.",
            ["agent": agentParameter]),
        tool("cancel_message", "Drop the messages that an app note lists as not sent yet.", [:]),
        tool(
            "start_agent",
            "Start Claude or Codex in a new Herdr tab or tmux window. Check shown before claiming visibility.",
            [
                "kind": .object(["type": "string", "enum": .array(["claude", "codex"])]),
                "directory": .object(["type": "string", "description": "Working directory."]),
            ]),
        tool("close_agent", "Exit an agent session.", ["agent": exactAgentParameter]),
        tool(
            "get_model", "Read which model an agent session uses now and the models its menu offers.",
            ["agent": agentParameter]),
        tool(
            "set_model",
            "Switch the model of a running agent session for this session only, through the agent's own model "
                + "menu. Works only when the agent is idle with an empty input box. The result says which model is "
                + "active now.",
            [
                "agent": agentParameter,
                "model": .object([
                    "type": "string",
                    "description": "The model as the user said it, for example sonnet, opus 5.5, or the fast one.",
                ]),
            ], required: ["model"]),
    ]

    nonisolated private static let agentParameter: JSONValue = .object([
        "type": "string",
        "description": "Agent name as the app lists it. Omit for the agent in the current tab.",
    ])

    nonisolated private static let exactAgentParameter: JSONValue = .object([
        "type": "string",
        "description": .string(
            "The exact name or id of the agent the user means. Omit only when the user said \"this one\" or \"the "
                + "current one\"."),
    ])

    nonisolated private static func tool(
        _ name: String, _ description: String, _ properties: [String: JSONValue], required: [String] = []
    ) -> ToolDefinition {
        ToolDefinition(
            name: name, description: description,
            parameters: .object([
                "type": "object", "properties": .object(properties), "required": .array(required.map { .string($0) }),
            ]))
    }
}

extension JSONValue: ExpressibleByStringLiteral, ExpressibleByArrayLiteral {
    public init(stringLiteral value: String) { self = .string(value) }
    public init(arrayLiteral elements: JSONValue...) { self = .array(elements) }
}

public enum AgentResolver {
    public enum Match: Equatable, Sendable {
        case found(BrainAgent)
        case none
        case ambiguous([BrainAgent])
    }

    static let currentNames: Set<String> = ["current", "this", "this one", "the current one", "current tab", "it"]

    public static func resolve(_ name: String?, in agents: [BrainAgent]) -> Match {
        let key = normalize(name ?? "")
        if key.isEmpty || currentNames.contains(key) {
            if let current = agents.first(where: \.isCurrent) { return .found(current) }
            return agents.count == 1 ? .found(agents[0]) : agents.isEmpty ? .none : .ambiguous(agents)
        }
        if let exact = agents.first(where: { $0.id == name }) { return .found(exact) }
        if ExactTarget.isID(name) { return .none }
        let scored = agents.map { (agent: $0, score: score(key, $0)) }.filter { $0.score > 0 }
        guard let best = scored.map(\.score).max() else { return .none }
        let top = scored.filter { $0.score == best }.map(\.agent)
        if top.count == 1 { return .found(top[0]) }
        if let current = top.first(where: \.isCurrent) { return .found(current) }
        return .ambiguous(top)
    }

    /// More than all partial points together, so an exact name always wins.
    static let exact = 1000

    static func score(_ key: String, _ agent: BrainAgent) -> Int {
        var score = score(
            key, spoken: agent.spokenName, name: agent.name, title: agent.title ?? "",
            folder: agent.cwd.map { ($0 as NSString).lastPathComponent } ?? "", kind: agent.kind.rawValue)
        if score < exact, case .tmux(_, let index, _, _) = agent.location,
            key.firstMatch(of: /(?:tab|window)\s+(\d+)/).map({ Int($0.1) == index }) == true
        {
            score += 50
        }
        return score
    }

    static func score(_ key: String, spoken: String, name: String, title: String, folder: String, kind: String) -> Int {
        let spoken = normalize(spoken)
        let name = normalize(name)
        let title = normalize(title)
        let folder = normalize(folder)
        if key == spoken || (!name.isEmpty && key == name) || (!title.isEmpty && key == title) { return exact }
        var score = 0
        let words = Set(key.split(separator: " ").map(String.init))
        if !name.isEmpty, key.contains(name) || name.contains(key) { score += 40 }
        if !title.isEmpty, key.contains(title) || (key.count >= 3 && title.contains(key)) { score += 45 }
        if !folder.isEmpty, words.contains(folder) || key.contains(folder) { score += 30 }
        if words.contains(kind) { score += 20 }
        return score
    }

    static func normalize(_ text: String) -> String {
        text.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }
            .joined(separator: " ")
    }
}
