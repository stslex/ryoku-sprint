//! Local metadata adapters. Only named columns from session indexes; no transcripts.
use crate::agents::output;
use serde_json::{Value as V, json};
use std::{
    env, fs,
    path::{Path, PathBuf},
    process::Command,
};

fn query(path: &Path, sql: &str) -> Option<Vec<V>> {
    let rows = read_index(path.as_os_str(), sql);
    #[cfg(target_os = "macos")]
    if rows.is_none() {
        return closed_index(path, sql);
    }
    rows
}

// A checkpointed WAL database may have no sidecars. The system CLI then
// refuses -readonly because it cannot create shared memory. Never bypass
// SQLite's locks on an active index, or consume a snapshot that changed.
#[cfg(target_os = "macos")]
fn closed_index(path: &Path, sql: &str) -> Option<Vec<V>> {
    use std::os::unix::fs::MetadataExt;
    let path = path.canonicalize().ok()?;
    let revision = || {
        for suffix in ["-wal", "-shm", "-journal"] {
            let mut sidecar = path.as_os_str().to_os_string();
            sidecar.push(suffix);
            if Path::new(&sidecar).try_exists().ok()? {
                return None;
            }
        }
        let info = path.metadata().ok()?;
        Some((
            info.dev(),
            info.ino(),
            info.len(),
            info.mtime(),
            info.mtime_nsec(),
        ))
    };
    let before = revision()?;
    let mut uri = url::Url::from_file_path(&path).ok()?;
    uri.set_query(Some("mode=ro&immutable=1"));
    let result = read_index(uri.as_str().as_ref(), sql)?;
    (before == revision()?).then_some(result)
}

fn read_index(path: &std::ffi::OsStr, sql: &str) -> Option<Vec<V>> {
    let raw = output(
        Command::new("sqlite3")
            .args(["-batch", "-readonly", "-init", "/dev/null", "-json"])
            .arg(path)
            .arg(sql),
    )
    .ok()?;
    if raw.is_empty() {
        Some(vec![])
    } else {
        serde_json::from_slice(&raw).ok()
    }
}

// Roles and spawn edges are absent for some internal Codex workers. Inspect the
// structured source as well, both in the full query and in the old-schema path.
const CODEX: &str = r#"SELECT t.id, t.name title, t.cwd, t.git_branch branch, t.agent_role phase,
 t.agent_nickname nickname, t.model, t.reasoning_effort effort, t.tokens_used tokens, t.updated_at updated,
 t.source, t.thread_source kind,
 CASE WHEN t.source='cli' THEN 'codex-cli' ELSE 'codex' END provider,
 coalesce(e.parent_thread_id,t.attached_thread_parent_id) parent,
 CASE WHEN t.archived THEN 'archived' WHEN r.first_unread_turn IS NOT NULL THEN 'unread'
 WHEN r.thread_id IS NOT NULL THEN 'read' ELSE 'idle' END raw
 FROM threads t LEFT JOIN thread_spawn_edges e ON e.child_thread_id=t.id
 LEFT JOIN thread_read_receipts r ON r.thread_id=t.id
 WHERE coalesce(t.thread_source,'') <> 'guardian_review'
 ORDER BY t.updated_at DESC LIMIT 100"#;
fn legacy_codex(sql: &str) -> String {
    sql.replace("t.thread_source kind,", "").replace(
        "WHERE coalesce(t.thread_source,'') <> 'guardian_review'",
        "",
    )
}

fn codex_index(home: &Path) -> PathBuf {
    env::var_os("CODEX_HOME")
        .map(PathBuf::from)
        .unwrap_or_else(|| home.join(".codex"))
        .join("state_5.sqlite")
}

// A loaded thread can be outside the recent non-internal page. Check IDs with
// missing live classifications against the index before admitting them.
pub fn guardian_ids<'a>(ids: impl Iterator<Item = &'a str>) -> std::collections::BTreeSet<String> {
    let mut hidden = std::collections::BTreeSet::new();
    let Some(home) = dirs::home_dir() else {
        return hidden;
    };
    let path = codex_index(&home);
    if !path.is_file() {
        return hidden;
    }
    let ids = ids
        .filter(|id| crate::agents::valid_id(id))
        .collect::<Vec<_>>();
    for batch in ids.chunks(100) {
        let sql = format!(
            "SELECT id FROM threads WHERE thread_source = 'guardian_review' AND id IN ('{}')",
            batch.join("','")
        );
        for row in query(&path, &sql).unwrap_or_default() {
            if let Some(id) = row["id"].as_str() {
                hidden.insert(id.to_owned());
            }
        }
    }
    hidden
}

const AGY_OWNER: &str = r#"source='CORTEX_TRAJECTORY_SOURCE_CLI' explicit_cli,
 CASE WHEN source='CORTEX_TRAJECTORY_SOURCE_CLI' OR rtrim(app_data_dir,'/') LIKE '%antigravity-cli' THEN 'agy'
 WHEN rtrim(app_data_dir,'/') LIKE '%antigravity' THEN 'antigravity' END owner,"#;
const AGY: &str = r#"conversation_id id, title, CASE WHEN json_valid(workspace_uris) THEN json_extract(workspace_uris,'$[0]') END cwd,
 CAST(strftime('%s',last_modified_time) AS INT) updated, step_count steps,
 parent_conversation_id parent, nesting_depth depth, agent_name phase,
 CASE WHEN killed THEN 'interrupted' ELSE status END raw
 FROM conversation_summaries ORDER BY last_modified_time DESC LIMIT 50"#;

fn antigravity_query(path: &Path) -> Option<Vec<V>> {
    // Older indexes have no owner metadata. Keep the client from the index.
    query(path, &format!("SELECT {AGY_OWNER} {AGY}"))
        .or_else(|| query(path, &format!("SELECT {AGY}")))
}
const HERMES: &str = r#"SELECT id,title,cwd,git_branch branch,model,parent_session_id parent,
 CAST(coalesce(last_activity_at,ended_at,started_at) AS INT) updated, source phase,
 input_tokens+output_tokens tokens,tool_call_count steps,
 CASE WHEN archived THEN 'archived' WHEN last_read_at >= last_activity_at THEN 'read'
 WHEN end_reason IN ('error','failed','interrupted') THEN 'failed'
 WHEN ended_at IS NOT NULL THEN 'done' ELSE 'unknown' END raw
 FROM sessions WHERE hidden IS NOT 1 AND source IN ('cli','local','desktop','gui','oneshot','api','acp','agent')
 ORDER BY updated DESC LIMIT 50"#;
const OPEN_CODE: &str = r#"SELECT id,title,directory cwd,parent_id parent, time_updated/1000 updated,agent phase,
 CASE WHEN json_valid(model) THEN json_extract(model,'$.id') END model,
 CASE WHEN json_valid(model) THEN json_extract(model,'$.providerID') END backend,
 tokens_input+tokens_output tokens,
 CASE WHEN time_archived IS NOT NULL THEN 'archived' ELSE 'unknown' END raw
 FROM session ORDER BY time_updated DESC LIMIT 50"#;
const ZCODE: &str = r#"SELECT task_id id,coalesce(title,cli_title) title,coalesce(worktree_root,workspace_path) cwd,
 model,mode phase,updated_at/1000 updated,
 CASE WHEN archived THEN 'archived' WHEN unread_at IS NOT NULL THEN 'unread'
 WHEN task_status='completed' THEN 'read' ELSE coalesce(nullif(task_status,''),'unknown') END raw
 FROM tasks WHERE deleted IS NOT 1 ORDER BY updated_at DESC LIMIT 50"#;
const COPILOT: &str = r#"SELECT id,summary title,cwd,branch,CAST(strftime('%s',updated_at) AS INT) updated,
 'unknown' raw FROM sessions s
 WHERE EXISTS (SELECT 1 FROM turns t WHERE t.session_id=s.id)
 ORDER BY updated_at DESC LIMIT 40"#;

fn basic_codex(path: &Path) -> Option<Vec<V>> {
    let columns = query(path, "SELECT name FROM pragma_table_info('threads')")?;
    let has = |name: &str| columns.iter().any(|r| r["name"] == name);
    if !has("id") {
        return None;
    }
    let mut fields = vec!["id"];
    for (col, expression) in [
        ("name", "name title"),
        ("cwd", "cwd"),
        ("git_branch", "git_branch branch"),
        ("agent_role", "agent_role phase"),
        ("updated_at", "updated_at updated"),
        ("model", "model"),
        ("source", "source"),
        ("thread_source", "thread_source kind"),
        (
            "attached_thread_parent_id",
            "attached_thread_parent_id parent",
        ),
        (
            "source",
            "CASE WHEN source='cli' THEN 'codex-cli' ELSE 'codex' END provider",
        ),
        (
            "archived",
            "CASE WHEN archived THEN 'archived' ELSE 'unknown' END raw",
        ),
    ] {
        if has(col) {
            fields.push(expression);
        }
    }
    let order = if has("updated_at") {
        "ORDER BY updated_at DESC"
    } else {
        ""
    };
    let visible = if has("thread_source") {
        "WHERE coalesce(thread_source,'') <> 'guardian_review'"
    } else {
        ""
    };
    query(
        path,
        &format!(
            "SELECT {} FROM threads {visible} {order} LIMIT 100",
            fields.join(",")
        ),
    )
}

fn indexes(home: &Path) -> Vec<(PathBuf, &'static str, &'static str, &'static str)> {
    let data = env::var_os("XDG_DATA_HOME")
        .map(PathBuf::from)
        .unwrap_or_else(|| home.join("./.local/share"));
    let hermes = env::var_os("HERMES_HOME")
        .map(PathBuf::from)
        .unwrap_or_else(|| home.join(".hermes"));
    let mut list = vec![
        (codex_index(home), "codex", "", CODEX),
        (
            home.join(".gemini/antigravity/conversation_summaries.db"),
            "antigravity",
            "antigravity",
            AGY,
        ),
        (
            home.join(".gemini/antigravity-cli/conversation_summaries.db"),
            "antigravity",
            "agy",
            AGY,
        ),
        (
            data.join("opencode/opencode.db"),
            "opencode",
            "opencode",
            OPEN_CODE,
        ),
        (
            data.join("opencode/opencode-stable.db"),
            "opencode",
            "opencode-stable",
            OPEN_CODE,
        ),
        (
            home.join(".zcode/v2/tasks-index.sqlite"),
            "zai",
            "zai",
            ZCODE,
        ),
        (
            home.join(".copilot/session-store.db"),
            "copilot",
            "copilot",
            COPILOT,
        ),
        (hermes.join("state.db"), "hermes", "hermes", HERMES),
    ];
    for dir in entries(&hermes.join("profiles")) {
        list.push((dir.join("state.db"), "hermes", "hermes-profile", HERMES));
    }
    list
}
fn entries(path: &Path) -> impl Iterator<Item = PathBuf> {
    fs::read_dir(path)
        .into_iter()
        .flatten()
        .flatten()
        .filter(|e| e.file_type().is_ok_and(|ty| !ty.is_symlink()))
        .map(|e| e.path())
}
fn process_gone(pid: u64) -> bool {
    #[cfg(target_os = "macos")]
    {
        if pid == 0 || pid > i32::MAX as u64 {
            return false;
        }
        // A missing process can turn a stale "active" session into a finished one.
        // A permission error alone cannot.
        crate::agents::local_environment(&mut Command::new("/bin/ps"))
            .args(["-p", &pid.to_string(), "-o", "pid="])
            .output()
            .is_ok_and(|o| o.status.code() == Some(1) && o.stderr.is_empty() && o.stdout.is_empty())
    }
    #[cfg(not(target_os = "macos"))]
    {
        cfg!(target_os = "linux") && !Path::new("/proc").join(pid.to_string()).exists()
    }
}
fn claude(home: &Path, items: &mut Vec<V>) {
    let dir = env::var_os("CLAUDE_CONFIG_DIR")
        .map(PathBuf::from)
        .unwrap_or_else(|| home.join(".claude"));
    for file in entries(&dir.join("sessions")) {
        if file.extension().is_none_or(|s| s != "json")
            || !file.metadata().is_ok_and(|m| m.len() < 65536)
        {
            continue;
        }
        let Some(v) = fs::read(file)
            .ok()
            .and_then(|b| serde_json::from_slice::<V>(&b).ok())
        else {
            continue;
        };
        let updated = v["updatedAt"].as_i64().unwrap_or_default();
        let mut raw = v["status"].as_str().unwrap_or("unknown");
        if matches!(raw, "active" | "running" | "working" | "busy" | "waiting")
            && v["pid"].as_u64().is_some_and(process_gone)
        {
            raw = "done";
        }
        items.push(json!({"provider":"claude","id":v["sessionId"],"title":v["name"],"cwd":v["cwd"],
            "parent":v["parentSessionId"],"nested":v["kind"]=="subagent",
            "raw":raw,"updated":if updated>10000000000{updated/1000}else{updated},"phase":v["kind"]}));
    }
}

// Process-only fallback for tools with no stable session index. A running client
// does not prove a running turn. Do not query command arguments or environments.
fn clients(items: &mut Vec<V>) {
    let Ok(bytes) = output(Command::new("ps").args(["-x", "-o", "pid=,comm="])) else {
        return;
    };
    for line in String::from_utf8_lossy(&bytes).lines() {
        let Some((number, comm)) = line.trim().split_once(char::is_whitespace) else {
            continue;
        };
        let Ok(pid) = number.parse::<u32>() else {
            continue;
        };
        let name = Path::new(comm.trim())
            .file_name()
            .and_then(|s| s.to_str())
            .unwrap_or_default();
        let provider = match name {
            "gemini" | "gemini-cli" => "gemini",
            "goose" => "goose",
            "aider" => "aider",
            "cursor-agent" => "cursor",
            // A background Copilot client can create empty session records.
            // Its process alone provides no evidence of an interactive turn.
            "copilot" => continue,
            "claude" => "claude",
            "opencode" => "opencode",
            "hermes" => "hermes",
            "agy" | ".agy-unwrapped" => "antigravity",
            _ => continue,
        };
        if items
            .iter()
            .any(|a| a["provider"] == provider && a["client"] != "process")
        {
            continue;
        }
        #[cfg(target_os = "macos")]
        let cwd = output(Command::new("/usr/sbin/lsof").args([
            "-nP",
            "-a",
            "-p",
            &pid.to_string(),
            "-d",
            "cwd",
            "-Fn",
        ]))
        .ok()
        .and_then(|v| String::from_utf8(v).ok())
        .and_then(|v| {
            v.lines()
                .find(|line| line.starts_with("n/"))
                .map(|s| s[1..].to_string())
        });
        #[cfg(not(target_os = "macos"))]
        let cwd = fs::read_link(format!("/proc/{pid}/cwd"))
            .ok()
            .and_then(|p| p.into_os_string().into_string().ok());
        items.push(json!({"provider":provider,"client":"process","id":format!("{provider}-{pid}"),"raw":"process",
            "title":format!("{name} · PID {pid}"),"cwd":cwd,"activity":"Клиент запущен"}));
    }
}
pub fn metadata(offline: &mut Vec<&'static str>) -> Vec<V> {
    let mut items = Vec::new();
    let Some(home) = dirs::home_dir() else {
        return items;
    };
    for (path, provider, client, sql) in indexes(&home) {
        if !path.is_file() {
            continue;
        }
        let rows = match provider {
            "antigravity" => antigravity_query(&path),
            "codex" => query(&path, sql)
                .or_else(|| query(&path, &legacy_codex(sql)))
                .or_else(|| basic_codex(&path)),
            _ => query(&path, sql),
        };
        let Some(mut rows) = rows else {
            if !offline.contains(&provider) {
                offline.push(provider);
            }
            continue;
        };
        for r in &mut rows {
            if r["provider"].is_null() {
                r["provider"] = json!(provider);
            }
            if !client.is_empty() {
                r["client"] = json!(client);
            }
            if client == "hermes-profile" {
                r["profile"] = json!(
                    path.parent()
                        .and_then(Path::file_name)
                        .and_then(|v| v.to_str())
                );
            }
            if r["backend"].as_str().is_some_and(|s| {
                matches!(
                    s,
                    "zai" | "zhipuai" | "zai-coding-plan" | "zhipuai-coding-plan"
                )
            }) {
                r["provider"] = json!("zai");
            }
            if provider == "antigravity" {
                if matches!(r["owner"].as_str(), Some("agy" | "antigravity")) {
                    r["client"] = r["owner"].clone();
                }
                if let Some(path) = r["cwd"]
                    .as_str()
                    .and_then(|s| url::Url::parse(s).ok())
                    .and_then(|u| u.to_file_path().ok())
                {
                    r["cwd"] = json!(path.to_str());
                }
                if r["depth"].as_i64().unwrap_or(0) > 0 {
                    r["nested"] = json!(true);
                }
            }
        }
        items.append(&mut rows);
    }
    claude(&home, &mut items);
    clients(&mut items);
    items
}

#[cfg(test)]
mod tests {
    #[cfg(target_os = "macos")]
    #[test]
    fn closed_wal_fallback_refuses_live_sidecars() {
        struct Fixture(PathBuf);
        impl Drop for Fixture {
            fn drop(&mut self) {
                let _ = fs::remove_dir_all(&self.0);
            }
        }
        let dir = std::env::temp_dir().join(format!("sprint closed-{}", std::process::id()));
        fs::create_dir(&dir).unwrap();
        let fixture = Fixture(dir);
        let original = fixture.0.join("original.db");
        let path = fixture.0.join("checkpoint.db");
        assert!(std::process::Command::new("sqlite3").args(["-init","/dev/null"]).arg(&original)
            .arg("PRAGMA journal_mode=WAL; CREATE TABLE items (id INT); INSERT INTO items VALUES(1); PRAGMA wal_checkpoint(TRUNCATE);")
            .output().unwrap().status.success());
        fs::copy(original, &path).unwrap();
        let sql = "SELECT id FROM items";
        assert_eq!(super::closed_index(&path, sql).unwrap()[0]["id"], 1);
        for suffix in ["-wal", "-shm", "-journal"] {
            let sidecar = format!("{}{suffix}", path.display());
            std::fs::File::create_new(&sidecar).unwrap();
            assert!(super::closed_index(&path, sql).is_none());
            std::fs::remove_file(sidecar).unwrap();
        }
    }
    #[test]
    fn copilot_ignores_background_records_before_applying_limit() {
        let path = std::env::temp_dir().join(format!("sprint-copilot-{}.db", std::process::id()));
        let status=std::process::Command::new("sqlite3").args(["-init","/dev/null"]).arg(&path).arg(
            "CREATE TABLE sessions (id TEXT, summary TEXT, cwd TEXT, branch TEXT, updated_at TEXT);
             CREATE TABLE turns (session_id TEXT);
             INSERT INTO sessions VALUES ('a','Real task',NULL,NULL,'2025-01-01'),('b','   ',NULL,NULL,'2025-01-02');
             INSERT INTO turns VALUES ('a'),('b');
             WITH RECURSIVE seq(x) AS (SELECT 1 UNION ALL SELECT x+1 FROM seq WHERE x<80)
             INSERT INTO sessions SELECT x,'Placeholder',NULL,NULL,'2025-02-01' FROM seq;").status().unwrap();
        assert!(status.success());
        let rows = super::query(&path, super::COPILOT).unwrap();
        let _ = std::fs::remove_file(path);
        assert_eq!(rows.len(), 2);
        assert_eq!(rows[0]["id"], "b");
        assert_eq!(rows[1]["id"], "a");
    }
    use super::*;
    #[test]
    fn antigravity_keeps_rows_with_incomplete_workspace_metadata() {
        let sql = format!(
            r#"WITH conversation_summaries(conversation_id,title,workspace_uris,last_modified_time,
        step_count,parent_conversation_id,nesting_depth,agent_name,killed,status,preview,source,app_data_dir) AS (VALUES
        ('abc','Review','["file:///tmp/demo"]','2026-03-01 15:10:00',2,null,0,'assistant',0,'CASCADE_RUN_STATUS_RUNNING','private','CORTEX_TRAJECTORY_SOURCE_CLI',null),
        ('def','Follow-up','',null,1,'abc',1,null,0,'CASCADE_RUN_STATUS_IDLE','private','','/tmp/antigravity/')) SELECT {AGY_OWNER} {AGY}"#
        );
        let rows = query(Path::new(":memory:"), &sql).unwrap();
        assert_eq!(rows.len(), 2);
        assert_eq!(rows[0]["owner"], "agy");
        assert_eq!(rows[0]["explicit_cli"], 1);
        assert_eq!(rows[1]["owner"], "antigravity");
        assert!(rows[1]["cwd"].is_null());
        assert_eq!(rows[1]["parent"], "abc");
        assert!(rows[0].get("preview").is_none());
        let old = sql
            .replace(",source,app_data_dir", "")
            .replace(",'CORTEX_TRAJECTORY_SOURCE_CLI',null", "")
            .replace(",'','/tmp/antigravity/'", "")
            .replace(AGY_OWNER, "");
        let legacy = query(Path::new(":memory:"), &old).unwrap();
        assert_eq!(legacy.len(), 2);
        assert_eq!(legacy[1]["parent"], "abc");
        assert!(legacy[0].get("owner").is_none());
    }
    #[test]
    fn codex_receipts_and_nested_sessions() {
        let sql = format!(
            r#"WITH threads(id,name,cwd,git_branch,agent_role,agent_nickname,model,reasoning_effort,tokens_used,
        updated_at,source,attached_thread_parent_id,archived,first_user_message,thread_source) AS
        (VALUES ('a','Fix crash','/tmp','feat/EX-33',null,null,'agent','high',120,12,'cli',null,0,'private','user'),
        ('c','Internal',null,null,null,null,null,null,null,14,'exec',null,0,'private','guardian_review'),
        ('b','Root cause','/tmp',null,'review',null,'agent','high',20,10,'vscode',null,0,'private','subagent')),
        thread_spawn_edges(child_thread_id,parent_thread_id) AS (VALUES('b','a')),
        thread_read_receipts(thread_id,first_unread_turn) AS (VALUES ('a',1),('b',null)) {CODEX}"#
        );
        let r = query(Path::new(":memory:"), &sql).unwrap();
        assert_eq!(r.len(), 2);
        assert_eq!(r[0]["raw"], "unread");
        assert_eq!(r[0]["provider"], "codex-cli");
        assert_eq!(r[1]["raw"], "read");
        assert_eq!(r[1]["parent"], "a");
        assert!(!json!(r).to_string().contains("private"));
        let old = legacy_codex(&sql)
            .replace(",thread_source)", ")")
            .replace(",'user')", ")")
            .replace(",'guardian_review')", ")")
            .replace(",'subagent')", ")");
        let legacy = query(Path::new(":memory:"), &old).unwrap();
        assert_eq!(legacy[1]["raw"], "unread");
        assert_eq!(legacy[2]["raw"], "read");
        assert_eq!(legacy[2]["parent"], "a");
    }
}
