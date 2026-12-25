import AppKit
import SwiftUI

enum IslandMetric: String, CaseIterable, Identifiable {
    case quota, sessions, notifications, issues, pulls, attention
    var id: String { rawValue }

    var title: String {
        switch self {
        case .quota: L("Лимиты", "Quota")
        case .sessions: L("Сессии", "Sessions")
        case .notifications: L("Уведомления", "Notifications")
        case .issues: L("Задачи", "Issues")
        case .pulls: "Pull requests"
        case .attention: L("К разбору", "To review")
        }
    }

    var symbol: String {
        switch self {
        case .quota: "gauge.with.dots.needle.67percent"
        case .sessions: "waveform"
        case .notifications: "bell"
        case .issues: "checklist"
        case .pulls: "arrow.triangle.branch"
        case .attention: "exclamationmark.circle"
        }
    }

    var tint: Color {
        switch self {
        case .quota: .mint
        case .sessions: .cyan
        case .notifications: .orange
        case .issues: .blue
        case .pulls: .purple
        case .attention: .pink
        }
    }
}

/// Keep the displayed order stable and leave at least one visible click target.
struct IslandSelection: Equatable {
    private static let standard: [IslandMetric] = [.quota, .sessions, .notifications]
    let items: [IslandMetric]

    init(_ values: [String] = []) {
        let known = IslandMetric.allCases.filter { values.contains($0.rawValue) }
        items = known.isEmpty ? Self.standard : known
    }

    func toggling(_ metric: IslandMetric) -> Self {
        if items.contains(metric) {
            guard items.count > 1 else { return self }
            return Self(items.filter { $0 != metric }.map(\.rawValue))
        }
        return Self((items + [metric]).map(\.rawValue))
    }
}

/// The top edge is the physical screen edge. Only the body of the menu is
/// constrained to the usable area below the camera and menu bar.
struct IslandLayout: Equatable {
    let top: CGPoint
    let visible: CGRect
    let barHeight: CGFloat
    let cameraWidth: CGFloat
    let selection: IslandSelection

    init(
        screen: CGRect, workArea: CGRect, safeTop: CGFloat, left: CGRect?, right: CGRect?,
        fallbackHeight: CGFloat, selection: IslandSelection
    ) {
        let inset = screen.maxY - workArea.maxY
        let menu = inset > 0 && inset <= 54 ? inset : fallbackHeight
        barHeight = ceil(max(safeTop, menu, 22))
        if safeTop > 0, let left, let right, right.minX > left.maxX {
            cameraWidth = ceil(right.minX - left.maxX)
            top = CGPoint(x: (right.minX + left.maxX) / 2, y: screen.maxY)
        } else {
            // A display can report an inset before the auxiliary areas are available.
            cameraWidth = safeTop > 0 ? ceil(safeTop * 6.5) : 0
            top = CGPoint(x: screen.midX, y: screen.maxY)
        }
        visible = CGRect(
            x: workArea.minX, y: workArea.minY, width: workArea.width,
            height: screen.maxY - barHeight - workArea.minY)
        self.selection = selection
    }

    @MainActor init(_ screen: NSScreen, selection: IslandSelection) {
        self.init(
            screen: screen.frame, workArea: screen.visibleFrame, safeTop: screen.safeAreaInsets.top,
            left: screen.auxiliaryTopLeftArea, right: screen.auxiliaryTopRightArea,
            fallbackHeight: NSStatusBar.system.thickness, selection: selection)
    }

    // A scaled desktop miniature can use a narrower camera or no cutout.
    static func sample(_ selection: IslandSelection, camera: CGFloat = 0, height: CGFloat = 30) -> Self {
        let rect = CGRect(x: 0, y: 0, width: 1200, height: 800)
        let side = CGRect(x: 0, y: 800 - height, width: (rect.width - camera) / 2, height: height)
        return Self(
            screen: rect, workArea: rect, safeTop: camera > 0 ? height : 0,
            left: side, right: side.offsetBy(dx: side.width + camera, dy: 0),
            fallbackHeight: height, selection: selection)
    }

    var split: Int { selection.items.count / 2 }
    var compactSize: CGSize {
        func length(_ entries: ArraySlice<IslandMetric>) -> CGFloat {
            entries.reduce(0) { $0 + ($1 == .quota ? 58 : 42) }
        }
        let items = selection.items
        let width: CGFloat
        if cameraWidth == 0 {
            width = max(92, length(items[...]) + 32)
        } else if items.count == 1 {
            width = cameraWidth + 2 * 64
        } else {
            width = cameraWidth + 2 * (max(length(items[..<split]), length(items[split...])) + 20)
        }
        return CGSize(width: ceil(width / 2) * 2, height: barHeight)
    }

    var expandedSize: CGSize {
        CGSize(
            width: max(368, compactSize.width + 28),
            height: barHeight + 20 + 32 * CGFloat(selection.items.count))
    }

    func size(at progress: CGFloat) -> CGSize {
        let start = compactSize
        let end = expandedSize
        return CGSize(
            width: start.width + (end.width - start.width) * progress,
            height: start.height + (end.height - start.height) * progress)
    }

    func hoverProgress(height: CGFloat) -> CGFloat {
        min(1, max(0, (height - barHeight) / (expandedSize.height - barHeight)))
    }

    func rect(expanded: Bool) -> CGRect {
        let size = expanded ? expandedSize : compactSize
        return CGRect(
            x: (top.x - size.width / 2).rounded(), y: top.y - size.height,
            width: size.width, height: size.height)
    }
}

/// Concave shoulders meet the display edge, with rounded corners along the base.
struct IslandOutline: Shape {
    static let shoulder: CGFloat = 7
    let radius: CGFloat
    func path(in rect: CGRect) -> Path {
        let a = Self.shoulder
        let l = rect.minX + a
        let r = rect.maxX - a
        let t = rect.minY
        let b = rect.maxY
        let c = max(0, min(radius, rect.height - a, (r - l) / 2))
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: t))
        path.addQuadCurve(to: CGPoint(x: l, y: t + a), control: CGPoint(x: l, y: t))
        path.addLine(to: CGPoint(x: l, y: b - c))
        path.addQuadCurve(to: CGPoint(x: l + c, y: b), control: CGPoint(x: l, y: b))
        path.addLine(to: CGPoint(x: r - c, y: b))
        path.addQuadCurve(to: CGPoint(x: r, y: b - c), control: CGPoint(x: r, y: b))
        path.addLine(to: CGPoint(x: r, y: t + a))
        path.addQuadCurve(to: CGPoint(x: rect.maxX, y: t), control: CGPoint(x: r, y: t))
        path.closeSubpath()
        return path
    }
}
