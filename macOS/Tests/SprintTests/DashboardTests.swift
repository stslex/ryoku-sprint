import XCTest

@testable import Sprint

final class DashboardTests: XCTestCase {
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
        "url": "https://example.invalid/browse/APP-1", "id": "APP-1", "title": "Поиск", "group": "blocked",
        "prs": [0, 5], "workers": [0], "urgent": true,
    ]
    let pr: Object = [
        "url": "https://example.invalid/pull/42", "id": "#42", "status": "На ревью", "ci": ["state": "failed"],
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
        XCTAssertTrue(detail.contains("ждёт ответа"))
        XCTAssertTrue(detail.contains("упала"))
        XCTAssertTrue(detail.contains("Заблокирована"))
        XCTAssertEqual(board.linked(task, "prs").count, 1)
        XCTAssertTrue(Dashboard().linked(task, "prs").isEmpty)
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
        bridge.request("save", service: "jira", fields: ["token": "a\nquit"])
        XCTAssertFalse(line.contains("\n"))
        XCTAssertTrue(line.hasPrefix("connections "))
        bridge.receive(["id": 2, "ok": true])
        XCTAssertTrue(bridge.busy)
        bridge.receive(["id": 1, "ok": false])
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
