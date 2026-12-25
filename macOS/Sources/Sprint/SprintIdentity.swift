import RyokuDesign
import SwiftUI

/// The same geometry drives the menu template, static artwork and live sprint.
enum SprintRing {
    static func shape(size: CGFloat, progress: SprintProgress? = nil) -> RingSegments {
        if let progress {
            return RingSegments(
                fraction: progress.fraction, count: min(20, progress.total),
                firstCenter: .degrees(-45), gap: .radians(0.115),
                lineWidth: size * 0.102, cornerRadius: size * 0.024)
        }
        // The 484-unit mark in the app icon has an accent on one of eight equal pieces.
        return RingSegments(
            fraction: 1.0 / 8, count: 8, firstCenter: .degrees(-45), gap: .degrees(11),
            lineWidth: size * 70 / 484, cornerRadius: size * 14 / 484)
    }
}

struct SprintMark: View {
    let size: CGFloat
    var progress: SprintProgress?
    @Environment(\.ryokuPalette) private var palette
    @Environment(\.ryokuMotion) private var motion
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let ring = SprintRing.shape(size: size, progress: progress)
        let ink = palette.primary
        let track = progress == nil ? ink : ink.opacity(contrast == .increased ? 0.38 : 0.22)
        ZStack {
            ring.track.fill(track)
            ring.fill(palette.selection.gradient)
                .animation(motion.emphasis, value: progress?.done)
            if let progress { fraction(progress) }
        }
        .frame(width: size, height: size)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(L("Прогресс спринта", "Sprint progress"))
        .accessibilityValue(progress?.description ?? "")
        .accessibilityHidden(progress == nil)
    }

    @ViewBuilder private func fraction(_ progress: SprintProgress) -> some View {
        if progress.counts.count > 5 {
            VStack(spacing: 0) {
                CountText(progress.done)
                RyokuDivider().frame(width: size * 0.43)
                CountText(progress.total)
            }
            .font(.system(size: size * 0.225, weight: .semibold, design: .rounded))
            .lineLimit(1).minimumScaleFactor(0.65).frame(width: size * 0.57)
        } else {
            Text(verbatim: progress.counts)
                .font(.system(size: size * 0.31, weight: .bold, design: .rounded)).monospacedDigit()
                .lineLimit(1).minimumScaleFactor(0.6).frame(width: size * 0.69)
                .contentTransition(motion.enabled ? .numericText(value: Double(progress.done)) : .identity)
                .animation(motion.settle, value: progress)
        }
    }
}

/// A common, quiet light source behind navigation, independent of status colors.
struct IceGlow: View {
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.ryokuPalette) private var palette

    var body: some View {
        if !opaque {
            ZStack {
                RadialGradient(
                    colors: [palette.selection.opacity(0.16), .clear], center: .topLeading,
                    startRadius: 0, endRadius: 290)
                LinearGradient(
                    colors: [.white.opacity(0.06), .clear, palette.selection.opacity(0.055)],
                    startPoint: .topLeading, endPoint: .bottomTrailing)
            }
            .allowsHitTesting(false)
        }
    }
}

/// Navigation symbols share a neutral glass surface. Only the active one picks up blue.
struct SectionGlyph: View {
    let section: SectionID
    let size: CGFloat
    let selected: Bool
    @Environment(\.ryokuMotion) private var motion
    @Environment(\.ryokuPalette) private var palette
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: size * 0.29, style: .continuous)
        let tint = selected ? palette.selection : palette.primary
        Group {
            if section == .overview {
                SprintMark(size: size * 0.65)
            } else {
                Image(systemName: section.info.1)
                    .font(.system(size: size * 0.52, weight: .semibold))
                    .foregroundStyle(tint)
                    .symbolEffect(.bounce, options: .nonRepeating, value: selected)
                    .symbolEffectsRemoved(!selected || !motion.enabled)
            }
        }
        .frame(width: size, height: size)
        .background {
            if opaque {
                shape.fill(Color(nsColor: .controlBackgroundColor))
            } else {
                shape.fill(
                    LinearGradient(
                        colors: [
                            .white.opacity(scheme == .dark ? 0.19 : 0.92),
                            .white.opacity(scheme == .dark ? 0.035 : 0.32),
                        ],
                        startPoint: .topLeading, endPoint: .bottomTrailing))
                shape.fill(tint.opacity(selected ? 0.075 : 0.025))
            }
            shape.strokeBorder(tint.opacity(contrast == .increased ? 0.6 : 0.14), lineWidth: 0.75)
        }
        .accessibilityHidden(true)
    }
}
