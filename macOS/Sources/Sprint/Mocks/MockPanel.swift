#if DEBUG && SPRINT_MOCKS
    import SwiftUI
    import RyokuDesign

    /// A persistent copy of the real panel. The menu bar window remains available for focus testing.
    struct MockPanel: View {
        @ObservedObject var store: Store
        @ObservedObject var updates: Updates
        @State private var scenario = MockScenario.normal
        @State private var narrow = false
        @State private var presented = false
        @State private var replay = 0
        @Environment(\.colorScheme) private var scheme

        static var windowTitle: String {
            L("Sprint Preview · Только тестовые данные", "Sprint Preview · Sample data only")
        }

        static func makeWindow(store: Store, updates: Updates) -> NSWindow {
            let root = MockPanel(store: store, updates: updates)
            let window = NSWindow(contentViewController: NSHostingController(rootView: root))
            window.styleMask = [.titled, .closable, .miniaturizable]
            window.title = windowTitle
            window.isReleasedWhenClosed = false
            window.isRestorable = false
            window.center()
            return window
        }

        var body: some View {
            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    Picker(L("Сценарий", "Scenario"), selection: $scenario) {
                        ForEach(MockScenario.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    .onChange(of: scenario) { store.engine.show(scenario, tab: store.tab) }
                    Spacer()
                    Button(L("Повторить открытие", "Replay opening"), systemImage: "play.fill") {
                        replay += 1
                    }.help(L("Повторить открытие панели", "Replay the panel opening animation"))
                    Button(
                        L("Сменить тему", "Switch theme"), systemImage: scheme == .dark ? "sun.max" : "moon"
                    ) {
                        NSApp.appearance = NSAppearance(named: scheme == .dark ? .aqua : .darkAqua)
                    }.help(L("Сменить тему", "Switch theme"))
                    Button(
                        L("Размер панели", "Panel size"),
                        systemImage: narrow
                            ? "arrow.up.left.and.arrow.down.right" : "arrow.down.right.and.arrow.up.left"
                    ) {
                        narrow.toggle()
                    }.help(
                        narrow
                            ? L("Обычная панель", "Standard size") : L("Минимальный размер", "Minimum size"))
                    Button(L("Сбросить", "Reset"), systemImage: "arrow.counterclockwise") {
                        store.engine.show(scenario, reset: true)
                    }.help(L("Сбросить настройки и данные сцены", "Reset scenario data and settings"))
                }
                .labelStyle(.iconOnly)
                .disabled(store.connections.editing || store.connections.busy)
                .padding(.horizontal, 18).frame(height: 50)
                ZStack {
                    LinearGradient(
                        colors: [.indigo.opacity(0.55), .cyan.opacity(0.32), .purple.opacity(0.46)],
                        startPoint: .topLeading, endPoint: .bottomTrailing)
                    let island =
                        store.indicatorMode == .island
                        ? IslandLayout.sample(store.islandSelection, camera: narrow ? 0 : 128) : nil
                    MenuSurface(
                        store: store, updates: updates, presented: presented, origin: .top,
                        sourceSize: island?.compactSize ?? CGSize(width: 156, height: 24),
                        lift: island?.barHeight ?? 0, island: island
                    )
                    .frame(width: narrow ? 320 : 456, height: narrow ? 280 : 594)
                    .padding(.top, island?.barHeight ?? 0)
                    .task(id: replay) {
                        if replay > 0 {
                            presented = false
                            do { try await Task.sleep(for: .milliseconds(430)) } catch { return }
                        } else {
                            await Task.yield()
                        }
                        if !Task.isCancelled { presented = true }
                    }
                }.frame(width: 504, height: 640)
            }
            .ryokuTheme()
            .environment(\.locale, store.language.locale)
        }
    }
#endif
