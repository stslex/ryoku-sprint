import RyokuDesign
import SwiftUI

private let rowHeight: CGFloat = 38
private let listPadding: CGFloat = 8
extension MenuOrder {
    fileprivate var contentHeight: CGFloat { CGFloat(entries.count + filters.count) * rowHeight }
}

extension Store {
    var panelFiltersHeight: CGFloat { MenuOrder.sections(tab).contentHeight + 2 * listPadding }

    func resetPanelFilters() {
        let kind = MenuOrder.sections(tab)
        let defaults = [SectionID.tasks, .pulls, .agents][tab].defaults
        let keys = kind.defaults.compactMap(kind.visibilityKey) + kind.filters.map(\.0)
        var values = defaults.filter { keys.contains($0.key) }
        if kind == .agents { values["hiddenStates"] = defaults["hiddenStates"] }
        if keys.contains("prioritize") { values["prioritize"] = SectionID.appearance.defaults["prioritize"] }
        values[kind.rawValue] = [String]()
        patch(values)
    }
}

struct PanelEditor: View {
    @ObservedObject var store: Store

    var body: some View {
        MenuOrderList(store: store, kind: .sections(store.tab))
            .id(store.tab)
            .padding(.horizontal, RyokuMetrics.inset)
            .padding(.vertical, listPadding)
    }
}

/// Native list reordering keeps the insertion indicator and edge autoscroll, including in a short popover.
struct MenuOrderList: View {
    @ObservedObject var store: Store
    let kind: MenuOrder
    @Environment(\.ryokuMotion) private var motion

    private var inSettings: Bool { kind == .tabs || kind == .bar }

    var body: some View {
        let ids = store.dashboard.order(kind)
        let names = Dictionary(uniqueKeysWithValues: kind.entries)
        func move(_ source: IndexSet, _ destination: Int) {
            guard source.allSatisfy(ids.indices.contains), (0...ids.count).contains(destination) else {
                return
            }
            var next = ids
            next.move(fromOffsets: source, toOffset: destination)
            if next != ids { store.patch([kind.rawValue: next]) }
        }

        return List {
            ForEach(ids, id: \.self) { id in
                let name = names[id] ?? id
                let index = ids.firstIndex(of: id) ?? 0
                HStack(spacing: 8) {
                    MenuGrip(title: name, index: index, count: ids.count) { step in
                        move(IndexSet(integer: index), step < 0 ? index - 1 : index + 2)
                    }
                    row(id, name).clipShape(RyokuMetrics.rowShape)
                }
                .frame(maxWidth: .infinity, minHeight: rowHeight, alignment: .leading)
                .contentShape(Rectangle())
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            }.onMove(perform: move)

            ForEach(kind.filters, id: \.0) { key, name in
                Switches(store: store, choices: [(key, name)])
                    .frame(minHeight: rowHeight)
                    .clipShape(RyokuMetrics.rowShape)
                    .padding(.leading, 4)
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
            }
        }
        .listStyle(.plain)
        .contentMargins(.all, 0, for: .scrollContent)
        .scrollContentBackground(.hidden)
        .scrollDisabled(inSettings)
        .frame(height: inSettings ? kind.contentHeight : nil)
        .toggleStyle(RyokuSwitchStyle(height: rowHeight, inset: 0)).controlSize(.small)
        .animation(motion.settle, value: ids)
    }

    @ViewBuilder private func row(_ id: String, _ name: String) -> some View {
        if let key = kind.visibilityKey(id) {
            Switches(store: store, choices: [(key, name)], inPanel: !inSettings)
        } else if kind == .agents && agentStates.contains(where: { $0.0 == id }) {
            Switches(store: store, choices: [(id, name)], list: "hiddenStates", hidden: true, inPanel: true)
        } else if kind == .tabs {
            let symbol = ["issues": "checklist", "pulls": "arrow.triangle.branch", "agents": "cpu"][id]
            PreferenceLabel(title: name, symbol: symbol ?? "rectangle", color: RyokuInk.accent)
        } else {
            Text(name)
        }
    }
}

private struct MenuGrip: View {
    let title: String
    let index: Int
    let count: Int
    let move: (Int) -> Void
    @State private var hovering = false
    @Environment(\.ryokuMotion) private var motion

    private func adjust(_ step: Int) {
        if (0..<count).contains(index + step) { move(step) }
    }

    var body: some View {
        Image(systemName: "line.3.horizontal")
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(hovering ? RyokuInk.accent : .secondary)
            .frame(width: 32, height: 32)
            .background(
                RyokuInk.accent.opacity(hovering ? 0.1 : 0),
                in: RoundedRectangle(cornerRadius: 8, style: .continuous)
            )
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
            .animation(motion.quick, value: hovering)
            .focusable()
            .onKeyPress(keys: [.upArrow, .downArrow]) { press in
                adjust(press.key == .upArrow ? -1 : 1)
                return .handled
            }
            .accessibilityLabel(L("Позиция «\(title)»", "Position of \(title)"))
            .accessibilityValue(L("\(index + 1) из \(count)", "\(index + 1) of \(count)"))
            .accessibilityAdjustableAction { adjust($0 == .increment ? 1 : -1) }
    }
}
