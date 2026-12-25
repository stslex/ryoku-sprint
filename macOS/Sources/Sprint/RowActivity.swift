import RyokuDesign
import SwiftUI

struct AgentActivity {
    let action, phase: String?
    let steps, tokens, elapsed: Int?
    let context: (used: Int, size: Int)?

    init?(_ row: Object, title: String) {
        func distinct(_ key: String) -> String? {
            let value = row.str(key).trimmingCharacters(in: .whitespacesAndNewlines)
            let state = agentStateLabels[row.str("state")]
            let labels = [title, row.str("name"), state?.0 ?? "", state?.1 ?? "", "Готово", "Done"]
            guard !labels.contains(where: { $0.caseInsensitiveCompare(value) == .orderedSame }) else {
                return nil
            }
            return value == "Клиент запущен" ? appText(value) : value.nonempty
        }
        func count(_ key: String) -> Int? {
            guard let number = row[key] as? NSNumber, number.intValue >= 0 else { return nil }
            return number.intValue
        }
        action = distinct("activity")
        let stage = distinct("phase")
        phase = stage?.lowercased() == action?.lowercased() ? nil : stage
        steps = count("steps")
        tokens = count("tokens")
        elapsed = count("elapsed")
        if let used = count("used"), let size = count("size"), size > 0 {
            context = (used, size)
        } else {
            context = nil
        }
        if action == nil && phase == nil && steps == nil && tokens == nil && elapsed == nil && context == nil
        {
            return nil
        }
    }
}

struct AgentActivityView: View {
    let activity: AgentActivity
    let running: Bool
    @Environment(\.ryokuMotion) private var motion

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            if let action = activity.action ?? activity.phase {
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    if running {
                        Image(systemName: "bolt.fill").foregroundStyle(RyokuInk.accent)
                            .symbolEffect(.pulse, options: .nonRepeating, value: action)
                            .symbolEffectsRemoved(!motion.enabled)
                            .accessibilityHidden(true)
                    }
                    ViewThatFits(in: .horizontal) {
                        HStack(alignment: .firstTextBaseline) {
                            Text(action).font(RyokuType.section).fixedSize()
                            Spacer(minLength: 8)
                            if let phase = activity.phase, phase != action {
                                Text(phase).foregroundStyle(RyokuInk.secondary).fixedSize()
                            }
                        }
                        VStack(alignment: .leading, spacing: 3) {
                            Text(action).font(RyokuType.section)
                            if let phase = activity.phase, phase != action {
                                Text(phase).foregroundStyle(RyokuInk.secondary)
                            }
                        }
                    }
                    .contentTransition(motion.enabled ? .opacity : .identity)
                    .animation(motion.settle, value: action)
                }
            }
            if activity.steps != nil || activity.tokens != nil || activity.elapsed != nil {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 14) { counters }.fixedSize()
                    VStack(alignment: .leading, spacing: 4) { counters }
                }.foregroundStyle(RyokuInk.secondary)
            }
            if let context = activity.context {
                VStack(spacing: 4) {
                    HStack {
                        Text(L("Контекст", "Context"))
                        Spacer(minLength: 6)
                        HStack(spacing: 4) {
                            number(context.used)
                            Text("/")
                            number(context.size)
                        }
                    }.foregroundStyle(RyokuInk.secondary)
                    ProgressView(value: Double(min(context.used, context.size)), total: Double(context.size))
                        .progressViewStyle(.linear).controlSize(.small).tint(RyokuInk.accent)
                        .animation(motion.settle, value: context.used)
                }
                .accessibilityElement(children: .ignore).accessibilityLabel(L("Контекст", "Context"))
                .accessibilityValue(
                    L("\(context.used) из \(context.size)", "\(context.used) of \(context.size)"))
            }
        }
    }

    @ViewBuilder private var counters: some View {
        if let steps = activity.steps {
            HStack(spacing: 4) {
                Text(L("Шагов", "Steps"))
                number(steps)
            }.accessibilityElement(children: .combine)
        }
        if let tokens = activity.tokens {
            HStack(spacing: 4) {
                Text(L("Токенов", "Tokens"))
                number(tokens)
            }.accessibilityElement(children: .combine)
        }
        if let elapsed = activity.elapsed {
            HStack(spacing: 4) {
                Image(systemName: "timer").accessibilityHidden(true)
                number(elapsed)
                Text(L("с", "s"))
            }.accessibilityElement(children: .ignore).accessibilityLabel(
                L("Прошло \(elapsed) с", "Elapsed time: \(elapsed) s"))
        }
    }

    private func number(_ value: Int) -> some View {
        Text(value, format: .number).monospacedDigit().foregroundStyle(.primary)
            .contentTransition(motion.enabled ? .numericText(value: Double(value)) : .identity)
            .animation(motion.settle, value: value)
    }
}
