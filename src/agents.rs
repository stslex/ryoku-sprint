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
        if started.elapsed() > Duration::from_secs(4) {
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
    } else {
        "routes"
    };
    let start = w["started"].as_f64().unwrap_or(0.) as i64;
    let ended = start + w["elapsed"].as_f64().unwrap_or(0.) as i64;
    json!({"id":id,"provider":provider,"client":"routes","name":name,"title":w["task"],"phase":w["phase"],
        "project":w["project"],"raw":w["state"],"parent":"Agent Routes","nested":true,"updated":ended,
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
        "model":t["model"],"nickname":t["agentNickname"]})
}
fn codex_socket() -> PathBuf {
    let home = env::var_os("CODEX_HOME")
        .map(PathBuf::from)
        .unwrap_or_else(|| dirs::home_dir().unwrap().join(".codex"));
    home.join("app-server-control/app-server-control.sock")
}
fn codex() -> Result<Vec<V>> {
    use tungstenite::{Message, client};
    let stream = UnixStream::connect(codex_socket())?;
    stream.set_read_timeout(Some(Duration::from_secs(4)))?;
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
    let _ = socket.close(None);
    Ok(rows)
}

fn normalize(mut v: V, branches: &mut BTreeMap<PathBuf, String>) -> Option<V> {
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
        "routes" => "Agent Routes",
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
        "routes" => "Открыть Agent Routes",
        "antigravity" => "Открыть Antigravity",
        "zai" => "Открыть ZCode",
        "hermes" | "hermes-profile" | "agy" | "claude" | "copilot" | "gemini" => {
            "Продолжить в терминале"
        }
        _ => "",
    };
    let nested = v["nested"] == true
        || !string(&v, "parent").is_empty()
        || (client.starts_with("codex") && !string(&v, "phase").is_empty());
    if string(&v, "name").is_empty() {
        v["name"] = json!(name);
    }
    let display = if title.is_empty() {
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

pub fn read() -> Feed {
    let mut offline = Vec::new();
    let mut items = sources::metadata(&mut offline);
    let mut index: BTreeMap<String, usize> = items
        .iter()
        .enumerate()
        .filter(|(_, r)| matches!(string(r, "provider"), "codex" | "codex-cli"))
        .map(|(i, r)| (string(r, "id").to_string(), i))
        .collect();
    if codex_socket().exists() {
        match codex() {
            Ok(rows) => {
                for r in rows {
                    if let Some(i) = index.remove(string(&r, "id")) {
                        let old = &mut items[i];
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
    let tool = dirs::state_dir()
        .unwrap_or_else(|| dirs::home_dir().unwrap().join(".local/state"))
        .join("agent-routes/current/bin/agent-routes");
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

impl Feed {
    pub fn open(&self, row: &V) -> Result<std::process::Child> {
        let (dir, profile) = self
            .targets
            .get(string(row, "identity"))
            .context("expired session")?;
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
            "antigravity" => Command::new("antigravity"),
            "zai" => Command::new("zcode"),
            "routes" => {
                let mut c = Command::new("ryoku-shell");
                c.args(["ipc", "call", "orpheus", "agents"]);
                c
            }
            "hermes" | "hermes-profile" | "claude" | "agy" | "copilot" | "gemini" => {
                let mut c = Command::new("kitty");
                if dir.is_absolute() && dir.is_dir() {
                    c.arg("--directory").arg(dir);
                }
                c.arg("--");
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
        let child = command
            .stdin(Stdio::null())
            .stdout(Stdio::null())
            .stderr(Stdio::null())
            .spawn()?;
        Ok(child)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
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
        assert_eq!(row["live"], true);
        for id in ["--resume", "a b", "a/b", "a?", ""] {
            assert!(!valid_id(id));
        }
    }
}
