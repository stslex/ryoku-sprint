//! Supported user settings locations and literal environment references.
use crate::tokens::variable_name;
use serde_json::Value as V;
use std::{fs, path::Path};

pub(crate) fn reference(raw: &str) -> Option<&str> {
    let s = raw.trim().strip_prefix("Bearer ").unwrap_or(raw.trim());
    let name = s
        .strip_prefix("${")
        .or_else(|| s.strip_prefix("{env:"))?
        .strip_suffix('}')?;
    let name = name.strip_prefix("env:").unwrap_or(name);
    let name = name.strip_prefix("env.").unwrap_or(name);
    variable_name(name).then_some(name)
}

pub(crate) fn read(path: &Path) -> Option<V> {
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

pub(crate) fn locations() -> Vec<(&'static str, std::path::PathBuf)> {
    let Some(home) = dirs::home_dir() else {
        return vec![];
    };
    let codex = std::env::var_os("CODEX_HOME")
        .map(Into::into)
        .unwrap_or_else(|| home.join(".codex"));
    let config = dirs::config_dir().unwrap_or_else(|| home.join(".config"));
    #[cfg(target_os = "macos")]
    let opencode = std::env::var_os("XDG_CONFIG_HOME")
        .map(std::path::PathBuf::from)
        .unwrap_or_else(|| home.join(".config"));
    #[cfg(not(target_os = "macos"))]
    let opencode = config.clone();
    vec![
        ("Codex", codex.join("config.toml")),
        ("Claude Code", home.join(".claude.json")),
        ("Gemini", home.join(".gemini/settings.json")),
        (
            "Antigravity",
            home.join(".gemini/antigravity/mcp_config.json"),
        ),
        ("OpenCode", opencode.join("opencode/opencode.json")),
        ("Claude", config.join("Claude/claude_desktop_config.json")),
    ]
}

#[test]
fn allows_only_simple_variable_references() {
    assert_eq!(reference("${JIRA_TOKEN}"), Some("JIRA_TOKEN"));
    assert_eq!(reference("{env:JIRA_TOKEN}"), Some("JIRA_TOKEN"));
    assert!(reference("plain").is_none());
    assert!(reference("$(cmd)").is_none());
}
