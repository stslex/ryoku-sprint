#[cfg(target_os = "linux")]
mod connections;
#[cfg(target_os = "macos")]
mod native;
#[cfg(target_os = "linux")]
mod settings;
#[cfg(target_os = "linux")]
mod theme;
use anyhow::{Context, Result, ensure};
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
    env, fs,
    io::{self, BufRead},
    os::unix::{fs::DirBuilderExt, net::UnixDatagram},
    path::PathBuf,
    sync::mpsc::{self, Sender},
    thread,
    time::Duration,
};
#[cfg(not(target_os = "macos"))]
use tao::{
    event::{Event, WindowEvent},
    event_loop::{ControlFlow, EventLoopBuilder, EventLoopProxy, EventLoopWindowTarget},
    window::WindowId,
};

type Service = &'static str;
#[cfg(not(target_os = "macos"))]
type Target = EventLoopWindowTarget<Msg>;
#[cfg(not(target_os = "macos"))]
type Proxy = EventLoopProxy<Msg>;
#[cfg(target_os = "macos")]
type Target = ();
#[cfg(target_os = "macos")]
#[derive(Clone)]
struct Proxy(Sender<Msg>);
#[cfg(target_os = "macos")]
impl Proxy {
    fn send_event(&self, msg: Msg) -> Result<(), ()> {
        self.0.send(msg).map_err(|_| ())
    }
}
enum Msg {
    #[cfg(target_os = "macos")]
    ProfileLoaded(Result<Option<Box<Profile>>>),
    #[cfg(target_os = "macos")]
    Connection(V),
    #[cfg(target_os = "macos")]
    Checked(u64, u64, Result<Option<Box<Profile>>, &'static str>),
    Setup,
    Refresh,
    Quit,
    #[cfg(target_os = "linux")]
    Ui(WindowId, V),
    Patch(V),
    #[cfg(target_os = "linux")]
    Import(Service, sprintctl::import::Connection),
    #[cfg(target_os = "linux")]
    Imported(WindowId, u64, Service, Result<Box<Profile>, &'static str>),

    Agents(bool),
    Feed(u64, agents::Feed),
    Limits(u64, &'static str, std::time::Instant, Vec<V>),
    Control(String, String),
    LaunchFailed(u64),
    #[cfg(target_os = "linux")]
    Verified(u64, Service, Result<(), &'static str>),
    Get(u64, Service, String, Sender<Reply>),
    Synced(u64, Service, Reply),
}
type Mark = (i64, String);
struct Undo {
    // Restore only the records touched by this action. Preserve later marks, options and tab.
    entries: Vec<(String, Option<Mark>, Mark)>,
}
impl Undo {
    fn between(before: &Preferences, after: &Preferences) -> Self {
        let entries = after
            .marks
            .iter()
            .filter_map(|(id, mark)| {
                let old = before.marks.get(id);
                (old != Some(mark)).then(|| (id.clone(), old.cloned(), mark.clone()))
            })
            .collect();
        Self { entries }
    }
    fn restore(&self, next: &mut Preferences) {
        for (id, old, mark) in &self.entries {
            if next.marks.get(id) != Some(mark) {
                continue;
            }
            if let Some(value) = old {
                next.marks.insert(id.clone(), value.clone());
            } else {
                next.marks.remove(id);
            }
        }
    }
}

struct App {
    ui: Preferences,
    previous: V,
    undo: Option<Undo>,
    proxy: Proxy,
    dir: PathBuf,
    #[cfg(target_os = "macos")]
    native: native::Session,
    watch: bool,
    profile: Profile,
    data: V,
    generation: u64,
    busy: usize,
    feed: agents::Feed,
    polling: bool,
    quota_reads: std::collections::BTreeMap<&'static str, std::time::Instant>,
    #[cfg(target_os = "linux")]
    form: Option<Form>,
}

fn get(proxy: &Proxy, generation: u64, service: Service, url: &str) -> Reply {
    let (tx, rx) = mpsc::channel();
    proxy
        .send_event(Msg::Get(generation, service, url.to_owned(), tx))
        .map_err(|_| OFFLINE)?;
    rx.recv_timeout(Duration::from_secs(16))
        .unwrap_or(Err(OFFLINE))
}

impl App {
    fn new(ui: Preferences, proxy: Proxy, dir: PathBuf, watch: bool) -> Self {
        Self {
            ui,
            previous: V::Null,
            undo: None,
            proxy,
            dir,
            #[cfg(target_os = "macos")]
            native: native::Session::default(),
            watch,
            profile: Profile::default(),
            data: V::Null,
            generation: 0,
            busy: 0,
            feed: agents::Feed::default(),
            polling: false,
            quota_reads: Default::default(),
            #[cfg(target_os = "linux")]
            form: None,
        }
    }

    fn apply_profile(&mut self, saved: Result<Option<Profile>>) {
        let locked = saved.is_err();
        let profile = saved.ok().flatten().unwrap_or_default();
        if self.generation != 0
            && self.profile == profile
            && self.data["error"].is_string() == locked
        {
            return;
        }
        self.reset();
        self.profile = profile;
        if locked {
            self.data["error"] = json!("Разблокируйте связку ключей");
        }
        if self.watch {
            self.refresh();
        }
    }

    fn emit(&mut self) {
        self.emit_sample("");
    }
    fn emit_sample(&mut self, source: &str) {
        self.publish(source, vec![]);
    }
    fn publish(&mut self, source: &str, mut notices: Vec<V>) {
        self.data["configured"] = json!(!self.profile.api.is_empty());
        self.data["refreshing"] = json!(self.busy > 0);
        self.data["generation"] = json!(self.generation);
        let mut next = model::dashboard(&self.data, &self.feed.value, &self.ui);
        #[cfg(target_os = "linux")]
        if let Some(form) = &self.form {
            form.update(&next, source)
        }
        if !self.watch {
            return;
        }
        notices.extend(model::events(&self.previous, &next, source));
        next["notices"] = V::Array(notices);
        println!("{next}");
        model::remember_ci(&self.previous, &mut next);
        self.previous = next;
    }
    #[cfg(target_os = "macos")]
    fn setup(&mut self, _: &Target) -> Result<()> {
        println!("{}", json!({"setup":true}));
        Ok(())
    }
    #[cfg(not(any(target_os = "linux", target_os = "macos")))]
    fn setup(&mut self, _: &Target) -> Result<()> {
        anyhow::bail!("Native settings require Ryoku on Linux")
    }
    #[cfg(not(target_os = "macos"))]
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
        self.form = Some(Form::new(target, self.proxy.clone(), locked)?);
        Ok(())
    }
    fn reset(&mut self) {
        self.quota_reads.clear();
        self.undo = None;
        self.previous = V::Null;
        self.generation += 1;
        self.busy = 0;
        self.polling = false;
        self.feed = agents::Feed::default();
        self.feed.value = json!({"rows":[],"offline":[]});
        self.data = json!({"jira":{},"bitbucket":{},"jenkins":{}});
    }
    fn replace(&mut self, next: Profile) -> Result<()> {
        if next == Profile::default() {
            Profile::forget()?;
        } else if next != self.profile {
            next.save()?;
        }
        self.reset();
        self.profile = next;
        self.emit();
        Ok(())
    }
    #[cfg(target_os = "linux")]
    fn verify(&self, service: Service) {
        let Some(form) = &self.form else { return };
        if !self.profile.api.contains_key(service) || form.locked {
            self.notice("Подключите сервис для этого адреса");
            return;
        }
        form.checking(service);
        let (proxy, p, g) = (self.proxy.clone(), self.profile.clone(), self.generation);
        thread::spawn(move || {
            let result =
                api::verify(service, &p, &|target, url| get(&proxy, g, target, url)).map(|_| ());
            let _ = proxy.send_event(Msg::Verified(g, service, result));
        });
    }
    fn refresh(&mut self) {
        if self.busy != 0 {
            return;
        }
        for s in SERVICES {
            if !self.profile.api.contains_key(s) {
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
    #[cfg(not(target_os = "macos"))]
    fn closed(&mut self, id: WindowId) -> Result<()> {
        #[cfg(target_os = "linux")]
        if self.form.as_ref().is_some_and(|p| p.window.id() == id) {
            self.form = None;
        }
        Ok(())
    }
    fn refresh_limits(&mut self) {
        let options = &self.ui.options;
        for provider in ["codex", "antigravity"] {
            let enabled = options["showAgents"] != false
                && options["limitProviders"]
                    .as_array()
                    .is_some_and(|a| a.iter().any(|v| v == provider));
            if !enabled {
                self.quota_reads.remove(provider);
                if let Some(limits) = self.data["limits"].as_object_mut() {
                    limits.remove(provider);
                }
                continue;
            }
            if self
                .quota_reads
                .get(provider)
                .is_some_and(|t| t.elapsed() < Duration::from_secs(300))
            {
                continue;
            }
            let started = std::time::Instant::now();
            self.quota_reads.insert(provider, started);
            let (proxy, generation) = (self.proxy.clone(), self.generation);
            thread::spawn(move || {
                let windows = sprintctl::limits::read(provider);
                let _ = proxy.send_event(Msg::Limits(generation, provider, started, windows));
            });
        }
    }
    fn patch(&mut self, values: V) {
        #[cfg(target_os = "macos")]
        let values = {
            let mut changes = values;
            native::expand_patch(&self.ui.options, &mut changes);
            changes
        };
        let Some(patch) = values.as_object() else {
            return;
        };
        let mut next = self.ui.clone();
        if let Some(options) = next.options.as_object_mut() {
            options.extend(patch.clone())
        }
        next.options = sprintctl::preferences::clean(&next.options);
        if next.options["rememberTab"] == false {
            next.tab = 0
        }
        if next.save().is_err() {
            self.notice("Не удалось сохранить настройку. Изменение отменено.");
            self.data["uiError"] = json!("Не удалось сохранить настройку");
            self.emit();
            self.data.as_object_mut().unwrap().remove("uiError");
            return;
        }
        self.ui = next;
        self.refresh_limits();
        self.emit();
    }
    #[cfg(target_os = "linux")]
    fn ui_event(&mut self, id: WindowId, v: V) -> Result<()> {
        let Some(form) = self.form.as_ref().filter(|f| f.window.id() == id) else {
            return Ok(());
        };
        let service = SERVICES.into_iter().find(|s| v["service"] == *s);
        match (v["action"].as_str(), service) {
            (Some("ready"), _) => form.init(
                &self.profile,
                &self.ui.options,
                &model::dashboard(&self.data, &self.feed.value, &self.ui),
            ),
            (Some("close"), _) => self.form = None,
            (Some("drag"), _) => {
                let _ = form.window.drag_window();
            }
            (Some("patch"), _) => self.patch(v["values"].clone()),
            (Some("check"), Some(s)) => self.verify(s),
            (Some("checkAll"), _) => {
                for s in SERVICES {
                    if self.profile.api.contains_key(s) {
                        self.verify(s)
                    }
                }
            }
            (Some("manual" | "mcp"), Some(s)) => {
                let address = v["address"]
                    .as_str()
                    .filter(|a| !a.trim().is_empty())
                    .unwrap_or(self.profile.base(s));
                form.connect(s, address, v["action"] == "manual", &self.proxy);
            }
            (Some("forget"), _) if !form.locked && v["confirmed"] == true => {
                self.replace(Profile::default())?;
                for service in SERVICES {
                    let path = self.dir.join(service);
                    if path.is_dir() {
                        fs::remove_dir_all(path)?;
                    }
                }
                self.form.as_ref().unwrap().display(&self.profile);
                self.notice("Подключения удалены");
            }
            _ => {}
        }
        Ok(())
    }
    fn handle(&mut self, target: &Target, msg: Msg) -> Result<()> {
        match msg {
            Msg::Setup => self.setup(target)?,
            #[cfg(target_os = "macos")]
            Msg::Connection(v) => self.connection(v),
            #[cfg(target_os = "macos")]
            Msg::Checked(id, g, result) => self.checked(id, g, result),
            #[cfg(target_os = "linux")]
            Msg::Ui(id, v) => self.ui_event(id, v)?,
            Msg::Patch(values) => self.patch(values),
            #[cfg(target_os = "linux")]
            Msg::Import(service, connection) if self.form.is_some() => {
                if self.form.as_ref().is_some_and(|f| f.locked) {
                    return Ok(());
                }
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
                self.notice("Проверяем подключение");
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
                form.signing_in(false);
                match result {
                    Err(reason) => {
                        form.import_failed(service);
                        self.notice(reason);
                    }
                    Ok(next) => {
                        if let Err(e) = self.replace(*next) {
                            self.form.as_ref().unwrap().import_failed(service);
                            return Err(e);
                        }
                        let form = self.form.as_ref().unwrap();
                        form.display(&self.profile);
                        form.verified(service, Ok(()));
                        self.notice("Подключение сохранено");
                        if self.watch {
                            self.refresh();
                        }
                    }
                }
            }
            #[cfg(target_os = "linux")]
            Msg::Verified(g, s, result) if g == self.generation => {
                if let Some(form) = &self.form
                    && !form.locked
                {
                    form.verified(s, result);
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
                    let undo = Undo::between(&self.ui, &next);
                    next.save()?;
                    self.data["archivedCount"] = json!(undo.entries.len());
                    self.undo = Some(undo);
                    self.ui = next;
                    self.emit();
                    self.data.as_object_mut().unwrap().remove("archivedCount");
                } else if action == "undo" && id == "archive" {
                    let Some(undo) = &self.undo else {
                        return Ok(());
                    };
                    let mut next = self.ui.clone();
                    undo.restore(&mut next);
                    next.save()?;
                    self.undo = None;
                    self.ui = next;
                    self.data["restored"] = json!(true);
                    self.emit();
                    self.data.as_object_mut().unwrap().remove("restored");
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
                } else if action == "open" {
                    self.data["launchError"] = json!("Сессия больше недоступна");
                    self.emit();
                    self.data.as_object_mut().unwrap().remove("launchError");
                }
            }
            Msg::Agents(true) if !self.polling && self.ui.options["showAgents"] != false => {
                self.refresh_limits();
                self.polling = true;
                let (proxy, g) = (self.proxy.clone(), self.generation);
                thread::spawn(move || {
                    let _ = proxy.send_event(Msg::Feed(g, agents::read()));
                });
            }
            Msg::Limits(g, provider, started, windows)
                if g == self.generation && self.quota_reads.get(provider) == Some(&started) =>
            {
                self.data["limits"][provider] = json!(windows);
                self.emit();
            }
            Msg::Agents(false) => {
                self.quota_reads.clear();
                self.data["limits"] = json!({});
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
                let _ = reply.send(Err(api::LOGIN));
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
    let dir = dirs::data_local_dir()
        .context("data directory")?
        .join("sprintctl")
        .join("profiles");
    fs::DirBuilder::new()
        .mode(0o700)
        .recursive(true)
        .create(&dir)?;
    let lock = fs::File::create(dir.join("owner.lock"))?;
    // Darwin limits Unix domain paths to 104 bytes. Bind relative to the
    // private directory before starting any threads, then restore the cwd.
    #[cfg(target_os = "macos")]
    let original = env::current_dir()?;
    #[cfg(target_os = "macos")]
    env::set_current_dir(&dir)?;
    #[cfg(target_os = "macos")]
    let socket_path = PathBuf::from("setup.sock");
    #[cfg(not(target_os = "macos"))]
    let socket_path = dir.join("setup.sock");
    if lock.try_lock().is_err() {
        ensure!(!watch, "already running");
        // The private socket accepts one action and never returns dashboard data.
        UnixDatagram::unbound()?.send_to(b"setup", &socket_path)?;
        return Ok(());
    }
    #[cfg(target_os = "macos")]
    if !watch {
        drop(lock);
        let status = std::process::Command::new("/usr/bin/open")
            .args(["-b", "io.github.stslex.RyokuSprint", "--args", "--settings"])
            .status()?;
        ensure!(status.success(), "settings unavailable");
        return Ok(());
    }
    if socket_path.exists() {
        fs::remove_file(&socket_path)?;
    }
    #[cfg(not(target_os = "macos"))]
    let events = EventLoopBuilder::<Msg>::with_user_event().build();
    #[cfg(not(target_os = "macos"))]
    let proxy = events.create_proxy();
    // The Swift parent owns AppKit. A second Cocoa event loop here would
    // activate a separate application and route keyboard focus to the worker.
    #[cfg(target_os = "macos")]
    let (events, proxy, receiver) = {
        let (sender, receiver) = mpsc::channel();
        ((), Proxy(sender), receiver)
    };
    let notify = proxy.clone();
    let socket = UnixDatagram::bind(&socket_path)?;
    #[cfg(target_os = "macos")]
    env::set_current_dir(original)?;
    thread::spawn(move || {
        let mut buf = [0; 6];
        while let Ok(n) = socket.recv(&mut buf) {
            if &buf[..n] == b"setup" && notify.send_event(Msg::Setup).is_err() {
                break;
            }
        }
    });
    let mut app = App::new(Preferences::load(), proxy.clone(), dir, watch);
    #[cfg(not(target_os = "macos"))]
    app.apply_profile(Profile::load());
    if watch {
        thread::spawn(move || {
            for line in io::stdin().lock().lines().map_while(Result::ok) {
                let msg = match line.as_str() {
                    "setup" => Msg::Setup,
                    "refresh" => Msg::Refresh,
                    "agents" => Msg::Agents(true),
                    "hide-agents" => Msg::Agents(false),
                    #[cfg(target_os = "macos")]
                    s if s.starts_with("connections ") && s.len() <= 16384 => {
                        let Ok(values) = serde_json::from_str(&s[12..]) else {
                            continue;
                        };
                        Msg::Connection(values)
                    }
                    "undo archive" => Msg::Control("undo".into(), "archive".into()),
                    s if s.starts_with("patch ") && s.len() <= 8192 => {
                        let Ok(values) = serde_json::from_str(&s[6..]) else {
                            continue;
                        };
                        Msg::Patch(values)
                    }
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
    #[cfg(target_os = "macos")]
    {
        app.watch_native(receiver);
        Ok(())
    }
    #[cfg(not(target_os = "macos"))]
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
            } => app.closed(window_id),
            _ => return,
        };
        if result.is_err() {
            app.notice("Не удалось сохранить подключения. Проверьте системную связку ключей.");
            app.data["error"] = json!("Ошибка настроек Sprint");
            app.emit();
        }
        if !app.watch && !app.has_form() {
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

#[test]
fn undo_keeps_unrelated_updates() {
    let mut before = Preferences::default();
    before.marks.insert("a".into(), (1, "read".into()));
    let mut next = before.clone();
    for id in ["a", "b", "c"] {
        next.marks.insert(id.into(), (2, "archived".into()));
    }
    let undo = Undo::between(&before, &next);
    next.marks.insert("b".into(), (3, "unread".into()));
    next.tab = 2;
    undo.restore(&mut next);
    assert_eq!(next.marks["a"], before.marks["a"]);
    assert_eq!(next.marks["b"].1, "unread");
    assert!(!next.marks.contains_key("c"));
    assert_eq!(next.tab, 2);
}
