#if DEBUG && SPRINT_MOCKS
    import Foundation

    enum MockScenario: CaseIterable {
        case normal, long, empty, setup, loading, offline, event

        var title: String {
            switch self {
            case .normal: L("Рабочий день", "Workday")
            case .long: L("Длинный список", "Long list")
            case .empty: L("Пусто", "Empty")
            case .setup: L("Без подключений", "No connections")
            case .loading: L("Загрузка", "Loading")
            case .offline: L("Ошибка сети", "Network error")
            case .event: L("События", "Events")
            }
        }
    }

    /// A synthetic watch stream. Settings, marks and the last archive action live only in this instance.
    @MainActor final class MockBoard {
        var scenario: MockScenario = .normal {
            didSet {
                guard oldValue != scenario else { return }
                completed.removeAll()
                step = 0
                marks.removeAll()
                undo.removeAll()
            }
        }
        var options: Object = SectionID.allCases.reduce(into: Object()) { values, section in
            values.merge(section.defaults) { _, value in value }
        }
        var refreshing = false
        var connected = Set(services)
        private var completed: Set<String> = []
        private var step = 0
        private let jiraSite = "https://jira.example.invalid"
        private let bitbucketSite = "https://bitbucket.example.invalid"
        private let now = Int(Date().timeIntervalSince1970)
        var generation = 1
        private var marks: [String: String] = [:]
        private var undo: Set<String> = []
        private var blank: Bool { scenario == .empty || scenario == .loading }

        init() { options["limitProviders"] = ["codex"] }

        func advanceAgents() {
            if options.flag("showAgents"), !blank, !completed.contains("TASK-3308") { step += 1 }
        }

        func finishRefresh() {
            refreshing = false
            advanceAgents()
            guard scenario != .offline else { return }
            // Advance real rows. Blocked work stays pending until the scene is reset.
            let rows = grouped(issues())
            for group in ["review", "todo", "active"] {
                if let row = rows.first(where: { $0.str("group") == group }) {
                    completed.insert(row.str("id"))
                    for child in row.rows("children") { completed.insert(child.str("id")) }
                    return
                }
            }
        }

        private func issues() -> [Object] {
            guard !blank, scenario != .setup, connected.contains("jira") else { return [] }
            func issue(
                _ number: Int, _ title: String, _ group: String, _ status: String,
                parent: String = ""
            ) -> Object {
                let id = "TASK-\(number)"
                return [
                    "id": id, "title": title, "url": jiraSite + "/browse/" + id,
                    "group": completed.contains(id) ? "done" : group,
                    "status": completed.contains(id) ? L("Готово", "Done") : status,
                    "parent": parent, "subtask": !parent.isEmpty,
                ]
            }
            var tasks = [
                issue(
                    3322, L("Собрать тестовую версию", "Create a test build"), "blocked",
                    L("Ожидает исправления сборки", "Waiting for a build fix")),
                issue(
                    3308, L("Быстрый поиск по проектам", "Quick project search"), "active",
                    L("Разработка", "In development")),
                issue(
                    3314, L("Сохранять позицию прокрутки", "Remember scroll position"), "blocked",
                    L("Ожидает ответа команды", "Waiting for the team")),
                issue(
                    3317, L("Тёмная тема календаря", "Calendar dark mode"), "review",
                    L("Проверка изменений", "In review")),
                issue(3328, L("Экран настроек", "Settings screen"), "done", L("Готово", "Done")),
                issue(
                    3331, L("Поиск по названию", "Search by name"), "todo", L("В очереди", "To do"),
                    parent: "TASK-3308"),
            ]
            if scenario == .long {
                let names = [
                    L(
                        "Восстановление черновика после перезапуска приложения на другом устройстве",
                        "Restore a draft after restarting the app on another device"),
                    L("Уведомления о встречах", "Meeting reminders"), L("Закладки", "Bookmarks"),
                    L("Расписание", "Schedule"), L("Синхронизация", "Sync"),
                    L("Импорт событий из календаря", "Import calendar events"),
                    L("Проверка прав доступа", "Check permissions"),
                ]
                let states = [
                    ("active", L("Разработка", "In development")),
                    ("review", L("Проверка изменений", "In review")),
                    ("blocked", L("Ожидает доступа", "Waiting for access")),
                    ("todo", L("В очереди", "To do")), ("done", L("Готово", "Done")),
                ]
                for i in 0..<24 {
                    let (group, status) = states[i % states.count]
                    tasks.append(
                        issue(
                            3400 + i,
                            names[i % names.count]
                                + L(" · Этап \(i / names.count + 1)", " · Stage \(i / names.count + 1)"),
                            group, status))
                }
            }
            return tasks
        }

        // As in the Rust model, group once for progress and again after filtering.
        private func grouped(_ rows: [Object]) -> [Object] {
            guard options.str("groupMode") != "separate" else { return rows }
            let ids = Set(rows.map { $0.str("id") })
            let children = Dictionary(grouping: rows.filter { $0.flag("subtask") }) { $0.str("parent") }
            return rows.compactMap { row in
                guard !ids.contains(row.str("parent")) else { return nil }
                guard let items = children[row.str("id")] else { return row }
                var parent = row
                parent["children"] = items
                parent["merged"] = options.str("groupMode") == "merge"
                parent["keys"] = [row.str("id")] + items.map { $0.str("id") }
                return parent
            }
        }

        private func requestURL(_ number: Int, _ repo: String) -> String {
            bitbucketSite + "/projects/MOB/repos/\(repo)/pull-requests/\(number)/overview"
        }

        private func requests() -> [Object] {
            guard !blank, scenario != .setup, connected.contains("bitbucket") else { return [] }
            func pull(
                _ number: Int, _ title: String, _ repo: String, _ issue: Int, _ build: String,
                approved: Int, reviewers: Int, openTaskCount: Int = 0, comments: Int = 0,
                changes: Bool = false, draft: Bool = false
            ) -> Object {
                let key = "TASK-\(issue)"
                let goal =
                    options.str("approvalMode") == "fixed"
                    ? min(50, max(1, options.int("approvalTarget", 2))) : reviewers
                let reached = goal > 0 && approved >= goal && !changes && !draft
                let attention = changes || openTaskCount > 0
                let status =
                    changes ? "Нужны правки" : draft ? "Черновик" : reached ? "Одобрен" : "На ревью"
                var row: Object = [
                    "id": "#\(number)", "title": title, "repo": repo, "url": requestURL(number, repo),
                    "branch": "feature/" + key, "target": "main", "keys": [key], "draft": draft,
                    "status": status, "reviewBlocked": changes, "approved": approved, "reviewers": reviewers,
                    "approvalGoal": goal, "approvalReached": reached, "comments": comments,
                    "tasks": openTaskCount, "attention": attention, "urgent": attention || build == "failed",
                ]
                if !build.isEmpty {
                    var ci: Object = ["state": build, "failed": build == "failed"]
                    if connected.contains("jenkins") {
                        ci["url"] = "https://jenkins.example.invalid/job/\(repo)/\(number)"
                    }
                    row["ci"] = ci
                }
                return row
            }
            var pulls = [
                pull(
                    124, L("Подпись тестовой сборки", "Sign the test build"), "mobile", 3322, "failed",
                    approved: 1, reviewers: 2,
                    openTaskCount: 2, comments: 4, changes: true),
                pull(
                    128, L("Тёмная тема календаря", "Calendar dark mode"), "calendar", 3317, "success",
                    approved: 2, reviewers: 2),
            ]
            if options.flag("showDrafts") {
                pulls.append(
                    pull(
                        130, L("Поиск по названию", "Search by name"), "mobile", 3331, "", approved: 0,
                        reviewers: 1, draft: true))
            }
            if scenario == .long {
                for i in 0..<16 {
                    let state = ["running", "success", "failed"][i % 3]
                    pulls.append(
                        pull(
                            150 + i,
                            L(
                                "Поддержка локализации · Модуль \(i + 1)",
                                "Localization support · Module \(i + 1)"),
                            "calendar",
                            3400 + i, state, approved: i % 4, reviewers: 3))
                }
            }
            return pulls
        }

        private func sessions() -> [Object] {
            guard !blank, options.flag("showAgents") else { return [] }
            let activities = [
                (L("Индексация", "Indexing"), L("Читает список проектов", "Reading the project list")),
                (L("Поиск", "Search"), L("Сверяет названия", "Matching project names")),
                (L("Проверка", "Testing"), L("Запускает тесты", "Running tests")),
                (L("Анализ", "Analysis"), L("Проверяет результаты", "Checking results")),
            ]
            let (phase, activity) = activities[step % activities.count]
            let active = !completed.contains("TASK-3308")
            var rows: [Object] = [
                [
                    "identity": "a", "provider": "hermes", "name": "Hermes",
                    "title": L("Проверка сборки", "Build check"),
                    "keys": ["TASK-3322"], "state": "waiting", "live": true, "open": "Открыть чат",
                    "project": "mobile", "branch": "feature/TASK-3322", "phase": L("Подпись", "Signing"),
                    "activity": L("Выбор сертификата", "Select a certificate"), "steps": 4, "tokens": 3910,
                    "elapsed": 68 + step * 3,
                    "updated": now,
                ],
                [
                    "identity": "b", "provider": "codex", "name": "Codex",
                    "title": L("Индекс проектов", "Project index"),
                    "keys": ["TASK-3308"], "project": "mobile", "branch": "feature/TASK-3308",
                    "state": active ? "running" : "ready", "live": active, "open": "Открыть чат",
                    "phase": active ? phase : L("Готово", "Done"),
                    "activity": active ? activity : L("Тесты прошли", "Tests passed"),
                    "steps": 8 + step, "tokens": 6430 + 396 * step, "elapsed": 92 + step * 3,
                    "used": min(128000, 21270 + 284 * step), "size": 128000,
                    "updated": Int(Date().timeIntervalSince1970),
                ],
                [
                    "identity": "c", "provider": "codex", "name": "Codex",
                    "title": L("Проверка контраста", "Contrast check"),
                    "keys": ["TASK-3317"], "state": "ready", "project": "calendar", "updated": now - 120,
                    "branch": "feature/TASK-3317", "phase": L("Итоги", "Summary"),
                    "activity": L("Проверены обе темы", "Checked both themes"),
                    "steps": 12, "tokens": 8720, "elapsed": 164, "open": "Открыть чат",
                ],
            ]
            if scenario == .long {
                let states = ["ready", "unread", "failed", "read", "ready", "unknown", "archived"]
                for i in 0..<22 {
                    let name = ["Codex", "Antigravity", "Hermes"][i % 3]
                    rows.append([
                        "identity": "run-\(i)", "name": name, "provider": name.lowercased(),
                        "title": L(
                            "Проверить экраны календаря и навигацию · \(i + 1)",
                            "Review calendar screens and navigation · \(i + 1)"),
                        "updated": now - 300 * i,
                        "state": states[i % states.count], "open": "Открыть чат", "project": "calendar",
                        "branch": "calendar/\(i)", "model": "Atlas", "steps": i + 2, "tokens": 1600 + 500 * i,
                        "keys": i.isMultiple(of: 2) ? ["TASK-\(3400 + i)"] : [],
                    ])
                }
                for i in 0..<2 {
                    rows.append([
                        "identity": "child-\(i)", "provider": "codex", "name": "Codex", "nested": true,
                        "title": i == 0
                            ? L("Аудит доступности", "Accessibility audit")
                            : L("Тесты поиска", "Search tests"),
                        "parentTitle": L("Индекс проектов", "Project index"),
                        "live": i == 0, "state": i == 0 ? "running" : "ready", "keys": ["TASK-3308"],
                        "orchestrator": i == 0 ? "Agent Routes" : "", "updated": now,
                    ])
                }
                rows.append([
                    "identity": "process", "client": "process", "name": "Gemini CLI", "provider": "gemini",
                ])
            }
            let fields = [
                "showNames": ["title", "parentTitle", "route", "nickname"],
                "showBranch": ["branch"], "showModel": ["model", "backend", "effort"],
                "showActivity": ["activity", "steps", "tokens", "phase", "elapsed", "used", "size"],
                "showProject": ["project"],
            ]
            return rows.compactMap { original in
                var row = original
                if let mark = marks[row.key] { row["state"] = mark }
                guard !options.strings("hiddenStates").contains(row.str("state")),
                    !options.strings("hiddenProviders").contains(row.str("provider")),
                    options.flag("showUnlinked") || !row.strings("keys").isEmpty,
                    options.flag("showNested") || !row.flag("nested"),
                    options.flag("showOrchestrated") || row.str("orchestrator").isEmpty
                else { return nil }
                for (option, keys) in fields where !options.flag(option) {
                    for key in keys { row.removeValue(forKey: key) }
                }
                row["urgent"] =
                    row.isRoot && ["waiting", "failed", "unread", "ready"].contains(row.str("state"))
                return row
            }
        }

        /// Wire indices always refer to the current filtered arrays. An attached child points to its root.
        private func link(
            _ tasks: inout [Object], _ pulls: inout [Object], _ agents: inout [Object],
            all: [Object]
        ) -> Int {
            let ids = tasks.map { [$0.str("id")] + $0.rows("children").map { $0.str("id") } }
            let issues = tasks.flatMap { [$0] + $0.rows("children") }
            var unlinked: Set<String> = []
            func connect(_ row: inout Object, candidates: [Object], showTitle: Bool = true) {
                let keys = Set(row.strings("keys"))
                let parents = ids.indices.filter { !keys.isDisjoint(with: ids[$0]) }
                row["issues"] = parents
                row["issueLinks"] = candidates.filter { keys.contains($0.str("id")) }.map {
                    var link = ["id": $0.str("id"), "url": $0.str("url")]
                    if showTitle { link["title"] = $0.str("title") }
                    return link
                }
                if parents.isEmpty && row.flag("urgent") {
                    unlinked.insert(keys.count == 1 ? keys.first ?? row.key : row.key)
                }
            }
            for i in agents.indices {
                connect(&agents[i], candidates: all, showTitle: options.flag("showNames", true))
            }
            for i in pulls.indices {
                connect(&pulls[i], candidates: issues)
                let keys = Set(pulls[i].strings("keys"))
                pulls[i]["workers"] = agents.indices.filter {
                    !keys.isDisjoint(with: agents[$0].strings("keys"))
                }
            }
            var count = unlinked.count
            for i in tasks.indices {
                let keys = Set(ids[i])
                let prs = pulls.indices.filter { !keys.isDisjoint(with: pulls[$0].strings("keys")) }
                let workers = agents.indices.filter { !keys.isDisjoint(with: agents[$0].strings("keys")) }
                tasks[i]["prs"] = prs
                tasks[i]["workers"] = workers
                let urgent =
                    prs.contains { pulls[$0].flag("urgent") }
                    || workers.contains { agents[$0].flag("urgent") }
                tasks[i]["urgent"] = urgent
                if urgent { count += 1 }
            }
            return count
        }

        func snapshot() -> Object {
            let raw = issues()
            let all = grouped(raw)
            var tasks = grouped(raw.filter { options.flag("show" + $0.str("group").capitalized, true) })
            var pulls = requests()
            var agents = sessions()
            let needsAttention = link(&tasks, &pulls, &agents, all: raw)
            let roots = agents.filter(\.isRoot)
            let live = roots.filter { $0.flag("live") }.count
            let alerts = roots.filter { ["waiting", "failed", "unread"].contains($0.str("state")) }.count
            let ready = roots.filter(\.ready).count
            let issueMode = options.str("barIssueMode")
            let prMode = options.str("barPrMode")
            let issueCount = tasks.filter {
                issueMode == "remaining"
                    ? $0.str("group") != "done"
                    : $0.str("group") == issueMode
                        || $0.rows("children").contains { $0.str("group") == issueMode }
            }.count
            let prCount = pulls.filter {
                prMode == "open"
                    || (prMode == "attention" ? $0.flag("urgent") : $0.obj("ci").str("state") == prMode)
            }.count
            let counts = ["active": live, "attention": alerts + ready, "all": roots.count]
            func service(_ id: String, _ rows: [Object]) -> Object {
                var info: Object = ["rows": rows]
                guard scenario != .setup, scenario != .loading, connected.contains(id) else { return info }
                info["synced"] = scenario == .offline ? now - 1800 : now
                if scenario == .offline {
                    info["error"] = L("Нет связи с сервером", "Cannot reach the server")
                }
                if id == "jira" {
                    info["url"] = jiraSite + "/issues/"
                    if !all.isEmpty { info["names"] = ["Mobile · Sprint 42"] }
                }
                if id == "bitbucket" { info["url"] = bitbucketSite + "/dashboard/pull-requests" }
                return info
            }
            var config = options
            if blank { config["limitProviders"] = [String]() }
            let done = tasks.filter { $0.str("group") == "done" }.count
            return [
                "generation": generation, "tab": 0, "options": config,
                "configured": scenario != .setup && !connected.isEmpty,
                "refreshing": refreshing || scenario == .loading,
                "sprintDone": all.filter { $0.str("group") == "done" }.count, "sprintTotal": all.count,
                "done": done, "remaining": tasks.count - done, "barIssues": issueCount, "barPrs": prCount,
                "sessionCount": roots.count, "live": live, "readyCount": ready, "agentAttention": alerts,
                "attention": pulls.filter { $0.flag("urgent") }.count, "needsAttention": needsAttention,
                "barAgents": counts[options.str("barAgentMode")] ?? live,
                "jira": service("jira", tasks), "bitbucket": service("bitbucket", pulls),
                "jenkins": service("jenkins", []),
                "feed": ["rows": agents, "offline": scenario == .offline ? ["Antigravity"] : []],
                "limits": [
                    "codex": [["window": L("5 ч", "5 h"), "remaining": 72, "reset": now + 3600]],
                    "antigravity": [["window": L("7 дн.", "7 d"), "remaining": 9, "reset": now + 86400]],
                ],
            ]
        }

        func events() -> [Object] {
            guard scenario == .event else { return [] }
            return [
                [
                    "tab": 1, "target": requestURL(128, "calendar"), "kind": "notifyApprovalReached",
                    "text": "PR #128 одобрен", "history": true,
                ],
                [
                    "tab": 2, "target": "c", "kind": "notifyAgentDone", "text": "Codex завершил проверку",
                    "history": true,
                ],
                [
                    "tab": 1, "target": requestURL(124, "mobile"), "kind": "notifyBuildFailure",
                    "text": "PR #124 · Сборка упала", "history": true, "bar": true,
                ],
            ]
        }

        private func patch(_ changes: Object) {
            if let m = changes["member"] as? Object {
                let name = m.str("list")
                let key = m.str("key")
                var list = options.strings(name).filter { $0 != key }
                if m.flag("include") { list.append(key) }
                options[name] = list
            } else if let c = changes["channel"] as? Object {
                var delivery = options.obj("delivery")
                let event = c.str("event")
                var channels = delivery.obj(event)
                channels[c.str("key")] = c.flag("enabled")
                delivery[event] = channels
                options["delivery"] = delivery
            } else {
                options.merge(changes) { _, value in value }
            }
        }

        func command(_ line: String) -> Object {
            let parts = line.split(separator: " ", maxSplits: 1).map(String.init)
            guard parts.count == 2 else { return snapshot() }
            let action = parts[0]
            let id = parts[1]
            var reply: Object = [:]
            switch action {
            case "patch":
                if let values = try? JSONSerialization.jsonObject(with: Data(id.utf8)) as? Object {
                    patch(values)
                }
            case "archive" where id == "ready":
                undo = Set(sessions().filter(\.ready).map(\.key))
                for key in undo { marks[key] = "archived" }
                reply["archivedCount"] = undo.count
            case "undo" where id == "archive":
                for key in undo { marks.removeValue(forKey: key) }
                reply["restored"] = !undo.isEmpty
                undo.removeAll()
            case "read", "unread", "archived", "restore":
                if let row = sessions().first(where: { $0.key == id }), !row.flag("live") {
                    undo.remove(id)
                    marks[id] = action == "restore" ? "read" : action
                }
            default: break
            }
            return snapshot().merging(reply) { _, value in value }
        }
    }
#endif
