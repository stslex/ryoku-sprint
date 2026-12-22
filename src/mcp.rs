//! Explicit, local discovery of environment *references*. Never evaluate
//! commands, return literal values or search arbitrary project directories.
use crate::tokens::variable_name;
use serde_json::Value as V;
use std::{collections::BTreeSet, fs, path::Path};

fn token_key(key: &str) -> bool {
    let key = key.to_ascii_lowercase();
    key.contains("token")
        || key.contains("api_key")
        || key.contains("api-key")
        || key.contains("apikey")
        || key == "authorization"
}

fn reference(raw: &str) -> Option<&str> {
    let s = raw.trim().strip_prefix("Bearer ").unwrap_or(raw.trim());
    let name = s
        .strip_prefix("${")
        .or_else(|| s.strip_prefix("{env:"))?
        .strip_suffix('}')?;
    let name = name.strip_prefix("env:").unwrap_or(name);
    let name = name.strip_prefix("env.").unwrap_or(name);
    variable_name(name).then_some(name)
}

fn candidates(file: &V, service: &str) -> BTreeSet<String> {
    let mut vars = BTreeSet::new();
    for servers in ["mcp_servers", "mcpServers", "mcp"] {
        let Some(table) = file[servers].as_object() else {
            continue;
        };
        for (alias, server) in table {
            let named = alias.to_lowercase().contains(service);
            if named
                && let Some(name) = server["bearer_token_env_var"]
                    .as_str()
                    .filter(|n| variable_name(n))
            {
                vars.insert(name.to_owned());
            }
            if let Some(names) = server["env_vars"].as_array() {
                for name in names.iter().filter_map(V::as_str).filter(|n| {
                    (named || n.to_lowercase().contains(service))
                        && token_key(n)
                        && variable_name(n)
                }) {
                    vars.insert(name.to_owned());
                }
            }
            for field in [
                "env",
                "environment",
                "http_headers",
                "headers",
                "env_http_headers",
            ] {
                let Some(map) = server[field].as_object() else {
                    continue;
                };
                for (key, value) in map {
                    if !(named || key.to_lowercase().contains(service)) || !token_key(key) {
                        continue;
                    }
                    let Some(raw) = value.as_str() else { continue };
                    let name = if field == "env_http_headers" {
                        variable_name(raw).then_some(raw)
                    } else {
                        reference(raw)
                    };
                    if let Some(name) = name {
                        vars.insert(name.to_owned());
                    }
                }
            }
        }
    }
    vars
}

fn read(path: &Path) -> Option<V> {
    let info = path.metadata().ok()?;
    if !info.is_file() || info.len() > 4_000_000 {
        return None;
    }
    let text = fs::read_to_string(path).ok()?;
    if path.extension()?.to_str()? == "toml" {
        let table = toml::from_str::<toml::Value>(&text).ok()?;
        serde_json::to_value(table).ok()
    } else {
        serde_json::from_str(&text).ok()
    }
}

pub fn find(service: &str) -> Vec<(String, &'static str)> {
    let Some(home) = dirs::home_dir() else {
        return vec![];
    };
    let codex = std::env::var_os("CODEX_HOME")
        .map(Into::into)
        .unwrap_or_else(|| home.join(".codex"));
    let config = dirs::config_dir().unwrap_or_else(|| home.join(".config"));
    let mut found = Vec::new();
    for (client, path) in [
        ("Codex", codex.join("config.toml")),
        ("Claude Code", home.join(".claude.json")),
        ("Gemini", home.join(".gemini/settings.json")),
        (
            "Antigravity",
            home.join(".gemini/antigravity/mcp_config.json"),
        ),
        ("OpenCode", config.join("opencode/opencode.json")),
        ("Claude", config.join("Claude/claude_desktop_config.json")),
    ] {
        if let Some(file) = read(&path) {
            found.extend(
                candidates(&file, service)
                    .into_iter()
                    .map(|name| (name, client)),
            );
        }
    }
    found
}

#[test]
fn shared_servers_and_hyphenated_headers_keep_only_explicit_references() {
    let doc = serde_json::json!({"mcpServers":{
        "atlassian":{"env_vars":["JIRA_API_TOKEN","BITBUCKET_API_TOKEN","JIRA_HOST"]},
        "jira":{"headers":{"X-API-Key":"{env:JIRA_KEY}","api-key":"literal"}}}});
    assert_eq!(
        candidates(&doc, "jira"),
        BTreeSet::from(["JIRA_API_TOKEN".into(), "JIRA_KEY".into()])
    );
    assert_eq!(
        candidates(&doc, "bitbucket"),
        BTreeSet::from(["BITBUCKET_API_TOKEN".into()])
    );
}

#[test]
fn explicit_env_references_only() {
    let doc = serde_json::json!({"mcp_servers":{
        "jira":{"bearer_token_env_var":"WORK_JIRA","env":{"API_KEY":"plain","OTHER_TOKEN":"${WORK_OTHER}","HOST":"https://example.org"}},
        "jenkins":{"env":{"TOKEN":"${env:JENKINS_API_TOKEN}"}},
        "other":{"env":{"TOKEN":"${UNRELATED}"}}}});
    assert_eq!(
        candidates(&doc, "jira"),
        BTreeSet::from(["WORK_JIRA".into(), "WORK_OTHER".into()])
    );
    assert_eq!(
        candidates(&doc, "jenkins"),
        BTreeSet::from(["JENKINS_API_TOKEN".into()])
    );
    assert!(candidates(&doc, "bitbucket").is_empty());
}
