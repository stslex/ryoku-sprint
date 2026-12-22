use crate::agents::valid_id;
use anyhow::{Context, Result, ensure};
use serde::{Deserialize, Serialize};
use serde_json::{Value as V, json};
use std::{
    collections::BTreeMap,
    fs,
    io::Write,
    os::unix::fs::{DirBuilderExt, OpenOptionsExt},
    path::PathBuf,
};

pub fn defaults() -> V {
    json!({
        "barIssues":true,"barPrs":true,"barAgents":true,"barAttention":true,"showDrafts":false,
        "showDone":true,"showBlocked":true,"showReview":true,"showActive":true,"showTodo":true,
        "showUnlinked":true,"showNested":true,"showFinished":true,"showRead":true,"showArchived":false,
        "showNames":true,"showBranch":true,"showProject":true,"showModel":true,"showActivity":true,"showAgentState":true,
        "notifyBuildSuccess":true,"notifyBuildFailure":true,"notifyAgentDone":true,"notifyAgentWaiting":true,
        "notifyReview":false,"notifyInBar":true,"notifyDesktop":false,"rememberTab":true,"animateTabs":true,"showAgents":true,
        "groupMode":"thread","hiddenProviders":[],"hiddenStates":[],"barIssueMode":"remaining",
        "barPrMode":"open","refreshMinutes":3,"noticeSeconds":15
    })
}
pub fn clean(settings: &V) -> V {
    let mut result = defaults();
    for (key, value) in result.as_object_mut().unwrap() {
        let next = &settings[key.as_str()];
        if value.is_boolean() && next.is_boolean() {
            *value = next.clone();
        }
    }
    for (k, options) in [
        ("groupMode", &["thread", "merge", "separate"][..]),
        ("barIssueMode", &["remaining", "active", "review"]),
        ("barPrMode", &["open", "attention", "failed", "running"]),
    ] {
        if let Some(value) = settings[k].as_str()
            && options.contains(&value)
        {
            result[k] = json!(value);
        }
    }
    for (key, min, max) in [("refreshMinutes", 1, 30), ("noticeSeconds", 5, 120)] {
        if let Some(n) = settings[key].as_u64() {
            result[key] = json!(n.clamp(min, max));
        }
    }
    for (k, options) in [
        (
            "hiddenProviders",
            &[
                "codex",
                "codex-cli",
                "antigravity",
                "hermes",
                "zai",
                "opencode",
                "claude",
                "gemini",
                "copilot",
                "routes",
                "other",
            ][..],
        ),
        (
            "hiddenStates",
            &[
                "running", "ready", "read", "unread", "unknown", "waiting", "failed", "archived",
            ],
        ),
    ] {
        if let Some(a) = settings[k].as_array() {
            result[k] = json!(
                options
                    .iter()
                    .filter(|v| a.iter().any(|i| i == **v))
                    .collect::<Vec<_>>()
            );
        }
    }
    result
}
#[derive(Clone, Serialize, Deserialize, Default)]
#[serde(default)]
pub struct Preferences {
    pub options: V,
    pub tab: u8,
    pub marks: BTreeMap<String, (i64, String)>,
}
impl Preferences {
    pub fn migrate_opt_out() -> Result<()> {
        if !Self::dir()?.join("ui.json").try_exists()? {
            let mut initial = Self::load();
            initial.options["showAgents"] = json!(false);
            initial.save()?;
        }
        Ok(())
    }
    fn dir() -> Result<PathBuf> {
        Ok(dirs::config_dir().context("config")?.join("sprintctl"))
    }
    pub fn load() -> Self {
        let mut ui = Self::dir()
            .ok()
            .and_then(|d| fs::read(d.join("ui.json")).ok())
            .and_then(|data| serde_json::from_slice::<Self>(&data).ok())
            .unwrap_or_default();
        ui.options = clean(&ui.options);
        ui.tab = ui.tab.min(2);
        ui
    }
    pub fn mark(&mut self, row: &V, mode: &str) -> Result<()> {
        let id = row["identity"].as_str().context("session")?;
        ensure!(valid_id(id) && matches!(mode, "read" | "archived" | "unread" | "restore"));
        if mode == "restore" && row["state"] != "archived" {
            self.marks.remove(id);
        } else {
            self.marks.insert(
                id.into(),
                (
                    row["updated"].as_i64().unwrap_or_default(),
                    if mode == "restore" { "read" } else { mode }.into(),
                ),
            );
        }
        Ok(())
    }
    pub fn save(&self) -> Result<()> {
        let dir = Self::dir()?;
        fs::DirBuilder::new()
            .mode(0o700)
            .recursive(true)
            .create(&dir)?;
        let tmp = dir.join(format!(
            "tmp-{}-{}",
            std::process::id(),
            std::time::SystemTime::now()
                .duration_since(std::time::UNIX_EPOCH)?
                .as_nanos()
        ));
        let mut file = fs::OpenOptions::new()
            .create_new(true)
            .write(true)
            .mode(0o600)
            .open(&tmp)?;
        let result = (|| -> Result<()> {
            file.write_all(&serde_json::to_vec(self)?)?;
            fs::rename(&tmp, dir.join("ui.json"))?;
            Ok(())
        })();
        if result.is_err() {
            let _ = fs::remove_file(tmp);
        }
        result
    }
}
#[test]
fn settings_allowlist() {
    let p = clean(
        &json!({"jira":"private","showDrafts":true,"groupMode":"invalid","noticeSeconds":999,"hiddenProviders":["abc","claude"]}),
    );
    assert!(p.get("jira").is_none());
    assert_eq!(p["showDrafts"], true);
    assert_eq!(p["groupMode"], "thread");
    assert_eq!(p["noticeSeconds"], 120);
    assert_eq!(p["hiddenProviders"], json!(["claude"]));
}
