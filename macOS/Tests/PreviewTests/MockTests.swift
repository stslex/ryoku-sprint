import XCTest

@testable import SprintPreview

final class MockTests: XCTestCase {
    @MainActor func testProgressDescribesTheUnfilteredSprintAndRealRows() throws {
        for scenario in [MockScenario.normal, .long] {
            for mode in ["thread", "merge", "separate"] {
                let board = MockBoard()
                board.scenario = scenario
                board.options["groupMode"] = mode
                let initial = Dashboard(board.snapshot())
                let total = (scenario == .normal ? 5 : 29) + (mode == "separate" ? 1 : 0)
                let done = initial.tasks.filter { $0.str("group") == "done" }.count
                XCTAssertEqual(initial.data.int("sprintTotal"), total)
                XCTAssertEqual(initial.tasks.count, total)
                XCTAssertEqual(initial.data.int("sprintDone"), done)
                XCTAssertEqual(done, scenario == .normal ? 1 : 5)
                XCTAssertEqual(initial.data.int("barIssues"), total - done)
                board.options["showDone"] = false
                board.options["showActive"] = false
                let filtered = Dashboard(board.snapshot())
                XCTAssertTrue(filtered.tasks.contains { $0.str("id") == "TASK-3331" })
                XCTAssertEqual(filtered.data.int("sprintTotal"), total)
                XCTAssertEqual(filtered.data.int("sprintDone"), done)
                XCTAssertEqual(filtered.data.int("barIssues"), filtered.tasks.count)
                board.finishRefresh()
                board.options["showDone"] = true
                board.options["showActive"] = true
                let updated = Dashboard(board.snapshot())
                XCTAssertEqual(updated.data.int("sprintDone"), done + 1)
                XCTAssertEqual(updated.tasks.filter { $0.str("group") == "done" }.count, done + 1)
                for _ in 0...total { board.finishRefresh() }
                let last = Dashboard(board.snapshot())
                XCTAssertGreaterThanOrEqual(last.data.int("sprintDone"), done + 1)
                XCTAssertEqual(
                    last.data.int("sprintDone"), last.tasks.filter { $0.str("group") == "done" }.count)
            }
        }
    }

    @MainActor func testJiraLinksAndAttentionTrackTheCurrentSnapshot() throws {
        let board = MockBoard()
        board.options["showDrafts"] = true
        let model = Dashboard(board.snapshot())
        let issues = model.tasks.flatMap { [$0] + $0.rows("children") }
        for issue in issues {
            let link = try XCTUnwrap(issue.link)
            XCTAssertEqual(link.host, "jira.example.invalid")
            XCTAssertEqual(link.lastPathComponent, issue.str("id"))
        }
        for row in model.pulls + model.agents {
            let issue = try XCTUnwrap(row.rows("issueLinks").first)
            XCTAssertEqual(issue.str("id"), row.strings("keys").first)
            let source = try XCTUnwrap(issues.first { $0.key == issue.key })
            XCTAssertEqual(issue.label, source.label)
            XCTAssertEqual(issue.link, source.link)
        }
        let blocked = model.tasks.filter { $0.str("group") == "blocked" }
        let failed = try XCTUnwrap(blocked.first { $0.flag("urgent") })
        XCTAssertTrue(model.linked(failed, "prs").contains { $0.obj("ci").failed })
        XCTAssertTrue(blocked.contains { !$0.flag("urgent") })
        let parent = try XCTUnwrap(model.tasks.first { !$0.rows("children").isEmpty })
        XCTAssertTrue(model.linked(parent, "prs").contains { $0.flag("draft") })
        board.options["showBlocked"] = false
        let filtered = Dashboard(board.snapshot())
        let worker = try XCTUnwrap(filtered.agents.first { $0.str("state") == "waiting" })
        XCTAssertEqual(worker.rows("issueLinks").first?.link, failed.link)
        XCTAssertEqual(worker["issues"] as? [Int], [])
        XCTAssertEqual(filtered.data.int("needsAttention"), model.data.int("needsAttention"))
        board.options["showNames"] = false
        let hidden = Dashboard(board.snapshot())
        let links = hidden.agents.flatMap { $0.rows("issueLinks") }
        XCTAssertFalse(links.isEmpty)
        XCTAssertTrue(links.allSatisfy { $0["title"] == nil && $0.link != nil })
    }

    @MainActor func testOpenTasksAreIndependentOfCommentsAndReviewVotes() throws {
        let board = MockBoard()
        board.options["showDrafts"] = true
        board.options["approvalMode"] = "fixed"
        board.options["approvalTarget"] = 1
        let model = Dashboard(board.snapshot())
        let blocked = try XCTUnwrap(model.pulls.first { $0.flag("reviewBlocked") })
        XCTAssertEqual(blocked.int("tasks"), 2)
        XCTAssertEqual(blocked.int("comments"), 4)
        XCTAssertFalse(blocked.flag("approvalReached"))
        XCTAssertEqual(blocked.str("status"), "Нужны правки")
        let approved = try XCTUnwrap(model.pulls.first { $0.flag("approvalReached") })
        XCTAssertEqual(approved.str("status"), "Одобрен")
        XCTAssertEqual(approved.int("tasks"), 0)
        board.options["approvalTarget"] = 3
        let updated = Dashboard(board.snapshot())
        XCTAssertFalse(updated.pulls.contains { $0.flag("approvalReached") })
        XCTAssertEqual(updated.pulls.first { $0.key == approved.key }?.str("status"), "На ревью")
    }

    @MainActor func testPollUpdatesTheExpandedSessionAndHonorsFieldPreferences() throws {
        let store = Store()
        store.start()
        defer { store.engine.quit() }
        store.choose(2)
        let agent = try XCTUnwrap(store.dashboard.agents.first { $0.str("state") == "running" })
        store.toggle(agent.key)
        store.poll()
        let updated = try XCTUnwrap(store.dashboard.agents.first { $0.key == agent.key })
        XCTAssertEqual(store.view.expanded, updated.key)
        XCTAssertNotEqual(updated.str("phase"), agent.str("phase"))
        XCTAssertNotEqual(updated.str("activity"), agent.str("activity"))
        XCTAssertGreaterThan(updated.int("steps"), agent.int("steps"))
        XCTAssertGreaterThan(updated.int("used"), agent.int("used"))
        store.patch(["showNames": false, "showActivity": false, "showProject": false, "showBranch": false])
        store.poll()
        for row in store.dashboard.agents {
            for key in [
                "title", "project", "branch", "phase", "activity", "steps", "tokens", "elapsed", "used",
                "size",
            ] {
                XCTAssertNil(row[key])
            }
        }
        store.session("open", agent.key)
        XCTAssertTrue(store.feedback.contains(L("Предпросмотр", "Preview")))
    }

    @MainActor func testEditorSurvivesNavigationAndRefreshUntilDone() throws {
        let store = Store()
        store.start()
        defer { store.engine.quit() }
        let rows = store.dashboard.groups(0).flatMap(\.items)
        store.toggle(rows[0].key)
        store.view.child = "nested"
        store.toggle(rows[1].key)
        XCTAssertNil(store.view.child)
        XCTAssertEqual(store.view.expanded, rows[1].key)
        store.layer = .filters
        store.patch(["showBlocked": false, "issueOrder": ["active", "important"]])
        store.choose(2)
        XCTAssertEqual(store.layer, .filters)
        store.patch(["agentOrder": ["running", "ready"]])
        store.choose(1)
        store.patch(["tabOrder": ["agents", "issues", "pulls"], "barOrder": ["barAgents", "barIssues"]])
        store.poll()
        store.choose(0)
        XCTAssertEqual(store.layer, .filters)
        XCTAssertEqual(store.dashboard.tabOrder, [2, 0, 1])
        XCTAssertEqual(store.dashboard.metrics.first?.id, "barAgents")
        XCTAssertEqual(store.dashboard.groups(0).first?.id, "active")
        XCTAssertEqual(store.dashboard.groups(2).first?.id, "running")
        XCTAssertFalse(store.dashboard.tasks.contains { $0.str("group") == "blocked" })
        store.resetPanelFilters()
        XCTAssertEqual(store.dashboard.order(.issues), MenuOrder.issues.defaults)
        XCTAssertTrue(store.dashboard.tasks.contains { $0.str("group") == "blocked" })
        XCTAssertEqual(store.dashboard.groups(2).first?.id, "running")
        XCTAssertEqual(store.dashboard.tabOrder, [2, 0, 1])
        XCTAssertEqual(store.dashboard.metrics.first?.id, "barAgents")
        XCTAssertEqual(store.layer, .filters)
        store.escape()
        XCTAssertNil(store.layer)
        XCTAssertEqual(store.view.expanded, rows[1].key)
    }

    @MainActor func testEverySceneRendersThroughStore() throws {
        let store = Store()
        store.start()
        defer { store.engine.quit() }
        for scenario in MockScenario.allCases {
            store.engine.show(scenario)
            let board = store.dashboard
            XCTAssertTrue(store.problem.isEmpty)
            _ = try XCTUnwrap(Dashboard.decode(board.data))
            switch scenario {
            case .normal:
                XCTAssertEqual(board.tasks.count, 5)
                XCTAssertEqual(board.pulls.count, 2)
                XCTAssertEqual(board.agents.count, 3)
                XCTAssertEqual(board.linked(board.tasks[0], "prs").first?.str("id"), "#124")
            case .long:
                XCTAssertGreaterThan(board.tasks.count, 20)
                XCTAssertGreaterThan(board.agents.count, 10)
            case .empty:
                for tab in 0...2 { XCTAssertTrue(board.groups(tab).isEmpty) }
            case .loading: XCTAssertTrue(board.data.flag("refreshing"))
            case .setup:
                XCTAssertFalse(board.data.flag("configured"))
                XCTAssertFalse(board.agents.isEmpty)
            case .offline: XCTAssertTrue(board.stale)
            case .event:
                XCTAssertFalse(store.history.isEmpty)
                XCTAssertFalse(store.notices.isEmpty)
            }
        }
        store.engine.show(.normal)
        XCTAssertTrue(store.history.isEmpty)
        XCTAssertTrue(store.notices.isEmpty)
    }

    @MainActor func testInteractionAndReset() throws {
        let store = Store()
        store.start()
        defer { store.engine.quit() }
        let issue = try XCTUnwrap(store.dashboard.tasks.first)
        store.toggle(issue.key)
        store.choose(2)
        store.choose(0)
        XCTAssertEqual(store.view.expanded, issue.key)
        store.patch(["showBlocked": false, "showDrafts": true, "animateTabs": false])
        XCTAssertFalse(store.dashboard.tasks.contains { $0.key == issue.key })
        XCTAssertEqual(store.dashboard.pulls.count, 3)
        store.patch(["member": ["list": "hiddenProviders", "key": "hermes", "include": true]])
        XCTAssertFalse(store.dashboard.agents.contains { $0.str("provider") == "hermes" })
        let ready = store.dashboard.ready.map(\.key)
        XCTAssertFalse(ready.isEmpty)
        store.command("archive ready")
        XCTAssertTrue(store.dashboard.ready.isEmpty)
        store.command("undo archive")
        XCTAssertEqual(store.dashboard.ready.map(\.key), ready)
        store.open(try XCTUnwrap(issue.link))
        XCTAssertTrue(store.feedback.contains(L("Предпросмотр", "Preview")))
        store.engine.show(.normal, reset: true)
        XCTAssertNil(store.view.expanded)
        XCTAssertTrue(store.options.flag("animateTabs"))
        XCTAssertTrue(store.feedback.isEmpty)
    }

    @MainActor func testFakeServices() async throws {
        let store = Store()
        store.start()
        defer { store.engine.quit() }
        store.engine.show(.setup)
        let model = store.connections
        model.snapshot()
        for _ in 0..<100 where model.busy { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(model.hasProfile)
        XCTAssertFalse(model.servicesByID.obj("jira").flag("configured"))
        model.request("save", service: "jira", fields: ["address": "example.invalid", "username": "fake"])
        for _ in 0..<100 where model.busy { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertFalse(model.busy)
        XCTAssertTrue(model.servicesByID.obj("jira").flag("configured"))
        XCTAssertFalse(store.dashboard.tasks.isEmpty)
        XCTAssertTrue(store.dashboard.pulls.isEmpty)
        let before = store.dashboard.data.int("sprintDone")
        store.refresh()
        XCTAssertTrue(store.dashboard.data.flag("refreshing"))
        for _ in 0..<100 where store.dashboard.data.flag("refreshing") {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(store.dashboard.data.int("sprintDone"), before + 1)
    }
}
