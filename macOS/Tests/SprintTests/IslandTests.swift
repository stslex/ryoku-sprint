import AppKit
import XCTest

@testable import Sprint

final class IslandTests: XCTestCase {
    func testSystemLanguageFollowsPreferredSupportedLanguage() {
        XCTAssertEqual(AppLanguage.system.resolved(preferred: ["ru-RU", "en-US"]), .russian)
        XCTAssertEqual(AppLanguage.system.resolved(preferred: ["de", "en-GB", "ru"]), .english)
        XCTAssertEqual(AppLanguage.system.resolved(preferred: ["fr"]), .english)
        XCTAssertEqual(AppLanguage.english.resolved(preferred: ["ru"]), .english)
    }

    @MainActor func testMacPreferencesAreLocalAndChangeWithoutRecreatingStore() throws {
        let suite = "SprintTests-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer {
            defaults.removePersistentDomain(forName: suite)
            AppLanguage.system.activate()
        }
        let store = Store(defaults: defaults)
        XCTAssertEqual(store.language, .system)
        XCTAssertEqual(store.indicatorMode, .menu)
        XCTAssertEqual(store.islandSelection.items, [.quota, .sessions, .notifications])
        store.indicatorMode = .island
        store.islandSelection = IslandSelection(["issues", "pulls", "attention"])
        store.language = .russian
        XCTAssertEqual(SectionID.overview.info.0, "Обзор")
        XCTAssertEqual(store.dashboard.tabs.first?.title, "Задачи")
        store.receive(nil)
        XCTAssertEqual(store.problem, "Не удалось прочитать данные Sprint")
        store.language = .english
        XCTAssertEqual(store.problem, "Could not read Sprint data")
        XCTAssertEqual(SectionID.overview.info.0, "Overview")
        XCTAssertEqual(store.dashboard.tabs.first?.title, "Issues")
        XCTAssertEqual(appText("Ошибка сборки · Моя задача"), "Build failed · Моя задача")
        XCTAssertEqual(appText("PR #1 · Нужны правки"), "PR #1 · Changes requested")
        XCTAssertEqual(appText("Собрать приложение"), "Собрать приложение")
        let reopened = Store(defaults: defaults)
        XCTAssertEqual(reopened.language, .english)
        XCTAssertEqual(reopened.indicatorMode, .island)
        XCTAssertEqual(reopened.islandSelection.items, [.issues, .pulls, .attention])
        XCTAssertNil(store.options["islandMetrics"])
        XCTAssertNil(store.options["indicatorMode"])
        XCTAssertNil(store.options["interfaceLanguage"])
    }

    @MainActor func testIslandDoesNotCountHiddenAgentsExpiredLimitsOrDuplicateEvents() {
        let store = Store()
        let now = Date(timeIntervalSince1970: 1000)
        var snapshot: Object = [
            "generation": 1, "options": ["limitProviders": ["codex"], "showNames": false],
            "jira": ["rows": []], "bitbucket": ["rows": []],
            "feed": [
                "rows": [
                    [
                        "identity": "root", "name": "Codex", "title": "Private", "live": true,
                        "state": "running",
                    ],
                    ["identity": "child", "nested": true, "live": true],
                    ["identity": "finished", "state": "ready", "live": false],
                ]
            ],
            "limits": [
                "codex": [
                    ["remaining": 1, "reset": 999], ["remaining": 35, "reset": 1100],
                    ["remaining": 15, "reset": "1970-01-01T00:18:00Z"], ["remaining": 108],
                    ["remaining": 4, "reset": "1970-01-01T00:15:00.555Z"],
                ], "antigravity": [["remaining": 8]],
            ],
            "notices": [
                [
                    "kind": "notifyBuildFailure", "history": true, "bar": true,
                    "text": "Ошибка сборки · PR #1",
                ]
            ],
        ]
        store.receive(snapshot)
        let summary = IslandSummary(store: store, now: now)
        XCTAssertEqual(summary.remaining, 15)
        XCTAssertEqual(summary.live, 1)
        XCTAssertEqual(summary.agent, "Codex")
        XCTAssertEqual(summary.alerts, 1)
        store.layer = .history
        XCTAssertEqual(IslandSummary(store: store, now: now).alerts, 0)
        XCTAssertNil(IslandSummary(store: store, now: now.addingTimeInterval(110)).remaining)
        snapshot["options"] = ["showAgents": false, "limitProviders": ["codex"]]
        snapshot["live"] = 20
        store.receive(snapshot)
        let hidden = IslandSummary(store: store, now: now)
        XCTAssertEqual(hidden.live, 0)
        XCTAssertNil(hidden.agent)
        XCTAssertNil(hidden.remaining)
    }

    @MainActor func testConfigurableMetricsUseTheirOwnCountsAndHideOtherDetails() {
        let store = Store()
        let chosen = IslandSelection(["pulls", "issues", "unknown", "issues", "attention"])
        XCTAssertEqual(chosen.items, [.issues, .pulls, .attention])
        XCTAssertEqual(IslandSelection(["unknown"]), IslandSelection())
        let last = chosen.toggling(.issues).toggling(.pulls)
        XCTAssertEqual(last.toggling(.attention), last)
        XCTAssertEqual(last.toggling(.quota).items, [.quota, .attention])
        store.islandSelection = chosen
        XCTAssertNil(IslandSummary(store: store).issues)
        store.receive([
            "generation": 1, "options": ["barStyle": "attention"], "needsAttention": 2, "remaining": 4,
            "jira": ["rows": [], "synced": 1], "bitbucket": ["rows": [["id": "p1"]], "synced": 1],
            "feed": ["rows": []], "barIssues": 1, "barPrs": 0, "live": 3,
        ])
        let summary = IslandSummary(store: store)
        XCTAssertEqual(chosen.items.map { summary.value($0) }, [4, 1, 2])
        XCTAssertFalse(summary.description.contains(IslandMetric.sessions.title))
        XCTAssertFalse(summary.description.contains(IslandMetric.notifications.title))
    }

    func testNotchTouchesTopOfScreenAndMenuClearsCamera() {
        let screen = CGRect(x: -1600, y: 80, width: 1512, height: 982)
        let left = CGRect(x: -1600, y: 1030, width: 663.5, height: 32)
        let right = left.offsetBy(dx: 848.5, dy: 0)
        let visible = CGRect(x: -1600, y: 80, width: 1512, height: 948)
        let layout = IslandLayout(
            screen: screen, workArea: visible, safeTop: 32,
            left: left, right: right, fallbackHeight: 22, selection: IslandSelection())
        XCTAssertEqual(layout.cameraWidth, 185)
        XCTAssertEqual(layout.barHeight, 34)
        XCTAssertEqual(layout.rect(expanded: false).minY, visible.maxY)
        for expanded in [false, true] {
            let frame = layout.rect(expanded: expanded)
            XCTAssertEqual(frame.maxY, screen.maxY)
            XCTAssertEqual(frame.midX, screen.midX)
            XCTAssertLessThan(frame.minX, left.maxX)
            XCTAssertGreaterThan(frame.maxX, right.minX)
            let placement = MenuPlacement(button: frame, visible: layout.visible, island: true)
            XCTAssertTrue(visible.contains(placement.body))
            XCTAssertEqual(placement.lift, layout.barHeight)
            XCTAssertEqual(placement.body.midX, frame.midX)
            XCTAssertEqual(placement.frame.maxY, screen.maxY)
            XCTAssertEqual(placement.body.maxY, visible.maxY)
        }
    }

    func testDisplayWithoutCameraStillUsesMenuBarEvenWhenAutoHidden() {
        let screen = CGRect(x: -1792, y: 400, width: 1792, height: 1120)
        let layout = IslandLayout(
            screen: screen, workArea: screen, safeTop: 0,
            left: nil, right: nil, fallbackHeight: 24, selection: IslandSelection())
        XCTAssertEqual(layout.barHeight, 24)
        XCTAssertEqual(layout.cameraWidth, 0)
        XCTAssertEqual(layout.rect(expanded: false).maxY, screen.maxY)
        XCTAssertEqual(layout.rect(expanded: false).midX, screen.midX)
        XCTAssertEqual(layout.visible.maxY, screen.maxY - 24)
    }

    func testEveryMetricCombinationKeepsHoverAndClickAnchored() {
        let items = IslandMetric.allCases
        for mask in 1..<(1 << items.count) {
            let keys = items.enumerated().filter { mask & (1 << $0.offset) != 0 }.map { $0.element.rawValue }
            for camera: CGFloat in [0, 185, 210] {
                let layout = IslandLayout.sample(IslandSelection(keys), camera: camera, height: 34)
                let compact = layout.rect(expanded: false)
                let expanded = layout.rect(expanded: true)
                XCTAssertGreaterThan(compact.width, camera)
                XCTAssertTrue(expanded.contains(compact))
                let placement = MenuPlacement(button: expanded, visible: layout.visible, island: true)
                XCTAssertTrue(placement.frame.contains(expanded))
                for p: CGFloat in [0, 0.25, 0.5, 0.75, 1] {
                    XCTAssertEqual(layout.hoverProgress(height: layout.size(at: p).height), p, accuracy: 0.01)
                }
            }
        }
    }
}
