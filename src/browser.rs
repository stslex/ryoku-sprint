use crate::{Msg, Proxy, Service, Target};
use anyhow::{Context, Result, ensure};
use serde_json::{Value, json};
use sprintctl::{
    api::{LOGIN, OFFLINE, Reply},
    config::Profile,
};
use std::path::Path;
use tao::{
    dpi::LogicalSize,
    window::{Window, WindowBuilder},
};
use url::Url;
use wry::{NewWindowResponse, PageLoadEvent, WebContext, WebView, WebViewBuilder};

// Only the bundled, non-navigable form has an IPC bridge. The login window never does.
pub struct Page {
    pub view: WebView,
    pub window: Window,
}

fn page(target: &Target, builder: WebViewBuilder<'_>, title: &str, visible: bool) -> Result<Page> {
    let (width, height) = if title == "Sprint" {
        (570, 690)
    } else {
        (950, 740)
    };
    let window = WindowBuilder::new()
        .with_title(title)
        .with_visible(visible)
        .with_focused(visible)
        .with_inner_size(LogicalSize::new(width, height))
        .build(target)?;
    let builder = builder
        .with_devtools(false)
        .with_download_started_handler(|_, _| false);
    #[cfg(target_os = "linux")]
    let view = {
        use tao::platform::unix::WindowExtUnix;
        use wry::WebViewBuilderExtUnix;
        builder.build_gtk(window.default_vbox().context("window")?)?
    };
    #[cfg(target_os = "macos")]
    let view = builder.build(&window)?;
    Ok(Page { view, window })
}

pub fn settings(target: &Target, proxy: Proxy) -> Result<Page> {
    let builder = WebViewBuilder::new()
        .with_incognito(true)
        .with_new_window_req_handler(|_, _| NewWindowResponse::Deny)
        .with_navigation_handler(|s| s == "about:blank")
        .with_html(include_str!("setup.html"))
        .with_ipc_handler(move |req| {
            if let Ok(value) = serde_json::from_str::<Value>(req.body()) {
                let _ = proxy.send_event(Msg::Form(value));
            }
        });
    page(target, builder, "Sprint", true)
}

pub struct Store {
    context: WebContext,
    #[cfg(target_os = "macos")]
    identifier: [u8; 16],
}

impl Store {
    pub fn new(dir: &Path, service: Service) -> Result<Self> {
        use std::os::unix::fs::DirBuilderExt;
        let path = dir.join(service);
        std::fs::DirBuilder::new()
            .mode(0o700)
            .recursive(true)
            .create(&path)?;
        #[cfg(target_os = "macos")]
        let identifier = {
            let file = path.join("identifier");
            if !file.exists() {
                let id = uuid::Uuid::new_v4();
                std::fs::write(&file, id.as_bytes())?;
            }
            std::fs::read(file)?
                .try_into()
                .map_err(|_| anyhow::anyhow!("identifier"))?
        };
        Ok(Self {
            context: WebContext::new(Some(path)),
            #[cfg(target_os = "macos")]
            identifier,
        })
    }
    fn builder(&mut self) -> WebViewBuilder<'_> {
        let builder = WebViewBuilder::new_with_web_context(&mut self.context);
        #[cfg(target_os = "macos")]
        let builder = {
            use wry::WebViewBuilderExtDarwin;
            builder.with_data_store_identifier(self.identifier)
        };
        builder
    }
    pub fn clear(&mut self, target: &Target) -> Result<()> {
        page(target, self.builder(), "Sprint", false)?
            .view
            .clear_all_browsing_data()?;
        Ok(())
    }
    pub fn login(
        &mut self,
        target: &Target,
        proxy: Proxy,
        id: u64,
        service: Service,
        base: &str,
    ) -> Result<Page> {
        let login = if service == "jira" {
            "/login.jsp"
        } else {
            "/login"
        };
        let address = format!("{base}{login}");
        let links = proxy.clone();
        let builder = self
            .builder()
            .with_url(&address)
            .with_new_window_req_handler(move |s, _| {
                // Keep SSO links inside the same constrained login view and profile.
                if s.starts_with("https://") {
                    let _ = links.send_event(Msg::Continue(id, s));
                }
                NewWindowResponse::Deny
            })
            .with_navigation_handler(|s| s == "about:blank" || s.starts_with("https://"))
            .with_on_page_load_handler(move |event, s| {
                if let Ok(u) = Url::parse(&s) {
                    let _ = proxy.send_event(Msg::LoginPage(
                        id,
                        u.origin().ascii_serialization(),
                        matches!(event, PageLoadEvent::Finished),
                    ));
                }
            });
        page(
            target,
            builder,
            &format!("Sprint · {service} · {base}"),
            true,
        )
    }

    pub fn request(&mut self, target: &Target, proxy: Proxy, id: u64, url: String) -> Result<Page> {
        let nav = proxy.clone();
        let wanted = url.clone();
        let builder = self
            .builder()
            .with_url(&url)
            .with_new_window_req_handler(|_, _| NewWindowResponse::Deny)
            .with_navigation_handler(move |s| {
                if s == wanted {
                    true
                } else {
                    let _ = nav.send_event(Msg::Result(id, Err(LOGIN)));
                    false
                }
            })
            .with_on_page_load_handler(move |event, s| {
                if matches!(event, PageLoadEvent::Finished) {
                    let _ = proxy.send_event(Msg::Loaded(id, s == url));
                }
            });
        page(target, builder, "Sprint API", false)
    }
}

pub fn service_for(profile: &Profile, url: &str) -> Result<Service> {
    ensure!(url.starts_with("https://"));
    sprintctl::config::SERVICES
        .into_iter()
        .filter(|s| {
            let base = profile.base(s);
            !base.is_empty()
                && url
                    .strip_prefix(base)
                    .is_some_and(|tail| tail.starts_with('/'))
        })
        .max_by_key(|s| profile.base(s).len())
        .context("unknown endpoint")
}

pub fn read_json(view: &WebView, proxy: Proxy, id: u64, url: &str) -> Result<()> {
    // This view loads exactly one REST response. No script runs inside the sign-in view.
    let script = format!(
        r#"(() => {{
        if(location.href!=={} || document.contentType!=="application/json") return null;
        const text=document.body.textContent;
        if(text.length > 8000000) return null;
        try {{ return JSON.parse(text); }} catch {{ return null; }}
    }})()"#,
        json!(url)
    );
    view.evaluate_script_with_callback(&script, move |s| {
        let reply: Reply = match serde_json::from_str::<Value>(&s) {
            Ok(v) if v.is_object() || v.is_array() => Ok(v),
            Ok(_) => Err(LOGIN),
            _ => Err(OFFLINE),
        };
        let _ = proxy.send_event(Msg::Result(id, reply));
    })?;
    Ok(())
}
