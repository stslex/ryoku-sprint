import SwiftUI

@MainActor final class Connections: ObservableObject {
    var send: (String) -> Bool = { _ in false }
    @Published var servicesByID: Object = [:]
    @Published var busy = false
    @Published var editing = false
    @Published var message = ""
    @Published var failed = false
    @Published var results: [String: String] = [:]
    private var sequence = 0
    private var callback: ((Object) -> Void)?
    private var timeout: Task<Void, Never>?

    func request(
        _ op: String, service: String = "", fields: Object = [:], completion: ((Object) -> Void)? = nil
    ) {
        guard !busy else { return }
        sequence += 1
        var body = fields
        body["id"] = sequence
        body["op"] = op
        if !service.isEmpty { body["service"] = service }
        guard let json = body.wire, json.utf8.count <= 16000, send("connections " + json) else {
            message = "Не удалось передать запрос. Проверьте подключение к ядру и размер данных."
            failed = true
            return
        }
        busy = true
        failed = false
        message = ""
        callback = completion
        timeout = Task { [weak self, sequence] in
            try? await Task.sleep(for: .seconds(90))
            guard !Task.isCancelled, self?.sequence == sequence else { return }
            self?.receive([
                "id": sequence, "ok": false,
                "message": "Время ожидания истекло. Проверьте состояние подключения.",
            ])
        }
    }
    func receive(_ data: Object) {
        guard busy, data.int("id") == sequence else { return }
        timeout?.cancel()
        if let latest = data["services"] as? Object { servicesByID = latest }
        busy = false
        failed = !data.flag("ok")
        message = data.str("message").nonempty ?? (failed ? "Не удалось выполнить запрос" : "")
        let finish = callback
        callback = nil
        finish?(data)
    }
    func disconnected() {
        timeout?.cancel()
        callback = nil
        busy = false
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
    func reload() {
        results = [:]
        request("list")
    }
}

struct ConnectionList: View {
    @ObservedObject var model: Connections
    @State private var service = ""
    @State private var deleting: String?
    var body: some View {
        Form {
            Section {
                HStack {
                    Button("Проверить все") {
                        model.check(services.filter { model.servicesByID.obj($0).flag("configured") })
                    }
                    Button("Обновить") { model.reload() }
                    Spacer()
                    if model.busy { ProgressView().controlSize(.small) }
                    Button("Забыть все", role: .destructive) { deleting = "all" }
                }
                if !model.message.isEmpty {
                    Text(model.message).foregroundStyle(model.failed ? Color.red : Color.secondary)
                }
            } footer: {
                Text("Данные доступа хранятся в Связке ключей. При замене сначала проверяется новый адрес.")
            }
            ForEach(services, id: \.self) { id in
                let current = model.servicesByID.obj(id)
                Section(serviceNames[id] ?? id) {
                    LabeledContent("Сервер", value: current.str("address").nonempty ?? "Не подключён")
                    if let result = model.results[id] { Text(result).foregroundStyle(.secondary) }
                    HStack {
                        Button(current.flag("configured") ? "Изменить…" : "Подключить…") {
                            service = id
                            model.message = ""
                            model.editing = true
                        }
                        if current.flag("configured") {
                            Button("Проверить") { model.check([id]) }
                            Spacer()
                            Button("Удалить", role: .destructive) { deleting = id }
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .disabled(model.busy)
        .onAppear { model.reload() }
        .sheet(isPresented: $model.editing) {
            ConnectionEditor(model: model, service: service)
        }
        .confirmationDialog(
            "Удалить \(deleting == "all" ? "все подключения" : "подключение") из Связки ключей?",
            isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
            titleVisibility: .visible, presenting: deleting
        ) { id in
            Button("Удалить", role: .destructive) {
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
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(serviceNames[service] ?? service).font(.title2.bold())
            Picker("Способ", selection: $manual) {
                Text("Импорт из MCP").tag(false)
                Text("Ввести вручную").tag(true)
            }.pickerStyle(.segmented).labelsHidden()
            TextField("Адрес сервера", text: $address).textContentType(.URL)
                .onChange(of: address) { selected = nil }
            if manual {
                TextField(service == "jenkins" ? "Логин" : "Логин для Basic, пусто для Bearer", text: $username)
                SecureField("API-токен", text: $token)
                Text("Пустое поле оставляет сохранённый токен для прежнего адреса и логина.").font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                Button("Найти в MCP") {
                    selected = nil
                    matches = []
                    model.request("find", service: service) { response in
                        matches = response.rows("candidates")
                        searched = response.flag("ok")
                    }
                }
                if searched && matches.isEmpty {
                    Text("Нет доступных подключений. Можно ввести данные вручную.")
                }
                if !matches.isEmpty {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 8) {
                            ForEach(matches.indices, id: \.self) { offset in
                                let match = matches[offset]
                                let index = match.int("index", offset)
                                Button {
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
                                        match.joined(["client", "alias", "detail"]),
                                        systemImage: selected == index ? "checkmark.circle.fill" : "circle"
                                    )
                                    .multilineTextAlignment(.leading).frame(
                                        maxWidth: .infinity, alignment: .leading)
                                }.buttonStyle(.plain)
                            }
                        }
                    }.frame(maxHeight: 150)
                }
                if selected != nil { LabeledContent("Получатель", value: destination).textSelection(.enabled) }
            }
            if !model.message.isEmpty {
                Text(model.message).foregroundStyle(model.failed ? Color.red : Color.secondary)
            }
            HStack {
                if model.busy { ProgressView().controlSize(.small) }
                Spacer()
                Button("Отмена") { model.editing = false }.keyboardShortcut(.cancelAction)
                Button("Проверить и сохранить") {
                    if manual {
                        model.request(
                            "save", service: service,
                            fields: ["address": address, "username": username, "token": token],
                            completion: finish)
                        token = ""
                    } else {
                        confirm = true
                    }
                }.keyboardShortcut(.defaultAction)
                    .disabled(manual ? address.isEmpty : selected == nil || destination.isEmpty)
            }
        }
        .textFieldStyle(.roundedBorder)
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
                ? "Запустить локальный Jenkins MCP для \(destination)?"
                : "Проверить подключение к \(destination)?", isPresented: $confirm, titleVisibility: .visible
        ) {
            Button(jenkins ? "Запустить и проверить" : "Проверить и сохранить") {
                guard let selected else { return }
                model.request(
                    "import", service: service,
                    fields: ["candidate": selected, "address": destination, "confirm": true], completion: finish
                )
            }
        } message: {
            Text(
                jenkins
                    ? "Sprint запустит выбранную команду и сверит адрес по URL одного задания Jenkins перед опросом сборок."
                    : "Данные доступа из выбранного MCP будут отправлены на указанный сервер.")
        }
    }
    func finish(_ response: Object) {
        if response.flag("ok") {
            model.editing = false
            model.reload()
        }
    }
}
