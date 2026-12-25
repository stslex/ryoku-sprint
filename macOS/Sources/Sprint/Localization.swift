import Foundation
import Observation

enum IndicatorMode: String, CaseIterable, Identifiable {
    case menu, island
    var id: String { rawValue }
    var title: String {
        switch self {
        case .menu: L("Строка меню", "Menu bar")
        case .island: L("Остров", "Island")
        }
    }
}

enum AppLanguage: String, CaseIterable, Identifiable {
    case system
    case russian = "ru"
    case english = "en"

    var id: String { rawValue }
    var title: String {
        switch self {
        case .system: L("Системный", "System")
        case .russian: "Русский"
        case .english: "English"
        }
    }

    func resolved(preferred: [String] = Locale.preferredLanguages) -> AppLanguage {
        guard self == .system else { return self }
        for identifier in preferred {
            switch Locale(identifier: identifier).language.languageCode?.identifier {
            case "ru": return .russian
            case "en": return .english
            default: continue
            }
        }
        return .english
    }

    var locale: Locale { Locale(identifier: resolved().rawValue) }

    // One choice per application. Observation also updates labels in views
    // that don't otherwise depend on the app store, without replacing forms.
    @Observable fileprivate final class Selection {
        var language = AppLanguage.system.resolved()
    }
    private static let selection = Selection()
    static var current: AppLanguage { selection.language }

    @MainActor func activate() {
        let next = resolved()
        if next != Self.current { Self.selection.language = next }
    }
}

func L(_ russian: String, _ english: String) -> String {
    AppLanguage.current == .russian ? russian : english
}

// Translate the engine's own status vocabulary at the display boundary.
// Preserve keys, repository names and any user-supplied suffix of an event.
private let engineLabels = [
    "Конфликт": "Conflict", "Нужны правки": "Changes requested", "Черновик": "Draft",
    "Без ревьюеров": "No reviewers", "Одобрен": "Approved", "На ревью": "In review",
    "Успешно": "Successful", "Ошибка": "Failed", "Сборка": "Building",
    "Нестабильно": "Unstable", "Отменено": "Cancelled", "Нет статуса": "No status",
    "Есть незавершённые подзадачи": "Unfinished subtasks", "Клиент запущен": "Client running",
    "Открыть чат": "Open chat", "Открыть оркестрацию": "Open orchestration",
    "Показать окно Antigravity Hub": "Show Antigravity Hub", "Открыть ZCode": "Open ZCode",
    "Продолжить в терминале": "Resume in Terminal", "Другой": "Other", "Агент": "Agent",
    "В работе": "In progress", "В очереди": "To do", "Готово": "Done", "В ожидании": "On hold",
    "Сборка готова": "Build ready", "Сборка упала": "Build failed", "Ошибка сборки": "Build failed",
    "Набраны одобрения": "Approval target reached", "Ждёт ответа": "Needs a reply",
    "Проверьте API-токен": "Check the API token", "Нет связи": "Offline",
    "Неожиданный ответ": "Unexpected response", "Нет ответа от Jenkins MCP": "Jenkins MCP did not respond",
    "Jenkins MCP не вернул данные": "Jenkins MCP returned no data",
    "Проверьте файл запуска Jenkins MCP": "Check the Jenkins MCP launcher",
    "Несовместимая версия Jenkins MCP": "Incompatible Jenkins MCP version",
    "Не удалось подтвердить адрес Jenkins по URL задания. Проверьте адрес и права MCP.":
        "Could not verify the Jenkins address using the job URL. Check the address and MCP permissions.",
    "Разблокируйте связку ключей": "Unlock the keychain",
    "Не удалось открыть приложение агента": "Could not open the agent app",
    "Сессия больше недоступна": "The session is no longer available",
    "Не удалось сохранить настройку": "Could not save this setting",
    "Не удалось сохранить изменения": "Could not save changes",
    "Ошибка настроек Sprint": "Sprint settings error",
    "Основной": "Primary", "Дополнительный": "Secondary", "Лимит": "Limit", "Claude и GPT": "Claude and GPT",
]

func appText(_ value: String) -> String {
    guard AppLanguage.current == .english, !value.isEmpty else { return value }
    if let label = engineLabels[value] { return label }
    #if DEBUG && SPRINT_MOCKS
        if value == "PR #128 одобрен" { return "PR #128 approved" }
        if value == "Codex завершил проверку" { return "Codex finished the review" }
    #endif
    if let split = value.range(of: " · ") {
        let prefix = String(value[..<split.lowerBound])
        let suffix = String(value[split.upperBound...])
        if prefix.hasPrefix("PR "), let status = engineLabels[suffix] { return prefix + " · " + status }
        if let translated = engineLabels[prefix] {
            let text =
                prefix == "Набраны одобрения"
                ? suffix.replacingOccurrences(of: " · Голосов ", with: " · Votes ") : suffix
            return translated + " · " + text
        }
    }
    return value
}
