//! The only document is a bundled local React application. Native Rust owns
//! the connection flow and receives small patches to the display preferences.
use crate::{Msg, Proxy, Service, Target, connections, theme};
use anyhow::{Context, Result};
use gtk::prelude::*;
use serde_json::{Value as V, json};
use sprintctl::{
    config::{Profile, SERVICES},
    preferences,
    tokens::Source,
};
use tao::{
    dpi::LogicalSize,
    platform::unix::WindowExtUnix,
    window::{Window, WindowBuilder},
};
use wry::{WebView, WebViewBuilder, WebViewBuilderExtUnix};

pub struct Form {
    web: WebView,
    pub window: Window,
    pub locked: bool,
    busy: std::cell::Cell<bool>,
    style: gtk::CssProvider,
}

// Explicit projection: no address, login, token, repository, task or session title.
fn accounts(profile: &Profile) -> V {
    let mut result = json!({});
    for s in SERVICES {
        result[s] = json!(profile.api.get(s).map(|a| match &a.source {
            Source::JenkinsMcp(_) => "MCP",
            Source::Variable(_) => "Переменная окружения",
            Source::Token(_) => "API-токен",
        }));
    }
    result
}

fn summary(data: &V) -> V {
    let mut stats = json!({});
    for name in [
        "sprintTotal",
        "sprintDone",
        "remaining",
        "barIssues",
        "barPrs",
        "barAgents",
        "needsAttention",
        "sessionCount",
        "attention",
        "live",
        "readyCount",
    ] {
        stats[name] = json!(data[name].as_u64().unwrap_or_default());
    }
    for s in SERVICES {
        stats[s] =
            json!({"synced":data[s]["synced"].as_u64(),"error":data[s]["error"].is_string()});
    }
    stats
}

impl Form {
    pub fn new(target: &Target, proxy: Proxy, locked: bool) -> Result<Self> {
        let window = WindowBuilder::new()
            .with_title("Sprint")
            .with_visible(false)
            .with_decorations(false)
            .with_inner_size(LogicalSize::new(946, 704))
            .with_min_inner_size(LogicalSize::new(520, 428))
            .build(target)?;
        window.gtk_window().set_icon_name(Some("sprintctl"));
        let host = window.default_vbox().context("GTK window")?;
        let style = gtk::CssProvider::new();
        let colors = theme::palette();
        style.load_from_data(theme::css(&colors).as_bytes())?;
        let id = window.id();
        let html = format!(
            r#"<!doctype html><html lang="ru"><head><meta charset="utf-8">
<meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src 'unsafe-inline'; style-src 'unsafe-inline'; base-uri 'none'; form-action 'none'">
<meta name="viewport" content="width=device-width,initial-scale=1"><style>{}</style></head>
<body><main id="app"></main><script>{}</script></body></html>"#,
            include_str!("../ui/style.css"),
            include_str!(env!("SPRINT_UI"))
        );
        let web = WebViewBuilder::new()
            .with_incognito(true)
            .with_devtools(false)
            .with_html(html)
            .with_navigation_handler(|url| url == "about:blank")
            .with_new_window_req_handler(|_, _| wry::NewWindowResponse::Deny)
            .with_ipc_handler(move |request| {
                let text = request.body();
                if text.len() <= 8192
                    && let Ok(v) = serde_json::from_str::<V>(text)
                {
                    let _ = proxy.send_event(Msg::Ui(id, v));
                }
            })
            .build_gtk(host)?;
        if let Some(screen) = gtk::gdk::Screen::default() {
            gtk::StyleContext::add_provider_for_screen(
                &screen,
                &style,
                gtk::STYLE_PROVIDER_PRIORITY_APPLICATION,
            );
        }
        window.set_visible(true);
        window.set_focus();
        Ok(Self {
            web,
            window,
            style,
            locked,
            busy: std::cell::Cell::new(false),
        })
    }
    pub fn send(&self, data: V) {
        let _ = self
            .web
            .evaluate_script(&format!("window.receive?.({data})"));
    }
    pub fn init(&self, profile: &Profile, options: &V, data: &V) {
        self.send(
            json!({"init":true,"accounts":accounts(profile),"options":options,
            "defaults":preferences::defaults(),"locked":self.locked,"palette":theme::palette(),
            "summary":summary(data),"version":env!("CARGO_PKG_VERSION")}),
        );
    }
    pub fn update(&self, data: &V, source: &str) {
        self.send(json!({"summary":summary(data),"options":data["options"],"synced":source}));
    }
    pub fn connect(&self, service: Service, address: &str, manual: bool, proxy: &Proxy) {
        if self.locked || self.busy.get() {
            return;
        }
        let name = match service {
            "jira" => "Jira",
            "bitbucket" => "Bitbucket",
            _ => "Jenkins",
        };
        let dialog = if manual {
            connections::manual_connection
        } else {
            connections::import_connection
        };
        dialog(
            self.window.gtk_window().upcast_ref(),
            service,
            name,
            address,
            proxy,
        )
    }
    pub fn notice(&self, text: &str) {
        self.send(json!({"notice":text}))
    }
    pub fn signing_in(&self, active: bool) {
        self.busy.set(active);
        self.send(json!({"busy":active}))
    }
    pub fn display(&self, p: &Profile) {
        self.send(json!({"accounts":accounts(p),"clearStatus":true}))
    }
    pub fn checking(&self, service: Service) {
        self.send(json!({"service":service,"status":"Проверка…"}))
    }
    pub fn import_failed(&self, service: Service) {
        self.send(json!({"service":service,"status":"Не сохранено"}))
    }
    pub fn verified(&self, service: Service, result: Result<(), &'static str>) {
        self.send(json!({"service":service,"status":result.err().unwrap_or("Подключено")}))
    }
}

impl Drop for Form {
    fn drop(&mut self) {
        if let Some(screen) = gtk::gdk::Screen::default() {
            gtk::StyleContext::remove_provider_for_screen(&screen, &self.style);
        }
    }
}

#[test]
fn settings_only_receive_non_sensitive_metadata() {
    let mut p = Profile::default();
    p.api.insert(
        "jira".into(),
        sprintctl::tokens::Access {
            username: "sample".into(),
            source: Source::Token("PRIVATE".into()),
        },
    );
    assert_eq!(accounts(&p)["jira"], "API-токен");
    assert!(!accounts(&p).to_string().contains("PRIVATE"));
    assert!(
        !summary(&json!({"jira":{"error":"PRIVATE","rows":[{"title":"PRIVATE"}]}}))
            .to_string()
            .contains("PRIVATE")
    );
}
