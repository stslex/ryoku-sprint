import RyokuDesign
import SwiftUI

// The menu bar, its miniature and the shared transition all use the same monochrome mark.
extension Metric {
    private static let template: NSImage = {
        let image = NSImage(size: NSSize(width: 16, height: 16), flipped: true) { _ in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            let rect = CGRect(x: 1, y: 1, width: 14, height: 14)
            let ring = SprintRing.shape(size: rect.width)
            // NSTextAttachment can draw a template directly, without applying
            // the status button's tint. Resolve the same ink as the count here.
            let ink = NSColor.labelColor
            context.setFillColor(ink.cgColor)
            context.addPath(ring.track.path(in: rect).cgPath)
            context.fillPath()
            context.setFillColor(ink.withAlphaComponent(1).cgColor)
            context.addPath(ring.path(in: rect).cgPath)
            context.fillPath()
            return true
        }
        image.cacheMode = .never
        image.isTemplate = true
        return image
    }()

    private var usesMark: Bool { id == "app" || id == "barIssues" }

    func barIcon(override: String? = nil) -> NSImage? {
        if override == nil && usesMark { return Self.template }
        return NSImage(systemSymbolName: override ?? symbol, accessibilityDescription: label)?
            .withSymbolConfiguration(.init(pointSize: 13, weight: .medium))
    }

    @ViewBuilder func barGlyph(override: String? = nil, size: CGFloat = 13) -> some View {
        if override == nil && usesMark {
            Image(nsImage: Self.template).renderingMode(.template).resizable().frame(
                width: size + 2, height: size + 2)
        } else {
            Image(systemName: override ?? symbol).font(.system(size: size, weight: .medium))
        }
    }
}

/// Positions relative to the center of the actual status button, including
/// optional labels, the preview prefix and any hidden or reordered metrics.
struct StatusStrip {
    let title: NSAttributedString
    let centers: [String: (symbol: CGFloat, count: CGFloat)]
    let captions: [(text: String, x: CGFloat)]
    let leadingSymbol: String?

    init(metrics: [Metric], style: String, leadingSymbol: String? = nil) {
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium),
            .foregroundColor: NSColor.labelColor,
        ]
        self.leadingSymbol = leadingSymbol
        var labels: [(String, CGFloat)] = []
        func compose(details: Bool) -> (NSAttributedString, [String: (CGFloat, CGFloat)]) {
            labels.removeAll()
            let result = NSMutableAttributedString()
            var points: [String: (CGFloat, CGFloat)] = [:]
            func append(_ text: String) {
                result.append(NSAttributedString(string: text, attributes: attributes))
            }
            func caption(_ text: String) {
                let start = result.size().width
                append(text)
                labels.append((text, (start + result.size().width) / 2))
            }
            #if DEBUG && SPRINT_MOCKS
                caption(L("Демо", "Demo"))
                append("  ")
            #endif
            for (index, metric) in metrics.enumerated() {
                if index > 0 { append("  ") }
                let attachment = NSTextAttachment()
                attachment.image = metric.barIcon(override: index == 0 ? leadingSymbol : nil)
                attachment.bounds = CGRect(x: 0, y: -3, width: 16, height: 16)
                let iconX = result.size().width + attachment.bounds.width / 2
                result.append(NSAttributedString(attachment: attachment))
                if details {
                    append(" ")
                    caption(metric.label)
                }
                if !metric.value.isEmpty { append(" ") }
                let countX = result.size().width
                append(metric.value)
                points[metric.id] = (iconX, (countX + result.size().width) / 2)
            }
            let mid = result.size().width / 2
            return (result, points.mapValues { ($0.0 - mid, $0.1 - mid) })
        }
        let detailed = style == "detail" || style == "attention"
        var (text, positions) = compose(details: detailed)
        if detailed && text.size().width > 220 { (text, positions) = compose(details: false) }
        title = text
        centers = positions
        let mid = text.size().width / 2
        captions = labels.map { ($0.0, $0.1 - mid) }
    }
}

/// Each bar item flies to the measured symbol and badge of its own tab.
/// The bell has no count, and narrow layouts can omit a tab symbol.
struct MenuTransition: View {
    let strip: StatusStrip?
    let metrics: [Metric]
    let anchors: RyokuTabAnchors.Value
    let progress: CGFloat
    let sourceSize: CGSize

    var body: some View {
        GeometryReader { proxy in
            // The symbols must clear the label positions before the captions return.
            let t = min(1, max(0, (progress - 0.06) / 0.56))
            let center = proxy.size.width / 2
            if let start = anchors[.trackStart], let end = anchors[.trackEnd] {
                let a = proxy[start]
                let b = proxy[end]
                let size = CGSize(width: abs(b.x - a.x), height: abs(b.y - a.y))
                let target = CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)
                Capsule()
                    .fill(.primary.opacity(0.065))
                    .overlay { Capsule().strokeBorder(.white.opacity(0.24 * (1 - t)), lineWidth: 0.8) }
                    .frame(
                        width: sourceSize.width + (size.width - sourceSize.width) * t,
                        height: sourceSize.height + (size.height - sourceSize.height) * t
                    )
                    .position(point(from: center, to: target, t: t))
            }
            // Only the optional text needs to fade in. Redrawing the title as a
            // bitmap would replace the live symbols with untinted attachments.
            if let strip {
                ForEach(strip.captions, id: \.text) { caption in
                    Text(verbatim: caption.text)
                        .font(.system(size: 12, weight: .medium))
                        .fixedSize()
                        .position(x: center + caption.x, y: sourceSize.height / 2)
                        .opacity(max(0, 1 - progress / 0.06))
                }
            }
            ForEach(Array(metrics.enumerated()), id: \.element.id) { index, metric in
                let tab = ["app": 0, "barIssues": 0, "barPrs": 1, "barAgents": 2, "barAttention": 3][
                    metric.id]
                let offset = strip?.centers[metric.id]
                let x = center + (CGFloat(index) - CGFloat(metrics.count - 1) / 2) * 36
                let symbol = tab.flatMap { anchors[.symbol($0)] }.map { proxy[$0] }
                let count = tab.flatMap { anchors[.count($0)] }.map { proxy[$0] }
                // Keep fading pairs together so a moving icon never crosses its own value.
                let iconTarget = symbol ?? count.map { CGPoint(x: $0.x - 16, y: $0.y) }
                let countTarget = count ?? symbol.map { CGPoint(x: $0.x + 16, y: $0.y) }
                metric.barGlyph(override: index == 0 ? strip?.leadingSymbol : nil)
                    .position(point(from: offset.map { center + $0.symbol } ?? x - 6, to: iconTarget, t: t))
                    .opacity(symbol == nil ? max(0, 1 - t * 2) : 1)
                Text(metric.value)
                    .font(.system(size: 12, weight: .medium)).monospacedDigit()
                    .position(point(from: offset.map { center + $0.count } ?? x + 9, to: countTarget, t: t))
                    .opacity(count == nil ? max(0, 1 - t * 2) : 1)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func point(from x: CGFloat, to target: CGPoint?, t: CGFloat) -> CGPoint {
        let y = sourceSize.height / 2
        guard let target else { return CGPoint(x: x, y: y) }
        return CGPoint(x: x + (target.x - x) * t, y: y + (target.y - y) * t)
    }
}
