//! Local metadata adapters. Only named columns from session indexes; no transcripts.
use crate::agents::output;
use serde_json::{Value as V, json};
use std::{
    env, fs,
    path::{Path, PathBuf},
    process::Command,
};

fn query(path: &Path, sql: &str) -> Option<Vec<V>> {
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

const CODEX: &str = r#"SELECT t.id, t.name title, t.cwd, t.git_branch branch, t.agent_role phase,
 t.agent_nickname nickname, t.model, t.reasoning_effort effort, t.tokens_used tokens, t.updated_at updated,
 CASE WHEN t.source='cli' THEN 'codex-cli' ELSE 'codex' END provider,
 coalesce(e.parent_thread_id,t.attached_thread_parent_id) parent,
 CASE WHEN t.archived THEN 'archived' WHEN r.first_unread_turn IS NOT NULL THEN 'unread'
 WHEN r.thread_id IS NOT NULL THEN 'read' ELSE 'idle' END raw
 FROM threads t LEFT JOIN thread_spawn_edges e ON e.child_thread_id=t.id
 LEFT JOIN thread_read_receipts r ON r.thread_id=t.id
 ORDER BY t.updated_at DESC LIMIT 100"#;
const AGY: &str = r#"SELECT conversation_id id, title, CASE WHEN json_valid(workspace_uris) THEN json_extract(workspace_uris,'$[0]') END cwd,
 CAST(strftime('%s',last_modified_time) AS INT) updated, step_count steps,
 parent_conversation_id parent, nesting_depth depth, agent_name phase,
 CASE WHEN killed THEN 'interrupted' ELSE status END raw
 FROM conversation_summaries ORDER BY last_modified_time DESC LIMIT 50"#;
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
 'unknown' raw FROM sessions ORDER BY updated_at DESC LIMIT 40"#;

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
    query(
        path,
        &format!("SELECT {} FROM threads {order} LIMIT 100", fields.join(",")),
    )
}

fn indexes(home: &Path) -> Vec<(PathBuf, &'static str, &'static str, &'static str)> {
    let data = env::var_os("XDG_DATA_HOME")
        .map(PathBuf::from)
        .unwrap_or_else(|| home.join(".local/share"));
    let codex = env::var_os("CODEX_HOME")
        .map(PathBuf::from)
        .unwrap_or_else(|| home.join(".codex"));
    let hermes = env::var_os("HERMES_HOME")
        .map(PathBuf::from)
        .unwrap_or_else(|| home.join(".hermes"));
    let mut list = vec![
        (codex.join("state_5.sqlite"), "codex", "", CODEX),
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
fn claude(home: &Path, items: &mut Vec<V>) {
    let dir = env::var_os("CLAUDE_CONFIG_DIR")
        .map(PathBuf::from)
        .unwrap_or_else(|| home.join(".claude"));
    for file in entries(&dir.join("sessions")) {
        if !file.extension().is_some_and(|s| s == "json")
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
            && cfg!(target_os = "linux")
            && v["pid"]
                .as_u64()
                .is_some_and(|pid| !Path::new("/proc").join(pid.to_string()).exists())
        {
            raw = "done";
        }
        items.push(json!({"provider":"claude","id":v["sessionId"],"title":v["name"],"cwd":v["cwd"],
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
        let mut parts = line.split_whitespace();
        let Some(pid) = parts.next().and_then(|s| s.parse::<u32>().ok()) else {
            continue;
        };
        let name = Path::new(parts.next().unwrap_or(""))
            .file_name()
            .and_then(|s| s.to_str())
            .unwrap_or_default();
        let provider = match name {
            "gemini" | "gemini-cli" => "gemini",
            "goose" => "goose",
            "aider" => "aider",
            "cursor-agent" => "cursor",
            "copilot" => "copilot",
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
        let Some(mut rows) = query(&path, sql).or_else(|| {
            if provider == "codex" {
                basic_codex(&path)
            } else {
                None
            }
        }) else {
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
    use super::*;
    #[test]
    fn antigravity_keeps_rows_with_incomplete_workspace_metadata() {
        let sql = format!(
            r#"WITH conversation_summaries(conversation_id,title,workspace_uris,last_modified_time,
        step_count,parent_conversation_id,nesting_depth,agent_name,killed,status,preview) AS (VALUES
        ('abc','Review','["file:///tmp/demo"]','2026-03-01 15:10:00',2,null,0,'assistant',0,'CASCADE_RUN_STATUS_RUNNING','private'),
        ('def','Follow-up','',null,1,'abc',1,null,0,'CASCADE_RUN_STATUS_IDLE','private')) {AGY}"#
        );
        let rows = query(Path::new(":memory:"), &sql).unwrap();
        assert_eq!(rows.len(), 2);
        assert!(rows[1]["cwd"].is_null());
        assert_eq!(rows[1]["parent"], "abc");
        assert!(rows[0].get("preview").is_none());
    }
    #[test]
    fn codex_receipts_and_nested_sessions() {
        let sql = format!(
            r#"WITH threads(id,name,cwd,git_branch,agent_role,agent_nickname,model,reasoning_effort,tokens_used,
        updated_at,source,attached_thread_parent_id,archived,first_user_message) AS
        (VALUES ('a','Fix crash','/tmp','feat/EX-33',null,null,'agent','high',120,12,'cli',null,0,'private'),
        ('b','Root cause','/tmp',null,'review',null,'agent','high',20,10,'vscode',null,0,'private')),
        thread_spawn_edges(child_thread_id,parent_thread_id) AS (VALUES('b','a')),
        thread_read_receipts(thread_id,first_unread_turn) AS (VALUES ('a',1),('b',null)) {CODEX}"#
        );
        let r = query(Path::new(":memory:"), &sql).unwrap();
        assert_eq!(r[0]["raw"], "unread");
        assert_eq!(r[0]["provider"], "codex-cli");
        assert_eq!(r[1]["raw"], "read");
        assert_eq!(r[1]["parent"], "a");
        assert!(!json!(r).to_string().contains("private"));
    }
}
