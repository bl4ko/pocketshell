import HerdrKit
import Testing

@MainActor
struct HerdrCreationTests {
    private let created = #"{"result":{"root_pane":{"pane_id":"w2:p3"}}}"#

    @Test func opensThePaneBeforeWaitingForAgentReadiness() async {
        let draft = HerdrCreation(
            item: .tab(workspaceID: "w2"), label: " topic ", cwd: "/srv/code", branch: "", agentKind: "codex")
        var actions: [String] = []
        let result = await draft.run(
            session: "work",
            reserveAgentName: { kind in
                actions.append("reserve")
                return Herdr.agentName(kind: kind, taken: ["codex"])
            },
            exec: { command in
                actions.append(command)
                if actions.count == 1 { return created }
                return #"{"error":{"code":"agent_not_ready","message":"Waiting for trust."}}"#
            }, onCreated: { actions.append("open and refresh focus") })
        #expect(
            actions == [
                Herdr.createCommand(session: "work", item: draft.item, label: "topic", cwd: "/srv/code"),
                "open and refresh focus",
                "reserve",
                Herdr.startAgentCommand(session: "work", name: "codex-2", kind: "codex", paneID: "w2:p3"),
            ])
        #expect(result == .created(warning: nil))
    }

    @Test func setupFailureDoesNotOfferToCreateThePaneAgain() async {
        let draft = HerdrCreation(
            item: .split(paneID: "w2:p1", direction: .down), label: "logs", cwd: "/srv", branch: "", agentKind: "pi")
        var opened = 0
        let result = await draft.run(
            session: "work", reserveAgentName: { $0 },
            exec: { command in
                if command.contains("pane split") { return created }
                if command.contains("pane rename") { return #"{"error":{"code":"lost","message":"Name rejected"}}"# }
                return #"{"error":{"code":"timeout","message":"Timed out"}}"#
            }, onCreated: { opened += 1 })
        #expect(opened == 1)
        guard case .created(let warning) = result else {
            Issue.record("The new pane already exists")
            return
        }
        #expect(warning?.contains("Name rejected") == true)
        #expect(warning?.contains("Timed out") == true)
    }

    @Test func failedWorkspaceCreationKeepsTheDraftOpen() async {
        let draft = HerdrCreation(item: .workspace, label: "", cwd: "/missing", branch: "", agentKind: nil)
        let result = await draft.run(
            session: "work", reserveAgentName: { $0 },
            exec: { _ in #"{"error":{"code":"missing","message":"Folder not found"}}"# },
            onCreated: { Issue.record("No workspace was created") })
        #expect(result == .failed("Folder not found"))
    }

    @Test func worktreesRequireANonemptyBranch() async {
        let draft = HerdrCreation(
            item: .worktree(workspaceID: "w2"), label: "", cwd: nil, branch: "  \n", agentKind: nil)
        #expect(!draft.canCreate)
        let result = await draft.run(
            session: "work", reserveAgentName: { $0 },
            exec: { _ in
                Issue.record("Should not send a command for a blank branch")
                return nil
            }, onCreated: { Issue.record("No worktree was created") })
        #expect(result == .failed("Enter a branch name."))
    }
}
