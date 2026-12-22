//! Native Ryoku preferences. WebKit is reserved for sign-in and REST pages.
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
    mcp, preferences,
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

fn import_connection(
    parent: &gtk::Window,
    service: Service,
    name: &str,
    address: &str,
    proxy: &Proxy,
) {
    use gtk::{ButtonsType, DialogFlags, MessageDialog, MessageType, ResponseType};
    let pick = gtk::FileChooserNative::new(
        Some(&format!("{name} · Выберите конфигурацию MCP или .env")),
        Some(parent),
        gtk::FileChooserAction::Open,
        Some("Проверить файл"),
        Some("Отмена"),
    );
    pick.set_local_only(true);
    pick.set_show_hidden(true);
    if pick.run() != ResponseType::Accept {
        return;
    }
    let Some(path) = pick.filename() else { return };
    let connection = match sprintctl::import::selected(&path, service, address) {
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
            alert.close();
            return;
        }
    };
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
    prompt.set_secondary_text(Some(&format!("Получатель — {}{}\n\nSprint отправит токен этому сервису для проверки. При успехе он заменит подключение {name} и сохранит токен в системной связке ключей для обновления данных. Файл останется без изменений.",connection.base,login)));
    prompt.add_button("Отмена", ResponseType::Cancel);
    prompt
        .add_button("Сохранить токен и подключить", ResponseType::Accept)
        .style_context()
        .add_class("suggested-action");
    prompt.set_default_response(ResponseType::Cancel);
    let accept = prompt.run() == ResponseType::Accept;
    prompt.close();
    if accept {
        let _ = proxy.send_event(Msg::Import(service, connection));
    }
}

struct Connection {
    service: Service,
    address: Entry,
    mode: ComboBoxText,
    username: Entry,
    token: Entry,
    variable: Entry,
    status: Label,
}
impl Connection {
    fn new(container: &Panel, service: Service, proxy: &Proxy) -> Self {
        let col = card(container);
        let name = match service {
            "jira" => "Jira",
            "bitbucket" => "Bitbucket",
            _ => "Jenkins",
        };
        let mode = combo(&[
            ("web", "WebKit"),
            ("token", "API-токен"),
            ("env", "Переменная"),
        ]);
        let status = note("");
        status.set_ellipsize(gtk::pango::EllipsizeMode::End);
        status.set_max_width_chars(15);
        let bar = Panel::new(Horizontal, 7);
        let icon = symbol(match service {
            "jira" => "\u{e862}",
            "bitbucket" => "\u{e86f}",
            _ => "\u{e869}",
        });
        icon.style_context().add_class("brand-icon");
        bar.pack_start(&icon, false, false, 0);
        bar.pack_start(&heading(name), false, false, 0);
        bar.pack_start(&status, true, true, 0);
        bar.pack_end(&mode, false, false, 0);
        col.add(&bar);
        let address = field("https://");
        address.set_input_purpose(gtk::InputPurpose::Url);
        let website = Button::with_label("Браузер ↗");
        website.style_context().add_class("flat");
        website.set_tooltip_text(Some(
            "Открыть сайт в системном браузере, чтобы создать токен в профиле. Сессия браузера останется в браузере.",
        ));
        let url = address.clone();
        let feedback = status.clone();
        website.connect_clicked(move |_| {
            let mut p = Profile::default();
            p.set_base(service, url.text().to_string());
            let Ok(site) = p.checked() else {
                feedback.set_text("Укажите HTTPS-адрес");
                return;
            };
            if gtk::gio::AppInfo::launch_default_for_uri(
                site.base(service),
                None::<&gtk::gio::AppLaunchContext>,
            )
            .is_err()
            {
                feedback.set_text("Браузер недоступен");
            }
        });
        bar.pack_end(&website, false, false, 0);
        let import = Button::with_label("Токен из MCP");
        import.style_context().add_class("flat");
        import.set_tooltip_text(Some("Выберите файл MCP. Перед передачей токена Sprint покажет адрес и запросит подтверждение."));
        let p = proxy.clone();
        let dest = address.clone();
        import.connect_clicked(move |b| {
            if let Some(parent) = b.toplevel().and_then(|w| w.downcast::<gtk::Window>().ok()) {
                import_connection(&parent, service, name, &dest.text(), &p);
            }
        });
        bar.pack_end(&import, false, false, 0);
        let actions = Panel::new(Horizontal, 6);
        let login = Button::with_label("Войти");
        let verify = Button::with_label("Проверить");
        let p = proxy.clone();
        login.connect_clicked(move |_| {
            let _ = p.send_event(Msg::Save(Some(service)));
        });
        let p = proxy.clone();
        verify.connect_clicked(move |_| {
            let _ = p.send_event(Msg::Verify(service));
        });
        actions.add(&verify);
        actions.add(&login);
        col.add(&pair(&address, &actions));

        let username = field(if service == "jenkins" {
            "Логин Jenkins"
        } else {
            "Логин для Basic, если нужен"
        });
        let token = field("Вставьте API-токен");
        token.set_visibility(false);
        token.set_input_purpose(gtk::InputPurpose::Password);
        token.set_max_length(4096);
        let variable = field(&format!("{}_API_TOKEN", service.to_uppercase()));
        variable.set_max_length(128);
        let find = Button::with_label("Найти в MCP");
        find.set_tooltip_text(Some(
            "Найти имена переменных в настройках MCP. Значения токенов не импортируются.",
        ));
        let env_row = pair(&variable, &find);
        let extra = Panel::new(Vertical, 8);
        extra.add(&username);
        extra.add(&token);
        extra.add(&env_row);
        let found = ComboBoxText::new();
        let selected = variable.clone();
        found.connect_changed(move |c| {
            if let Some(name) = c.active_id() {
                selected.set_text(&name)
            }
        });
        extra.add(&found);
        col.add(&extra);
        let results = found.clone();
        let feedback = status.clone();
        find.connect_clicked(move |_| {
            let refs = mcp::find(service);
            results.remove_all();
            for (name, client) in &refs {
                results.append(Some(name), &format!("{name} · {client}"));
            }
            results.set_visible(!refs.is_empty());
            if refs.is_empty() {
                feedback.set_text("Ссылок в MCP нет");
            } else {
                feedback.set_text("Выберите переменную");
                let choices = results.clone();
                gtk::glib::idle_add_local_once(move || {
                    if choices.is_mapped() {
                        choices.popup();
                    }
                });
            }
        });
        let fields = (token.clone(), found.clone(), status.clone());
        mode.connect_changed(move |c| {
            let web = c.active_id().as_deref() == Some("web");
            let env = c.active_id().as_deref() == Some("env");

            extra.set_visible(!web);
            env_row.set_visible(env);
            fields.0.set_visible(!env);
            fields.1.hide();
            fields.2.set_text("");
            login.set_label(if web {
                "Войти в Sprint"
            } else {
                "Сохранить"
            });
        });
        for e in [&address, &username, &variable, &token] {
            let label = status.clone();
            e.connect_changed(move |_| {
                label.set_text("");
                label.set_tooltip_text(None);
            });
        }
        // Bind new input and selected environment references to the intended
        // service. Editing its destination must require an explicit choice.
        for e in [&address, &username] {
            let (secret, name, choices) = (token.clone(), variable.clone(), found.clone());
            e.connect_changed(move |_| {
                secret.set_text("");
                secret.set_placeholder_text(Some("Вставьте API-токен"));
                name.set_text("");
                choices.remove_all();
                choices.hide();
            });
        }
        Self {
            service,
            address,
            mode,
            username,
            token,
            variable,
            status,
        }
    }

    fn show(&self, saved: &Profile) {
        let access = saved.api.get(self.service);
        let source = access.map(|a| &a.source);
        self.address.set_text(saved.base(self.service));
        self.username.set_text(access.map_or("", |a| &a.username));
        self.token.set_text("");
        self.token
            .set_placeholder_text(Some(if matches!(source, Some(Source::Token(_))) {
                "Сохранён в связке ключей · вставьте для замены"
            } else {
                "Вставьте API-токен"
            }));
        self.variable
            .set_text(if let Some(Source::Variable(name)) = source {
                name
            } else {
                ""
            });
        self.mode.set_active(None);
        self.mode.set_active_id(Some(match source {
            None => "web",
            Some(Source::Variable(_)) => "env",
            Some(Source::Token(_)) => "token",
        }));
        self.status
            .set_text(if saved.base(self.service).is_empty() {
                ""
            } else {
                "Сохранено"
            });
    }

    fn update(&self, next: &mut Profile) -> Result<(), &'static str> {
        if self.address.text().trim().is_empty()
            && self.variable.text().is_empty()
            && self.token.text().is_empty()
        {
            return next.edit(self.service, "", None);
        }
        let source = match self.mode.active_id().as_deref() {
            Some("env") => Some(Source::Variable(self.variable.text().trim().to_owned())),
            Some("token") => Some(Source::Token(self.token.text().trim().to_owned())),
            _ => None,
        };
        let access = source.map(|source| Access {
            username: self.username.text().trim().to_owned(),
            source,
        });
        next.edit(self.service, &self.address.text(), access)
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
            "Выберите способ входа для каждого сервиса. В браузере можно создать токен, в Sprint — войти через WebKit.",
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
        let save = button("Сохранить и войти", &proxy, || {
            Msg::Save(None)
        });
        save.set_sensitive(!locked);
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
        self.save.set_sensitive(!active);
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
    }
    pub fn draft(&self, p: &Profile, selected: Option<Service>) -> Result<Profile, &'static str> {
        let mut next = p.clone();
        for field in &self.fields {
            if selected.is_none_or(|s| s == field.service) {
                if selected.is_some() && field.address.text().trim().is_empty() {
                    return Err("Укажите адрес сервиса");
                }
                field.update(&mut next)?;
            }
        }
        next.checked()
            .map_err(|_| "Укажите разные HTTPS-адреса без параметров")
    }
    pub fn matches(&self, p: &Profile, s: Service) -> bool {
        self.draft(p, Some(s)).is_ok_and(|v| v == *p)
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
        self.status(s, "Не импортировано")
    }
    pub fn pending_login(&self, s: Service) {
        self.status(s, "Требуется вход")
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
