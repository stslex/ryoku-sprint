use crate::api::keys;
use anyhow::{Context, Result, bail};
use serde_json::{Value as V, json};
use std::{
    collections::BTreeMap,
    env,
    io::Read,
    os::unix::net::UnixStream,
    path::{Path, PathBuf},
    process::{Command, Stdio},
    thread,
    time::{Duration, Instant},
};

pub(crate) fn output(cmd: &mut Command) -> Result<Vec<u8>> {
    output_timeout(cmd, Duration::from_secs(4))
}

// Environment-backed API tokens stay with the watch. Collectors, external
// openers and helpers must not inherit the entire user's environment.
#[cfg(target_os = "macos")]
pub(crate) fn local_environment(cmd: &mut Command) -> &mut Command {
    cmd.env_clear();
    for key in [
        "HOME",
        "USER",
        "LOGNAME",
        "PATH",
        "TMPDIR",
        "LANG",
        "LC_ALL",
        "SHELL",
        "XDG_DATA_HOME",
        "XDG_CONFIG_HOME",
        "XDG_STATE_HOME",
        "CODEX_HOME",
        "HERMES_HOME",
        "SSH_AUTH_SOCK",
        "__CF_USER_TEXT_ENCODING",
    ] {
        if let Some(value) = env::var_os(key) {
            cmd.env(key, value);
        }
    }
    cmd
}

pub(crate) fn output_timeout(cmd: &mut Command, timeout: Duration) -> Result<Vec<u8>> {
    #[cfg(target_os = "macos")]
    local_environment(cmd);
    let mut child = cmd
        .stdin(Stdio::null())
        .stderr(Stdio::null())
        .stdout(Stdio::piped())
        .spawn()?;
    let out = child.stdout.take().unwrap();
    let reader = thread::spawn(move || {
        let mut bytes = Vec::new();
        out.take(2_000_000).read_to_end(&mut bytes).map(|_| bytes)
    });
    let started = Instant::now();
    loop {
        if let Some(status) = child.try_wait()? {
            if !status.success() {
                bail!("command unavailable")
            }
            return Ok(reader.join().unwrap()?);
        }
        if started.elapsed() > timeout {
            let _ = child.kill();
            let _ = child.wait();
            bail!("timeout")
        }
        thread::sleep(Duration::from_millis(25));
    }
}

use crate::sources;
use std::time::{SystemTime, UNIX_EPOCH};

fn string<'a>(v: &'a V, k: &str) -> &'a str {
    v[k].as_str().unwrap_or_default()
}
fn timestamp() -> i64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap_or_default()
        .as_secs() as i64
}
pub fn valid_id(s: &str) -> bool {
    !s.is_empty()
        && s.len() <= 150
        && s.as_bytes()[0].is_ascii_alphanumeric()
        && s.bytes()
            .all(|c| c.is_ascii_alphanumeric() || b"-_.".contains(&c))
}
fn git_branch(dir: &Path) -> String {
    // Only inspect the checkout supplied by the session, never walk the home directory.
    if !dir.is_absolute() || !dir.is_dir() {
        return String::new();
    }
    output(
        Command::new("git")
            .arg("-C")
            .arg(dir)
            .args(["symbolic-ref", "--short", "HEAD"]),
    )
    .ok()
    .and_then(|b| String::from_utf8(b).ok())
    .unwrap_or_default()
    .trim()
    .to_owned()
}

fn route(w: &V) -> V {
    let id = format!("{}-{}", string(w, "run"), w["worker"].as_u64().unwrap_or(0));
    let name = string(w, "name");
    let lower = name.to_lowercase();
    let provider = if lower.contains("hermes") {
        "hermes"
    } else if lower.contains("antigravity") || lower.starts_with("agy") {
        "antigravity"
    } else if lower.contains("z.ai") || lower.contains("zcode") {
        "zai"
    } else if lower.contains("codex") {
        "codex"
    } else if lower.contains("claude") {
        "claude"
    } else if lower.contains("opencode") {
        "opencode"
    } else if lower.contains("gemini") {
        "gemini"
    } else if lower.contains("copilot") {
        "copilot"
    } else {
        "other"
    };
    let start = w["started"].as_f64().unwrap_or(0.) as i64;
    let ended = start + w["elapsed"].as_f64().unwrap_or(0.) as i64;
    json!({"id":id,"provider":provider,"client":"routes","name":name,"orchestrator":"Agent Routes","title":w["task"],"phase":w["phase"],
        "project":w["project"],"raw":w["state"],"route":w["route"],"nested":true,"updated":ended,
        "effort":w["effort"],"activity":w["tool"],"elapsed":w["elapsed"],"used":w["used"],"size":w["size"]})
}

fn codex_row(t: &V) -> V {
    let status = &t["status"];
    let role = string(t, "agentRole");
    let source = &t["source"];
    let parent = source
        .pointer("/subAgent/thread_spawn/parent_thread_id")
        .and_then(V::as_str)
        .unwrap_or_default();
    let raw = status["activeFlags"]
        .as_array()
        .and_then(|flags| {
            flags
                .iter()
                .find(|f| matches!(f.as_str(), Some("waitingOnUserInput" | "waitingOnApproval")))
        })
        .unwrap_or(&status["type"]);
    let live_source = matches!(
        status["type"].as_str(),
        Some("active" | "idle" | "systemError")
    );
    json!({"id":t["id"],"raw":raw,"liveSource":live_source,"provider":if source=="cli"{"codex-cli"}else{"codex"},
        "cwd":t["cwd"],"branch":t["gitInfo"]["branch"],"title":t["name"],"phase":role,
        "nested":!role.is_empty()||source.get("subAgent").is_some(),"parent":parent,"updated":t["updatedAt"],
        "source":source,"kind":t["threadSource"],
        "model":t["model"],"nickname":t["agentNickname"]})
}
fn codex_socket() -> PathBuf {
    let home = env::var_os("CODEX_HOME")
        .map(PathBuf::from)
        .unwrap_or_else(|| dirs::home_dir().unwrap().join(".codex"));
    home.join("app-server-control/app-server-control.sock")
}
type CodexCall<'a> = dyn FnMut(usize, &str, V) -> Result<V> + 'a;

fn with_codex<T>(
    timeout: Duration,
    request: impl FnOnce(&mut CodexCall<'_>) -> Result<T>,
) -> Result<T> {
    use tungstenite::{Message, client};
    let stream = UnixStream::connect(codex_socket())?;
    stream.set_read_timeout(Some(timeout))?;
    stream.set_write_timeout(Some(Duration::from_secs(3)))?;
    let (mut socket, _) = client("ws://localhost/rpc", stream)?;
    let mut call = |id: usize, method: &str, params: V| -> Result<V> {
        socket.send(Message::text(
            json!({"method":method,"params":params,"id":id}).to_string(),
        ))?;
        for _ in 0..128 {
            if let Message::Text(msg) = socket.read()? {
                let v: V = serde_json::from_str(&msg)?;
                if v["id"] == id {
                    if id == 1 {
                        socket.send(Message::text(r#"{"method":"initialized"}"#))?;
                    }
                    return v.get("result").cloned().context("missing result");
                }
            }
        }
        bail!("missing reply")
    };
    call(
        1,
        "initialize",
        json!({"clientInfo":{"name":"sprint_widget","version":env!("CARGO_PKG_VERSION")}}),
    )?;
    let result = request(&mut call);
    let _ = socket.close(None);
    result
}

pub(crate) fn codex_limits() -> Result<V> {
    with_codex(Duration::from_secs(15), |call| {
        call(
            2,
            "account/rateLimits/read",
            json!({"excludeResetCreditDetails":true}),
        )
    })
}

fn codex() -> Result<Vec<V>> {
    with_codex(Duration::from_secs(4), |call| {
        let loaded = call(2, "thread/loaded/list", json!({}))?;
        let mut rows: Vec<V> = Vec::new();
        for (i, batch) in loaded["data"]
            .as_array()
            .context("loaded")?
            .chunks(100)
            .enumerate()
        {
            let data = call(
                3 + i,
                "thread/list",
                json!({"includedThreadIds":batch,"useStateDbOnly":true,"limit":100,
            "sourceKinds":["vscode","cli","exec","appServer","subAgent","subAgentReview","subAgentThreadSpawn","subAgentOther"]}),
            )?;
            rows.extend(
                data["data"]
                    .as_array()
                    .context("threads")?
                    .iter()
                    .map(codex_row),
            );
        }
        Ok(rows)
    })
}

// The app server and the local store use different spellings. Neither the
// raw source nor its free-form "other" payload belongs in the dashboard.
fn classify_codex(row: &mut V) -> bool {
    let source = row
        .as_object_mut()
        .unwrap()
        .remove("source")
        .unwrap_or_default();
    let parsed = source
        .as_str()
        .and_then(|s| serde_json::from_str::<V>(s).ok());
    let src = parsed.as_ref().unwrap_or(&source);
    let child = src.get("subAgent").or_else(|| src.get("subagent"));
    let kind = row
        .as_object_mut()
        .unwrap()
        .remove("kind")
        .unwrap_or_default();
    if kind == "guardian_review"
        || kind == "guardianReview"
        || child
            .is_some_and(|c| matches!(c["other"].as_str(), Some("guardian" | "guardian_review")))
    {
        return false;
    }
    if child.is_some()
        || matches!(kind.as_str(), Some("subagent" | "subAgent"))
        || matches!(
            src.as_str(),
            Some(
                "subAgent"
                    | "subagent"
                    | "subAgentReview"
                    | "subAgentThreadSpawn"
                    | "subAgentOther"
                    | "mcp"
            )
        )
    {
        row["nested"] = json!(true);
    }
    if string(row, "parent").is_empty()
        && let Some(id) = child
            .and_then(|v| {
                v.pointer("/thread_spawn/parent_thread_id")
                    .or_else(|| v.pointer("/threadSpawn/parentThreadId"))
            })
            .and_then(V::as_str)
        && valid_id(id)
    {
        row["parent"] = json!(id);
    }
    true
}

// Agent Routes runs workers in isolated checkouts. Never infer parentage
// merely from two conversations sharing a branch, a provider or a task title.
fn worker_checkout(cwd: &Path) -> bool {
    let Some(base) = [Path::new("/private/tmp"), Path::new("/tmp")]
        .into_iter()
        .find(|base| cwd.starts_with(base))
    else {
        return false;
    };
    let mut parts = cwd.strip_prefix(base).unwrap().iter();
    let Some(dir) = parts.next().and_then(|d| d.to_str()) else {
        return false;
    };
    let Some(suffix) = dir
        .strip_prefix("routes-")
        .or_else(|| dir.strip_prefix("ar-"))
    else {
        return false;
    };
    if suffix.len() < 6
        || !suffix
            .bytes()
            .all(|c| c.is_ascii_alphanumeric() || c == b'_')
        || parts.next().is_none_or(|p| p != "project")
    {
        return false;
    }
    // A temp path alone is ambiguous. Check the review marker or the
    // isolated home/scratch layout used for editable worker sandboxes.
    let root = base.join(dir);
    root.join("project/.agent-routes.diff").is_file() || root.join("home/tmp").is_dir()
}

fn normalize(mut v: V, branches: &mut BTreeMap<PathBuf, String>) -> Option<V> {
    if matches!(string(&v, "provider"), "codex" | "codex-cli") && !classify_codex(&mut v) {
        return None;
    }
    let id = string(&v, "id").to_owned();
    if !valid_id(&id) {
        return None;
    }
    let provider = string(&v, "provider").to_owned();
    let client = if string(&v, "client").is_empty() {
        provider.as_str()
    } else {
        string(&v, "client")
    }
    .to_owned();
    let identity = format!("{client}-{id}");
    let title = string(&v, "title")
        .trim()
        .chars()
        .take(180)
        .collect::<String>()
        .replace(['\n', '\r', '\t'], " ");
    let name = match provider.as_str() {
        "codex" => "Codex Desktop",
        "codex-cli" => "Codex CLI",
        "opencode" => "OpenCode",
        "antigravity" if client == "agy" => "Antigravity CLI",
        "antigravity" => "Antigravity",
        "claude" => "Claude Code",
        "hermes" => "Hermes",
        "zai" => "Z.ai",
        "gemini" => "Gemini CLI",
        "copilot" => "Copilot",
        "goose" => "Goose",
        "aider" => "Aider",
        "cursor" => "Cursor",
        "other" => "Другой",
        _ => "Агент",
    };
    let raw = string(&v, "raw").to_lowercase();
    let stamp = v["updated"].as_f64().unwrap_or_default() as i64;
    let state = match raw.as_str() {
        "waitingonapproval"
        | "waitingonuserinput"
        | "waiting"
        | "awaiting_input"
        | "needs_input"
        | "permission"
        | "blocked"
        | "cascade_run_status_waiting_for_user" => "waiting",
        "cascade_run_status_error" | "cascade_run_status_failed" => "failed",
        "failed" | "error" | "systemerror" | "cancelled" | "interrupted" | "killed" | "aborted" => {
            "failed"
        }
        "running"
        | "active"
        | "working"
        | "busy"
        | "executing"
        | "queued"
        | "in_progress"
        | "preparing"
        | "connecting"
        | "processing"
        | "cascade_run_status_running" => "running",
        "unread" => "unread",
        "read" => "read",
        "archived" => "archived",
        "idle" | "done" | "completed" | "finished" | "success" | "cascade_run_status_idle" => {
            "ready"
        }
        _ => "unknown",
    };
    let live = matches!(state, "running" | "waiting");
    let cwd = PathBuf::from(string(&v, "cwd"));
    if worker_checkout(&cwd) {
        v["nested"] = json!(true);
        v["orchestrator"] = json!("Agent Routes");
    }
    let project = if !string(&v, "project").is_empty() {
        string(&v, "project").to_owned()
    } else {
        cwd.file_name()
            .unwrap_or_default()
            .to_string_lossy()
            .to_string()
    };
    let mut branch = string(&v, "branch").to_owned();
    let mut inferred = false;
    if live && keys(&branch).is_empty() && cwd.is_absolute() {
        let head = branches
            .entry(cwd.clone())
            .or_insert_with(|| git_branch(&cwd));
        if !head.is_empty() {
            branch = head.clone();
            inferred = true;
        }
    }
    let linked = keys(&format!("{branch} {title}"));
    let open = match client.as_str() {
        "codex" | "codex-cli" | "opencode" | "opencode-stable" => "Открыть чат",
        "routes" => "Открыть оркестрацию",
        "antigravity" => "Показать окно Antigravity Hub",
        "zai" => "Открыть ZCode",
        "hermes" | "hermes-profile" | "agy" | "claude" | "copilot" | "gemini" => {
            "Продолжить в терминале"
        }
        _ => "",
    };
    let nested = v["nested"] == true
        || client == "routes"
        || !string(&v, "parent").is_empty()
        || (client.starts_with("codex") && !string(&v, "phase").is_empty());
    if string(&v, "name").is_empty() {
        v["name"] = json!(name);
    }
    let display = if title.is_empty() && !string(&v, "nickname").is_empty() {
        string(&v, "nickname").to_owned()
    } else if title.is_empty() {
        format!(
            "{} · {}",
            string(&v, "name"),
            id.chars().take(8).collect::<String>()
        )
    } else {
        title
    };
    v.as_object_mut()?.remove("cwd");
    v.as_object_mut()?.extend(json!({"identity":identity,"title":display,"client":client,"open":open,"live":live,
        "state":state,"updated":stamp,"project":project,"branch":branch,"keys":linked,"inferred":inferred,"nested":nested}).as_object()?.clone());
    Some(v)
}

#[derive(Default)]
pub struct Feed {
    pub value: V,
    // Kept only in memory. Paths and profile names never enter the view model.
    targets: BTreeMap<String, (PathBuf, String)>,
}

// Hub and CLI mirror each other's conversations. Prefer the actual owner
// for launching, the latest known status for display and retain parentage.
fn merge_antigravity(items: &mut Vec<V>) {
    let mut conversations: BTreeMap<String, V> = BTreeMap::new();
    items.retain_mut(|item| {
        if !matches!(string(item, "client"), "agy" | "antigravity") {
            return true;
        }
        let id = string(item, "id").to_owned();
        let mut row = item.take();
        if let Some(old) = conversations.remove(&id) {
            let rank = |r: &V| {
                (
                    !string(r, "raw").is_empty(),
                    r["updated"].as_i64().unwrap_or(0),
                    matches!(
                        string(r, "raw"),
                        "CASCADE_RUN_STATUS_RUNNING"
                            | "CASCADE_RUN_STATUS_WAITING_FOR_USER"
                            | "running"
                            | "waiting"
                    ),
                    !string(r, "owner").is_empty(),
                )
            };
            let other = if rank(&old) > rank(&row) {
                std::mem::replace(&mut row, old)
            } else {
                old
            };
            for key in ["title", "cwd", "parent", "owner"] {
                if string(&row, key).is_empty() && !string(&other, key).is_empty() {
                    row[key] = other[key].clone();
                }
            }
            if other["nested"] == true {
                row["nested"] = json!(true);
            }
            if other["explicit_cli"] == 1 {
                row["explicit_cli"] = json!(1);
            }
        }
        if row["explicit_cli"] == 1 {
            row["owner"] = json!("agy");
        }
        if !string(&row, "owner").is_empty() {
            row["client"] = row["owner"].clone();
        }
        conversations.insert(id, row);
        false
    });
    items.extend(conversations.into_values().map(|mut row| {
        row.as_object_mut().unwrap().remove("explicit_cli");
        row
    }));
}

pub fn read() -> Feed {
    let mut offline = Vec::new();
    let mut items = sources::metadata(&mut offline);
    merge_antigravity(&mut items);
    let mut index: BTreeMap<String, usize> = items
        .iter()
        .enumerate()
        .filter(|(_, r)| matches!(string(r, "provider"), "codex" | "codex-cli"))
        .map(|(i, r)| (string(r, "id").to_string(), i))
        .collect();
    if codex_socket().exists() {
        match codex() {
            Ok(rows) => {
                let hidden = sources::guardian_ids(
                    rows.iter()
                        .filter(|r| r["kind"].as_str().is_none_or(str::is_empty))
                        .map(|r| string(r, "id"))
                        .filter(|id| !index.contains_key(*id)),
                );
                for r in rows {
                    if hidden.contains(string(&r, "id")) {
                        continue;
                    }
                    if let Some(i) = index.remove(string(&r, "id")) {
                        let old = &mut items[i];
                        // Preserve the local worker classification even for
                        // app-server versions that omit source details.
                        if !classify_codex(old) {
                            *old = json!({});
                            continue;
                        }
                        for (key, value) in r.as_object().unwrap() {
                            if (key == "raw"
                                && value == "idle"
                                && matches!(string(old, "raw"), "read" | "unread" | "archived"))
                                || value.is_null()
                                || value == ""
                                || value == false
                                || (key == "raw" && value == "notLoaded")
                            {
                                continue;
                            }
                            old[key] = value.clone();
                        }
                    } else {
                        items.push(r);
                    }
                }
            }
            Err(_) => {
                offline.push("Codex");
                for &i in index.values() {
                    if items[i]["raw"] == "idle" {
                        items[i]["raw"] = json!("unknown");
                    }
                }
            }
        }
    }
    // An explicit relative path keeps adjacent Rust literals from forming
    // a hostname ending in ".local" in the packaged binary.
    let tool = dirs::state_dir()
        .unwrap_or_else(|| dirs::home_dir().unwrap().join("./.local/state"))
        .join("agent-routes/current/bin/agent-routes");
    #[cfg(target_os = "macos")]
    let tool = [
        PathBuf::from("/Applications"),
        dirs::home_dir().unwrap_or_default().join("Applications"),
    ]
    .into_iter()
    .map(|p| p.join("Agent Routes.app/Contents/Resources/engine/agent-routes"))
    .find(|p| p.is_file())
    .unwrap_or(tool);
    let tool = if tool.is_file() {
        tool
    } else {
        "agent-routes".into()
    };
    if let Some(feed) = output(Command::new(tool).args(["bar", "--details"]))
        .ok()
        .and_then(|raw| serde_json::from_slice::<V>(&raw).ok())
    {
        items.extend(feed["workers"].as_array().into_iter().flatten().map(route));
    }
    let mut branches = BTreeMap::new();
    let mut targets = BTreeMap::new();
    let mut rows: Vec<_> = items
        .into_iter()
        .filter_map(|mut v| {
            let cwd = PathBuf::from(string(&v, "cwd"));
            let profile = string(&v, "profile").to_string();
            v.as_object_mut()?.remove("profile");
            let row = normalize(v, &mut branches)?;
            targets
                .entry(string(&row, "identity").to_string())
                .or_insert((cwd, profile));
            Some(row)
        })
        .collect();
    let scope = |r: &V| match string(r, "client") {
        "agy" => "antigravity".to_owned(),
        "codex-cli" => "codex".to_owned(),
        s => s.to_owned(),
    };
    let names: BTreeMap<_, _> = rows
        .iter()
        .map(|r| ((scope(r), string(r, "id").to_string()), r["title"].clone()))
        .collect();
    for row in &mut rows {
        if let Some(parent) = names.get(&(scope(row), string(row, "parent").to_owned())) {
            row["parentTitle"] = parent.clone();
        }
    }
    rows.sort_by_key(|r| {
        (
            r["live"] != true,
            std::cmp::Reverse(r["updated"].as_i64().unwrap_or_default()),
        )
    });
    let mut seen = std::collections::BTreeSet::new();
    rows.retain(|r| seen.insert(string(r, "identity").to_owned()));
    Feed {
        value: json!({"rows":rows,"offline":offline,"sampled":timestamp()}),
        targets,
    }
}

fn hub_window(windows: &V, title: &str) -> Option<u64> {
    windows
        .as_array()?
        .iter()
        .filter(|w| {
            matches!(
                string(w, "app_id").to_ascii_lowercase().as_str(),
                "antigravity-app" | "antigravity-hub" | "antigravity"
            )
        })
        .max_by_key(|w| {
            (
                !title.is_empty() && string(w, "title").contains(title),
                w["is_focused"] == true,
            )
        })
        .and_then(|w| w["id"].as_u64())
}

fn hub_command(title: &str) -> Command {
    if cfg!(target_os = "macos") {
        let mut cmd = Command::new("open");
        cmd.args(["-a", "Antigravity"]);
        return cmd;
    }
    // Relaunching an already running Hub can exit successfully without
    // activating its window, especially from a layer-shell panel.
    if env::var_os("NIRI_SOCKET").is_some()
        && let Ok(raw) = output(Command::new("niri").args(["msg", "-j", "windows"]))
        && let Ok(windows) = serde_json::from_slice::<V>(&raw)
        && let Some(id) = hub_window(&windows, title)
    {
        let mut cmd = Command::new("niri");
        cmd.args(["msg", "action", "focus-window", "--id"])
            .arg(id.to_string());
        return cmd;
    }
    Command::new("antigravity")
}

impl Feed {
    // Capture only the clicked session. Both window discovery and the launch
    // itself may block on the compositor or filesystem.
    pub fn opener(&self, row: &V) -> impl FnOnce() -> Result<Command> + Send + 'static {
        let target = self.targets.get(string(row, "identity")).cloned();
        let row = row.clone();
        move || {
            let (dir, profile) = target.context("expired session")?;
            Self::command(&row, &dir, &profile)
        }
    }

    fn command(row: &V, dir: &Path, profile: &str) -> Result<Command> {
        let id = string(row, "id");
        if !valid_id(id) {
            bail!("session")
        }
        let client = string(row, "client");
        let mut command = match client {
            "codex" | "codex-cli" | "opencode" | "opencode-stable" => {
                let link = if client.starts_with("codex") {
                    format!("codex://threads/{id}")
                } else {
                    format!("opencode://session/{id}")
                };
                let mut c = Command::new(if cfg!(target_os = "macos") {
                    "open"
                } else {
                    "xdg-open"
                });
                c.arg(link);
                c
            }
            "antigravity" => hub_command(string(row, "title")),
            #[cfg(target_os = "macos")]
            "zai" | "routes" => {
                let mut c = Command::new("/usr/bin/open");
                c.args([
                    "-a",
                    if client == "routes" {
                        "Agent Routes"
                    } else {
                        "ZCode"
                    },
                ]);
                c
            }
            #[cfg(not(target_os = "macos"))]
            "zai" => Command::new("zcode"),
            #[cfg(not(target_os = "macos"))]
            "routes" => {
                let mut c = Command::new("ryoku-shell");
                c.args(["ipc", "call", "orpheus", "agents"]);
                c
            }
            "hermes" | "hermes-profile" | "claude" | "agy" | "copilot" | "gemini" => {
                #[cfg(not(target_os = "macos"))]
                let mut c = Command::new("kitty");
                // Terminal receives a constant AppleScript. Session metadata is
                // passed as separate argv items and quoted by AppleScript.
                #[cfg(target_os = "macos")]
                let mut c = {
                    let mut cmd = Command::new("/usr/bin/osascript");
                    cmd.args([
                        "-e",
                        r#"on run argv
set instruction to "cd " & quoted form of (item 1 of argv) & " && exec"
repeat with part in rest of argv
    set instruction to instruction & " " & quoted form of (contents of part)
end repeat
tell application "Terminal"
    activate
    do script instruction
end tell
end run"#,
                        "--",
                    ]);
                    if dir.is_absolute() && dir.is_dir() {
                        cmd.arg(dir);
                    } else {
                        cmd.arg(dirs::home_dir().context("home")?);
                    }
                    cmd
                };
                #[cfg(not(target_os = "macos"))]
                {
                    if dir.is_absolute() && dir.is_dir() {
                        c.arg("--directory").arg(dir);
                    }
                    c.arg("--");
                }
                if client == "hermes-profile" {
                    if !valid_id(profile) {
                        bail!("profile")
                    }
                    c.args(["hermes", "--profile", profile]);
                } else if client == "hermes" && env::var_os("HERMES_HOME").is_none() {
                    c.args(["hermes", "--profile", "default"]);
                } else {
                    c.arg(client);
                }
                c.args([
                    if client == "agy" {
                        "--conversation"
                    } else {
                        "--resume"
                    },
                    id,
                ]);
                c
            }
            _ => bail!("unsupported"),
        };
        #[cfg(target_os = "macos")]
        local_environment(&mut command);
        command
            .stdin(Stdio::null())
            .stdout(Stdio::null())
            .stderr(Stdio::null());
        Ok(command)
    }
}

#[cfg(test)]
mod tests {
    #[cfg(target_os = "macos")]
    #[test]
    fn collectors_do_not_inherit_connection_tokens() {
        let response = super::output(
            std::process::Command::new("/bin/sh")
                .env("JIRA_TOKEN", "fixture")
                .args(["-c", "test -n \"$HOME\" && test -z \"$JIRA_TOKEN\""]),
        );
        assert!(response.is_ok());
    }
    #[test]
    fn only_dedicated_sandbox_checkouts_are_nested() {
        for dir in [
            "/tmp/routes-abcdef01/project",
            "/private/tmp/ar-a1b2c3d4/project/src",
            "/project",
            "/tmp/routes-work",
            "/home/user/project",
            "/tmp/routes-abcdef01/repo",
        ] {
            assert!(!worker_checkout(Path::new(dir)));
        }
    }
    use super::*;
    #[test]
    fn structured_orchestration_metadata_beats_missing_role_and_parent_edge() {
        let mut row = json!({"provider":"codex","source":r#"{"subagent":{"thread_spawn":{"parent_thread_id":"p"}}}"#});
        assert!(classify_codex(&mut row));
        assert_eq!(row["parent"], "p");
        assert_eq!(row["nested"], true);
        assert!(row.get("source").is_none());
        for mut internal in [
            json!({"source":{"subAgent":{"other":"guardian"}}}),
            json!({"kind":"guardian_review"}),
            json!({"source":r#"{"subagent":{"other":"guardian"}}"#}),
        ] {
            assert!(!classify_codex(&mut internal));
        }
        let mut mcp = json!({"source":"mcp"});
        assert!(classify_codex(&mut mcp));
        assert_eq!(mcp["nested"], true);
        let mut user = json!({"source":"vscode","kind":"user"});
        assert!(classify_codex(&mut user));
        assert_ne!(user["nested"], true);
    }

    #[test]
    fn mirrored_conversations_have_one_owner_and_keep_parent() {
        let mut rows = vec![
            json!({"id":"same","client":"antigravity","owner":"agy","parent":"origin","raw":"idle","updated":3}),
            json!({"id":"same","client":"agy","title":"A","raw":"running","updated":8}),
            json!({"id":"other","client":"antigravity","title":"A","raw":"idle","updated":1}),
            json!({"id":"same","provider":"codex"}),
        ];
        merge_antigravity(&mut rows);
        assert_eq!(rows.len(), 3);
        let a = rows.iter().find(|r| r["client"] == "agy").unwrap();
        assert_eq!(a["parent"], "origin");
        assert_eq!(a["raw"], "running");
        assert_eq!(a["title"], "A");
    }
    #[test]
    fn cli_origin_and_active_state_survive_conflicting_mirrors() {
        let mut rows = vec![
            json!({"id":"cli","client":"agy","owner":"agy","explicit_cli":1,"raw":"idle","updated":3}),
            json!({"id":"cli","client":"antigravity","owner":"antigravity","raw":"running","updated":4}),
            json!({"id":"gui","client":"antigravity","owner":"antigravity","raw":"CASCADE_RUN_STATUS_RUNNING","updated":4}),
            json!({"id":"gui","client":"agy","owner":"antigravity","raw":"CASCADE_RUN_STATUS_IDLE","updated":4}),
        ];
        merge_antigravity(&mut rows);
        assert_eq!(rows.len(), 2);
        assert_eq!(rows[0]["client"], "agy");
        assert_eq!(rows[0]["raw"], "running");
        assert_eq!(rows[1]["raw"], "CASCADE_RUN_STATUS_RUNNING");
        assert!(rows[0].get("explicit_cli").is_none());
    }
    #[test]
    fn opens_specific_cli_id_or_matching_hub_window() {
        let windows = json!([{"id":9,"app_id":"other","title":"Chosen"},
            {"id":10,"app_id":"Antigravity-App","title":"Chosen — Antigravity"},
            {"id":11,"app_id":"antigravity-app","title":"Other","is_focused":true}]);
        assert_eq!(hub_window(&windows, "Chosen"), Some(10));
        assert_eq!(hub_window(&windows, ""), Some(11));
        assert_eq!(hub_window(&json!([]), "Chosen"), None);
        let mut feed = Feed::default();
        feed.targets.insert("agy-abc".into(), Default::default());
        let open = feed.opener(&json!({"identity":"agy-abc","id":"abc","client":"agy"}));
        let cmd = open().unwrap();
        #[cfg(target_os = "macos")]
        {
            assert_eq!(cmd.get_program(), "/usr/bin/osascript");
            let args = cmd.get_args().collect::<Vec<_>>();
            assert_eq!(&args[args.len() - 3..], ["agy", "--conversation", "abc"]);
        }
        #[cfg(not(target_os = "macos"))]
        {
            assert_eq!(cmd.get_program(), "kitty");
            assert_eq!(
                cmd.get_args().collect::<Vec<_>>(),
                ["--", "agy", "--conversation", "abc"]
            );
        }
    }
    #[test]
    fn individual_chats() {
        let t = json!({"id":"aa-1","cwd":"/gone","source":"cli","name":"Investigate crash EX-42","status":{"type":"active","activeFlags":["waitingOnApproval"]},"preview":"PRIVATE"});
        let row = normalize(codex_row(&t), &mut BTreeMap::new()).unwrap();
        assert_eq!(row["provider"], "codex-cli");
        assert_eq!(row["title"], t["name"]);
        assert_eq!(row["keys"], json!(["EX-42"]));
        assert_eq!(row["state"], "waiting");
        assert!(!row.to_string().contains("PRIVATE"));
        assert!(row.get("cwd").is_none());
    }
    #[test]
    fn status_is_not_guessed() {
        for (raw, want) in [
            ("CASCADE_RUN_STATUS_ERROR", "failed"),
            ("CASCADE_RUN_STATUS_WAITING_FOR_USER", "waiting"),
            ("notLoaded", "unknown"),
            ("new-kind", "unknown"),
            ("", "unknown"),
        ] {
            let r = normalize(
                json!({"provider":"antigravity","id":"a","raw":raw}),
                &mut BTreeMap::new(),
            )
            .unwrap();
            assert_eq!(r["state"], want);
        }
        let r = normalize(
            json!({"provider":"codex","phase":"review","id":"a","raw":"idle"}),
            &mut BTreeMap::new(),
        )
        .unwrap();
        assert_eq!(r["nested"], true);
    }
    #[test]
    fn research_without_branch() {
        let r = route(
            &json!({"state":"working","task":"Crash analysis","worker":1,"run":"aa","name":"Hermes"}),
        );
        let row = normalize(r, &mut BTreeMap::new()).unwrap();
        assert_eq!(row["nested"], true);
        assert_eq!(row["keys"], json!([]));
        assert_eq!(row["provider"], "hermes");
        assert_eq!(row["orchestrator"], "Agent Routes");
        assert_eq!(row["live"], true);
        for id in ["--resume", "a b", "a/b", "a?", ""] {
            assert!(!valid_id(id));
        }
    }
}
