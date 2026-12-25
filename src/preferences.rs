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

const EVENTS: [&str; 6] = [
    "notifyBuildSuccess",
    "notifyBuildFailure",
    "notifyReview",
    "notifyApprovalReached",
    "notifyAgentDone",
    "notifyAgentWaiting",
];
const CHANNELS: [(&str, &str); 3] = [
    ("bar", "notifyInBar"),
    ("desktop", "notifyDesktop"),
    ("history", "notifyHistory"),
];
const STATES: [&str; 8] = [
    "running", "ready", "read", "unread", "unknown", "waiting", "failed", "archived",
];

pub fn defaults() -> V {
    clean(&V::Null)
}

fn base_options() -> V {
    json!({
        "barIssues":true,"barPrs":true,"barAgents":true,"barAttention":true,"showDrafts":false,
        "showDone":true,"showBlocked":true,"showReview":true,"showActive":true,"showTodo":true,
        "showUnlinked":true,"showNested":false,"showOrchestrated":true,
        "showNames":true,"showBranch":true,"showProject":true,"showModel":true,"showActivity":true,"showAgentState":true,
        "notifyBuildSuccess":true,"notifyBuildFailure":true,"notifyAgentDone":true,"notifyAgentWaiting":true,
        "approvalMode":"all","approvalTarget":2,"limitProviders":[],"notifyApprovalReached":true,
        "notifyReview":false,"notifyInBar":true,"notifyDesktop":false,"notifyHistory":true,
        "rememberTab":true,"animateTabs":true,"showAgents":true,"prioritize":true,
        "density":"comfort","barStyle":"compact","barAgentMode":"active",
        "groupMode":"thread","hiddenProviders":[],"hiddenStates":["archived"],"barIssueMode":"remaining",
        "barPrMode":"open","refreshMinutes":3,"noticeSeconds":15
    })
}

// Old profiles used one flag per event and a pair of global destinations. New
// profiles control each cell independently. Derive the old summary flags from
// the matrix so they can never override an explicitly selected destination.
fn delivery(settings: &V, result: &mut V) {
    for kind in EVENTS {
        for (channel, global) in CHANNELS {
            let enabled = if let Some(rule) = settings["delivery"].get(kind) {
                rule[channel] == true
            } else if kind == "notifyApprovalReached" && settings[kind].is_null() {
                channel != "desktop" && result[global] == true
            } else {
                result[kind] == true && result[global] == true
            };
            result["delivery"][kind][channel] = json!(enabled);
        }
        result[kind] = json!(
            CHANNELS
                .iter()
                .any(|(channel, _)| result["delivery"][kind][*channel] == true)
        );
    }
    for (channel, global) in CHANNELS {
        result[global] = json!(
            EVENTS
                .iter()
                .any(|kind| result["delivery"][*kind][channel] == true)
        );
    }
}

// In v1 a row had to pass both the individual filters and the group switches.
// Collapse that intersection once so changing one checkbox can show it again.
fn hidden_states(settings: &V) -> V {
    let hidden = settings["hiddenStates"].as_array();
    let legacy = ["showFinished", "showRead", "showArchived"]
        .iter()
        .any(|k| settings[*k].is_boolean());
    json!(
        STATES
            .into_iter()
            .filter(|state| {
                hidden.is_some_and(|states| states.iter().any(|v| v == *state))
                    || (*state == "archived"
                        && (legacy || hidden.is_none())
                        && settings["showArchived"] != true)
                    || (*state == "read" && settings["showRead"] == false)
                    || (matches!(*state, "ready" | "read" | "unread" | "failed")
                        && settings["showFinished"] == false)
            })
            .collect::<Vec<_>>()
    )
}

pub fn clean(settings: &V) -> V {
    let mut result = base_options();
    for (key, value) in result.as_object_mut().unwrap() {
        let next = &settings[key.as_str()];
        if value.is_boolean() && next.is_boolean() {
            *value = next.clone();
        }
    }
    for (k, options) in [
        ("approvalMode", &["all", "fixed"][..]),
        ("groupMode", &["thread", "merge", "separate"][..]),
        ("barIssueMode", &["remaining", "active", "review"]),
        ("barPrMode", &["open", "attention", "failed", "running"]),
        ("barAgentMode", &["active", "attention", "all"]),
        ("barStyle", &["compact", "detail", "attention"]),
        ("density", &["comfort", "compact"]),
    ] {
        if let Some(value) = settings[k].as_str()
            && options.contains(&value)
        {
            result[k] = json!(value);
        }
    }
    for (key, min, max) in [
        ("approvalTarget", 1, 50),
        ("refreshMinutes", 1, 30),
        ("noticeSeconds", 5, 120),
    ] {
        if let Some(n) = settings[key].as_u64() {
            result[key] = json!(n.clamp(min, max));
        }
    }
    if let Some(hidden) = settings["hiddenProviders"].as_array() {
        // The MCP used to be a provider. Preserve that choice independently
        // of visibility for native subagents or the real worker's client.
        if !settings["showOrchestrated"].is_boolean() && hidden.iter().any(|id| id == "routes") {
            result["showOrchestrated"] = json!(false);
        }
        let providers = [
            "codex",
            "codex-cli",
            "antigravity",
            "hermes",
            "zai",
            "opencode",
            "claude",
            "gemini",
            "copilot",
            "other",
        ];
        result["hiddenProviders"] = json!(
            providers
                .into_iter()
                .filter(|v| hidden.iter().any(|i| i == *v))
                .collect::<Vec<_>>()
        );
    }
    if let Some(selected) = settings["limitProviders"].as_array() {
        result["limitProviders"] = json!(
            ["codex", "antigravity"]
                .into_iter()
                .filter(|id| selected.iter().any(|v| v == id))
                .collect::<Vec<_>>()
        );
    }
    // Only stable presentation IDs can be persisted. Never store titles, work IDs or URLs.
    for (field, allowed) in [
        ("tabOrder", &["issues", "pulls", "agents"][..]),
        (
            "barOrder",
            &["barIssues", "barPrs", "barAgents", "barAttention"][..],
        ),
        (
            "issueOrder",
            &["important", "blocked", "active", "review", "todo", "done"][..],
        ),
        ("prOrder", &["important", "open"][..]),
        (
            "agentOrder",
            &[
                "waiting",
                "failed",
                "unread",
                "ready",
                "running",
                "limits",
                "nestedLive",
                "unknown",
                "read",
                "archived",
                "nested",
                "process",
            ][..],
        ),
    ] {
        if let Some(items) = settings[field].as_array() {
            let mut ids = Vec::new();
            for id in items.iter().filter_map(V::as_str) {
                if allowed.contains(&id) && !ids.contains(&id) {
                    ids.push(id);
                }
            }
            result[field] = json!(ids);
        }
    }
    result["hiddenStates"] = hidden_states(settings);
    delivery(settings, &mut result);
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
            .and_then(|data| Self::decode(&data))
            .unwrap_or_default();
        ui.options = clean(&ui.options);
        ui.tab = ui.tab.min(2);
        ui
    }
    fn decode(data: &[u8]) -> Option<Self> {
        let saved: V = serde_json::from_slice(data).ok()?;
        let legacy = saved.get("version").is_none();
        let mut ui = serde_json::from_value::<Self>(saved).ok()?;
        // v0.3 persisted showNested=true even if the user never touched it.
        // Keep this release's opt-in separate from that old default.
        if legacy && let Some(options) = ui.options.as_object_mut() {
            options.remove("showNested");
        }
        Some(ui)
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
            let mut stored = serde_json::to_value(self)?;
            stored["version"] = json!(2);
            file.write_all(&serde_json::to_vec(&stored)?)?;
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

#[test]
fn nested_agents_hidden_by_default_and_opt_in_preserved() {
    assert_eq!(defaults()["showNested"], false);
    assert_eq!(clean(&json!({}))["showNested"], false);
    assert_eq!(clean(&json!({"showNested": "yes"}))["showNested"], false);
    assert_eq!(clean(&json!({"showNested": true}))["showNested"], true);
    let legacy =
        Preferences::decode(br#"{"options":{"showNested":true,"showAgents":false},"tab":1}"#)
            .unwrap();
    assert_eq!(clean(&legacy.options)["showNested"], false);
    assert_eq!(legacy.options["showAgents"], false);
    assert_eq!(legacy.tab, 1);
    let chosen = Preferences::decode(br#"{"version":1,"options":{"showNested":true}}"#).unwrap();
    assert_eq!(clean(&chosen.options)["showNested"], true);
}

#[test]
fn display_options_are_allowlisted_and_hidden_states_are_independent() {
    let mut p = clean(&json!({
        "density":"compact","barStyle":"detail","barAgentMode":"attention","prioritize":false,
        "showArchived":false,"showFinished":false,"showRead":true,
        "hiddenStates":["unknown","invalid","unknown"]
    }));
    assert_eq!(p["density"], "compact");
    assert_eq!(p["barStyle"], "detail");
    assert_eq!(p["barAgentMode"], "attention");
    assert_eq!(p["prioritize"], false);
    assert_eq!(
        p["hiddenStates"],
        json!(["ready", "read", "unread", "unknown", "failed", "archived"])
    );
    for key in ["showRead", "showFinished", "showArchived"] {
        assert!(p.get(key).is_none());
    }
    assert_eq!(p, clean(&p));
    p["hiddenStates"] = json!([]);
    assert_eq!(clean(&p)["hiddenStates"], json!([]));
    assert_eq!(
        clean(&json!({"showArchived":true}))["hiddenStates"],
        json!([])
    );
    assert_eq!(
        clean(&json!({"showRead":false}))["hiddenStates"],
        json!(["read", "archived"])
    );
    assert_eq!(
        clean(&json!({"density":42,"barStyle":"bad","barAgentMode":"bad"})),
        defaults()
    );
}

#[test]
fn delivery_migrates_legacy_options_and_allows_independent_destinations() {
    let mut p = clean(&json!({
        "notifyInBar":false, "notifyDesktop":true, "notifyAgentDone":false, "notifyReview":true
    }));
    assert_eq!(
        p["delivery"]["notifyReview"],
        json!({"bar":false,"desktop":true,"history":true})
    );
    assert_eq!(
        p["delivery"]["notifyAgentDone"],
        json!({"bar":false,"desktop":false,"history":false})
    );
    p["delivery"]["notifyAgentDone"] = json!({"bar":true,"extra":true,"desktop":"yes"});
    p["delivery"]["unexpected"] = json!({"bar":true});
    let next = clean(&p);
    assert!(next["delivery"].get("unexpected").is_none());
    assert_eq!(
        next["delivery"]["notifyAgentDone"],
        json!({"bar":true,"desktop":false,"history":false})
    );
    assert_eq!(next["notifyAgentDone"], true);
    assert_eq!(next["notifyInBar"], true);
    assert_eq!(clean(&next), next);
}

#[test]
fn approval_and_limit_choices_are_bounded() {
    let v = clean(
        &json!({"approvalTarget":120,"approvalMode":"fixed","notifyDesktop":true,"hiddenProviders":["routes"],"limitProviders":["codex","custom","codex"]}),
    );
    assert_eq!(v["approvalTarget"], 50);
    assert_eq!(v["limitProviders"], json!(["codex"]));
    assert_eq!(v["hiddenProviders"], json!([]));
    assert_eq!(v["showOrchestrated"], false);
    assert_eq!(clean(&v), v);
    assert_eq!(defaults()["showOrchestrated"], true);
    assert_eq!(
        v["delivery"]["notifyApprovalReached"],
        json!({"desktop":false,"bar":true,"history":true})
    );
    assert_eq!(defaults()["approvalMode"], "all");
    assert_eq!(defaults()["approvalTarget"], 2);
    assert_eq!(defaults()["limitProviders"], json!([]));
}

#[test]
fn menu_order_is_stable_and_only_known_ids_are_saved() {
    let cleaned = clean(&json!({
        "barOrder": ["barAgents","unknown","barIssues","barAgents"],
        "tabOrder": ["pulls",17,"issues","agents"],
        "issueOrder": ["review","open","active"],
        "prOrder": ["open","important"],
        "agentOrder": ["ready","nestedLive","ignore","process"]
    }));
    assert_eq!(cleaned["barOrder"], json!(["barAgents", "barIssues"]));
    assert_eq!(cleaned["tabOrder"], json!(["pulls", "issues", "agents"]));
    assert_eq!(cleaned["issueOrder"], json!(["review", "active"]));
    assert_eq!(cleaned["prOrder"], json!(["open", "important"]));
    assert_eq!(
        cleaned["agentOrder"],
        json!(["ready", "nestedLive", "process"])
    );
    assert_eq!(clean(&cleaned), cleaned);
}
