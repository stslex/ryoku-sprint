#if DEBUG && SPRINT_MOCKS
    import Combine
    import Foundation

    @MainActor final class Updates: ObservableObject {
        @Published var automatic = false
        @Published private(set) var busy = false
        @Published private(set) var available: String?
        @Published private var statusText: () -> String = {
            L(
                "Демо · Проверка и установка выполняются локально.",
                "Demo · Update checks and installation run locally.")
        }
        var status: String { statusText() }
        var prepareToQuit: (() async -> Bool)?

        func recoverIfNeeded() -> Bool { false }
        func markReady() {}

        func check() {
            guard !busy else { return }
            available = nil
            busy = true
            statusText = { L("Демо · Проверка обновлений…", "Demo · Checking for updates…") }
            Task {
                try? await Task.sleep(for: .seconds(1))
                let version = "9.9.9-demo"
                available = version
                statusText = {
                    L(
                        "Демо · Доступно обновление Sprint \(version).",
                        "Demo · Sprint \(version) is available.")
                }
                busy = false
            }
        }

        func install() {
            guard !busy, let version = available else { return }
            busy = true
            statusText = {
                L("Демо · Установка Sprint \(version)…", "Demo · Installing Sprint \(version)…")
            }
            Task {
                try? await Task.sleep(for: .seconds(1))
                available = nil
                statusText = {
                    L(
                        "Демо · Установка завершена. Файлы приложения не изменились.",
                        "Demo · Installation complete. App files are unchanged.")
                }
                busy = false
            }
        }
    }

    @MainActor final class MockConnections {
        // Deliberately omit address, username and token from the decoded request.
        private struct Request: Decodable {
            let id: Int
            let op: String
            let service: String?
            let candidate: Int?
            let confirm: Bool?
        }

        private(set) var configured = Set(services)
        private var found: String?
        private var selected: String?
        private var generation = 0

        func reset(configured: Bool) {
            generation += 1
            self.configured = configured ? Set(services) : []
            found = nil
            selected = nil
        }

        func respond(_ json: String, reply: @escaping (Object) -> Void) {
            let request = try? JSONDecoder().decode(Request.self, from: Data(json.utf8))
            Task { [generation] in
                try? await Task.sleep(for: .milliseconds(260))
                guard let request, self.generation == generation else {
                    reply(["id": request?.id ?? -1, "ok": false, "message": "Демо · Запрос отменён"])
                    return
                }
                var result = response(to: request)
                result["id"] = request.id
                reply(result)
            }
        }

        private func address(_ service: String) -> String { "https://\(service).example.invalid" }

        private var summary: Object {
            var result: Object = [:]
            for service in services {
                let active = configured.contains(service)
                let item: Object = [
                    "configured": active, "address": active ? address(service) : "",
                    "username": active ? "demo" : "",
                ]
                result[service] = item
            }
            return result
        }

        private func response(to request: Request) -> Object {
            let invalid: Object = ["ok": false, "message": "Демо · Проверьте выбранное подключение"]
            switch request.op {
            case "health": return ["ok": true, "healthy": true]
            case "snapshot", "list": return ["ok": true, "services": summary]
            case "forget":
                reset(configured: false)
                return ["ok": true, "services": summary]
            case "discard":
                found = nil
                selected = nil
                return ["ok": true]
            default: break
            }
            guard let service = request.service, services.contains(service) else { return invalid }
            switch request.op {
            case "find":
                found = service
                selected = nil
                let match: Object = [
                    "index": 0, "client": L("Демо MCP", "Demo MCP"), "alias": service,
                    "detail": address(service),
                ]
                return ["ok": true, "candidates": [match]]
            case "select":
                guard found == service, request.candidate == 0 else { return invalid }
                selected = service
                return ["ok": true, "address": address(service), "jenkinsMcp": service == "jenkins"]
            case "import":
                guard selected == service, request.candidate == 0, request.confirm == true else {
                    return invalid
                }
                selected = nil
                configured.insert(service)
            case "save": configured.insert(service)
            case "verify":
                guard configured.contains(service) else { return invalid }
            case "remove":
                configured.remove(service)
                return ["ok": true, "services": summary]
            default: return invalid
            }
            return ["ok": true, "services": summary, "message": "Демо · Подключение проверено"]
        }
    }
#endif
