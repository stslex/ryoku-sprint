import RyokuDesign
import SwiftUI

enum MenuPart: Hashable {
    case header, footer
    case page(Int)
}

private struct MenuHeights: PreferenceKey {
    static let defaultValue: [MenuPart: CGFloat] = [:]
    static func reduce(value: inout [MenuPart: CGFloat], nextValue: () -> [MenuPart: CGFloat]) {
        value.merge(nextValue()) { _, new in new }
    }
}

extension View {
    func measureMenuPart(_ part: MenuPart) -> some View {
        background {
            GeometryReader { proxy in
                Color.clear.preference(key: MenuHeights.self, value: [part: proxy.size.height.rounded(.up)])
            }
        }
    }
}

/// When the panel reaches the real menu bar button, hold its geometry still and
/// let the button show through. The pinned preview owns its collapsed capsule.
struct MenuPhase {
    let expansion: CGFloat
    let opacity: CGFloat

    init(progress: CGFloat, desktop: Bool) {
        let landing: CGFloat = desktop ? 0.18 : 0
        let travel = max(0, (progress - landing) / (1 - landing))
        // Ease the edges to rest before crossfading over the stationary button.
        let brake = min(1, travel / 0.30)
        expansion = travel * brake * (2 - brake)
        if desktop {
            // Progress is already eased. Leave a transparent frame before orderOut.
            opacity = min(1, max(0, (progress - 0.015) / (landing - 0.015)))
        } else {
            opacity = 1
        }
    }

    static let closing = Animation.timingCurve(0.35, 0, 0.42, 1, duration: 0.33)
}

/// The status item and the expanded menu share one continuous shape. The panel
/// always lays out at its final width so text doesn't wrap while the edges move.
struct MenuSurface: View {
    @ObservedObject var store: Store
    @ObservedObject var updates: Updates
    let presented: Bool
    let origin: UnitPoint
    var sourceSize = CGSize(width: 156, height: 24)
    var lift: CGFloat = 0
    var desktop = false
    var island: IslandLayout?
    var strip: StatusStrip?
    var onHeightChange: (CGFloat) -> Void = { _ in }
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var heights: [MenuPart: CGFloat] = [:]

    private var animated: Bool { !reduced && store.options.flag("animateTabs", true) }

    private func height(in available: CGFloat) -> CGFloat {
        let header = heights[.header] ?? 118
        let editing = store.layer == .filters
        let rows = editing ? store.panelFiltersHeight : heights[.page(store.index)] ?? available
        let footer = editing && store.feedback.isEmpty ? 0 : (heights[.footer] ?? 44) + 1
        return min(available, max(260, header + 1 + rows + footer + 4))
    }

    var body: some View {
        GeometryReader { proxy in
            let target = height(in: proxy.size.height)
            Panel(store: store, updates: updates)
                .transaction { $0.animation = nil }
                .modifier(
                    MenuMorph(
                        progress: presented ? 1 : 0, height: target,
                        width: proxy.size.width, origin: origin, sourceSize: sourceSize,
                        lift: lift, desktop: desktop, strip: strip, metrics: store.dashboard.metrics,
                        onHeightChange: onHeightChange,
                        island: island.map { ($0, IslandSummary(store: store)) })
                )
                .animation(animated ? .smooth(duration: 0.30) : nil, value: target)
                .transaction(value: presented) { transaction in
                    if !animated {
                        transaction.animation = nil
                    } else if presented {
                        transaction.animation = .spring(duration: 0.54, bounce: 0.14)
                    } else if !desktop {
                        transaction.animation = MenuPhase.closing
                    }
                }
                .onPreferenceChange(MenuHeights.self) { heights = $0 }
                .allowsHitTesting(presented)
                .accessibilityHidden(!presented)
        }
    }
}

private struct MenuMorph: ViewModifier, Animatable {
    var progress, height: CGFloat
    let width: CGFloat
    let origin: UnitPoint
    let sourceSize: CGSize
    let lift: CGFloat
    let desktop: Bool
    let strip: StatusStrip?
    let metrics: [Metric]
    let onHeightChange: (CGFloat) -> Void
    let island: (IslandLayout, IslandSummary)?
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.colorScheme) private var scheme

    nonisolated var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { .init(progress, height) }
        set {
            progress = newValue.first
            height = newValue.second
        }
    }

    func body(content: Content) -> some View {
        Group {
            if let (layout, summary) = island {
                docked(content, layout: layout, summary: summary)
            } else {
                standard(content)
            }
        }
        .onChange(of: height, initial: true) { onHeightChange(height) }
    }

    /// The black band stays anchored to the screen throughout the transition.
    /// The menu grows below it, with its first control clear of the camera.
    private func docked(_ content: Content, layout: IslandLayout, summary: IslandSummary) -> some View {
        let travel = MenuPhase(progress: progress, desktop: false).expansion
        let p = min(1, travel)
        let expand = p * (2 - p)
        let hover = layout.hoverProgress(height: sourceSize.height)
        let start = 12 + 13 * hover
        let radius = start + (28 - start) * expand
        let shape = IslandOutline(radius: radius)
        let ears = 2 * IslandOutline.shoulder
        let w = sourceSize.width + (width + ears - sourceSize.width) * expand
        let h = sourceSize.height + (height + lift - sourceSize.height) * travel * (0.50 + p * 0.50)
        let bodyHeight = max(0, h - lift)
        // On the return to a compact island there are no hover details to
        // crossfade against. Keep the menu visible until its last few points.
        let reveal = min(1, max(0, (p - 0.08 * hover) / 0.52))
        return ZStack(alignment: .top) {
            content
                .frame(width: width, height: height, alignment: .top)
                .scaleEffect(min(1, (w - ears) / width), anchor: .top)
                .frame(width: w - ears, height: bodyHeight, alignment: .top)
                .clipped()
                .background {
                    if opaque {
                        Color(nsColor: .windowBackgroundColor)
                    } else if desktop {
                        MenuMaterial(radius: 0)
                    } else {
                        Rectangle().fill(.regularMaterial)
                    }
                }
                .opacity(reveal)
                .padding(.top, lift)
            IslandContents(
                summary: summary, layout: layout, width: w, progress: hover,
                detailOpacity: max(0, 1 - p / 0.36)
            )
            .frame(width: w, height: h, alignment: .top)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
        .frame(width: w, height: h, alignment: .top)
        .background {
            VStack(spacing: 0) {
                Color.black.frame(height: lift)
                Color.black.opacity(1 - reveal)
            }
        }
        .clipShape(shape)
        .contentShape(.interaction, shape)
        .background {
            shape.fill(.black.opacity(0.06)).shadow(color: .black.opacity(0.18), radius: 11 * p, y: 5 * p)
        }
        .offset(y: -lift)
        .frame(width: width, height: height, alignment: .top)
    }

    private func standard(_ content: Content) -> some View {
        let phase = MenuPhase(progress: progress, desktop: desktop)
        let opening = phase.expansion
        let p = min(1, opening)
        let expand = 1 - (1 - p) * (1 - p)
        let w = sourceSize.width + (width - sourceSize.width) * expand
        let h = sourceSize.height + (height - sourceSize.height) * opening * (0.50 + p * 0.50)
        let x = (origin.x * width - sourceSize.width / 2) * (1 - expand)
        let startRadius = sourceSize.height / 2
        let radius = startRadius + (28 - startRadius) * expand
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        // Land all shared elements before making the real header visible.
        let reveal = min(1, max(0, (p - 0.62) / 0.24))
        return
            content
            .frame(width: width, height: height, alignment: .top)
            .scaleEffect(w / width, anchor: .top)
            .opacity(reveal)
            .frame(width: w, height: h, alignment: .top)
            .overlayPreferenceValue(RyokuTabAnchors.self) { anchors in
                if reveal < 1 {
                    MenuTransition(
                        strip: strip, metrics: metrics, anchors: anchors,
                        progress: p, sourceSize: sourceSize
                    )
                    .opacity(1 - reveal)
                }
            }
            .background {
                if opaque {
                    Color(nsColor: .windowBackgroundColor)
                } else if desktop {
                    MenuMaterial(radius: radius)
                } else {
                    Rectangle().fill(.regularMaterial)
                }
            }
            .clipShape(shape)
            .contentShape(.interaction, shape)
            .overlay {
                shape.strokeBorder(
                    LinearGradient(
                        colors: [
                            .white.opacity(scheme == .dark ? 0.30 : 0.85),
                            .primary.opacity(0.10), .white.opacity(0.16),
                        ],
                        startPoint: .top, endPoint: .bottom), lineWidth: 0.8
                ).allowsHitTesting(false)
            }
            .background {
                shape.fill(.black.opacity(0.06))
                    .shadow(color: .black.opacity(0.18), radius: 11 * p, y: 5 * p)
            }
            .opacity(phase.opacity)
            .offset(x: x, y: -lift * (1 - p))
            .frame(width: width, height: height, alignment: .topLeading)
    }
}

private struct MenuMaterial: NSViewRepresentable {
    let radius: CGFloat
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.blendingMode = .behindWindow
        view.material = .popover
        view.state = .active
        view.wantsLayer = true
        view.layer?.masksToBounds = true
        view.layer?.cornerCurve = .continuous
        return view
    }
    func updateNSView(_ view: NSVisualEffectView, context: Context) {
        view.layer?.cornerRadius = radius
    }
}
