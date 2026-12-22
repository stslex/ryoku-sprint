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
type Trees = BTreeMap<PathBuf, String>;

fn output(cmd: &mut Command) -> Result<Vec<u8>> {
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

fn add_trees(raw: &str, trees: &mut Trees) {
    for record in raw.split("\0\0") {
        let lines = record.split('\0');
        if lines.clone().any(|s| s.starts_with("prunable")) {
            continue;
        }
        if let Some(dir) = lines.clone().find_map(|s| s.strip_prefix("worktree ")) {
            let branch = lines
                .into_iter()
                .find_map(|s| s.strip_prefix("branch refs/heads/"))
                .unwrap_or("");
            trees.insert(dir.into(), branch.to_string());
        }
    }
}

fn basename(path: &Path) -> &str {
    path.file_name()
        .and_then(|n| n.to_str())
        .unwrap_or_default()
}
fn route(w: &V, trees: &Trees) -> Option<V> {
    let project = w["project"].as_str().unwrap_or_default();
    let mut matches = trees.iter().filter(|(p, _)| basename(p) == project);
    let first = matches.next();
    let mut linked = keys(w["task"].as_str().unwrap_or_default());
    if first.is_none() && linked.is_empty() {
        return None;
    }
    let state = w["state"].as_str()?;
    let live = !matches!(state, "done" | "cancelled" | "failed" | "interrupted");
    let mut branch = "";
    if live && linked.is_empty() && matches.next().is_none() {
        branch = first?.1;
        linked = keys(branch);
    }
    if !live && linked.is_empty() {
        return None;
    }
    Some(
        json!({"identity":format!("route-{}-{}",w["run"],w["worker"]),"name":w["name"].as_str().unwrap_or("Agent Routes"),
        "project":project,"phase":w["phase"],"live":live,"branch":branch,"state":state,"keys":linked,"inferred":!branch.is_empty()}),
    )
}

fn codex_row(t: &V, trees: &Trees) -> Option<V> {
    let status = &t["status"];
    let kind = status["type"].as_str()?;
    if kind == "notLoaded" {
        return None;
    }
    let (dir, head) = Path::new(t["cwd"].as_str()?)
        .ancestors()
        .find_map(|p| trees.get_key_value(p))?;
    let live = kind == "active";
    let saved = t["gitInfo"]["branch"].as_str().unwrap_or_default();
    let inferred = live && keys(saved).is_empty();
    let branch = if inferred { head.as_str() } else { saved };
    let linked = keys(branch);
    if kind == "idle" && linked.is_empty() {
        return None;
    }
    let state = status["activeFlags"][0].as_str().unwrap_or(kind);
    let role = t["agentRole"].as_str().unwrap_or_default();
    let project = basename(dir);
    let identity = if kind == "idle" {
        json!([project, branch, role]).to_string()
    } else {
        format!("codex-{}", t["id"])
    };
    Some(
        json!({"identity":identity,"name":"Codex","state":state,"live":live,"keys":linked,
        "branch":branch,"inferred":inferred,"phase":role,"project":project,"count":1}),
    )
}

fn codex(trees: &Trees) -> Result<Vec<V>> {
    use tungstenite::{Message, client};
    let home = env::var_os("CODEX_HOME")
        .map(PathBuf::from)
        .unwrap_or_else(|| dirs::home_dir().unwrap().join(".codex"));
    let stream = UnixStream::connect(home.join("app-server-control/app-server-control.sock"))?;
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
        for row in data["data"]
            .as_array()
            .context("threads")?
            .iter()
            .filter_map(|t| codex_row(t, trees))
        {
            if let Some(old) = rows.iter_mut().find(|r| r["identity"] == row["identity"]) {
                old["count"] = json!(old["count"].as_u64().unwrap_or(1) + 1);
            } else {
                rows.push(row);
            }
        }
    }
    let _ = socket.close(None);
    Ok(rows)
}

pub fn read(roots: &[PathBuf]) -> V {
    let mut trees = Trees::new();
    let mut offline = Vec::new();
    for root in roots {
        match output(Command::new("git").arg("-C").arg(root).args([
            "worktree",
            "list",
            "--porcelain",
            "-z",
        ])) {
            Ok(raw) => add_trees(&String::from_utf8_lossy(&raw), &mut trees),
            Err(_) if !offline.contains(&"Git") => offline.push("Git"),
            _ => {}
        }
    }
    let mut rows = if trees.is_empty() {
        vec![]
    } else {
        codex(&trees).unwrap_or_else(|_| {
            offline.push("Codex");
            vec![]
        })
    };
    let tool = dirs::state_dir()
        .unwrap_or_else(|| dirs::home_dir().unwrap().join(".local/state"))
        .join("agent-routes/current/bin/agent-routes");
    let tool = if tool.is_file() {
        tool
    } else {
        "agent-routes".into()
    };
    match output(Command::new(tool).args(["bar", "--details"]))
        .ok()
        .and_then(|raw| serde_json::from_slice::<V>(&raw).ok())
    {
        Some(feed) => rows.extend(
            feed["workers"]
                .as_array()
                .into_iter()
                .flatten()
                .filter_map(|w| route(w, &trees)),
        ),
        None => offline.push("Agent Routes"),
    }
    rows.sort_by_key(|r| r["live"] != true);
    json!({"rows":rows,"offline":offline})
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn workers() {
        let mut trees = Trees::new();
        add_trees(
            "worktree /code/project\0branch refs/heads/feature/EX-42\0\0",
            &mut trees,
        );
        let mut worker =
            json!({"project":"project","state":"running","task":"review","worker":1,"run":"a"});
        assert_eq!(route(&worker, &trees).unwrap()["keys"], json!(["EX-42"]));
        worker["state"] = json!("done");
        assert!(route(&worker, &trees).is_none());
        worker["task"] = json!("EX-30");
        assert_eq!(route(&worker, &trees).unwrap()["keys"], json!(["EX-30"]));
        let thread = json!({"id":"1","cwd":"/code/project/src","status":{"type":"active","activeFlags":["waitingOnApproval"]},
            "gitInfo":{"branch":"dev/EX-10"},"preview":"private"});
        let row = codex_row(&thread, &trees).unwrap();
        assert_eq!(row["state"], "waitingOnApproval");
        assert_eq!(row["keys"], json!(["EX-10"]));
        assert!(!row.to_string().contains("private"));
    }
}
