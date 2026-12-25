import XCTest

@testable import Sprint

final class MenuPlacementTests: XCTestCase {
    func testNativeMenuSettlesBeforeGivingTheButtonBack() {
        var previous = MenuPhase(progress: 1, desktop: true)
        XCTAssertEqual(previous.expansion, 1, accuracy: 0.0001)
        XCTAssertEqual(previous.opacity, 1)
        var fadesAtRest = false
        for i in (0..<100).reversed() {
            let phase = MenuPhase(progress: CGFloat(i) / 100, desktop: true)
            XCTAssertLessThanOrEqual(phase.expansion, previous.expansion)
            XCTAssertLessThanOrEqual(phase.opacity, previous.opacity)
            if phase.opacity < 1 {
                XCTAssertEqual(phase.expansion, 0)
                fadesAtRest = fadesAtRest || phase.opacity > 0
            }
            previous = phase
        }
        XCTAssertTrue(fadesAtRest)
        XCTAssertEqual(previous.opacity, 0)
        XCTAssertEqual(MenuPhase(progress: 0, desktop: false).opacity, 1)
    }

    @MainActor func testSharedElementsFollowVisibleBarOrder() throws {
        let metrics = [
            Metric(id: "barAgents", symbol: "cpu", label: "AI", value: "2"),
            Metric(id: "barIssues", symbol: "checklist", label: "Задачи", value: "14"),
        ]
        for style in ["compact", "detail"] {
            let strip = StatusStrip(metrics: metrics, style: style)
            XCTAssertNil(strip.centers["barPrs"])
            let agents = try XCTUnwrap(strip.centers["barAgents"])
            let tasks = try XCTUnwrap(strip.centers["barIssues"])
            XCTAssertLessThan(agents.symbol, agents.count)
            XCTAssertLessThan(agents.count, tasks.symbol)
            XCTAssertLessThan(tasks.symbol, tasks.count)
            XCTAssertLessThan(tasks.count, strip.title.size().width / 2)
            XCTAssertEqual(strip.title.string.contains("Задачи"), style == "detail")
            XCTAssertEqual(strip.captions.map(\.text), style == "detail" ? ["AI", "Задачи"] : [])
            if let label = strip.captions.last {
                XCTAssertGreaterThan(label.x, tasks.symbol)
                XCTAssertLessThan(label.x, tasks.count)
            }
        }
    }

    func testCapsuleTracksIndicatorEvenWhenMenuIsClamped() {
        let visible = CGRect(x: -1280, y: -320, width: 1280, height: 800)
        for x: CGFloat in [-1280, -690, -120] {
            let button = CGRect(x: x, y: visible.maxY, width: 120, height: 24)
            let layout = MenuPlacement(button: button, visible: visible)
            XCTAssertTrue(visible.contains(layout.body))
            XCTAssertEqual(layout.body.width, 456)
            XCTAssertEqual(layout.body.height, 594)
            XCTAssertEqual(layout.body.maxY, button.minY - 6)
            XCTAssertEqual(
                layout.body.minX + layout.origin.x * layout.body.width, button.midX, accuracy: 0.01)
            XCTAssertEqual(layout.body.maxY + layout.lift, button.maxY)
            XCTAssertTrue(layout.frame.contains(button))
            XCTAssertTrue(layout.frame.contains(layout.body))
        }
    }

    func testShortScreenKeepsPanelInsideVisibleArea() {
        let visible = CGRect(x: 0, y: 120, width: 336, height: 308)
        let button = CGRect(x: 150, y: visible.maxY, width: 60, height: 22)
        let layout = MenuPlacement(button: button, visible: visible)
        XCTAssertTrue(visible.contains(layout.body))
        XCTAssertEqual(layout.body.size, CGSize(width: 320, height: 280))
    }
}
