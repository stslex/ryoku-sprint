mod browser;
use anyhow::{Context, Result, ensure};
use browser::{Page, Store};
use serde_json::{Value as V, json};
use sprintctl::{
    agents,
    api::{self, OFFLINE, Reply},
    config::{Profile, SERVICES},
};
use sprintctl::{
    model,
    preferences::{self, Preferences},
};
use std::{
    collections::{HashMap, VecDeque},
    env, fs,
    io::{self, BufRead},
    os::unix::{fs::DirBuilderExt, net::UnixDatagram},
    path::PathBuf,
    sync::mpsc::{self, Sender},
    thread,
    time::Duration,
};
use tao::{
    event::{Event, WindowEvent},
    event_loop::{ControlFlow, EventLoopBuilder, EventLoopProxy, EventLoopWindowTarget},
    window::WindowId,
};
use url::Url;

type Service = &'static str;
type Target = EventLoopWindowTarget<Msg>;
type Proxy = EventLoopProxy<Msg>;
enum Msg {
    Setup,
    Refresh,
    Quit,
    Form(V),
    Agents(bool),
    Feed(u64, agents::Feed),
    Control(String, String),
    LaunchFailed(u64),
    Verified(u64, Service, bool),
    Get(u64, String, Sender<Reply>),
    Loaded(u64, bool),
    Result(u64, Reply),
    LoginPage(u64, String, bool),
    Continue(u64, String),
    Checked(u64, bool),
    Probe(u64),
    Synced(u64, Service, Reply),
}
struct Request {
    page: Page,
    url: String,
    reply: Sender<Reply>,
}
struct Login {
    page: Page,
    id: u64,
    service: Service,
    checking: bool,
}
struct App {
    ui: Preferences,
    previous: V,
    proxy: Proxy,
    dir: PathBuf,
    watch: bool,
    profile: Profile,
    data: V,
    generation: u64,
    seq: u64,
    busy: usize,
    feed: agents::Feed,
    polling: bool,
    form: Option<Page>,
    login: Option<Login>,
    queue: VecDeque<Service>,
    pending: HashMap<u64, Request>,
    stores: HashMap<Service, Store>,
}

fn get(proxy: &Proxy, generation: u64, url: &str) -> Reply {
    let (tx, rx) = mpsc::channel();
    proxy
        .send_event(Msg::Get(generation, url.to_owned(), tx))
        .map_err(|_| OFFLINE)?;
    rx.recv_timeout(Duration::from_secs(16))
        .unwrap_or(Err(OFFLINE))
}

fn after(proxy: Proxy, seconds: u64, msg: Msg) {
    thread::spawn(move || {
        thread::sleep(Duration::from_secs(seconds));
        let _ = proxy.send_event(msg);
    });
}

impl App {
    fn emit(&mut self) {
        self.emit_sample("");
    }
    fn emit_sample(&mut self, source: &str) {
        self.publish(source, vec![]);
    }
    fn publish(&mut self, source: &str, mut notices: Vec<V>) {
        if !self.watch {
            return;
        }
        self.data["configured"] = json!(SERVICES.iter().any(|s| !self.profile.base(s).is_empty()));
        self.data["refreshing"] = json!(self.busy > 0);
        self.data["generation"] = json!(self.generation);
        let mut next = model::dashboard(&self.data, &self.feed.value, &self.ui);
        notices.extend(model::events(&self.previous, &next, source));
        next["notices"] = V::Array(notices);
        println!("{next}");
        model::remember_ci(&self.previous, &mut next);
        self.previous = next;
    }
    fn notice(&self, text: &str) {
        if let Some(page) = &self.form {
            let _ = page
                .view
                .evaluate_script(&format!("message({})", json!(text)));
        }
    }
    fn setup(&mut self, target: &Target) -> Result<()> {
        if let Some(page) = self.login.as_ref().map(|l| &l.page).or(self.form.as_ref()) {
            page.window.set_focus();
        } else {
            self.form = Some(browser::settings(target, self.proxy.clone())?);
        }
        Ok(())
    }
    fn reset(&mut self) {
        self.previous = V::Null;
        self.pending.clear();
        self.queue.clear();
        self.login = None;
        self.generation += 1;
        self.busy = 0;
        self.polling = false;
        self.feed = agents::Feed::default();
        self.feed.value = json!({"rows":[],"offline":[]});
        self.data = json!({"jira":{},"bitbucket":{},"jenkins":{}});
    }
    fn store(&mut self, s: Service) -> Result<&mut Store> {
        if let std::collections::hash_map::Entry::Vacant(slot) = self.stores.entry(s) {
            slot.insert(Store::new(&self.dir, s)?);
        }
        Ok(self.stores.get_mut(s).unwrap())
    }
    fn replace(&mut self, target: &Target, next: Profile) -> Result<()> {
        self.reset();
        for service in SERVICES {
            if self.profile.base(service) != next.base(service) || next == Profile::default() {
                let path = self.dir.join(service);
                if path.exists() {
                    self.store(service)?.clear(target)?;
                    self.stores.remove(service);
                    fs::remove_dir_all(path)?;
                }
            }
        }
        if next == Profile::default() {
            Profile::forget()?;
        } else {
            next.save()?;
        }
        self.profile = next;
        self.emit();
        Ok(())
    }
    fn handle_form(&mut self, target: &Target, v: V) -> Result<()> {
        let Some(form) = self.form.as_ref() else {
            return Ok(());
        };
        match v["action"].as_str() {
            Some("ready") => {
                form.view
                    .evaluate_script(&format!("preferences({})", self.ui.options))?;
                match Profile::load() {
                    Ok(p) => {
                        let saved = p.unwrap_or_default();
                        form.view
                            .evaluate_script(&format!("display({})", json!(saved)))?;
                        if self.profile != saved
                            || self.data["error"] == "Разблокируйте связку ключей"
                        {
                            self.reset();
                            self.profile = saved;
                            if self.watch {
                                self.refresh();
                            }
                        }
                    }
                    Err(_) => self.notice(
                        "Разблокируйте системную связку ключей и откройте настройки заново.",
                    ),
                }
            }
            Some("verify") => {
                if let Some(service) = SERVICES
                    .into_iter()
                    .find(|s| v["service"] == *s && !self.profile.base(s).is_empty())
                {
                    let (proxy, p, g) = (self.proxy.clone(), self.profile.clone(), self.generation);
                    thread::spawn(move || {
                        let ok = api::verify(service, &p, &|url| get(&proxy, g, url)).is_ok();
                        let _ = proxy.send_event(Msg::Verified(g, service, ok));
                    });
                } else if let Some(service) = SERVICES.into_iter().find(|s| v["service"] == *s) {
                    form.view
                        .evaluate_script(&format!("verification({},false)", json!(service)))?;
                }
            }
            Some("preferences") => {
                let mut next = self.ui.clone();
                next.options = preferences::clean(&v["settings"]);
                if next.options["rememberTab"] == false {
                    next.tab = 0;
                }
                if next.save().is_err() {
                    self.notice("Не удалось сохранить настройки.");
                    return Ok(());
                }
                self.ui = next;
                form.view
                    .evaluate_script(&format!("preferences({})", self.ui.options))?;
                self.emit();
            }
            Some("save") => {
                let Ok(p) = serde_json::from_value::<Profile>(v["profile"].clone())
                    .map_err(anyhow::Error::from)
                    .and_then(Profile::checked)
                else {
                    self.notice(
                        "Укажите разные HTTPS-адреса сервисов без параметров и данных входа.",
                    );
                    return Ok(());
                };
                let selected = v["service"].as_str().unwrap_or("");
                self.replace(target, p)?;
                self.queue = SERVICES
                    .into_iter()
                    .filter(|s| {
                        !self.profile.base(s).is_empty() && (selected.is_empty() || selected == *s)
                    })
                    .collect();
                self.form = None;
                self.next(target)?;
            }
            Some("forget") => {
                self.replace(target, Profile::default())?;
                self.form
                    .as_ref()
                    .unwrap()
                    .view
                    .evaluate_script("display({});message('Подключения удалены.')")?;
            }
            _ => {}
        }
        Ok(())
    }
    fn next(&mut self, target: &Target) -> Result<()> {
        self.login = None;
        if let Some(service) = self.queue.pop_front() {
            self.seq += 1;
            let id = self.seq;
            let base = self.profile.base(service).to_owned();
            let proxy = self.proxy.clone();
            let page = self
                .store(service)?
                .login(target, proxy, id, service, &base)?;
            self.login = Some(Login {
                page,
                id,
                service,
                checking: false,
            });
            after(self.proxy.clone(), 4, Msg::Probe(id));
        } else if self.watch {
            self.refresh();
        }
        Ok(())
    }
    fn probe(&mut self, id: u64) {
        if let Some(login) = &mut self.login
            && login.id == id
            && !login.checking
        {
            login.checking = true;
            let service = login.service;
            let (proxy, p, g) = (self.proxy.clone(), self.profile.clone(), self.generation);
            thread::spawn(move || {
                let ok = api::verify(service, &p, &|url| get(&proxy, g, url)).is_ok();
                let _ = proxy.send_event(Msg::Checked(id, ok));
            });
        }
    }
    fn refresh(&mut self) {
        if self.busy != 0 || self.login.is_some() {
            return;
        }
        for s in SERVICES {
            if self.profile.base(s).is_empty() {
                continue;
            }
            let (proxy, p, g) = (self.proxy.clone(), self.profile.clone(), self.generation);
            self.busy += 1;
            thread::spawn(move || {
                let result = api::fetch(s, &p, &|url| get(&proxy, g, url));
                let _ = proxy.send_event(Msg::Synced(g, s, result));
            });
        }
        self.emit();
    }
    fn closed(&mut self, target: &Target, id: WindowId) -> Result<()> {
        if self.form.as_ref().is_some_and(|p| p.window.id() == id) {
            self.form = None;
        }
        if self
            .login
            .as_ref()
            .is_some_and(|l| l.page.window.id() == id)
        {
            self.next(target)?;
        }
        Ok(())
    }
    fn handle(&mut self, target: &Target, msg: Msg) -> Result<()> {
        match msg {
            Msg::Setup => self.setup(target)?,
            Msg::Verified(g, s, ok) if g == self.generation => {
                if let Some(form) = &self.form {
                    form.view
                        .evaluate_script(&format!("verification({},{ok})", json!(s)))?;
                }
            }
            Msg::LaunchFailed(g) if g == self.generation => {
                self.data["launchError"] = json!("Не удалось открыть приложение агента");
                self.emit();
                self.data.as_object_mut().unwrap().remove("launchError");
            }
            Msg::Control(action, id) => {
                if action == "tab" {
                    if self.ui.options["rememberTab"] == true
                        && let Ok(tab @ 0..=2) = id.parse::<u8>()
                    {
                        self.ui.tab = tab;
                        self.ui.save()?;
                    }
                } else if let Some(row) = self.feed.value["rows"]
                    .as_array()
                    .and_then(|rows| rows.iter().find(|r| r["identity"] == id))
                {
                    if action == "open" {
                        let (proxy, g) = (self.proxy.clone(), self.generation);
                        let child = self.feed.open(row);
                        thread::spawn(move || {
                            if !child
                                .is_ok_and(|mut c| c.wait().is_ok_and(|status| status.success()))
                            {
                                let _ = proxy.send_event(Msg::LaunchFailed(g));
                            }
                        });
                        // Opening an external client doesn't confirm a read receipt.
                        return Ok(());
                    }
                    let mut next = self.ui.clone();
                    next.mark(row, &action)?;
                    next.save()?;
                    self.ui = next;
                    self.emit();
                }
            }
            Msg::Agents(true) if !self.polling && self.ui.options["showAgents"] != false => {
                self.polling = true;
                let (proxy, g) = (self.proxy.clone(), self.generation);
                thread::spawn(move || {
                    let _ = proxy.send_event(Msg::Feed(g, agents::read()));
                });
            }
            Msg::Agents(false) => {
                self.polling = false;
                self.feed = agents::Feed::default();
                self.feed.value = json!({"rows":[],"offline":[]});
                self.emit();
            }
            Msg::Feed(g, feed) if g == self.generation && self.polling => {
                self.polling = false;
                let notices = model::agent_events(&self.feed.value, &feed.value, &self.ui);
                self.feed = feed;
                self.publish("", notices);
            }
            Msg::Refresh => self.refresh(),
            Msg::Form(v) => self.handle_form(target, v)?,
            Msg::Get(g, url, reply) if g == self.generation => {
                let service = browser::service_for(&self.profile, &url)?;
                self.seq += 1;
                let id = self.seq;
                let proxy = self.proxy.clone();
                let page = self
                    .store(service)?
                    .request(target, proxy, id, url.clone())?;
                self.pending.insert(id, Request { page, url, reply });
                after(self.proxy.clone(), 15, Msg::Result(id, Err(OFFLINE)));
            }
            Msg::Loaded(id, same) => {
                if let Some(r) = self.pending.get(&id) {
                    if !same {
                        self.handle(target, Msg::Result(id, Err(api::LOGIN)))?
                    } else {
                        browser::read_json(&r.page.view, self.proxy.clone(), id, &r.url)?
                    }
                }
            }
            Msg::Result(id, result) => {
                if let Some(r) = self.pending.remove(&id) {
                    let _ = r.reply.send(result);
                }
            }
            Msg::Continue(id, url) => {
                if let Some(l) = &self.login
                    && l.id == id
                {
                    l.page.view.load_url(&url)?;
                }
            }
            Msg::LoginPage(id, origin, finished) => {
                if let Some(l) = &self.login
                    && l.id == id
                {
                    l.page
                        .window
                        .set_title(&format!("Sprint · {} · {origin}", l.service));
                    if finished
                        && Url::parse(self.profile.base(l.service))?
                            .origin()
                            .ascii_serialization()
                            == origin
                    {
                        self.probe(id);
                    }
                }
            }
            Msg::Probe(id) => self.probe(id),
            Msg::Checked(id, ok) => {
                if let Some(l) = &mut self.login
                    && l.id == id
                {
                    if ok {
                        self.next(target)?
                    } else {
                        l.checking = false;
                        after(self.proxy.clone(), 6, Msg::Probe(id));
                    }
                }
            }
            Msg::Synced(g, s, value) if g == self.generation => {
                api::update(&mut self.data[s], value);
                self.busy -= 1;
                self.emit_sample(s);
            }
            _ => {}
        }
        Ok(())
    }
}
fn run() -> Result<()> {
    let mode = env::args().nth(1).unwrap_or_else(|| "setup".to_owned());
    if mode == "migrate-agents-off" {
        return Preferences::migrate_opt_out();
    }
    if mode == "watch" && env::args().nth(2).as_deref() == Some("--legacy-agents-off") {
        Preferences::migrate_opt_out()?;
    }
    if mode == "agents" {
        let result = agents::read().value;
        println!("{result}");
        return Ok(());
    }
    if !matches!(mode.as_str(), "setup" | "watch") {
        println!("sprintctl setup | watch | agents");
        return Ok(());
    }
    let watch = mode == "watch";
    #[cfg(target_os = "macos")]
    {
        // WKWebsiteDataStore identifiers are available from macOS Sonoma onwards.
        let version = std::process::Command::new("/usr/bin/sw_vers")
            .arg("-productVersion")
            .output()?;
        if String::from_utf8_lossy(&version.stdout)
            .split('.')
            .next()
            .and_then(|v| v.parse::<u32>().ok())
            .unwrap_or_default()
            < 14
        {
            eprintln!("Для отдельных профилей Sprint требуется macOS 14 или новее.");
            std::process::exit(1);
        }
    }
    let dir = dirs::data_local_dir()
        .context("data directory")?
        .join("sprintctl")
        .join("profiles");
    fs::DirBuilder::new()
        .mode(0o700)
        .recursive(true)
        .create(&dir)?;
    let lock = fs::File::create(dir.join("owner.lock"))?;
    let socket_path = dir.join("setup.sock");
    if lock.try_lock().is_err() {
        ensure!(!watch, "already running");
        // The private socket accepts one action and never returns dashboard data.
        UnixDatagram::unbound()?.send_to(b"setup", &socket_path)?;
        return Ok(());
    }
    if socket_path.exists() {
        fs::remove_file(&socket_path)?;
    }
    let events = EventLoopBuilder::<Msg>::with_user_event().build();
    let proxy = events.create_proxy();
    let notify = proxy.clone();
    let socket = UnixDatagram::bind(&socket_path)?;
    thread::spawn(move || {
        let mut buf = [0; 6];
        while let Ok(n) = socket.recv(&mut buf) {
            if &buf[..n] == b"setup" && notify.send_event(Msg::Setup).is_err() {
                break;
            }
        }
    });
    let saved = Profile::load();
    let mut app = App {
        ui: Preferences::load(),
        previous: V::Null,
        proxy: proxy.clone(),
        dir,
        watch,
        profile: saved.as_ref().ok().cloned().flatten().unwrap_or_default(),
        data: V::Null,
        generation: 0,
        seq: 0,
        busy: 0,
        feed: agents::Feed::default(),
        polling: false,
        form: None,
        login: None,
        queue: VecDeque::new(),
        pending: HashMap::new(),
        stores: HashMap::new(),
    };
    app.reset();
    if saved.is_err() {
        app.data["error"] = json!("Разблокируйте связку ключей");
    }
    if watch {
        app.refresh();
        thread::spawn(move || {
            for line in io::stdin().lock().lines().map_while(Result::ok) {
                let msg = match line.as_str() {
                    "setup" => Msg::Setup,
                    "refresh" => Msg::Refresh,
                    "agents" => Msg::Agents(true),
                    "hide-agents" => Msg::Agents(false),
                    "quit" => break,
                    _ => match line.split_once(' ') {
                        Some((
                            a @ ("open" | "read" | "unread" | "archived" | "restore" | "tab"),
                            arg,
                        )) if agents::valid_id(arg) => Msg::Control(a.into(), arg.into()),
                        _ => continue,
                    },
                };
                if proxy.send_event(msg).is_err() {
                    return;
                }
            }
            let _ = proxy.send_event(Msg::Quit);
        });
    } else {
        app.setup(&events)?;
    }
    events.run(move |event, target, flow| {
        let _keep_lock = &lock;
        *flow = ControlFlow::Wait;
        let result = match event {
            Event::UserEvent(Msg::Quit) => {
                *flow = ControlFlow::Exit;
                return;
            }
            Event::UserEvent(msg) => app.handle(target, msg),
            Event::WindowEvent {
                event: WindowEvent::CloseRequested,
                window_id,
                ..
            } => app.closed(target, window_id),
            _ => return,
        };
        if result.is_err() {
            app.notice("Не удалось сохранить подключения. Проверьте системную связку ключей.");
            app.data["error"] = json!("Ошибка профиля или WebKit");
            app.emit();
        }
        if !app.watch && app.login.is_none() && app.form.is_none() {
            *flow = ControlFlow::Exit;
        }
    });
}
fn main() {
    if run().is_err() {
        eprintln!("Sprint недоступен. Если виджет уже запущен, откройте настройки в его панели.");
        std::process::exit(1);
    }
}
