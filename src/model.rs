//! Shared view model. Clients only render rows, styles and user actions.
use crate::preferences::Preferences;
use serde_json::{Value as V, json};
use std::collections::{BTreeMap, HashMap};

fn list(v: &V) -> &[V] {
    v.as_array().map(Vec::as_slice).unwrap_or_default()
}
fn rows(v: &V) -> &[V] {
    list(&v["rows"])
}
fn key<'a>(v: &'a V, name: &str) -> &'a str {
    v[name].as_str().unwrap_or_default()
}
fn matches(a: &V, b: &V) -> bool {
    list(&a["keys"])
        .iter()
        .any(|id| id == &b["id"] || list(&b["keys"]).contains(id))
}
fn related(row: &V, others: &[V]) -> V {
    json!(
        others
            .iter()
            .enumerate()
            .filter(|(_, r)| matches(row, r) || matches(r, row))
            .map(|(i, _)| i)
            .collect::<Vec<_>>()
    )
}
fn issue_links(row: &V, tasks: &[V]) -> V {
    let keys = list(&row["keys"]);
    json!(
        tasks
            .iter()
            .flat_map(|t| std::iter::once(t).chain(list(&t["children"])))
            .filter(|t| keys.contains(&t["id"]))
            .map(|t| json!({"id":t["id"],"title":t["title"],"url":t["url"]}))
            .collect::<Vec<_>>()
    )
}

fn issues(raw: &V, settings: &V) -> Vec<V> {
    let mut visible: Vec<_> = rows(raw)
        .iter()
        .filter(|r| {
            settings[match key(r, "group") {
                "active" => "showActive",
                "done" => "showDone",
                "review" => "showReview",
                "blocked" => "showBlocked",
                _ => "showTodo",
            }] != false
        })
        .cloned()
        .collect();
    if settings["groupMode"] == "separate" {
        return visible;
    }
    let mut groups: BTreeMap<String, Vec<V>> = BTreeMap::new();
    let roots: Vec<String> = visible.iter().map(|r| key(r, "id").to_owned()).collect();
    visible.retain(|r| {
        let parent = key(r, "parent");
        if !parent.is_empty() && parent != key(r, "id") && roots.iter().any(|s| s == parent) {
            groups.entry(parent.into()).or_default().push(r.clone());
            false
        } else {
            true
        }
    });
    for root in &mut visible {
        if let Some(children) = groups.remove(key(root, "id")) {
            let mut keys = vec![root["id"].clone()];
            keys.extend(children.iter().map(|r| r["id"].clone()));
            root["keys"] = json!(keys);
            // A completed parent must never conceal unfinished work.
            if root["group"] == "done"
                && let Some(child) =
                    children
                        .iter()
                        .filter(|r| r["group"] != "done")
                        .min_by_key(|r| match key(r, "group") {
                            "blocked" => 0,
                            "active" => 1,
                            "review" => 2,
                            _ => 3,
                        })
            {
                root["group"] = child["group"].clone();
                root["status"] = json!("Есть незавершённые подзадачи");
            }
            root["children"] = json!(children);
            root["merged"] = json!(settings["groupMode"] == "merge");
        }
    }
    visible
}

fn sessions(feed: &V, ui: &Preferences) -> Vec<V> {
    let s = &ui.options;
    if s["showAgents"] == false {
        return vec![];
    }
    let mut result = Vec::new();
    for row in rows(feed) {
        let mut r = row.clone();
        let hidden = list(&s["hiddenProviders"]);
        let provider = match key(row, "provider") {
            "aider" | "goose" | "cursor" => "other",
            p => p,
        };
        if hidden
            .iter()
            .any(|p| p == provider || (p == "routes" && r["client"] == "routes"))
            || (s["showNested"] == false && r["nested"] == true)
            || (s["showUnlinked"] == false && list(&r["keys"]).is_empty())
        {
            continue;
        }
        if let Some((at, state)) = ui.marks.get(key(&r, "identity"))
            && r["live"] != true
            && *at >= r["updated"].as_i64().unwrap_or_default()
        {
            r["state"] = json!(state);
        }
        let state = key(&r, "state");
        if list(&s["hiddenStates"]).contains(&r["state"])
            || (state == "read" && s["showRead"] == false)
            || (state == "archived" && s["showArchived"] != true)
            || (matches!(state, "read" | "ready" | "unread" | "failed")
                && s["showFinished"] == false)
        {
            continue;
        }
        for (setting, fields) in [
            ("showNames", &["title", "parentTitle", "nickname"][..]),
            ("showProject", &["project"]),
            ("showBranch", &["branch"]),
            (
                "showActivity",
                &[
                    "activity", "used", "size", "steps", "tokens", "phase", "elapsed",
                ],
            ),
            ("showModel", &["model", "effort", "backend"]),
        ] {
            if s[setting] == false {
                for field in fields {
                    r.as_object_mut().unwrap().remove(*field);
                }
            }
        }
        result.push(r);
    }
    result
}

pub fn dashboard(data: &V, feed: &V, ui: &Preferences) -> V {
    let s = &ui.options;
    let mut model = data.clone();
    let tasks = issues(&data["jira"], s);
    let prs = rows(&data["bitbucket"])
        .iter()
        .filter(|r| s["showDrafts"] != false || r["draft"] != true)
        .cloned()
        .collect::<Vec<_>>();
    let agents = sessions(feed, ui);
    let done = tasks.iter().filter(|t| t["group"] == "done").count();
    let remaining = tasks.len() - done;
    let attention = prs.iter().filter(|p| p["attention"] == true).count();
    let bar_pr = match key(s, "barPrMode") {
        "attention" => attention,
        "running" | "failed" => prs
            .iter()
            .filter(|p| p["ci"]["state"] == s["barPrMode"])
            .count(),
        _ => prs.len(),
    };
    let bar_issue = match key(s, "barIssueMode") {
        "active" | "review" => tasks
            .iter()
            .filter(|t| {
                t["group"] == s["barIssueMode"]
                    || list(&t["children"])
                        .iter()
                        .any(|c| c["group"] == s["barIssueMode"])
            })
            .count(),
        _ => remaining,
    };
    model["options"] = s.clone();
    model["tab"] = json!(
        if s["rememberTab"] == false || (ui.tab == 2 && s["showAgents"] == false) {
            0
        } else {
            ui.tab
        }
    );
    model["done"] = json!(done);
    model["remaining"] = json!(remaining);
    model["barIssues"] = json!(bar_issue);
    model["barPrs"] = json!(bar_pr);
    model["attention"] = json!(attention);
    model["live"] = json!(agents.iter().filter(|a| a["live"] == true).count());
    model["feed"] = json!({"rows":agents,"offline":feed["offline"]});
    model["jira"]["rows"] = json!(tasks);
    model["bitbucket"]["rows"] = json!(prs);
    for (i, t) in tasks.iter().enumerate() {
        let row = &mut model["jira"]["rows"][i];
        row["prs"] = related(t, &prs);
        row["workers"] = related(t, &agents);
    }
    for (i, p) in prs.iter().enumerate() {
        let row = &mut model["bitbucket"]["rows"][i];
        row["workers"] = related(p, &agents);
        row["issues"] = related(p, &tasks);
        row["issueLinks"] = issue_links(p, &tasks);
    }
    for (i, a) in agents.iter().enumerate() {
        model["feed"]["rows"][i]["issues"] = related(a, &tasks);
        model["feed"]["rows"][i]["issueLinks"] = issue_links(a, &tasks);
    }
    model
}

// Only retain the last observed CI state for comparison, never show stale CI as current.
pub fn remember_ci(before: &V, after: &mut V) {
    let previous: HashMap<_, _> = rows(&before["bitbucket"])
        .iter()
        .map(|r| (key(r, "url"), &r["ci"]))
        .collect();
    if let Some(prs) = after["bitbucket"]["rows"].as_array_mut() {
        for row in prs {
            if (row["ci"].is_null() || row["ci"]["state"] == "unknown")
                && let Some(ci) = previous.get(key(row, "url"))
            {
                row["ci"] = (*ci).clone();
            }
        }
    }
}

// Visibility of completed rows is independent from completion alerts. Keep
// provider, nesting, unlinked-work and name privacy settings for alerts.
pub fn agent_events(before: &V, after: &V, ui: &Preferences) -> Vec<V> {
    let mut alerts = ui.clone();
    alerts.options["showFinished"] = json!(true);
    alerts.options["showRead"] = json!(true);
    alerts.options["hiddenStates"] = json!([]);
    alerts.marks.clear();
    let sample =
        |feed: &V| json!({"options":alerts.options,"feed":{"rows":sessions(feed,&alerts)}});
    events(&sample(before), &sample(after), "feed")
}

// Compare successful samples only. Initial data, UI changes and repeated samples are silent.
pub fn events(before: &V, after: &V, source: &str) -> Vec<V> {
    let mut notices = Vec::new();
    let s = &after["options"];
    let mut push = |tab: u8, text: String| notices.push(json!({"tab":tab,"text":text}));
    if source == "bitbucket" && after[source]["error"].is_null() {
        let old: HashMap<_, _> = rows(&before[source])
            .iter()
            .map(|r| (key(r, "url"), r))
            .collect();
        for p in rows(&after[source]) {
            let Some(prev) = old.get(key(p, "url")) else {
                continue;
            };
            let ci = &p["ci"];
            let id = key(p, "id");
            if prev["ci"]["state"] != ci["state"] || prev["ci"]["id"] != ci["id"] {
                let label = format!("{} {id}", key(p, "repo"));
                if ci["state"] == "success" && s["notifyBuildSuccess"] == true {
                    push(1, format!("Сборка готова · {label}"));
                }
                if ci["state"] == "failed" && s["notifyBuildFailure"] == true {
                    push(1, format!("Ошибка сборки · {label}"));
                }
            }
            if s["notifyReview"] == true
                && (p["status"] != prev["status"] || p["approved"] != prev["approved"])
            {
                push(1, format!("PR {id} · {}", key(p, "status")));
            }
        }
    }
    if source == "feed" {
        let old: HashMap<_, _> = rows(&before[source])
            .iter()
            .map(|r| (key(r, "identity"), r))
            .collect();
        for agent in rows(&after[source]) {
            let Some(prev) = old.get(key(agent, "identity")) else {
                continue;
            };
            if agent["liveSource"] != prev["liveSource"] {
                continue;
            }
            let name = agent["title"]
                .as_str()
                .unwrap_or(key(agent, "name"))
                .chars()
                .take(48)
                .collect::<String>();
            if prev["live"] == true
                && agent["live"] == false
                && matches!(key(agent, "state"), "ready" | "unread" | "read" | "failed")
                && s["notifyAgentDone"] == true
            {
                push(
                    2,
                    format!(
                        "{} · {name}",
                        if agent["state"] == "failed" {
                            "Ошибка"
                        } else {
                            "Готово"
                        }
                    ),
                );
            }
            if prev["state"] != "waiting"
                && agent["state"] == "waiting"
                && s["notifyAgentWaiting"] == true
            {
                push(2, format!("Ждёт ответа · {name}"));
            }
        }
    }
    notices
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::preferences::defaults;
    fn ui() -> Preferences {
        Preferences {
            options: defaults(),
            ..Default::default()
        }
    }
    #[test]
    fn joins_filters_and_groups() {
        let data = json!({"jira":{"rows":[{"id":"EX-2","group":"done"},{"id":"EX-3","group":"review","parent":"EX-2"},{"id":"EX-4","parent":"OTHER-1"}]},
            "bitbucket":{"rows":[{"keys":["EX-3"]},{"draft":true}]}});
        let feed = json!({"rows":[{"keys":["EX-3"],"live":true},{"keys":[],"nested":true}]});
        let mut p = ui();
        for mode in ["thread", "merge"] {
            p.options["groupMode"] = json!(mode);
            let v = dashboard(&data, &feed, &p);
            assert_eq!(v["remaining"], 2);
            assert_eq!(v["jira"]["rows"][0]["prs"], json!([0]));
            assert_eq!(v["bitbucket"]["rows"][0]["workers"], json!([0]));
            assert_eq!(v["bitbucket"]["rows"][0]["issueLinks"][0]["id"], "EX-3");
            assert_eq!(v["feed"]["rows"][0]["issues"], json!([0]));
            assert_eq!(v["barPrs"], 1);
        }
        p.options["groupMode"] = json!("separate");
        p.options["showUnlinked"] = json!(false);
        p.options["showDrafts"] = json!(true);
        let v = dashboard(&data, &feed, &p);
        assert_eq!(rows(&v["jira"]).len(), 3);
        assert_eq!(rows(&v["feed"]).len(), 1);
        assert_eq!(v["barPrs"], 2);
        p.options["showDone"] = json!(false);
        assert_eq!(rows(&dashboard(&data, &feed, &p)["jira"]).len(), 2);
    }
    #[test]
    fn archive_is_local_and_an_updated_session_returns() {
        let mut p = ui();
        let mut feed = json!({"rows":[{"identity":"provider-1","title":"Research","provider":"hermes","state":"unread","updated":7,"live":false}]});
        let row = feed["rows"][0].clone();
        p.mark(&row, "read").unwrap();
        assert_eq!(sessions(&feed, &p)[0]["state"], "read");
        p.mark(&row, "archived").unwrap();
        assert!(sessions(&feed, &p).is_empty());
        p.options["showArchived"] = json!(true);
        assert_eq!(sessions(&feed, &p)[0]["state"], "archived");
        p.options["showArchived"] = json!(false);
        feed["rows"][0]["updated"] = json!(8);
        assert_eq!(sessions(&feed, &p)[0]["state"], "unread");
        assert!(!serde_json::to_string(&p).unwrap().contains("Research"));
    }

    #[test]
    fn selected_bar_metrics_use_the_filtered_rows() {
        let mut p = ui();
        p.options["barPrMode"] = json!("failed");
        p.options["barIssueMode"] = json!("active");
        let data = json!({"jira":{"rows":[{"group":"active"},{"group":"todo"},{"group":"done"}]},
            "bitbucket":{"rows":[{"draft":true,"ci":{"state":"failed"}},{"ci":{"state":"failed"}},{"ci":{"state":"success"}}]}});
        let model = dashboard(&data, &V::Null, &p);
        assert_eq!(model["barIssues"], 1);
        assert_eq!(model["remaining"], 2);
        assert_eq!(model["barPrs"], 1);
        assert_eq!(rows(&model["bitbucket"]).len(), 2);
    }
    #[test]
    fn finish_alerts_respect_privacy_and_work_with_hidden_finished_rows() {
        let before = json!({"rows":[{"identity":"a","provider":"claude","name":"Claude","title":"private","live":true,"state":"running"}]});
        let mut after = before.clone();
        after["rows"][0]["state"] = json!("ready");
        after["rows"][0]["live"] = json!(false);
        let mut p = ui();
        p.options["showFinished"] = json!(false);
        p.options["showNames"] = json!(false);
        let alert = agent_events(&before, &after, &p);
        assert_eq!(alert.len(), 1);
        assert!(!json!(alert).to_string().contains("private"));
        p.options["hiddenProviders"] = json!(["claude"]);
        assert!(agent_events(&before, &after, &p).is_empty());
    }
    #[test]
    fn no_completion_or_waiting_alert_on_source_loss_and_recovery() {
        let online = json!({"rows":[{"identity":"a","provider":"codex","liveSource":true,"live":true,"state":"waiting"}]});
        let offline =
            json!({"rows":[{"identity":"a","provider":"codex","live":false,"state":"ready"}]});
        assert!(agent_events(&online, &offline, &ui()).is_empty());
        assert!(agent_events(&offline, &online, &ui()).is_empty());
    }
    #[test]
    fn recovery_is_not_a_new_build() {
        let good = json!({"options":defaults(),"bitbucket":{"rows":[{"url":"x","ci":{"id":"a","state":"success"}}]}});
        let mut missing = json!({"bitbucket":{"rows":[{"url":"x"}]}});
        remember_ci(&good, &mut missing);
        assert!(events(&missing, &good, "bitbucket").is_empty());
    }
    #[test]
    fn only_on_change() {
        let mut a = json!({"options":defaults(),"bitbucket":{"rows":[{"url":"x","id":"#1","ci":{"state":"running"}}]},
        "feed":{"rows":[{"identity":"a","live":true,"state":"running"}]}});
        let before = a.clone();
        a["bitbucket"]["rows"][0]["ci"]["state"] = json!("success");
        a["feed"]["rows"][0] = json!({"identity":"a","live":false,"state":"ready"});
        assert_eq!(events(&before, &a, "bitbucket").len(), 1);
        assert_eq!(events(&before, &a, "feed").len(), 1);
        assert!(events(&V::Null, &a, "feed").is_empty());
        assert!(events(&a, &a, "bitbucket").is_empty());
        a["options"]["notifyAgentDone"] = json!(false);
        assert!(events(&before, &a, "feed").is_empty());
    }
}
