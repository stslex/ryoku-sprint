#if DEBUG && SPRINT_MOCKS
    import Foundation

    /// Local replacement for the process boundary. Never spawns sprintctl or an external client.
    @MainActor final class Engine {
        var received: ((Object?) -> Void)?
        var stopped: (() -> Void)?
        private(set) var running = false
        private(set) var board = MockBoard()
        private let connections = MockConnections()
        private var refresh: Task<Void, Never>?
        private var animation: Task<Void, Never>?
        private var publishing = false
        var animateAgents: (() -> Bool)?

        func start() throws {
            running = true
            show(.normal)
            animation?.cancel()
            guard animateAgents != nil else { return }
            animation = Task { [weak self] in
                while !Task.isCancelled {
                    do { try await Task.sleep(for: .seconds(3)) } catch { return }
                    guard let self, running else { return }
                    if animateAgents?() == true { send("agents") }
                }
            }
        }

        func quit() {
            running = false
            refresh?.cancel()
            animation?.cancel()
        }

        func drain() async -> Bool {
            quit()
            return true
        }

        func show(_ scenario: MockScenario, tab: Int = 0, reset: Bool = false) {
            refresh?.cancel()
            let next = board.generation + 1
            if reset { board = MockBoard() }
            board.generation = next
            board.refreshing = false
            board.scenario = scenario
            connections.reset(configured: scenario != .setup)
            board.connected = connections.configured
            var snapshot = board.snapshot()
            snapshot["tab"] = tab
            if scenario == .event { snapshot["notices"] = board.events() }
            publish(snapshot)
        }

        func refreshLanguage() {
            guard running else { return }
            publish(board.snapshot())
        }

        private func publish(_ snapshot: Object) {
            guard running else { return }
            // Store.receive may synchronously request an initial poll for the new generation.
            publishing = true
            defer { publishing = false }
            received?(snapshot)
        }

        @discardableResult func send(_ line: String) -> Bool {
            guard running else { return false }
            if line.hasPrefix("connections ") {
                let previous = connections.configured
                connections.respond(String(line.dropFirst("connections ".count))) { [weak self] result in
                    guard let self, running else { return }
                    received?(["connections": result])
                    if previous != connections.configured {
                        board.connected = connections.configured
                        if board.scenario == .setup && !connections.configured.isEmpty {
                            board.scenario = .normal
                        }
                        publish(board.snapshot())
                    }
                }
            } else if line == "agents" {
                guard !publishing, !board.refreshing, board.options.flag("showAgents") else { return true }
                board.advanceAgents()
                publish(board.snapshot())
            } else if line == "refresh" {
                guard !board.refreshing else { return true }
                board.refreshing = true
                publish(board.snapshot())
                refresh = Task { [weak self] in
                    do { try await Task.sleep(for: .milliseconds(950)) } catch { return }
                    guard let self else { return }
                    board.finishRefresh()
                    publish(board.snapshot())
                }
            } else if line.hasPrefix("open ") {
                var snapshot = board.snapshot()
                snapshot["launchError"] = L(
                    "Предпросмотр · Переход в чат отключён", "Preview · Opening chats is disabled")
                publish(snapshot)
            } else if !line.hasPrefix("tab ") && line != "hide-agents" {
                publish(board.command(line))
            }
            return true
        }
    }
#endif
