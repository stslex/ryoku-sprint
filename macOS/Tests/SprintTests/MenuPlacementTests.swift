import SwiftUI
import XCTest

@testable import Sprint

final class MenuPlacementTests: XCTestCase {
    func testIceAccentIsTheFirstSegmentOfTheRing() {
        let rect = CGRect(x: 0, y: 0, width: 42, height: 42)
        func check(_ progress: SprintProgress?, count: Int, filled: Int) {
            let ring = SprintRing.shape(size: rect.width, progress: progress)
            let ink = ring.path(in: rect)
            let track = ring.track.path(in: rect)
            func point(_ index: Double) -> CGPoint {
                let angle = -Double.pi / 4 + 2 * Double.pi * index / Double(count)
                return CGPoint(x: rect.midX + cos(angle) * 18, y: rect.midY + sin(angle) * 18)
            }
            for index in 0..<count {
                let center = point(Double(index))
                XCTAssertTrue(track.contains(center))
                XCTAssertEqual(ink.contains(center), index < filled)
                XCTAssertFalse(track.contains(point(Double(index) + 0.5)))
            }
            XCTAssertFalse(track.contains(CGPoint(x: rect.midX, y: rect.midY)))
        }
        check(nil, count: 8, filled: 1)
        for total in [1, 2, 5, 8, 20] {
            for done in 0...total {
                check(
                    SprintProgress(["sprintTotal": total, "sprintDone": done]),
                    count: total, filled: done)
            }
        }
        check(SprintProgress(["sprintTotal": 100, "sprintDone": 65]), count: 20, filled: 13)
    }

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

    @MainActor func testSprintMarkFollowsTheCounterAcrossMenuAppearances() throws {
        let issue = Metric(id: "barIssues", symbol: "checklist", label: "Issues", value: "8")
        let strip = StatusStrip(metrics: [issue], style: "compact")
        let positions = try XCTUnwrap(strip.centers[issue.id])
        let width = Int(ceil(strip.title.size().width)) + 4
        // Reuse the same attachment to catch a cached tint after a theme switch.
        for scale in [1, 2] {
            for mode in [NSAppearance.Name.aqua, .darkAqua, .aqua] {
                let appearance = try XCTUnwrap(NSAppearance(named: mode))
                let bitmap = try XCTUnwrap(
                    NSBitmapImageRep(
                        bitmapDataPlanes: nil, pixelsWide: width * scale, pixelsHigh: 24 * scale,
                        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
                let context = try XCTUnwrap(NSGraphicsContext(bitmapImageRep: bitmap))
                let dark = mode == .darkAqua
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = context
                context.cgContext.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
                appearance.performAsCurrentDrawingAppearance {
                    (dark ? NSColor.black : NSColor.white).setFill()
                    NSRect(x: 0, y: 0, width: width, height: 24).fill()
                    strip.title.draw(at: CGPoint(x: 2, y: 4))
                }
                NSGraphicsContext.restoreGraphicsState()

                let origin = 2 + strip.title.size().width / 2
                let split = Int((origin + positions.count) * CGFloat(scale))
                let center = Int((origin + positions.symbol) * CGFloat(scale))
                func contrast(_ range: Range<Int>) throws -> CGFloat {
                    var peak: CGFloat = 0
                    for x in range {
                        for y in 0..<bitmap.pixelsHigh {
                            let ink = try XCTUnwrap(bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB))
                            peak = max(peak, dark ? ink.redComponent : 1 - ink.redComponent)
                        }
                    }
                    return peak
                }
                let digit = try contrast(split..<bitmap.pixelsWide)
                XCTAssertGreaterThan(digit, 0.5)
                // The accent alone must not make an otherwise invisible ring pass.
                for side in [(center - 8 * scale)..<center, center..<(center + 8 * scale)] {
                    XCTAssertEqual(try contrast(side), digit, accuracy: 0.2, "\(mode.rawValue) at \(scale)×")
                }
            }
        }
    }

    @MainActor func testIssueMarkIsATemplateAndNotificationsKeepPriority() throws {
        let issue = Metric(id: "barIssues", symbol: "checklist", label: "Issues", value: "2")
        let mark = try XCTUnwrap(issue.barIcon())
        XCTAssertTrue(mark.isTemplate)
        XCTAssertEqual(mark.size.width, 16)
        XCTAssertFalse(mark === issue.barIcon(override: "bell.fill"))
        let strip = StatusStrip(metrics: [issue], style: "compact")
        XCTAssertTrue(strip.centers.keys.contains("barIssues"))
        XCTAssertEqual(
            strip.title.size().width,
            StatusStrip(
                metrics: [issue], style: "compact", leadingSymbol: "bell.fill"
            ).title.size().width)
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
