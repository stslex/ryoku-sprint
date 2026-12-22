mod browser;
#[cfg(target_os = "linux")]
mod settings;
#[cfg(target_os = "linux")]
mod theme;
use anyhow::{Context, Result, ensure};
use browser::{Page, Store};
use serde_json::{Value as V, json};
#[cfg(target_os = "linux")]
use settings::Form;
use sprintctl::{
    agents,
    api::{self, OFFLINE, Reply},
    config::{Profile, SERVICES},
};
use sprintctl::{model, preferences::Preferences};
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
    #[cfg(target_os = "linux")]
    Save(Option<Service>),
    #[cfg(target_os = "linux")]
    Import(Service, sprintctl::import::Connection),
    #[cfg(target_os = "linux")]
    Imported(WindowId, u64, Service, Result<Box<Profile>, &'static str>),
    #[cfg(target_os = "linux")]
    Verify(Service),
    #[cfg(target_os = "linux")]
    Apply,
    #[cfg(target_os = "linux")]
    Defaults,
    #[cfg(target_os = "linux")]
    Forget,
    #[cfg(target_os = "linux")]
    CloseForm,
    Agents(bool),
    Feed(u64, agents::Feed),
    Control(String, String),
    LaunchFailed(u64),
    #[cfg(target_os = "linux")]
    Verified(u64, Service, Result<(), &'static str>, bool),
    Get(u64, Service, String, Sender<Reply>),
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
    #[cfg(target_os = "linux")]
    form: Option<Form>,
    login: Option<Login>,
    queue: VecDeque<Service>,
    pending: HashMap<u64, Request>,
    stores: HashMap<Service, Store>,
}

fn get(proxy: &Proxy, generation: u64, service: Service, url: &str) -> Reply {
    let (tx, rx) = mpsc::channel();
    proxy
        .send_event(Msg::Get(generation, service, url.to_owned(), tx))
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
    #[cfg(not(target_os = "linux"))]
    fn setup(&mut self, _: &Target) -> Result<()> {
        anyhow::bail!("Native settings require Ryoku on Linux")
    }
    fn has_form(&self) -> bool {
        #[cfg(target_os = "linux")]
        {
            self.form.is_some()
        }
        #[cfg(not(target_os = "linux"))]
        {
            false
        }
    }
    fn notice(&self, text: &str) {
        #[cfg(not(target_os = "linux"))]
        let _ = text;
        #[cfg(target_os = "linux")]
        if let Some(form) = &self.form {
            form.notice(text);
        }
    }
    #[cfg(target_os = "linux")]
    fn setup(&mut self, target: &Target) -> Result<()> {
        if let Some(login) = &self.login {
            login.page.window.set_focus();
            return Ok(());
        }
        if let Some(form) = &self.form {
            form.window.set_focus();
            return Ok(());
        }
        let saved = Profile::load();
        let locked = saved.is_err();
        if let Ok(p) = saved {
            let profile = p.unwrap_or_default();
            if self.profile != profile || self.data["error"] == "Разблокируйте связку ключей"
            {
                self.reset();
                self.profile = profile;
                if self.watch {
                    self.refresh();
                }
            }
        }
        let form = Form::new(
            target,
            self.proxy.clone(),
            &self.profile,
            &self.ui.options,
            locked,
        )?;
        self.form = Some(form);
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
    #[cfg(target_os = "linux")]
    fn replace(&mut self, target: &Target, next: Profile) -> Result<()> {
        // A locked keyring must leave the working profile and WebKit sessions intact.
        if next == Profile::default() {
            Profile::forget()?;
        } else if next != self.profile {
            next.save()?;
        }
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
        self.profile = next;
        self.emit();
        Ok(())
    }
    #[cfg(target_os = "linux")]
    fn save_form(&mut self, target: &Target, selected: Option<Service>) -> Result<()> {
        if let Some(login) = &self.login {
            login.page.window.set_focus();
            return Ok(());
        }
        let Some(form) = &self.form else {
            return Ok(());
        };
        let profile = match form.draft(&self.profile, selected) {
            Ok(p) => p,
            Err(error) => {
                self.notice(error);
                return Ok(());
            }
        };
        let mut login = VecDeque::new();
        let mut check = Vec::new();
        for service in SERVICES {
            if selected.is_some_and(|s| s != service) || profile.base(service).is_empty() {
                continue;
            }
            if profile.api.contains_key(service) {
                check.push((service, false));
            } else if selected.is_some()
                || profile.base(service) != self.profile.base(service)
                || self.profile.api.contains_key(service)
            {
                login.push_back(service);
            } else {
                // Retry a skipped or expired login without prompting signed-in users.
                check.push((service, true));
            }
        }
        self.replace(target, profile)?;
        let form = self.form.as_ref().unwrap();
        form.display(&self.profile, selected);
        self.notice("Подключения сохранены");
        for (service, sign_in_if_needed) in check {
            self.verify(service, sign_in_if_needed);
        }
        self.queue = login;
        self.next(target)
    }
    #[cfg(target_os = "linux")]
    fn verify(&self, service: Service, sign_in_if_needed: bool) {
        let Some(form) = &self.form else { return };
        if !form.matches(&self.profile, service) || self.profile.base(service).is_empty() {
            self.notice("Сначала сохраните параметры подключения");
            return;
        }
        form.checking(service);
        let (proxy, p, g) = (self.proxy.clone(), self.profile.clone(), self.generation);
        thread::spawn(move || {
            let result =
                api::verify(service, &p, &|target, url| get(&proxy, g, target, url)).map(|_| ());
            let _ = proxy.send_event(Msg::Verified(g, service, result, sign_in_if_needed));
        });
    }
    fn next(&mut self, target: &Target) -> Result<()> {
        self.login = None;
        #[cfg(target_os = "linux")]
        if let Some(form) = &self.form {
            form.signing_in(false);
        }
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
            #[cfg(target_os = "linux")]
            if let Some(form) = &self.form {
                form.signing_in(true);
            }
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
                let ok =
                    api::verify(service, &p, &|target, url| get(&proxy, g, target, url)).is_ok();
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
                let result = api::fetch(s, &p, &|target, url| get(&proxy, g, target, url));
                let _ = proxy.send_event(Msg::Synced(g, s, result));
            });
        }
        self.emit();
    }
    fn closed(&mut self, target: &Target, id: WindowId) -> Result<()> {
        #[cfg(target_os = "linux")]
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
            #[cfg(target_os = "linux")]
            Msg::Save(service) => self.save_form(target, service)?,
            #[cfg(target_os = "linux")]
            Msg::Import(service, connection) if self.login.is_none() && self.form.is_some() => {
                let mut next = self.profile.clone();
                if next
                    .edit(service, &connection.base, Some(connection.access))
                    .is_err()
                    || next.clone().checked().is_err()
                {
                    self.notice("Проверьте адрес и параметры подключения");
                    return Ok(());
                }
                let form = self.form.as_ref().unwrap();
                form.signing_in(true);
                form.checking(service);
                self.notice("Проверяем токен");
                let (window, g, proxy) = (form.window.id(), self.generation, self.proxy.clone());
                thread::spawn(move || {
                    let result = api::verify(service, &next, &|requested, url| {
                        if requested != service || !next.accepts(service, url) {
                            return Err(OFFLINE);
                        }
                        next.api[service].get(next.base(service), url)
                    })
                    .map(|_| Box::new(next));
                    let _ = proxy.send_event(Msg::Imported(window, g, service, result));
                });
            }
            #[cfg(target_os = "linux")]
            Msg::Imported(window, g, service, result)
                if g == self.generation
                    && self
                        .form
                        .as_ref()
                        .is_some_and(|form| form.window.id() == window) =>
            {
                let form = self.form.as_ref().unwrap();
                if self.login.is_some() {
                    self.notice("Завершите вход и повторите импорт");
                    return Ok(());
                }
                form.signing_in(false);
                match result {
                    Err(reason) => {
                        form.import_failed(service);
                        self.notice(reason);
                    }
                    Ok(next) => {
                        if let Err(e) = self.replace(target, *next) {
                            self.form.as_ref().unwrap().import_failed(service);
                            return Err(e);
                        }
                        let form = self.form.as_ref().unwrap();
                        form.display(&self.profile, Some(service));
                        form.verified(service, Ok(()));
                        self.notice("Подключение импортировано");
                        if self.watch {
                            self.refresh();
                        }
                    }
                }
            }
            #[cfg(target_os = "linux")]
            Msg::Defaults => {
                if let Some(form) = &self.form {
                    form.defaults()
                }
            }
            #[cfg(target_os = "linux")]
            Msg::Apply => {
                if let Some(form) = &self.form {
                    let mut next = self.ui.clone();
                    next.options = sprintctl::preferences::clean(&form.options());
                    if next.options["rememberTab"] == false {
                        next.tab = 0
                    }
                    if next.save().is_err() {
                        self.notice("Не удалось сохранить настройки");
                        return Ok(());
                    }
                    self.ui = next;
                    self.notice("Настройки сохранены");
                    self.emit();
                }
            }
            #[cfg(target_os = "linux")]
            Msg::Forget if self.form.is_some() && self.login.is_none() => {
                self.replace(target, Profile::default())?;
                self.form.as_ref().unwrap().display(&self.profile, None);
                self.notice("Подключения удалены");
            }
            #[cfg(target_os = "linux")]
            Msg::CloseForm => self.form = None,
            #[cfg(target_os = "linux")]
            Msg::Verify(service) => self.verify(service, false),
            #[cfg(target_os = "linux")]
            Msg::Verified(g, s, result, sign_in_if_needed) if g == self.generation => {
                if let Some(form) = &self.form
                    && form.matches(&self.profile, s)
                {
                    if sign_in_if_needed && result == Err(api::LOGIN) {
                        form.pending_login(s);
                        self.queue.push_back(s);
                        if self.login.is_none() {
                            self.next(target)?;
                        }
                    } else {
                        form.verified(s, result);
                    }
                }
            }
            Msg::LaunchFailed(g) if g == self.generation => {
                self.data["launchError"] = json!("Не удалось открыть приложение агента");
                self.emit();
                self.data.as_object_mut().unwrap().remove("launchError");
            }
            Msg::Control(action, id) => {
                if action == "archive" && id == "ready" {
                    let mut next = self.ui.clone();
                    model::archive_ready(&self.feed.value, &mut next)?;
                    next.save()?;
                    self.ui = next;
                    self.emit();
                } else if action == "tab" {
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
                        let open = self.feed.opener(row);
                        thread::spawn(move || {
                            if !open()
                                .is_ok_and(|mut c| c.status().is_ok_and(|status| status.success()))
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
            Msg::Get(g, service, url, reply) if g == self.generation => {
                if !self.profile.accepts(service, &url) {
                    let _ = reply.send(Err(OFFLINE));
                    return Ok(());
                }
                if let Some(access) = self.profile.api.get(service).cloned() {
                    let base = self.profile.base(service).to_owned();
                    thread::spawn(move || {
                        let _ = reply.send(access.get(&base, &url));
                    });
                    return Ok(());
                }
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
                        #[cfg(target_os = "linux")]
                        if let Some(form) = &self.form
                            && form.matches(&self.profile, l.service)
                        {
                            form.verified(l.service, Ok(()));
                        }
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
        let ui = Preferences::load();
        let feed = agents::read().value;
        let model = model::dashboard(&V::Null, &feed, &ui);
        let mut result = model["feed"].clone();
        result["sampled"] = feed["sampled"].clone();
        result["live"] = model["live"].clone();
        result["sessionCount"] = model["sessionCount"].clone();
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
        #[cfg(target_os = "linux")]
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
                    "archive ready" => Msg::Control("archive".into(), "ready".into()),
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
        if !app.watch && app.login.is_none() && !app.has_form() {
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
