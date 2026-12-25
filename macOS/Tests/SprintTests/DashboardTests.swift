import XCTest

@testable import Sprint

final class DashboardTests: XCTestCase {
    func testProgressUsesTheEntireSprintEvenWhenOnlyOneRowIsVisible() throws {
        let board = Dashboard([
            "sprintTotal": 5, "sprintDone": 3,
            "jira": ["rows": [["id": "TASK-3322"]], "names": ["Sprint 42"]],
            "options": ["showDone": false],
        ])
        XCTAssertEqual(board.tasks.count, 1)
        XCTAssertEqual(board.sprintName, "Sprint 42")
        let progress = try XCTUnwrap(board.progress)
        XCTAssertEqual(progress.counts, "3/5")
        XCTAssertEqual(progress.fraction, 0.6)
    }

    func testProgressHandlesMissingAndInconsistentTotals() {
        XCTAssertNil(Dashboard().progress)
        XCTAssertNil(Dashboard(["sprintTotal": 0, "sprintDone": 2]).progress)
        XCTAssertNil(Dashboard(["sprintTotal": -1]).progress)
        XCTAssertEqual(Dashboard(["sprintTotal": 5, "sprintDone": -1]).progress?.counts, "0/5")
        XCTAssertEqual(Dashboard(["sprintTotal": 5, "sprintDone": 8]).progress?.counts, "5/5")
        XCTAssertEqual(Dashboard(["sprintTotal": 241, "sprintDone": 102]).progress?.counts, "102/241")
    }

    @MainActor func testSingleSnapshotBeforeEOF() async throws {
        let engine = Engine()
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
        defer {
            engine.quit()
            try? FileManager.default.removeItem(at: dir)
        }
        let worker = dir.appendingPathComponent("watch")
        try "#!/bin/sh\necho '{\"generation\":1}'\nread -r line\n".write(
            to: worker, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: worker.path)
        var value: Object?
        engine.received = { value = $0 }
        try engine.start(url: worker)
        for _ in 0..<100 where value == nil { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(value?.int("generation"), 1)
        XCTAssertTrue(engine.running)
        let closed = await engine.drain()
        XCTAssertTrue(closed)
    }
    let task: Object = [
        "url": "https://example.invalid/browse/TASK-3322", "id": "TASK-3322", "title": "Поиск",
        "group": "blocked",
        "prs": [0, 5], "workers": [0], "urgent": true,
    ]
    let pr: Object = [
        "url": "https://example.invalid/pull/42", "id": "#42", "status": "На ревью",
        "ci": ["state": "failed"],
    ]
    let session: Object = ["identity": "a", "client": "codex", "state": "waiting"]
    func model(generation: Int = 1, notices: [Object] = []) -> Object {
        [
            "generation": generation, "tab": 1, "options": ["barStyle": "attention"], "needsAttention": 1,
            "jira": ["rows": [task]], "bitbucket": ["rows": [pr]], "feed": ["rows": [session]],
            "notices": notices,
        ]
    }
    func testFramingSplitsScalarsAndKeepsOrder() throws {
        let wire = try XCTUnwrap(model().wire)
        var record = Records()
        var items = [Object?]()
        let bytes = Data((wire + "\nBAD\n" + wire + "\n").utf8)
        for byte in bytes { record.append(Data([byte])) { items.append($0) } }
        XCTAssertEqual(items.count, 3)
        XCTAssertEqual(items.first??.obj("jira").rows().first?.label, "Поиск")
        XCTAssertNil(items[1])
        XCTAssertTrue(record.appendTest(bytes) == 3)
        XCTAssertNil(Dashboard.decode(["generation": 1]))
    }
    func testRelatedRowsUseOnlyCurrentSnapshot() throws {
        let board = try XCTUnwrap(Dashboard.decode(model()))
        XCTAssertEqual(board.metrics.map(\.value), ["1"])
        XCTAssertEqual(board.groups(0).first?.id, "important")
        let detail = board.summary(task, tab: 0)
        XCTAssertTrue(detail.contains(L("ждёт ответа", "needs a reply")))
        XCTAssertTrue(detail.contains(L("упала", "failed")))
        XCTAssertTrue(detail.contains(L("В ожидании", "On hold")))
        XCTAssertEqual(
            board.summary(task, tab: 0, compact: true),
            L("Сборка упала  ·  Агент ждёт ответа", "Build failed  ·  Agent needs a reply"))
        XCTAssertEqual(board.linked(task, "prs").count, 1)
        XCTAssertTrue(Dashboard().linked(task, "prs").isEmpty)
    }
    func testMenuOrderKeepsStableIDsAndRestoresHiddenItems() {
        var data = model()
        var options: Object = [
            "tabOrder": ["agents", "pulls", "agents", "unknown"], "showAgents": false,
            "barOrder": ["barAttention", "barPrs", "barAgents"], "barPrs": false,
            "issueOrder": ["done", "unknown", "done"], "prOrder": ["open", "important"],
        ]
        data["options"] = options
        data["jira"] = ["rows": [task, ["id": "T", "group": "done"]]]
        data["bitbucket"] = ["rows": [["id": "1", "urgent": true], pr]]
        let filtered = Dashboard(data)
        XCTAssertEqual(filtered.tabOrder, [1, 0])
        XCTAssertEqual(filtered.metrics.map(\.id), ["barAttention", "barIssues"])
        XCTAssertEqual(filtered.groups(0).map(\.id), ["done", "important"])
        XCTAssertEqual(filtered.groups(1).map(\.id), ["open", "important"])
        options["showAgents"] = true
        options["barPrs"] = true
        data["options"] = options
        let board = Dashboard(data)
        XCTAssertEqual(board.tabs.map(\.id), [2, 1, 0])
        XCTAssertEqual(board.metrics.map(\.id), ["barAttention", "barPrs", "barAgents", "barIssues"])
    }

    func testApprovalsAreVisibleEvenWhenBuildFailed() {
        var pull = pr
        pull["approved"] = 1
        pull["approvalGoal"] = 2
        pull["tasks"] = 2
        pull["comments"] = 4
        let board = Dashboard(model())
        let compact = board.summary(pull, tab: 1, compact: true)
        XCTAssertTrue(compact.hasPrefix(L("Одобрили 1/2", "Approvals 1/2")))
        XCTAssertTrue(compact.contains(L("Сборка упала", "Build failed")))
        let details = RowPresentation(row: pull, tab: 1, model: board).details
        XCTAssertTrue(details.contains(L("Открытые задачи ревью: 2", "Open review tasks: 2")))
        XCTAssertTrue(details.contains(L("Комментарии: 4", "Comments: 4")))
        pull["approved"] = 2
        pull["approvalReached"] = true
        pull["status"] = "Одобрен"
        XCTAssertEqual(
            board.summary(pull, tab: 1), L("Одобрили 2/2  ·  Сборка упала", "Approvals 2/2  ·  Build failed"))
        pull["approvalGoal"] = 0
        XCTAssertFalse(board.summary(pull, tab: 1).contains("/0"))
    }

    func testStatusHierarchyKeepsTaskAndBuildDistinct() {
        let board = Dashboard(model())
        let failed = RowPresentation(row: task, tab: 0, model: board)
        XCTAssertEqual(failed.symbol, "xmark.circle.fill")
        XCTAssertTrue(failed.important)
        let neutral = RowPresentation(row: ["group": "blocked"], tab: 0, model: board)
        XCTAssertEqual(neutral.symbol, "pause.circle")
        XCTAssertFalse(neutral.important)
        var row = task
        row["group"] = "active"
        row["status"] = "Готово к QA"
        let labels = board.labels(row, tab: 0)
        XCTAssertEqual(labels.additional, ["Готово к QA"])
        XCTAssertTrue(Set(labels.header).isDisjoint(with: labels.additional))
        var hidden = model()
        hidden["options"] = ["showAgentState": false]
        XCTAssertFalse(Dashboard(hidden).summary(row, tab: 0).contains(L("ждёт ответа", "needs a reply")))
    }

    func testDisclosureRequiresNewContent() {
        let row: Object = ["identity": "b", "state": "running", "activity": "Работает"]
        let board = Dashboard(model())
        XCTAssertFalse(RowPresentation.canExpand(row, tab: 2, model: board))
        XCTAssertTrue(RowPresentation.canExpand(task, tab: 0, model: board))
        var agent = row
        agent["phase"] = "Индексация"
        XCTAssertTrue(RowPresentation.canExpand(agent, tab: 2, model: board))
    }

    @MainActor func testReadingHistoryAcknowledgesTheBarWithoutChangingCI() {
        let store = Store()
        let event: Object = ["history": true, "bar": true, "kind": "notifyBuildFailure", "tab": 1]
        store.receive(model(notices: [event]))
        XCTAssertEqual(store.unreadEvents.count, 1)
        XCTAssertEqual(store.notices.count, 1)
        store.layer = .history
        XCTAssertTrue(store.notices.isEmpty)
        XCTAssertTrue(store.unreadEvents.isEmpty)
        store.receive(model(notices: [event]))
        XCTAssertEqual(store.history.count, 2)
        XCTAssertTrue(store.notices.isEmpty)
        store.clearHistory()
        XCTAssertTrue(store.history.isEmpty)
        XCTAssertTrue(store.dashboard.pulls[0].obj("ci").failed)
        store.layer = nil
        store.receive(model(notices: [["history": false, "bar": true, "kind": "notifyReview"]]))
        store.layer = .history
        XCTAssertTrue(store.history.isEmpty)
        XCTAssertEqual(store.notices.count, 1)
    }

    func testIndependentReadyQueue() {
        let rows: [Object] = [
            ["identity": "1", "state": "ready"], ["identity": "2", "state": "ready", "nested": true],
            ["identity": "3", "state": "ready", "client": "process"],
            ["identity": "4", "state": "ready", "live": true],
        ]
        XCTAssertEqual(Dashboard(["feed": ["rows": rows]]).ready.map(\.key), ["1"])
        XCTAssertEqual(Dashboard(["feed": ["rows": rows], "options": ["showAgents": false]]).agents.count, 0)
    }
    func testExternalTargets() {
        for target in [
            "file:///tmp/test", "http://example.org", "https://user:pass@example.org", "javascript:alert(1)",
            "https:///path",
        ] {
            XCTAssertNil(URL.sprintLink(target))
        }
        XCTAssertNotNil(task.link)
    }
    @MainActor func testStateAndProfileIsolation() {
        let controller = Store()
        let events: [Object] = (1...50).map {
            ["history": true, "bar": true, "text": String($0), "kind": "notifyReview"]
        }
        controller.receive(model(notices: events))
        XCTAssertEqual(controller.tab, 1)
        XCTAssertEqual(controller.history.count, 40)
        XCTAssertEqual(controller.notices.count, 8)
        controller.toggle(pr.key)
        controller.view.child = "child"
        controller.escape()
        XCTAssertEqual(controller.view.expanded, pr.key)
        controller.tab = 0
        controller.receive(model())
        XCTAssertNil(controller.view.expanded)
        controller.tab = 1
        XCTAssertEqual(controller.view.expanded, pr.key)
        controller.receive(model(generation: 2))
        XCTAssertTrue(controller.history.isEmpty)
        XCTAssertTrue(controller.notices.isEmpty)
        XCTAssertNil(controller.view.expanded)
    }
    @MainActor func testConnectionCommandsMatchReplyAndEscapeNewlines() throws {
        let bridge = Connections()
        var line = ""
        bridge.send = {
            line = $0
            return true
        }
        bridge.snapshot()
        let empty = Dictionary(uniqueKeysWithValues: services.map { ($0, ["configured": false]) })
        bridge.receive(["id": 1, "ok": true, "services": empty])
        bridge.request("save", service: "jira", fields: ["token": "a\nquit"])
        XCTAssertFalse(line.contains("\n"))
        XCTAssertTrue(line.hasPrefix("connections "))
        bridge.receive(["id": 1, "ok": true])
        XCTAssertTrue(bridge.busy)
        bridge.receive(["id": 2, "ok": false])
        XCTAssertTrue(bridge.failed)
        XCTAssertFalse(bridge.busy)
    }
}
extension Records {
    fileprivate mutating func appendTest(_ data: Data) -> Int {
        var count = 0
        append(data) { _ in count += 1 }
        return count
    }
}
