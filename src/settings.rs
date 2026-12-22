//! Native Ryoku preferences.
use crate::{Msg, Proxy, Service, Target};
use anyhow::{Context, Result};
use gtk::{
    Align, Box as Panel, Button, ComboBoxText, Entry, Label,
    Orientation::{Horizontal, Vertical},
    SpinButton, Switch,
    prelude::*,
};
use serde_json::{Value as V, json};
use sprintctl::{
    config::{Profile, SERVICES},
    preferences,
    tokens::{Access, Source},
};
use tao::{
    dpi::LogicalSize,
    platform::unix::WindowExtUnix,
    window::{Window, WindowBuilder},
};

pub struct Form {
    pub window: Window,
    fields: Vec<Connection>,
    controls: Vec<Control>,
    message: Label,
    forget: Button,
    accounts: Panel,
    save: Button,
}

fn text(s: &str) -> Label {
    let l = Label::new(Some(s));
    l.set_xalign(0.);
    l
}
fn symbol(glyph: &str) -> Label {
    let l = text(glyph);
    l.style_context().add_class("symbol");
    l
}
fn heading(s: &str) -> Label {
    let l = text("");
    l.set_markup(&format!("<b>{s}</b>"));
    l
}
fn note(s: &str) -> Label {
    let l = text(s);
    l.style_context().add_class("dim-label");
    l.set_line_wrap(true);
    l.set_max_width_chars(55);
    l
}
fn pair(left: &impl IsA<gtk::Widget>, right: &impl IsA<gtk::Widget>) -> Panel {
    let row = Panel::new(Horizontal, 10);
    row.pack_start(left, true, true, 0);
    row.pack_end(right, false, false, 0);
    row
}
fn combo(options: &[(&str, &str)]) -> ComboBoxText {
    let c = ComboBoxText::new();
    for (key, name) in options {
        c.append(Some(key), name);
    }
    c.set_active(Some(0));
    c
}
fn field(hint: &str) -> Entry {
    let entry = Entry::new();
    entry.set_width_chars(12);
    entry.set_placeholder_text(Some(hint));
    entry
}
fn card(parent: &Panel) -> Panel {
    let frame = gtk::Frame::new(None);
    frame.set_shadow_type(gtk::ShadowType::None);
    frame.style_context().add_class("sprint-card");
    let group = Panel::new(Vertical, 9);
    group.set_border_width(17);
    frame.add(&group);
    parent.pack_start(&frame, false, false, 0);
    group
}
fn page(stack: &gtk::Stack, key: &str, title: &str, subtitle: &str) -> Panel {
    let scroll = gtk::ScrolledWindow::new(gtk::Adjustment::NONE, gtk::Adjustment::NONE);
    scroll.set_policy(gtk::PolicyType::Never, gtk::PolicyType::Automatic);
    let col = Panel::new(Vertical, 12);
    col.set_border_width(30);
    let h = text(title);
    h.style_context().add_class("title");
    col.pack_start(&h, false, false, 0);
    let lead = note(subtitle);
    lead.set_margin_bottom(6);
    col.pack_start(&lead, false, false, 0);
    scroll.add(&col);
    stack.add_titled(&scroll, key, title);
    col
}
fn button(name: &str, proxy: &Proxy, action: fn() -> Msg) -> Button {
    let b = Button::with_label(name);
    let proxy = proxy.clone();
    b.connect_clicked(move |_| {
        let _ = proxy.send_event(action());
    });
    b
}

fn pick_connection(
    parent: &gtk::Window,
    service: Service,
    name: &str,
    address: &str,
) -> Option<Result<sprintctl::import::Connection, &'static str>> {
    use gtk::{Dialog, DialogFlags, ResponseType};
    let entries = sprintctl::import::available(service);
    let dialog = Dialog::with_buttons(
        Some(&format!("{name} · Подключения MCP")),
        Some(parent),
        DialogFlags::MODAL,
        &[("Отмена", ResponseType::Cancel)],
    );
    dialog.set_widget_name("sprint-settings");
    dialog.set_default_width(505);
    let body = dialog.content_area();
    body.set_border_width(18);
    body.set_spacing(12);
    body.add(&heading(&format!("{name} · Подключения MCP")));
    if entries.is_empty() {
        body.add(&note("Для этого сервиса в конфигурациях агентов нет подходящих подключений. Можно ввести API-токен вручную."));
    } else {
        body.add(&note("Выберите источник. Перед подключением Sprint покажет параметры и запросит подтверждение."));
        let scroll = gtk::ScrolledWindow::new(gtk::Adjustment::NONE, gtk::Adjustment::NONE);
        scroll.set_policy(gtk::PolicyType::Never, gtk::PolicyType::Automatic);
        scroll.set_max_content_height(320);
        scroll.set_propagate_natural_height(true);
        let rows = Panel::new(Vertical, 6);
        for (i, option) in entries.iter().take(u16::MAX as usize).enumerate() {
            let item = Button::new();
            let col = Panel::new(Vertical, 4);
            col.set_border_width(9);
            for (s, dim) in [
                (format!("{}  ·  {}", option.client, option.alias), false),
                (option.detail.clone(), true),
            ] {
                let label = text(&s);
                label.set_max_width_chars(49);
                label.set_ellipsize(gtk::pango::EllipsizeMode::Middle);
                label.set_tooltip_text(Some(&s));
                if dim {
                    label.style_context().add_class("dim-label");
                }
                col.add(&label);
            }
            item.add(&col);
            let d = dialog.downgrade();
            item.connect_clicked(move |_| {
                if let Some(d) = d.upgrade() {
                    d.response(ResponseType::Other(i as u16 + 1));
                }
            });
            rows.add(&item);
        }
        scroll.add(&rows);
        body.add(&scroll);
    }
    dialog.show_all();
    let result = dialog.run();
    dialog.hide();
    dialog.close();
    match result {
        ResponseType::Other(id) if id > 0 => {
            Some(entries.get(usize::from(id) - 1)?.select(address))
        }
        _ => None,
    }
}

fn import_connection(
    parent: &gtk::Window,
    service: Service,
    name: &str,
    address: &str,
    proxy: &Proxy,
) {
    use gtk::{ButtonsType, DialogFlags, MessageDialog, MessageType, ResponseType};
    let Some(choice) = pick_connection(parent, service, name, address) else {
        return;
    };
    let mut connection = match choice {
        Ok(c) => c,
        Err(reason) => {
            let alert = MessageDialog::new(
                Some(parent),
                DialogFlags::MODAL,
                MessageType::Warning,
                ButtonsType::Close,
                reason,
            );
            alert.set_widget_name("sprint-settings");
            alert.run();
            alert.hide();
            alert.close();
            return;
        }
    };
    if let Source::JenkinsMcp(alias) = &connection.access.source {
        let dialog = gtk::Dialog::with_buttons(
            Some("Подключить Jenkins MCP"),
            Some(parent),
            DialogFlags::MODAL,
            &[("Отмена", ResponseType::Cancel)],
        );
        dialog.set_widget_name("sprint-settings");
        dialog.set_default_width(480);
        dialog
            .add_button("Проверить и подключить", ResponseType::Accept)
            .style_context()
            .add_class("suggested-action");
        let body = dialog.content_area();
        body.set_spacing(12);
        body.set_border_width(18);
        body.add(&heading("Jenkins · через MCP"));
        body.add(&note(&format!("Sprint запустит ~/.local/bin/{alias}-mcp для проверки сервера и чтения статусов сборок. Токен останется у MCP.")));
        let url = field("Адрес Jenkins");
        url.set_text(&connection.base);
        body.add(&url);
        let hint = note(
            "Укажите адрес этого Jenkins для сопоставления сборок с PR. MCP не сообщает адрес сервера.",
        );
        body.add(&hint);
        dialog.show_all();
        url.grab_focus();
        while dialog.run() == ResponseType::Accept {
            let raw = url.text();
            let raw = raw.trim();
            let mut profile = Profile::default();
            profile.set_base(
                service,
                if raw.contains("://") {
                    raw.into()
                } else {
                    format!("https://{raw}")
                },
            );
            let Ok(site) = profile.checked() else {
                hint.set_text("Укажите домен или базовый HTTPS-адрес Jenkins.");
                continue;
            };
            connection.base = site.base(service).into();
            let _ = proxy.send_event(Msg::Import(service, connection));
            break;
        }
        dialog.hide();
        dialog.close();
        return;
    }
    let prompt = MessageDialog::new(
        Some(parent),
        DialogFlags::MODAL,
        MessageType::Question,
        ButtonsType::None,
        &format!("Передать токен {name} из MCP в Sprint?"),
    );
    let login = if connection.access.username.is_empty() {
        String::new()
    } else {
        format!("\nЛогин — {}", connection.access.username)
    };
    prompt.set_widget_name("sprint-settings");
    let (source, action) = match &connection.access.source {
        Source::JenkinsMcp(_) => return,
        Source::Variable(var) => (
            format!("Переменная — {var}. Сохранится только её имя."),
            "Подключить через переменную",
        ),
        Source::Token(_) => (
            "Токен сохранится в системной связке ключей.".to_owned(),
            "Сохранить токен и подключить",
        ),
    };
    let change =
        if !address.trim().is_empty() && address.trim().trim_end_matches('/') != connection.base {
            "Изменится адрес сервиса.\n"
        } else {
            ""
        };
    prompt.set_secondary_text(Some(&format!("{change}Получатель — {}{}\n\nSprint отправит токен этому сервису для проверки. При успехе он заменит подключение {name}. {source} Файл останется без изменений.",connection.base,login)));
    prompt.add_button("Отмена", ResponseType::Cancel);
    prompt
        .add_button(action, ResponseType::Accept)
        .style_context()
        .add_class("suggested-action");
    prompt.set_default_response(ResponseType::Cancel);
    let accept = prompt.run() == ResponseType::Accept;
    prompt.hide();
    prompt.close();
    if accept {
        let _ = proxy.send_event(Msg::Import(service, connection));
    }
}

fn manual_connection(
    parent: &gtk::Window,
    service: Service,
    name: &str,
    address: &str,
    proxy: &Proxy,
) {
    use gtk::{Dialog, DialogFlags, ResponseType};
    let d = Dialog::with_buttons(
        Some(&format!("{name} · API-токен")),
        Some(parent),
        DialogFlags::MODAL,
        &[("Отмена", ResponseType::Cancel)],
    );
    d.set_widget_name("sprint-settings");
    d.set_default_width(480);
    d.add_button("Проверить и сохранить", ResponseType::Accept)
        .style_context()
        .add_class("suggested-action");
    let col = d.content_area();
    col.set_spacing(12);
    col.set_border_width(18);
    col.add(&heading(&format!("{name} · API-токен")));
    let url = field("HTTPS-адрес сервиса");
    url.set_text(address);
    let username = field(if service == "jenkins" {
        "Логин Jenkins"
    } else {
        "Логин для Basic · необязательно"
    });
    let token = field("API-токен");
    token.set_visibility(false);
    token.set_input_purpose(gtk::InputPurpose::Password);
    token.set_max_length(4096);
    col.add(&url);
    col.add(&username);
    col.add(&token);
    let note = note(
        "Sprint проверит токен по указанному адресу. После успешной проверки подключение сохранится в системной связке ключей.",
    );
    col.add(&note);
    d.show_all();
    if !address.is_empty() {
        token.grab_focus();
    }
    while d.run() == ResponseType::Accept {
        let mut p = Profile::default();
        p.set_base(service, url.text().to_string());
        let Ok(site) = p.checked() else {
            note.set_text("Укажите базовый HTTPS-адрес сервиса.");
            continue;
        };
        let access = Access {
            username: username.text().trim().to_owned(),
            source: Source::Token(token.text().trim().into()),
        };
        if !access.valid(service) {
            note.set_text(if service == "jenkins" {
                "Введите логин Jenkins и API-токен."
            } else {
                "Проверьте логин и API-токен."
            });
            continue;
        }
        let _ = proxy.send_event(Msg::Import(
            service,
            sprintctl::import::Connection {
                base: site.base(service).into(),
                access,
            },
        ));
        break;
    }
    token.set_text("");
    d.hide();
    d.close();
}

struct Connection {
    service: Service,
    address: Entry,
    status: Label,
    verify: Button,
}
impl Connection {
    fn new(container: &Panel, service: Service, proxy: &Proxy) -> Self {
        let col = card(container);
        let (name, glyph) = match service {
            "jira" => ("Jira", "\u{e862}"),
            "bitbucket" => ("Bitbucket", "\u{e86f}"),
            _ => ("Jenkins", "\u{e869}"),
        };
        let status = note("");
        status.set_ellipsize(gtk::pango::EllipsizeMode::End);
        status.set_max_width_chars(17);
        let bar = Panel::new(Horizontal, 7);
        let icon = symbol(glyph);
        icon.style_context().add_class("brand-icon");
        bar.add(&icon);
        bar.add(&heading(name));
        bar.pack_start(&status, true, true, 0);
        let address = field("HTTPS-адрес · если не указан в MCP");
        address.set_input_purpose(gtk::InputPurpose::Url);
        let manual = Button::with_label("Ввести вручную");
        manual.style_context().add_class("flat");
        let find = Button::with_label("Найти в MCP");
        find.style_context().add_class("suggested-action");
        for (button, action) in [
            (
                &manual,
                manual_connection as fn(&gtk::Window, Service, &str, &str, &Proxy),
            ),
            (&find, import_connection),
        ] {
            let p = proxy.clone();
            let url = address.clone();
            button.connect_clicked(move |b| {
                if let Some(parent) = b.toplevel().and_then(|w| w.downcast::<gtk::Window>().ok()) {
                    action(&parent, service, name, &url.text(), &p);
                }
            });
            bar.add(button);
        }
        col.add(&bar);
        let verify = Button::with_label("Проверить");
        let p = proxy.clone();
        verify.connect_clicked(move |_| {
            let _ = p.send_event(Msg::Verify(service));
        });
        col.add(&pair(&address, &verify));
        let feedback = status.clone();
        address.connect_changed(move |_| {
            feedback.set_text("");
            feedback.set_tooltip_text(None);
        });
        Self {
            service,
            address,
            status,
            verify,
        }
    }

    fn show(&self, saved: &Profile) {
        self.address.set_text(saved.base(self.service));
        let active = saved.api.contains_key(self.service);
        self.verify.set_sensitive(active);
        self.status.set_tooltip_text(None);
        self.status.set_text(
            if matches!(
                saved.api.get(self.service).map(|a| &a.source),
                Some(Source::JenkinsMcp(_))
            ) {
                "Через MCP"
            } else if active {
                "Сохранено"
            } else if saved.base(self.service).is_empty() {
                ""
            } else {
                "Нужен токен"
            },
        );
    }
}

enum Control {
    Toggle(Service, Switch),
    Choice(Service, ComboBoxText),
    Number(Service, SpinButton),
    Include(Service, Service, gtk::CheckButton),
}
impl Control {
    fn set(&self, v: &V) {
        match self {
            Self::Toggle(k, w) => w.set_active(v[*k] == true),
            Self::Choice(k, w) => {
                w.set_active_id(v[*k].as_str());
            }
            Self::Number(k, w) => w.set_value(v[*k].as_f64().unwrap_or_default()),
            Self::Include(k, id, w) => w.set_active(
                !v[*k]
                    .as_array()
                    .is_some_and(|hidden| hidden.iter().any(|i| i == id)),
            ),
        }
    }
    fn store(&self, v: &mut V) {
        match self {
            Self::Toggle(k, w) => v[*k] = json!(w.is_active()),
            Self::Choice(k, w) => v[*k] = json!(w.active_id().as_deref()),
            Self::Number(k, w) => v[*k] = json!(w.value_as_int()),
            Self::Include(k, id, w) => {
                if !w.is_active() {
                    v[*k].as_array_mut().unwrap().push(json!(id))
                }
            }
        }
    }
}

#[derive(Default)]
struct Options(Vec<Control>);
impl Options {
    fn toggles(&mut self, box_: &Panel, options: &[(Service, &str)]) {
        for (k, name) in options {
            let w = Switch::new();
            w.set_valign(Align::Center);
            box_.add(&pair(&text(name), &w));
            self.0.push(Control::Toggle(k, w));
        }
    }
    fn choice(&mut self, group: &Panel, key: Service, title: &str, options: &[(&str, &str)]) {
        let w = combo(options);
        group.add(&pair(&text(title), &w));
        self.0.push(Control::Choice(key, w));
    }
    fn number(&mut self, group: &Panel, key: Service, title: &str, min: f64, max: f64) {
        let w = SpinButton::with_range(min, max, 1.);
        group.add(&pair(&text(title), &w));
        self.0.push(Control::Number(key, w));
    }
    fn filter(&mut self, parent: &Panel, key: Service, title: &str, options: &[(Service, &str)]) {
        let group = card(parent);
        group.add(&heading(title));
        let grid = gtk::Grid::new();
        grid.set_column_homogeneous(true);
        grid.set_row_spacing(6);
        for (i, (id, name)) in options.iter().enumerate() {
            let w = gtk::CheckButton::with_label(name);
            grid.attach(&w, (i % 2) as i32, (i / 2) as i32, 1, 1);
            self.0.push(Control::Include(key, id, w));
        }
        group.add(&grid);
    }
    fn pages(&mut self, stack: &gtk::Stack) {
        let bar = page(
            stack,
            "bar",
            "Панель",
            "Выберите, что показывать в строке состояния.",
        );
        self.toggles(
            &card(&bar),
            &[
                ("barIssues", "Задачи спринта"),
                ("barPrs", "Pull requests"),
                ("barAgents", "Активные агенты"),
                ("barAttention", "PR требуют внимания"),
            ],
        );
        let counts = card(&bar);
        self.choice(
            &counts,
            "barIssueMode",
            "Счётчик задач",
            &[
                ("remaining", "Оставшиеся"),
                ("active", "В работе"),
                ("review", "На ревью"),
            ],
        );
        self.choice(
            &counts,
            "barPrMode",
            "Счётчик PR",
            &[
                ("open", "Открытые"),
                ("attention", "Требуют внимания"),
                ("failed", "Ошибка сборки"),
                ("running", "Идёт сборка"),
            ],
        );
        self.toggles(
            &card(&bar),
            &[
                ("rememberTab", "Запоминать последнюю вкладку"),
                ("animateTabs", "Плавное переключение вкладок"),
            ],
        );
        let sprint = page(
            stack,
            "sprint",
            "Спринт",
            "В списке остаются задачи, назначенные вам.",
        );
        let grouping = card(&sprint);
        self.choice(
            &grouping,
            "groupMode",
            "Подзадачи",
            &[
                ("thread", "Под родителем"),
                ("merge", "В одной строке"),
                ("separate", "Отдельно"),
            ],
        );
        self.number(
            &grouping,
            "refreshMinutes",
            "Интервал обновления, мин",
            1.,
            30.,
        );
        self.toggles(
            &card(&sprint),
            &[
                ("showTodo", "К выполнению"),
                ("showActive", "В работе"),
                ("showBlocked", "Заблокированы"),
                ("showReview", "На ревью"),
                ("showDone", "Готовые"),
                ("showDrafts", "Черновики PR"),
            ],
        );
        let agents = page(
            stack,
            "agents",
            "Агенты",
            "В счётчиках и уведомлениях участвуют только основные сессии.",
        );
        self.toggles(
            &card(&agents),
            &[
                ("showAgents", "Показывать агентов"),
                ("showNested", "Подагенты и исполнители MCP"),
                ("showUnlinked", "Без привязки к задаче"),
                ("showFinished", "Завершённые"),
                ("showRead", "Прочитанные"),
                ("showArchived", "Архив"),
            ],
        );
        self.filter(
            &agents,
            "hiddenProviders",
            "Источники",
            &[
                ("codex", "Codex Desktop"),
                ("codex-cli", "Codex CLI"),
                ("antigravity", "Antigravity"),
                ("hermes", "Hermes"),
                ("zai", "Z.ai"),
                ("opencode", "OpenCode"),
                ("claude", "Claude Code"),
                ("gemini", "Gemini CLI"),
                ("copilot", "Copilot"),
                ("routes", "Agent Routes"),
                ("other", "Другие"),
            ],
        );
        self.filter(
            &agents,
            "hiddenStates",
            "Состояния",
            &[
                ("running", "Работают"),
                ("waiting", "Ждут ответа"),
                ("ready", "Готовы к разбору"),
                ("unread", "Непрочитанные"),
                ("read", "Прочитанные"),
                ("failed", "Прерваны"),
                ("unknown", "Неизвестно"),
                ("archived", "В архиве"),
            ],
        );
        let fields = card(&agents);
        fields.add(&heading("Детали сессий"));
        self.toggles(
            &fields,
            &[
                ("showNames", "Название"),
                ("showAgentState", "Статус"),
                ("showActivity", "Активность и токены"),
                ("showProject", "Проект"),
                ("showBranch", "Ветка"),
                ("showModel", "Модель"),
            ],
        );
        let alerts = page(
            stack,
            "alerts",
            "Уведомления",
            "События с момента предыдущего обновления.",
        );
        self.toggles(
            &card(&alerts),
            &[
                ("notifyBuildSuccess", "Сборка прошла успешно"),
                ("notifyBuildFailure", "Ошибка сборки"),
                ("notifyReview", "Изменение ревью PR"),
                ("notifyAgentWaiting", "Агент ждёт ответа"),
                ("notifyAgentDone", "Агент завершил работу"),
            ],
        );
        let delivery = card(&alerts);
        self.toggles(
            &delivery,
            &[
                ("notifyInBar", "В строке состояния"),
                ("notifyDesktop", "В центре уведомлений"),
            ],
        );
        self.number(
            &delivery,
            "noticeSeconds",
            "Показывать в панели, с",
            5.,
            120.,
        );
    }
}

impl Form {
    pub fn new(
        target: &Target,
        proxy: Proxy,
        profile: &Profile,
        options: &V,
        locked: bool,
    ) -> Result<Self> {
        let window = WindowBuilder::new()
            .with_title("Sprint")
            .with_visible(false)
            .with_decorations(false)
            .with_inner_size(LogicalSize::new(950, 744))
            .with_min_inner_size(LogicalSize::new(840, 500))
            .build(target)?;
        let host = window.default_vbox().context("GTK window")?;
        host.set_widget_name("sprint-settings");
        let css = gtk::CssProvider::new();
        css.load_from_data(crate::theme::css().as_bytes())?;
        if let Some(screen) = gtk::gdk::Screen::default() {
            gtk::StyleContext::add_provider_for_screen(
                &screen,
                &css,
                gtk::STYLE_PROVIDER_PRIORITY_APPLICATION,
            );
            window.gtk_window().connect_destroy(move |_| {
                gtk::StyleContext::remove_provider_for_screen(&screen, &css)
            });
        }
        let canvas = Panel::new(Horizontal, 0);
        host.pack_start(&canvas, true, true, 0);
        let side = Panel::new(Vertical, 10);
        side.style_context().add_class("sprint-side");
        side.set_width_request(207);
        let brand = Panel::new(Horizontal, 10);
        brand.set_border_width(18);
        let logo = symbol("\u{e065}");
        logo.style_context().add_class("logo");
        brand.add(&logo);
        let word = text("Sprint");
        word.style_context().add_class("word");
        brand.add(&word);
        side.pack_start(&brand, false, false, 0);
        let stack = gtk::Stack::new();
        stack.set_transition_type(gtk::StackTransitionType::Crossfade);
        stack.set_transition_duration(125);
        for (id, title, icon) in [
            ("accounts", "Подключения", "\u{e157}"),
            ("bar", "Панель", "\u{e8f0}"),
            ("sprint", "Спринт", "\u{e2e6}"),
            ("agents", "Агенты", "\u{f06c}"),
            ("alerts", "Уведомления", "\u{e7f4}"),
        ] {
            let item = Button::new();
            item.style_context().add_class("nav");
            let row = Panel::new(Horizontal, 12);
            row.add(&symbol(icon));
            row.add(&text(title));
            item.add(&row);
            let dest = stack.downgrade();
            item.connect_clicked(move |_| {
                if let Some(s) = dest.upgrade() {
                    s.set_visible_child_name(id)
                }
            });
            let style = item.style_context();
            stack.connect_visible_child_name_notify(move |s| {
                if s.visible_child_name().as_deref() == Some(id) {
                    style.add_class("active")
                } else {
                    style.remove_class("active")
                }
            });
            side.pack_start(&item, false, false, 0);
        }
        let close = button("Закрыть     Esc", &proxy, || Msg::CloseForm);
        close.style_context().add_class("flat");
        close.set_margin_start(15);
        close.set_margin_end(15);
        close.set_margin_bottom(16);
        side.pack_end(&close, false, false, 0);
        canvas.pack_start(&side, false, false, 0);
        canvas.pack_start(&gtk::Separator::new(Vertical), false, false, 0);
        let main = Panel::new(Vertical, 0);
        canvas.pack_start(&main, true, true, 0);
        main.pack_start(&stack, true, true, 0);
        let accounts = page(
            &stack,
            "accounts",
            "Подключения",
            "Найдите подключение в настройках агентов или введите API-токен вручную. Перед сохранением Sprint проверит доступ.",
        );
        let fields = SERVICES
            .into_iter()
            .map(|s| Connection::new(&accounts, s, &proxy))
            .collect();
        accounts.add(&note("Адреса и токены защищены системной связкой ключей. Для переменных сохраняются только имена."));
        accounts.set_sensitive(!locked);
        let mut prefs = Options::default();
        prefs.pages(&stack);
        let controls = prefs.0;
        for control in &controls {
            control.set(options)
        }
        main.pack_start(&gtk::Separator::new(Horizontal), false, false, 0);
        let footer = Panel::new(Horizontal, 10);
        footer.set_border_width(14);
        let forget = Button::with_label("Забыть подключения");
        forget.style_context().add_class("flat");
        let confirm = Panel::new(Horizontal, 6);
        let cancel = Button::with_label("Отмена");
        let erase = button("Удалить данные входа", &proxy, || {
            Msg::Forget
        });
        erase.style_context().add_class("destructive-action");
        confirm.add(&cancel);
        confirm.add(&erase);
        let save = button("Проверить все", &proxy, || Msg::CheckAll);
        let apply = button("Применить", &proxy, || Msg::Apply);
        let defaults = Button::with_label("По умолчанию");
        for b in [&save, &apply] {
            b.style_context().add_class("suggested-action");
        }
        let p = proxy.clone();
        defaults.connect_clicked(move |_| {
            let _ = p.send_event(Msg::Defaults);
        });
        let actions = gtk::Stack::new();
        let forget_slot = Panel::new(Horizontal, 0);
        forget_slot.add(&forget);
        actions.add_named(&forget_slot, "forget");
        actions.add_named(&confirm, "confirm");
        actions.add_named(&defaults, "defaults");
        actions.set_homogeneous(false);
        let buttons = gtk::Stack::new();
        buttons.add_named(&save, "save");
        buttons.add_named(&apply, "apply");
        let message = note("");
        message.set_max_width_chars(28);
        footer.pack_start(&actions, false, false, 0);
        footer.pack_start(&message, true, true, 0);
        footer.pack_end(&buttons, false, false, 0);
        main.pack_end(&footer, false, false, 0);
        for (btn, view) in [
            (&forget, "confirm"),
            (&cancel, "forget"),
            (&erase, "forget"),
        ] {
            let weak = actions.downgrade();
            let b = buttons.clone();
            btn.connect_clicked(move |_| {
                if let Some(actions) = weak.upgrade() {
                    actions.set_visible_child_name(view)
                }
                b.set_visible(view != "confirm");
            });
        }
        let label = message.clone();
        stack.connect_visible_child_name_notify(move |s| {
            let accounts = s.visible_child_name().as_deref() == Some("accounts");
            actions.set_visible_child_name(if accounts { "forget" } else { "defaults" });
            buttons.set_visible(true);
            buttons.set_visible_child_name(if accounts { "save" } else { "apply" });
            label.set_text(if accounts && locked {
                "Разблокируйте связку ключей и откройте настройки заново"
            } else {
                ""
            });
        });
        let p = proxy.clone();
        window
            .gtk_window()
            .connect_key_press_event(move |_, event| {
                if event.keyval() == gtk::gdk::keys::constants::Escape {
                    let _ = p.send_event(Msg::CloseForm);
                    return gtk::glib::Propagation::Stop;
                }
                gtk::glib::Propagation::Proceed
            });
        host.show_all();
        // Tao calls show_all again on presentation. Don't unhide the inactive
        // authentication fields or confirmation controls on that second pass.
        host.set_no_show_all(true);
        stack.set_visible_child_name("accounts");
        let form = Self {
            window,
            fields,
            controls,
            message,
            forget,
            accounts,
            save,
        };
        form.display(profile, None);
        if locked {
            form.forget.set_sensitive(false);
            form.notice("Разблокируйте связку ключей и откройте настройки заново")
        }
        form.window.set_visible(true);
        form.window.set_focus();
        Ok(form)
    }
    pub fn notice(&self, message: &str) {
        self.message.set_text(message)
    }
    pub fn signing_in(&self, active: bool) {
        self.accounts.set_sensitive(!active);
        self.save
            .set_sensitive(!active && self.fields.iter().any(|f| f.verify.is_sensitive()));
        self.forget.set_sensitive(!active);
    }
    pub fn display(&self, p: &Profile, selected: Option<Service>) {
        for field in &self.fields {
            if selected.is_none_or(|s| s == field.service) {
                field.show(p);
            } else if field.status.text() == "Проверка…" {
                self.status(field.service, "");
            }
        }
        self.forget.set_visible(p != &Profile::default());
        self.save.set_sensitive(!p.api.is_empty());
    }
    pub fn matches(&self, p: &Profile, s: Service) -> bool {
        self.fields
            .iter()
            .any(|f| f.service == s && f.address.text().trim().trim_end_matches('/') == p.base(s))
    }
    fn status(&self, s: Service, value: &str) {
        if let Some(field) = self.fields.iter().find(|f| f.service == s) {
            field.status.set_text(value);
            field.status.set_tooltip_text(Some(value));
        }
    }
    pub fn checking(&self, s: Service) {
        self.status(s, "Проверка…")
    }
    pub fn import_failed(&self, s: Service) {
        self.status(s, "Не сохранено")
    }
    pub fn verified(&self, s: Service, result: Result<(), &'static str>) {
        let status = result.err().unwrap_or("Подключено");
        self.status(s, status);
        if result.is_err() {
            self.notice(status);
        }
    }
    pub fn defaults(&self) {
        let defaults = preferences::defaults();
        for control in &self.controls {
            control.set(&defaults)
        }
    }
    pub fn options(&self) -> V {
        let mut v = preferences::defaults();
        for c in &self.controls {
            c.store(&mut v);
        }
        v
    }
}
