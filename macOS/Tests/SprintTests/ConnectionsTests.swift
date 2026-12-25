import XCTest

@testable import Sprint

final class ConnectionsTests: XCTestCase {
    @MainActor private final class Session {
        let model: Connections
        var operations: [String] = []

        init(timeout: Duration = .seconds(90)) {
            model = Connections(timeoutDuration: timeout)
            model.send = { [weak self] line in
                let json = Data(line.dropFirst("connections ".count).utf8)
                guard line.hasPrefix("connections "),
                    let request = try? JSONSerialization.jsonObject(with: json) as? Object
                else { return false }
                self?.operations.append(request.str("op"))
                return true
            }
        }

        func summary(jira: Bool = false) -> Object {
            Dictionary(uniqueKeysWithValues: services.map { ($0, ["configured": jira && $0 == "jira"]) })
        }

        func loaded(jira: Bool = false) {
            model.snapshot()
            model.receive(["id": 1, "ok": true, "services": summary(jira: jira)])
        }
    }

    @MainActor func testLockedSnapshotAllowsOnlyManualRefresh() {
        let session = Session()
        let model = session.model
        model.workerDidStart()
        XCTAssertTrue(session.operations.isEmpty)
        model.request("forget")
        model.snapshot()
        model.workerDidStart()
        XCTAssertFalse(model.hasProfile)
        XCTAssertTrue(model.busy)
        let locked = "Разблокируйте связку ключей и обновите список подключений"
        model.receive(["id": 1, "ok": false, "message": locked, "services": session.summary()])
        model.request("save", service: "jira")
        model.request("remove", service: "jira")
        model.request("forget")
        XCTAssertEqual(session.operations, ["snapshot"])
        XCTAssertTrue(model.failed)
        XCTAssertEqual(model.message, locked)
        XCTAssertFalse(model.hasProfile)
        XCTAssertFalse(model.busy)

        model.request("list")
        model.request("list")
        model.receive(["id": 2, "ok": true, "services": session.summary()])
        XCTAssertEqual(session.operations, ["snapshot", "list"])
        XCTAssertFalse(model.failed)
        XCTAssertTrue(model.hasProfile)
        XCTAssertFalse(model.servicesByID.obj("jira").flag("configured"))
    }

    @MainActor func testSaveAndImportUseReplyAndKeepEditorOnFailure() {
        for operation in ["save", "import"] {
            let session = Session()
            let model = session.model
            session.loaded()
            model.results = ["jira": "Ошибка"]
            model.editing = true
            model.snapshot()
            model.request("list")
            model.request(operation, service: "jira")
            model.receive(["id": 2, "ok": false, "message": "Ошибка"])
            XCTAssertTrue(model.editing)
            XCTAssertEqual(model.results["jira"], "Ошибка")
            XCTAssertFalse(model.servicesByID.obj("jira").flag("configured"))
            model.request(operation, service: "jira")
            model.receive([
                "id": 3, "ok": true, "services": session.summary(jira: true),
                "message": "Подключение проверено",
            ])
            XCTAssertEqual(session.operations, ["snapshot", operation, operation])
            XCTAssertFalse(model.editing)
            XCTAssertFalse(model.busy)
            XCTAssertTrue(model.results.isEmpty)
            XCTAssertTrue(model.servicesByID.obj("jira").flag("configured"))
            if operation == "import" {
                model.request("discard")
                model.receive(["id": 4, "ok": true])
                XCTAssertEqual(model.message, "Подключение проверено")
            }
        }
    }

    @MainActor func testReopeningDoesNotInterruptVerificationAndRestartUsesMemory() {
        let session = Session()
        let model = session.model
        session.loaded(jira: true)
        model.check(["jira"])
        model.snapshot()
        model.receive(["id": 2, "ok": true, "message": "Проверено"])
        XCTAssertEqual(model.results["jira"], "Проверено")
        model.disconnected()
        XCTAssertFalse(model.hasProfile)
        model.workerDidStart()
        model.receive(["id": 2, "ok": true, "services": session.summary()])
        XCTAssertTrue(model.busy)
        model.receive(["id": 3, "ok": true, "services": session.summary(jira: true)])
        XCTAssertEqual(session.operations, ["snapshot", "verify", "snapshot"])
        XCTAssertTrue(model.servicesByID.obj("jira").flag("configured"))
        XCTAssertTrue(model.results.isEmpty)
    }

    @MainActor func testIncompleteRefreshDoesNotEnableWrites() {
        let session = Session()
        let model = session.model
        session.loaded(jira: true)
        model.request("list")
        model.receive(["id": 2, "ok": true, "services": ["jira": ["configured": false]]])
        XCTAssertTrue(model.failed)
        XCTAssertFalse(model.hasProfile)
        model.request("forget")
        XCTAssertEqual(session.operations, ["snapshot", "list"])
    }

    @MainActor func testSnapshotKeepsRowsWhileLoadingAndDisablesEditsOnDenial() {
        let session = Session()
        let model = session.model
        session.loaded(jira: true)
        model.snapshot()
        XCTAssertTrue(model.servicesByID.obj("jira").flag("configured"))
        XCTAssertTrue(model.busy)
        model.receive(["id": 2, "ok": false])
        XCTAssertFalse(model.hasProfile)
        model.request("forget")
        XCTAssertEqual(session.operations, ["snapshot", "snapshot"])
    }

    @MainActor func testTimeoutAllowsRetryAndIgnoresLateSnapshot() async throws {
        let session = Session(timeout: .milliseconds(5))
        let model = session.model
        model.snapshot()
        for _ in 0..<100 where model.busy { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertFalse(model.busy)
        XCTAssertTrue(model.failed)
        XCTAssertFalse(model.hasProfile)
        model.request("list")
        model.receive(["id": 1, "ok": true, "services": session.summary()])
        XCTAssertTrue(model.busy)
        model.receive(["id": 2, "ok": true, "services": session.summary(jira: true)])
        XCTAssertTrue(model.hasProfile)
        XCTAssertEqual(session.operations, ["snapshot", "list"])
    }
}
