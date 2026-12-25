import SwiftUI

/// A horizontal rule on a themed surface. A native divider can inherit
/// the secondary label color and turn solid white on a dark material.
public struct RyokuDivider: View {
    @Environment(\.ryokuPalette) private var palette
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.displayScale) private var scale

    public init() {}

    public var body: some View {
        Rectangle()
            .fill(palette.primary.opacity(contrast == .increased ? 0.4 : 0.16))
            .frame(height: 1 / max(1, scale))
            .accessibilityHidden(true)
    }
}

/// Keep the semantic color in a separate layer. macOS desaturates a native
/// tinted glass effect as soon as the application loses focus.
public struct RyokuGlass<Contour: InsettableShape>: View {
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.colorScheme) private var scheme
    private let shape: Contour
    private let tint: Color

    public init(in shape: Contour, tint: Color = .clear) {
        self.shape = shape
        self.tint = tint
    }

    public var body: some View {
        ZStack {
            if opaque {
                shape.fill(Color(nsColor: .controlBackgroundColor))
            } else {
                ControlGlassMaterial()
                    .clipShape(shape)
                shape.fill(.white.opacity(scheme == .dark ? 0.11 : 0.70))
            }
            shape.fill(tint)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

// Limit active appearance to the backdrop. Keyboard focus, hover and the
// enabled state of the controls still follow the window.
private struct ControlGlassMaterial: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.blendingMode = .withinWindow
        view.material = .popover
        view.state = .active
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {}
}

/// A single shared material for related controls. Content rows stay on the base surface.
public struct GlassBar<Content: View>: View {
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.colorSchemeContrast) private var contrast
    private let content: Content
    public init(@ViewBuilder content: () -> Content) { self.content = content() }

    public var body: some View {
        HStack(spacing: 2) { content }
            .padding(3)
            .ryokuTheme()
            .background {
                Color.clear.modifier(ControlSurface(opaque: opaque, outlined: contrast == .increased))
            }
    }
}

struct ControlSurface: ViewModifier {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.ryokuPalette) private var palette
    let opaque: Bool
    let outlined: Bool
    func body(content: Content) -> some View {
        content
            .background { RyokuGlass(in: Capsule()) }
            .overlay {
                if !opaque {
                    Capsule().strokeBorder(
                        LinearGradient(
                            colors: [
                                .white.opacity(scheme == .dark ? 0.30 : 0.85),
                                .white.opacity(0.03), .white.opacity(0.15),
                            ],
                            startPoint: .top, endPoint: .bottom), lineWidth: 0.8
                    )
                    .allowsHitTesting(false)
                }
            }
            .shadow(color: .black.opacity(opaque ? 0 : scheme == .dark ? 0.15 : 0.09), radius: 3, y: 1)
            .overlay {
                if outlined || opaque {
                    Capsule().strokeBorder(palette.primary.opacity(outlined ? 0.55 : 0.19)).allowsHitTesting(
                        false)
                }
            }
    }
}

/// Keeps the hit area still while the label responds to the pointer.
public struct ControlPressStyle: ButtonStyle {
    private let active: Bool
    public init(active: Bool = false) { self.active = active }
    public func makeBody(configuration: Configuration) -> some View {
        Press(configuration: configuration, active: active)
    }

    private struct Press: View {
        @Environment(\.ryokuMotion) var motion
        @Environment(\.ryokuPalette) var palette
        @Environment(\.isEnabled) var enabled
        @State private var hovered = false
        let configuration: Configuration
        let active: Bool
        var body: some View {
            configuration.label
                .scaleEffect(motion.enabled && configuration.isPressed ? 0.93 : 1)
                .foregroundStyle(active ? palette.selection : palette.primary)
                .background {
                    Capsule().fill(active ? palette.selection.opacity(0.15) : Color.clear)
                    Capsule().fill(
                        palette.primary.opacity(
                            configuration.isPressed ? 0.12 : hovered && enabled ? 0.07 : 0))
                }
                .contentShape(Rectangle())
                .opacity(enabled ? 1 : 0.55)
                .onHover { hovered = $0 }
                .animation(motion.quick, value: hovered)
                .animation(motion.quick, value: configuration.isPressed)
        }
    }
}

public struct StatusGlyph: View {
    @Environment(\.ryokuMotion) private var motion
    @Environment(\.colorSchemeContrast) private var contrast
    private let symbol: String
    private let tint: Color
    private let size: CGFloat

    public init(_ symbol: String, tint: Color, size: CGFloat = 30) {
        self.symbol = symbol
        self.tint = tint
        self.size = size
    }

    public var body: some View {
        let shape = RoundedRectangle(cornerRadius: size * 0.32, style: .continuous)
        Image(systemName: symbol)
            .font(.system(size: size * 0.51, weight: .semibold))
            .symbolRenderingMode(.hierarchical)
            .foregroundStyle(contrast == .increased ? .primary : tint)
            .contentTransition(motion.enabled ? .symbolEffect(.replace) : .identity)
            .animation(motion.settle, value: symbol)
            .frame(width: size, height: size)
            .background(tint.gradient.opacity(0.14), in: shape)
            .overlay(shape.strokeBorder(tint.opacity(contrast == .increased ? 0.7 : 0.13), lineWidth: 0.75))
    }
}

public struct ProgressRing<Content: View>: View {
    @Environment(\.ryokuMotion) private var motion
    private let fraction: Double
    private let tint: Color
    private let start: Color
    private let segments: Int?
    private let content: Content
    public init(
        value: Double, tint: Color = RyokuInk.accent, start: Color? = nil, segments: Int? = nil,
        @ViewBuilder content: () -> Content
    ) {
        self.segments = segments
        self.start = start ?? tint
        self.fraction = value.isFinite ? min(1, max(0, value)) : 0
        self.tint = tint
        self.content = content()
    }

    public var body: some View {
        ZStack {
            let line = StrokeStyle(lineWidth: 3, lineCap: .round)
            RingArc(fraction: 1, segments: segments).stroke(tint.opacity(0.16), style: line)
            RingArc(fraction: fraction, segments: segments)
                .stroke(
                    AngularGradient(
                        colors: [start, tint], center: .center, startAngle: .degrees(-90),
                        endAngle: .degrees(-90 + 360 * fraction)), style: line
                )
                .animation(motion.emphasis, value: fraction)
            content
        }.aspectRatio(1, contentMode: .fit)
    }
}

private struct RingArc: Shape {
    var fraction: Double
    let segments: Int?
    var animatableData: Double {
        get { fraction }
        set { fraction = newValue }
    }

    func path(in rect: CGRect) -> Path {
        let radius = max(0, min(rect.width, rect.height) / 2 - 1.5)
        let center = CGPoint(x: rect.midX, y: rect.midY)
        guard radius > 0, fraction > 0 else { return Path() }
        // Keep the gaps legible even for sprints with hundreds of tasks.
        let count = max(1, min(segments ?? 1, Int(2 * .pi * radius / 5.5)))
        let step = 360 / Double(count)
        let gap = count > 1 ? min(step * 0.8, 6.25 * 180 / (.pi * radius)) : 0
        var path = Path()
        for index in 0..<count {
            let fill = min(1, fraction * Double(count) - Double(index))
            if fill <= 0 { break }
            let start = -90 + Double(index) * step + gap / 2
            let radians = start * .pi / 180
            path.move(to: CGPoint(x: center.x + radius * cos(radians), y: center.y + radius * sin(radians)))
            path.addArc(
                center: center, radius: radius, startAngle: .degrees(start),
                endAngle: .degrees(start + fill * (step - gap)), clockwise: false)
        }
        return path
    }
}

public struct ActivityRing: View {
    @Environment(\.ryokuMotion) private var motion
    private let size: CGFloat
    public init(size: CGFloat = 16) { self.size = size }

    public var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: !motion.enabled)) { context in
            let phase = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1)
            Circle().trim(from: 0.04, to: 0.96)
                .stroke(
                    AngularGradient(
                        colors: [RyokuInk.accent.opacity(0.08), RyokuInk.accent],
                        center: .center), style: StrokeStyle(lineWidth: size * 0.115, lineCap: .round)
                )
                .rotationEffect(.degrees(motion.enabled ? 360 * phase : 0))
                .padding(size * 0.06)
        }.frame(width: size, height: size).accessibilityHidden(true)
    }
}
