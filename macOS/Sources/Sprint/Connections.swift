import RyokuDesign
import SwiftUI

@MainActor final class Connections: ObservableObject {
    var send: (String) -> Bool = { _ in false }
    // An empty dictionary means the profile is unavailable. Even a new profile
    // includes a "configured" flag for every supported service.
    @Published private(set) var servicesByID: Object = [:]
    var hasProfile: Bool { !servicesByID.isEmpty }
    @Published private var pending: String?
    var busy: Bool { pending != nil }
    @Published var editing = false
    @Published var message = ""
    @Published var failed = false
    @Published var results: [String: String] = [:]
    private var sequence = 0
    private var callback: ((Object) -> Void)?
    private var timeout: Task<Void, Never>?
    private let timeoutDuration: Duration
    private var opened = false

    init(timeoutDuration: Duration = .seconds(90)) {
        self.timeoutDuration = timeoutDuration
    }

    func snapshot() {
        opened = true
        request("snapshot")
    }
    func workerDidStart() {
        if opened && !hasProfile { snapshot() }
    }

    func request(
        _ op: String, service: String = "", fields: Object = [:], completion: ((Object) -> Void)? = nil
    ) {
        guard !busy else { return }
        if op == "snapshot" || op == "list" {
            guard !editing else { return }
            if op == "list" {
                servicesByID = [:]
                results = [:]
            }
        } else {
            guard hasProfile else { return }
        }
        sequence += 1
        var body = fields
        body["id"] = sequence
        body["op"] = op
        if !service.isEmpty { body["service"] = service }
        guard let json = body.wire, json.utf8.count <= 16000, send("connections " + json) else {
            if op == "snapshot" { servicesByID = [:] }
            message = "Не удалось передать запрос. Проверьте подключение к ядру и размер данных."
            failed = true
            return
        }
        pending = op
        if op != "discard" {
            failed = false
            message = ""
        }
        callback = completion
        timeout = Task { [weak self, sequence, timeoutDuration] in
            try? await Task.sleep(for: timeoutDuration)
            guard !Task.isCancelled, self?.sequence == sequence else { return }
            self?.receive([
                "id": sequence, "ok": false,
                "message": "Время ожидания истекло. Проверьте состояние подключения.",
            ])
        }
    }
    func receive(_ data: Object) {
        guard let op = pending, data.int("id") == sequence else { return }
        timeout?.cancel()
        pending = nil
        let finish = callback
        callback = nil
        var reply = data
        if data.flag("ok") {
            let latest = data.obj("services")
            if services.allSatisfy({ latest.obj($0)["configured"] is Bool }) {
                servicesByID = latest
                if op == "save" || op == "import" {
                    results = [:]
                    editing = false
                }
            } else if ["snapshot", "list", "save", "import", "remove", "forget"].contains(op) {
                reply["ok"] = false
                reply["message"] = "Не удалось выполнить запрос"
            }
        }
        if op == "snapshot" && !reply.flag("ok") {
            servicesByID = [:]
            results = [:]
        }
        // Dismissing an MCP editor discards the candidate. Keep the save result visible.
        if op != "discard" || !reply.flag("ok") {
            failed = !reply.flag("ok")
            message = reply.str("message").nonempty ?? (failed ? "Не удалось выполнить запрос" : "")
        }
        finish?(reply)
    }
    func disconnected() {
        timeout?.cancel()
        callback = nil
        pending = nil
        editing = false
        results = [:]
        servicesByID = [:]
        message = "Нет связи с ядром"
        failed = true
    }
    func check(_ ids: [String]) {
        guard let first = ids.first else { return }
        request("verify", service: first) { [weak self] response in
            self?.results[first] =
                response.str("message").nonempty ?? (response.flag("ok") ? "Проверено" : "Ошибка")
            self?.check(Array(ids.dropFirst()))
        }
    }
}

// Keep original replies in the model so changing the language never repeats a request.
private func connectionText(_ value: String) -> String {
    switch value {
    case "Не удалось передать запрос. Проверьте подключение к ядру и размер данных.":
        return L(
            value, "Could not send the request. Check the connection to the engine and the data size.")
    case "Время ожидания истекло. Проверьте состояние подключения.":
        return L(value, "The request timed out. Check your connection.")
    case "Не удалось выполнить запрос": return L(value, "The request failed")
    case "Нет связи с ядром": return L(value, "Cannot reach the engine")
    case "Проверено": return L(value, "Verified")
    case "Ошибка": return L(value, "Error")
    case "Разблокируйте связку ключей и обновите список подключений":
        return L(value, "Unlock Keychain and refresh the connection list")
    case "Проверьте параметры подключения": return L(value, "Check the connection settings")
    case "Снова выберите подключение и подтвердите адрес":
        return L(value, "Select the connection again and confirm the address")
    case "Дождитесь окончания проверки": return L(value, "Wait for the connection test to finish")
    case "Не удалось удалить прежний профиль":
        return L(value, "Could not remove the previous profile")
    case "Подключение проверено": return L(value, "Connection verified")
    case "Неизвестный сервис": return L(value, "Unknown service")
    case "Укажите адрес сервиса": return L(value, "Enter the service address")
    case "Вставьте API-токен": return L(value, "Paste the API token")
    case "Для другого адреса или логина введите токен заново":
        return L(value, "Enter the token again for the new address or username")
    case "Укажите логин Jenkins": return L(value, "Enter your Jenkins username")
    case "Проверьте логин, токен или имя переменной":
        return L(value, "Check the username, token or variable name")
    case "Переменная недоступна процессу Sprint":
        return L(value, "Sprint cannot access the environment variable")
    case "Проверьте API-токен и логин": return L(value, "Check the API token and username")
    case "В выбранном подключении нет токена этого сервиса.":
        return L(value, "The selected connection has no token for this service.")
    case "В подключении несколько токенов. Укажите нужный вручную.":
        return L(value, "The connection has multiple tokens. Enter the correct one manually.")
    case "У подключения указано несколько разных адресов. Проверьте получателя.":
        return L(value, "The connection has multiple addresses. Check the destination.")
    case "Не удалось прочитать конфигурацию MCP.":
        return L(value, "Could not read the MCP configuration.")
    case "Для этой переменной укажите API-токен вручную.":
        return L(value, "Enter the API token manually for this variable.")
    case "Ссылка на секрет не поддерживается. Введите токен вручную.":
        return L(value, "Secret references are not supported. Enter the token manually.")
    case "Укажите HTTPS-адрес сервиса и повторите импорт.":
        return L(value, "Enter the HTTPS address of the service and try importing again.")
    case "В файле нет адреса. Укажите адрес сервиса и повторите импорт.":
        return L(value, "The file has no address. Enter the service address and try importing again.")
    case "Вместо логина указана ссылка. Укажите логин вручную.":
        return L(value, "The username is a reference. Enter it manually.")
    case "Проверьте токен и логин в конфигурации. Для Jenkins нужен логин.":
        return L(
            value, "Check the token and username in the configuration. Jenkins requires a username.")
    #if DEBUG && SPRINT_MOCKS
        case "Демо · Запрос отменён": return L(value, "Demo · Request cancelled")
        case "Демо · Проверьте выбранное подключение":
            return L(value, "Demo · Check the selected connection")
        case "Демо · Подключение проверено": return L(value, "Demo · Connection verified")
    #endif
    default: return appText(value)
    }
}

private func candidateDetail(_ value: String) -> String {
    let source = "Адрес из настроек Sprint"
    if value.hasPrefix(source + " · ") {
        return L(source, "Address from Sprint settings") + value.dropFirst(source.count)
    }
    if value == "Через Jenkins MCP · без передачи токена" {
        return L(value, "Via Jenkins MCP · no token sent")
    }
    return value
}

struct ConnectionList: View {
    @ObservedObject var model: Connections
    @State private var service = ""
    @State private var deleting: String?
    @Environment(\.ryokuMotion) private var motion

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            PreferencesHeader(
                section: .connections,
                subtitle: L(
                    "При замене подключения Sprint сначала проверит новый адрес.",
                    "Sprint verifies the new address before replacing a connection.")
            )
            ViewThatFits(in: .horizontal) {
                toolbar(compact: false)
                toolbar(compact: true)
            }
            if !model.message.isEmpty {
                Label(
                    connectionText(model.message),
                    systemImage: model.failed ? "exclamationmark.triangle" : "info.circle"
                )
                .foregroundStyle(model.failed ? RyokuInk.critical : Color.secondary)
                .transition(motion.reveal)
            }
            if model.hasProfile {
                PreferencesGroup {
                    ForEach(services, id: \.self) { id in
                        let current = model.servicesByID.obj(id)
                        let configured = current.flag("configured")
                        VStack(alignment: .leading, spacing: 7) {
                            HStack(spacing: 8) {
                                ServiceLabel(service: id).fixedSize()
                                Spacer(minLength: 4)
                                ViewThatFits(in: .horizontal) {
                                    serviceActions(id, configured: configured, compact: false)
                                    serviceActions(id, configured: configured, compact: true)
                                }
                            }
                            Text(current.str("address").nonempty ?? L("Не подключён", "Not connected"))
                                .font(RyokuType.detail).textSelection(.enabled).foregroundStyle(
                                    RyokuInk.secondary
                                )
                                .padding(.leading, 38)
                            if let result = model.results[id] {
                                Text(connectionText(result)).font(RyokuType.detail).padding(.leading, 38)
                                    .transition(motion.reveal)
                            }
                        }.padding(.vertical, 6)
                    }
                }
            }
            Label(
                L("Данные доступа хранятся в Связке ключей.", "Credentials are stored in Keychain."),
                systemImage: "lock"
            )
            .font(RyokuType.detail).foregroundStyle(RyokuInk.secondary)
        }
        .animation(motion.settle, value: model.results)
        .animation(motion.settle, value: model.message)
        .disabled(model.busy)
        .onAppear { model.snapshot() }
        .sheet(isPresented: $model.editing) {
            ConnectionEditor(model: model, service: service)
        }
        .confirmationDialog(
            deleting == "all"
                ? L("Удалить все подключения из Связки ключей?", "Remove all connections from Keychain?")
                : L("Удалить подключение из Связки ключей?", "Remove this connection from Keychain?"),
            isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
            titleVisibility: .visible, presenting: deleting
        ) { id in
            Button(L("Отмена", "Cancel"), role: .cancel) {}
            Button(L("Удалить", "Remove"), role: .destructive) {
                if id == "all" {
                    model.request("forget") { reply in
                        if reply.flag("ok") { model.results = [:] }
                    }
                } else {
                    model.request("remove", service: id) { reply in
                        if reply.flag("ok") { model.results[id] = nil }
                    }
                }
            }
        }
    }

    private func toolbar(compact: Bool) -> some View {
        let configured = services.filter { model.servicesByID.obj($0).flag("configured") }
        let refresh = L("Обновить", "Refresh")
        return HStack(spacing: 8) {
            Button(L("Проверить все", "Test all"), systemImage: "checkmark.circle") {
                model.check(configured)
            }
            .buttonStyle(RyokuActionStyle())
            .disabled(configured.isEmpty)
            Button(refresh, systemImage: "arrow.clockwise") { model.request("list") }
                .buttonStyle(RyokuActionStyle(compact ? .icon : .regular))
                .accessibilityLabel(refresh).help(refresh)
            Spacer(minLength: 18)
                .overlay {
                    if model.busy {
                        ProgressView().controlSize(.small)
                            .accessibilityLabel(L("Запрос выполняется", "Request in progress"))
                    }
                }
            Button(role: .destructive) {
                deleting = "all"
            } label: {
                Label(L("Забыть все", "Forget all"), systemImage: "trash")
            }.buttonStyle(RyokuActionStyle(.destructive))
                .disabled(!model.hasProfile)
        }
        .controlSize(compact ? .small : .regular)
    }

    private func serviceActions(_ id: String, configured: Bool, compact: Bool) -> some View {
        let name = serviceNames[id] ?? id
        let style = RyokuActionStyle(compact ? .icon : .regular)
        let test = L("Проверить ", "Test ") + name
        let edit = (configured ? L("Изменить ", "Edit ") : L("Подключить ", "Connect ")) + name
        let remove = L("Удалить подключение ", "Remove connection to ") + name
        return HStack(spacing: 7) {
            if configured {
                Button(L("Проверить", "Test"), systemImage: "checkmark.circle") { model.check([id]) }
                    .accessibilityLabel(test).help(test)
                    .buttonStyle(style)
            }
            Button(
                configured ? L("Изменить…", "Edit…") : L("Подключить…", "Connect…"),
                systemImage: configured ? "pencil" : "plus"
            ) {
                service = id
                model.message = ""
                model.editing = true
            }
            .accessibilityLabel(edit).help(edit)
            .buttonStyle(style)
            if configured {
                Button(role: .destructive) {
                    deleting = id
                } label: {
                    Image(systemName: "trash")
                }
                .accessibilityLabel(remove).help(remove)
                .buttonStyle(RyokuActionStyle(.icon))
            }
        }.controlSize(.small)
    }
}

struct ConnectionEditor: View {
    @ObservedObject var model: Connections
    let service: String
    @State private var manual = false
    @State private var address = ""
    @State private var username = ""
    @State private var token = ""
    @State private var matches: [Object] = []
    @State private var selected: Int?
    @State private var destination = ""
    @State private var jenkins = false
    @State private var confirm = false
    @State private var searched = false
    @Environment(\.ryokuMotion) private var motion
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            ServiceLabel(service: service)
            #if DEBUG && SPRINT_MOCKS
                Label(
                    L(
                        "Демо · Используйте вымышленные данные. Запросы к серверу не отправляются.",
                        "Demo · Use fictional data. No requests are sent to the server."),
                    systemImage: "info.circle"
                ).font(.callout).foregroundStyle(RyokuInk.secondary)
            #endif
            GlassSegments(
                L("Способ", "Method"),
                choices: [
                    (false, L("Импорт из MCP", "Import from MCP")),
                    (true, L("Ввести вручную", "Enter manually")),
                ],
                selection: $manual)
            TextField(L("Адрес сервера", "Server address"), text: $address).textContentType(.URL)
                .onChange(of: address) { selected = nil }
            if manual {
                TextField(
                    service == "jenkins"
                        ? L("Логин", "Username")
                        : L(
                            "Логин для Basic, пусто для Bearer", "Username for Basic, leave blank for Bearer"),
                    text: $username)
                SecureField(L("API-токен", "API token"), text: $token)
                Text(
                    L(
                        "Пустое поле оставляет сохранённый токен для прежнего адреса и логина.",
                        "Leave this blank to keep the saved token for the same address and username.")
                ).font(.callout)
                    .foregroundStyle(RyokuInk.secondary)
            } else {
                Button(L("Найти в MCP", "Search MCP"), systemImage: "magnifyingglass") {
                    selected = nil
                    matches = []
                    model.request("find", service: service) { response in
                        matches = response.rows("candidates")
                        searched = response.flag("ok")
                    }
                }.buttonStyle(RyokuActionStyle())
                if searched && matches.isEmpty {
                    Text(
                        L(
                            "Нет доступных подключений. Можно ввести данные вручную.",
                            "No connections found. You can enter the details manually."))
                }
                if !matches.isEmpty {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 8) {
                            ForEach(matches.indices, id: \.self) { offset in
                                let match = matches[offset]
                                let index = match.int("index", offset)
                                RyokuRowButton {
                                    selected = nil
                                    model.request(
                                        "select", service: service,
                                        fields: ["candidate": index, "address": address]
                                    ) { response in
                                        guard response.flag("ok") else { return }
                                        selected = index
                                        destination = response.str("address").nonempty ?? address
                                        jenkins = response.flag("jenkinsMcp")
                                    }
                                } label: {
                                    Label(
                                        [
                                            match.str("client"), match.str("alias"),
                                            candidateDetail(match.str("detail")),
                                        ]
                                        .compactJoined,
                                        systemImage: selected == index ? "checkmark.circle.fill" : "circle"
                                    )
                                    .multilineTextAlignment(.leading)
                                    .padding(9).frame(maxWidth: .infinity, alignment: .leading)
                                }
                                .ryokuRowSurface(selected == index ? RyokuInk.accent.opacity(0.12) : .clear)
                                .accessibilityAddTraits(
                                    selected == index ? .isSelected : [])
                            }
                        }
                    }.frame(maxHeight: 150)
                }
                if selected != nil {
                    LabeledContent(L("Получатель", "Destination"), value: destination).textSelection(.enabled)
                }
            }
            if !model.message.isEmpty {
                Text(connectionText(model.message)).foregroundStyle(
                    model.failed ? RyokuInk.critical : Color.secondary)
            }
            HStack {
                if model.busy {
                    ProgressView().controlSize(.small)
                        .accessibilityLabel(L("Запрос выполняется", "Request in progress"))
                }
                Spacer()
                Button(L("Отмена", "Cancel")) { model.editing = false }.keyboardShortcut(.cancelAction)
                    .buttonStyle(RyokuActionStyle())
                Button(L("Проверить и сохранить", "Test and save"), systemImage: "checkmark") {
                    if manual {
                        model.request(
                            "save", service: service,
                            fields: ["address": address, "username": username, "token": token])
                        token = ""
                    } else {
                        confirm = true
                    }
                }.keyboardShortcut(.defaultAction).buttonStyle(RyokuActionStyle(.prominent))
                    .disabled(manual ? address.isEmpty : selected == nil || destination.isEmpty)
            }
        }
        .textFieldStyle(.roundedBorder)
        .controlSize(.regular)
        .animation(motion.settle, value: selected)
        .padding(24).frame(width: 490)
        .disabled(model.busy).interactiveDismissDisabled(model.busy)
        .onDisappear {
            token = ""
            if searched && !model.busy { model.request("discard") }
        }
        .onAppear {
            let item = model.servicesByID.obj(service)
            address = item.str("address")
            username = item.str("username")
        }
        .onChange(of: manual) {
            selected = nil
            token = ""
            model.message = ""
        }
        .confirmationDialog(
            jenkins
                ? L(
                    "Запустить локальный Jenkins MCP для \(destination)?",
                    "Start the local Jenkins MCP server for \(destination)?")
                : L("Проверить подключение к \(destination)?", "Test the connection to \(destination)?"),
            isPresented: $confirm, titleVisibility: .visible
        ) {
            Button(L("Отмена", "Cancel"), role: .cancel) {}
            Button(
                jenkins
                    ? L("Запустить и проверить", "Start and test")
                    : L("Проверить и сохранить", "Test and save")
            ) {
                guard let selected else { return }
                model.request(
                    "import", service: service,
                    fields: ["candidate": selected, "address": destination, "confirm": true]
                )
            }
        } message: {
            Text(
                jenkins
                    ? L(
                        "Sprint запустит выбранную команду и сверит адрес по URL одного задания Jenkins перед опросом сборок.",
                        "Sprint will run the selected command and verify the address against a Jenkins job URL before checking builds."
                    )
                    : L(
                        "Данные доступа из выбранного MCP будут отправлены на указанный сервер.",
                        "Credentials from the selected MCP connection will be sent to this server."))
        }
    }
}
