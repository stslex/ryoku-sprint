//! Connection consent and token entry stay in native dialogs, outside the web view.
use crate::{Msg, Proxy, Service};
use gtk::{Box as Panel, Button, Entry, Label, Orientation::Vertical, prelude::*};
use sprintctl::{
    config::Profile,
    tokens::{Access, Source},
};
fn text(s: &str) -> Label {
    let l = Label::new(Some(s));
    l.set_xalign(0.);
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
fn field(hint: &str) -> Entry {
    let entry = Entry::new();
    entry.set_width_chars(12);
    entry.set_placeholder_text(Some(hint));
    entry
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

pub fn import_connection(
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

pub fn manual_connection(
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
