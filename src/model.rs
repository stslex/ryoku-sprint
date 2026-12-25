//! Shared view model. Clients only render rows, styles and user actions.
use crate::preferences::Preferences;
use serde_json::{Value as V, json};
use std::collections::{BTreeMap, HashMap, HashSet};

fn list(v: &V) -> &[V] {
    v.as_array().map(Vec::as_slice).unwrap_or_default()
}
fn rows(v: &V) -> &[V] {
    list(&v["rows"])
}
fn key<'a>(v: &'a V, name: &str) -> &'a str {
    v[name].as_str().unwrap_or_default()
}
fn is_root_session(row: &V) -> bool {
    row["nested"] != true && row["client"] != "process"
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
fn issue_links(row: &V, tasks: &[V], include_titles: bool) -> V {
    let keys = list(&row["keys"]);
    json!(
        tasks
            .iter()
            .flat_map(|t| std::iter::once(t).chain(list(&t["children"])))
            .filter(|t| keys.contains(&t["id"]))
            .map(|t| {
                let mut link = json!({"id":t["id"],"url":t["url"]});
                if include_titles {
                    link["title"] = t["title"].clone();
                }
                link
            })
            .collect::<Vec<_>>()
    )
}

fn issues(raw: &V, settings: &V, filter: bool) -> Vec<V> {
    let mut visible: Vec<_> = rows(raw)
        .iter()
        .filter(|r| {
            !filter
                || settings[match key(r, "group") {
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
        if hidden.iter().any(|p| p == provider)
            || (s["showNested"] != true && r["nested"] == true)
            || (s["showOrchestrated"] == false
                && (r["client"] == "routes" || r["orchestrator"] == "Agent Routes"))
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
        let hidden = list(&s["hiddenStates"]).contains(&r["state"]);
        // Settings loaded from disk use only hiddenStates. Also accept callers
        // providing the original display switches directly.
        let archived = s["showArchived"].as_bool().unwrap_or_else(|| {
            !hidden && s["hiddenStates"].is_array() && s["showFinished"].is_null()
        });
        if match state {
            "archived" => !archived,
            "read" => hidden || s["showRead"] == false || s["showFinished"] == false,
            "ready" | "unread" | "failed" => hidden || s["showFinished"] == false,
            _ => hidden,
        } {
            continue;
        }
        for (setting, fields) in [
            (
                "showNames",
                &["title", "parentTitle", "nickname", "route"][..],
            ),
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
    // The progress bar describes the sprint, even if the user hides done rows.
    let all = issues(&data["jira"], s, false);
    let sprint_done = all.iter().filter(|t| t["group"] == "done").count();
    let sprint_total = all.len();
    let tasks = if [
        "showActive",
        "showReview",
        "showTodo",
        "showDone",
        "showBlocked",
    ]
    .iter()
    .any(|k| s[*k] == false)
    {
        issues(&data["jira"], s, true)
    } else {
        all
    };
    let mut prs = rows(&data["bitbucket"])
        .iter()
        .filter(|r| s["showDrafts"] != false || r["draft"] != true)
        .cloned()
        .collect::<Vec<_>>();
    for pr in &mut prs {
        let goal = if s["approvalMode"] == "fixed" {
            s["approvalTarget"].as_u64().unwrap_or(2).clamp(1, 50)
        } else {
            pr["reviewers"].as_u64().unwrap_or_default()
        };
        let approved = pr["approved"].as_u64().unwrap_or_default();
        let reached =
            goal > 0 && approved >= goal && pr["draft"] != true && pr["reviewBlocked"] != true;
        pr["approvalGoal"] = json!(goal);
        pr["approvalReached"] = json!(reached);
        if reached {
            pr["status"] = json!("Одобрен");
        } else if pr["status"] == "Одобрен" {
            pr["status"] = json!("На ревью");
        }
        pr["urgent"] = json!(
            pr["attention"] == true || pr["ci"]["state"] == "failed" || pr["ci"]["failed"] == true
        );
    }
    let mut agents = sessions(feed, ui);
    for agent in &mut agents {
        agent["urgent"] = json!(
            is_root_session(agent)
                && matches!(
                    key(agent, "state"),
                    "waiting" | "unread" | "failed" | "ready"
                )
        );
    }
    let done = tasks.iter().filter(|t| t["group"] == "done").count();
    let remaining = tasks.len() - done;
    let pr_attention = prs.iter().filter(|p| p["urgent"] == true).count();
    let ready_count = agents
        .iter()
        .filter(|a| is_root_session(a) && a["state"] == "ready" && a["live"] != true)
        .count();
    let agent_attention = agents
        .iter()
        .filter(|a| {
            is_root_session(a) && matches!(key(a, "state"), "waiting" | "unread" | "failed")
        })
        .count();
    let session_count = agents.iter().filter(|a| is_root_session(a)).count();
    let live = agents
        .iter()
        .filter(|a| is_root_session(a) && a["live"] == true)
        .count();
    let bar_agents = match key(s, "barAgentMode") {
        "attention" => agent_attention + ready_count,
        "all" => session_count,
        _ => live,
    };
    let bar_pr = match key(s, "barPrMode") {
        "attention" => pr_attention,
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
    model["sprintDone"] = json!(sprint_done);
    model["sprintTotal"] = json!(sprint_total);
    model["remaining"] = json!(remaining);
    model["barIssues"] = json!(bar_issue);
    model["barPrs"] = json!(bar_pr);
    model["barAgents"] = json!(bar_agents);
    model["readyCount"] = json!(ready_count);
    model["attention"] = json!(pr_attention);
    model["agentAttention"] = json!(agent_attention);
    model["live"] = json!(live);
    model["sessionCount"] = json!(session_count);
    model["feed"] = json!({"rows":agents,"offline":feed["offline"]});
    model["jira"]["rows"] = json!(tasks);
    model["bitbucket"]["rows"] = json!(prs);
    let mut needs_attention = 0;
    for (i, t) in tasks.iter().enumerate() {
        let row = &mut model["jira"]["rows"][i];
        row["prs"] = related(t, &prs);
        row["workers"] = related(t, &agents);
        // Waiting on a dependency is passive. Only actionable linked work needs attention.
        let urgent = linked_urgent(&row["prs"], &prs) || linked_urgent(&row["workers"], &agents);
        row["urgent"] = json!(urgent);
        needs_attention += usize::from(urgent);
    }
    for (i, p) in prs.iter().enumerate() {
        let row = &mut model["bitbucket"]["rows"][i];
        row["workers"] = related(p, &agents);
        row["issues"] = related(p, &tasks);
        row["issueLinks"] = issue_links(p, &tasks, true);
    }
    for (i, a) in agents.iter().enumerate() {
        model["feed"]["rows"][i]["issues"] = related(a, &tasks);
        // Issue visibility filters apply to the Issues tab. Keep context in Agents
        // even when a related issue is temporarily hidden there.
        model["feed"]["rows"][i]["issueLinks"] =
            issue_links(a, rows(&data["jira"]), s["showNames"] != false);
    }
    // A blocked task, failed PR and waiting session on the same thread
    // count once. Unlinked work still counts even with Jira unavailable.
    let mut seen = HashSet::new();
    for row in rows(&model["bitbucket"]).iter().chain(rows(&model["feed"])) {
        if row["urgent"] != true || !list(&row["issues"]).is_empty() {
            continue;
        }
        if let [id] = list(&row["keys"])
            && let Some(id) = id.as_str().filter(|id| !id.is_empty())
            && !seen.insert(id)
        {
            continue;
        }
        needs_attention += 1;
    }
    model["needsAttention"] = json!(needs_attention);
    model
}

fn linked_urgent(indices: &V, rows: &[V]) -> bool {
    list(indices)
        .iter()
        .filter_map(V::as_u64)
        .any(|i| rows[i as usize]["urgent"] == true)
}

/// Apply the same filters as the panel, including rows beyond its first page.
pub fn archive_ready(feed: &V, ui: &mut Preferences) -> anyhow::Result<()> {
    for row in sessions(feed, ui) {
        if is_root_session(&row) && row["state"] == "ready" && row["live"] != true {
            ui.mark(&row, "archived")?;
        }
    }
    Ok(())
}

#[test]
fn bulk_archive_only_visible_ready_roots() {
    let mut p = Preferences {
        options: crate::preferences::defaults(),
        ..Default::default()
    };
    p.options["showNested"] = json!(true);
    p.options["hiddenProviders"] = json!(["claude"]);
    let mut feed = json!({"rows":[
        {"identity":"a","state":"ready","updated":1},
        {"identity":"b","state":"ready","provider":"claude"},
        {"identity":"c","state":"ready","nested":true},
        {"identity":"d","state":"ready","client":"process"},
        {"identity":"e","state":"running","live":true},
        {"identity":"f","state":"unread"}
    ]});
    archive_ready(&feed, &mut p).unwrap();
    assert_eq!(p.marks.len(), 1);
    assert_eq!(p.marks["a"], (1, "archived".to_owned()));
    feed["rows"][0]["updated"] = json!(2);
    assert_eq!(sessions(&feed, &p)[0]["state"], "ready");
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
// provider, unlinked-work and name privacy settings for alerts, while excluding
// nested children and non-session process fallbacks even if shown in the feed.
pub fn agent_events(before: &V, after: &V, ui: &Preferences) -> Vec<V> {
    let mut alerts = ui.clone();
    alerts.options["showNested"] = json!(false);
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
    let delivery = |kind: &str| {
        let rule = &s["delivery"][kind];
        let bar = rule["bar"].as_bool().unwrap_or(s["notifyInBar"] == true);
        let desktop = rule["desktop"]
            .as_bool()
            .unwrap_or(s["notifyDesktop"] == true);
        let history = rule["history"]
            .as_bool()
            .unwrap_or(s["notifyHistory"] == true);
        if s[kind] == false {
            [false; 3]
        } else {
            [bar, desktop, history]
        }
    };
    let mut push = |tab: u8, kind: &str, target: &str, text: String, covered_by: Option<&str>| {
        let enabled = delivery(kind);
        let covered = covered_by.map(delivery).unwrap_or_default();
        let [bar, desktop, history] = std::array::from_fn(|i| enabled[i] && !covered[i]);
        if bar || desktop || history {
            notices.push(json!({
                "tab":tab, "kind":kind, "target":target, "text":text,
                "bar":bar, "desktop":desktop, "history":history
            }));
        }
    };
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
                if ci["state"] == "success" {
                    push(
                        1,
                        "notifyBuildSuccess",
                        key(p, "url"),
                        format!("Сборка готова · {label}"),
                        None,
                    );
                }
                if ci["state"] == "failed" {
                    push(
                        1,
                        "notifyBuildFailure",
                        key(p, "url"),
                        format!("Ошибка сборки · {label}"),
                        None,
                    );
                }
            }
            let approval = p["approvalReached"] == true
                && prev["approvalReached"] == false
                && prev["draft"] != true
                && before[source]["error"].is_null()
                && before["options"]["approvalMode"] == s["approvalMode"]
                && before["options"]["approvalTarget"] == s["approvalTarget"]
                && prev["approved"]
                    .as_u64()
                    .is_some_and(|votes| votes < p["approvalGoal"].as_u64().unwrap_or_default());
            if approval {
                push(
                    1,
                    "notifyApprovalReached",
                    key(p, "url"),
                    format!(
                        "Набраны одобрения · {} {id} · Голосов {}",
                        key(p, "repo"),
                        p["approved"]
                    ),
                    None,
                );
            }
            if p["status"] != prev["status"] || p["approved"] != prev["approved"] {
                push(
                    1,
                    "notifyReview",
                    key(p, "url"),
                    format!("PR {id} · {}", key(p, "status")),
                    approval.then_some("notifyApprovalReached"),
                );
            }
        }
    }
    if source == "feed" {
        let old: HashMap<_, _> = rows(&before[source])
            .iter()
            .filter(|r| is_root_session(r))
            .map(|r| (key(r, "identity"), r))
            .collect();
        for agent in rows(&after[source]).iter().filter(|r| is_root_session(r)) {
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
            {
                push(
                    2,
                    "notifyAgentDone",
                    key(agent, "identity"),
                    format!(
                        "{} · {name}",
                        if agent["state"] == "failed" {
                            "Ошибка"
                        } else {
                            "Готово"
                        }
                    ),
                    None,
                );
            }
            if prev["state"] != "waiting" && agent["state"] == "waiting" {
                push(
                    2,
                    "notifyAgentWaiting",
                    key(agent, "identity"),
                    format!("Ждёт ответа · {name}"),
                    None,
                );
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
    fn progress_ignores_visibility_but_respects_subtask_grouping() {
        let data = json!({"jira":{"rows":[
            {"id":"EX-1","group":"done"},
            {"id":"EX-2","group":"done"},
            {"id":"EX-3","parent":"EX-2","group":"review"},
            {"id":"EX-4","group":"active"}
        ]}});
        let mut p = ui();
        p.options["showDone"] = json!(false);
        p.options["showActive"] = json!(false);
        let merged = dashboard(&data, &V::Null, &p);
        assert_eq!(merged["sprintTotal"], 3);
        assert_eq!(merged["sprintDone"], 1);
        assert_eq!(merged["remaining"], 1);
        assert_eq!(merged["jira"]["rows"][0]["id"], "EX-3");
        p.options["groupMode"] = json!("separate");
        let separate = dashboard(&data, &V::Null, &p);
        assert_eq!(separate["sprintTotal"], 4);
        assert_eq!(separate["sprintDone"], 2);
    }

    #[test]
    fn waiting_has_no_alert_unless_related_work_needs_action() {
        let mut data = json!({"jira":{"rows":[
            {"id":"EX-1","group":"blocked","title":"Review","url":"https://example.org/browse/EX-1"},
            {"id":"EX-2","group":"active"},
            {"id":"EX-3","group":"blocked","parent":"EX-2"}
        ]}});
        let feed = json!({"rows":[{"identity":"a","keys":["EX-1"],"state":"running"}]});
        let mut p = ui();
        assert_eq!(dashboard(&data, &feed, &p)["needsAttention"], 0);
        data["bitbucket"] = json!({"rows":[{"keys":["EX-1"],"ci":{"state":"failed"}}]});
        assert_eq!(dashboard(&data, &feed, &p)["needsAttention"], 1);
        p.options["showBlocked"] = json!(false);
        let hidden = dashboard(&data, &feed, &p);
        assert_eq!(
            hidden["feed"]["rows"][0]["issueLinks"][0]["title"],
            "Review"
        );
        assert_eq!(hidden["feed"]["rows"][0]["issues"], json!([]));
    }

    #[test]
    fn hidden_agent_names_omit_issue_titles_without_changing_pr_links() {
        let data = json!({
            "jira":{"rows":[
                {"id":"EX-1","group":"blocked","title":"Review","url":"https://example.org/browse/EX-1"},
                {"id":"EX-2","group":"active","title":"Design","url":"https://example.org/browse/EX-2"}
            ]},
            "bitbucket":{"rows":[{"keys":["EX-2"]}]}
        });
        let feed = json!({"rows":[{"identity":"a","keys":["EX-1","EX-2"],"state":"running"}]});
        let mut p = ui();
        p.options["showBlocked"] = json!(false);
        p.options["showNames"] = json!(false);
        let view = dashboard(&data, &feed, &p);
        assert_eq!(
            view["feed"]["rows"][0]["issueLinks"],
            json!([
                {"id":"EX-1","url":"https://example.org/browse/EX-1"},
                {"id":"EX-2","url":"https://example.org/browse/EX-2"}
            ])
        );
        assert_eq!(
            view["bitbucket"]["rows"][0]["issueLinks"][0]["title"],
            "Design"
        );
    }

    #[test]
    fn attention_count_follows_threads_and_includes_pending_unlinked_work() {
        let data = json!({
            "jira":{"rows":[
                {"id":"EX-1","group":"active"},
                {"id":"EX-2","parent":"EX-1","group":"review"},
                {"id":"EX-3","group":"blocked"},
                {"id":"EX-4","group":"active"}
            ]},
            "bitbucket":{"rows":[
                {"keys":["EX-2"],"ci":{"state":"failed"}},
                {"keys":["EX-4"],"attention":true,"draft":true},
                {"keys":["EX-5"],"attention":true}
            ]}
        });
        let feed = json!({"rows":[
            {"identity":"a","state":"waiting","keys":["EX-1"],"live":true},
            {"identity":"b","state":"failed","keys":["EX-5"]},
            {"identity":"c","state":"ready","keys":[]},
            {"identity":"d","state":"unread","keys":[]},
            {"identity":"e","state":"ready","nested":true,"keys":["EX-4"]},
            {"identity":"f","state":"waiting","client":"process","keys":["EX-4"]},
            {"identity":"g","state":"read","keys":[]}
        ]});
        let mut p = ui();
        p.options["showNested"] = json!(true);
        p.options["barAgentMode"] = json!("attention");
        let snapshot = dashboard(&data, &feed, &p);
        assert_eq!(snapshot["needsAttention"], 4);
        assert_eq!(snapshot["barAgents"], 4);
        assert_eq!(snapshot["readyCount"], 1);
        assert_eq!(snapshot["bitbucket"]["rows"][0]["urgent"], true);
        assert_eq!(snapshot["jira"]["rows"][0]["urgent"], true);
        assert_eq!(snapshot["jira"]["rows"][1]["urgent"], false);
        assert_eq!(snapshot["jira"]["rows"][2]["urgent"], false);
        p.options["barAgentMode"] = json!("active");
        assert_eq!(dashboard(&data, &feed, &p)["barAgents"], 1);
        p.options["barAgentMode"] = json!("all");
        assert_eq!(dashboard(&data, &feed, &p)["barAgents"], 5);
        archive_ready(&feed, &mut p).unwrap();
        let archived = dashboard(&data, &feed, &p);
        assert_eq!(archived["readyCount"], 0);
        assert_eq!(archived["needsAttention"], 3);
    }

    #[test]
    fn events_route_to_the_changed_item_and_respect_per_event_channels() {
        let original = json!({
            "bitbucket":{"rows":[{"url":"https://example.org/pr/12","ci":{"state":"running"},"approved":0}]},
            "feed":{"rows":[{"identity":"session-1","live":true,"state":"running"}]}
        });
        let mut after = original.clone();
        after["options"] = crate::preferences::clean(&json!({"delivery":{
            "notifyBuildFailure":{"history":true},
            "notifyReview":{"bar":true},
            "notifyAgentWaiting":{"desktop":true}
        }}));
        after["bitbucket"]["rows"][0]["ci"]["state"] = json!("failed");
        after["bitbucket"]["rows"][0]["approved"] = json!(1);
        after["feed"]["rows"][0]["state"] = json!("waiting");
        let pr = events(&original, &after, "bitbucket");
        assert_eq!(pr.len(), 2);
        assert_eq!(pr[0]["kind"], "notifyBuildFailure");
        assert_eq!(pr[0]["target"], "https://example.org/pr/12");
        assert_eq!(pr[0]["history"], true);
        assert_eq!(pr[0]["bar"], false);
        assert_eq!(pr[0]["desktop"], false);
        assert_eq!(pr[1]["target"], pr[0]["target"]);
        assert_eq!(pr[1]["bar"], true);
        assert_eq!(pr[1]["history"], false);
        let session = events(&original, &after, "feed");
        assert_eq!(session.len(), 1);
        assert_eq!(session[0]["target"], "session-1");
        assert_eq!(session[0]["desktop"], true);
        assert_eq!(session[0]["bar"], false);
        after["options"]["delivery"]["notifyAgentWaiting"]["desktop"] = json!(false);
        assert!(events(&original, &after, "feed").is_empty());
    }
    #[test]
    fn approval_threshold_crossing_is_not_a_merge_signal() {
        let options = crate::preferences::clean(
            &json!({"approvalMode":"fixed","approvalTarget":2,"notifyReview":true}),
        );
        let view = |votes, blocked: bool, draft: bool| {
            let status = if blocked {
                "Нужны правки"
            } else {
                "На ревью"
            };
            let ui = Preferences {
                options: options.clone(),
                ..Default::default()
            };
            dashboard(
                &json!({"jira":{"rows":[]},"bitbucket":{"rows":[{"id":"#1","repo":"demo","url":"https://example.org/pr/1","approved":votes,"reviewers":10,"reviewBlocked":blocked,"draft":draft,"status":status,"tasks":1,"attention":true,"ci":{"state":"failed"}}]}}),
                &json!({"rows":[]}),
                &ui,
            )
        };
        let before = view(1, false, false);
        let after = view(2, false, false);
        let pr = &after["bitbucket"]["rows"][0];
        assert_eq!(pr["approvalReached"], true);
        assert_eq!(pr["status"], "Одобрен");
        assert_eq!(pr["urgent"], true);
        let alerts = events(&before, &after, "bitbucket");
        assert_eq!(alerts.len(), 1);
        assert_eq!(alerts[0]["kind"], "notifyApprovalReached");
        let jump = events(&before, &view(3, false, false), "bitbucket");
        assert_eq!(jump.len(), 1);
        assert_eq!(jump[0]["text"], "Набраны одобрения · demo #1 · Голосов 3");
        let mut split = after.clone();
        split["options"]["delivery"]["notifyApprovalReached"] =
            json!({"bar":false,"desktop":false,"history":true});
        split["options"]["delivery"]["notifyReview"] =
            json!({"bar":false,"desktop":true,"history":true});
        let alerts = events(&before, &split, "bitbucket");
        assert_eq!(alerts.len(), 2);
        assert_eq!(alerts[0]["history"], true);
        assert_eq!(alerts[0]["desktop"], false);
        assert_eq!(alerts[1]["desktop"], true);
        assert_eq!(alerts[1]["history"], false);
        assert!(
            !events(&view(2, true, false), &view(3, false, false), "bitbucket")
                .iter()
                .any(|e| e["kind"] == "notifyApprovalReached")
        );
        assert!(events(&after, &after, "bitbucket").is_empty());
        assert!(events(&V::Null, &after, "bitbucket").is_empty());
        let mut offline = before.clone();
        offline["bitbucket"]["error"] = json!("offline");
        assert!(
            !events(&offline, &after, "bitbucket")
                .iter()
                .any(|e| e["kind"] == "notifyApprovalReached")
        );
        assert!(
            !events(&after, &view(3, false, false), "bitbucket")
                .iter()
                .any(|e| e["kind"] == "notifyApprovalReached")
        );
        assert_eq!(
            view(2, true, false)["bitbucket"]["rows"][0]["status"],
            "Нужны правки"
        );
        assert!(events(&view(1, false, true), &after, "bitbucket").is_empty());
        let mut changed = before.clone();
        changed["options"]["approvalTarget"] = json!(4);
        assert!(
            !events(&changed, &after, "bitbucket")
                .iter()
                .any(|e| e["kind"] == "notifyApprovalReached")
        );
    }

    #[test]
    fn all_reviewers_and_fixed_modes_preserve_real_vote_counts() {
        let data = json!({"bitbucket":{"rows":[{"approved":1,"reviewers":1,"status":"Одобрен"},{"approved":0,"reviewers":0,"status":"Без ревьюеров"}]}});
        let mut ui = Preferences {
            options: crate::preferences::defaults(),
            ..Default::default()
        };
        let snapshot = dashboard(&data, &V::Null, &ui);
        assert_eq!(snapshot["bitbucket"]["rows"][0]["approvalReached"], true);
        assert_eq!(snapshot["bitbucket"]["rows"][1]["approvalReached"], false);
        ui.options["approvalMode"] = json!("fixed");
        let v = dashboard(&data, &V::Null, &ui);
        assert_eq!(v["bitbucket"]["rows"][0]["approvalReached"], false);
        assert_eq!(v["bitbucket"]["rows"][0]["status"], "На ревью");
        assert_eq!(v["bitbucket"]["rows"][0]["approvalGoal"], 2);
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
    #[test]
    fn nested_and_process_rows_do_not_inflate_root_counts_or_break_links() {
        let data = json!({
            "jira": {"rows": [{"id": "EX-1", "title": "Main task", "group": "active", "url": "https://example.org/EX-1"}]},
            "bitbucket": {"rows": [{"keys": ["EX-1"], "attention": true}]}
        });
        let feed = json!({
            "rows": [
                {"identity": "codex-1", "provider": "codex", "client": "codex", "keys": ["EX-1"], "live": true, "state": "running"},
                {"identity": "codex-2", "provider": "codex", "client": "codex", "keys": ["EX-1"], "live": true, "state": "waiting"},
                {"identity": "codex-3", "provider": "codex", "client": "codex", "keys": [], "live": false, "state": "unread"},
                {"identity": "codex-4", "provider": "codex", "client": "codex", "keys": [], "live": false, "state": "failed"},
                {"identity": "codex-5", "provider": "codex", "client": "codex", "keys": [], "live": false, "state": "ready"},
                {"identity": "routes-1", "provider": "hermes", "client": "routes", "nested": true, "keys": ["EX-1"], "live": true, "state": "waiting"},
                {"identity": "mcp-1", "provider": "codex", "client": "codex", "nested": true, "keys": ["EX-1"], "live": false, "state": "unread"},
                {"identity": "child-1", "provider": "claude", "client": "claude", "nested": true, "keys": [], "live": false, "state": "failed"},
                {"identity": "process-gemini-1", "provider": "gemini", "client": "process", "keys": ["EX-1"], "live": true, "state": "waiting"}
            ]
        });

        let mut p = ui();
        p.options["barPrMode"] = json!("attention");
        let hidden_nested = dashboard(&data, &feed, &p);
        assert_eq!(rows(&hidden_nested["feed"]).len(), 6);
        assert_eq!(hidden_nested["live"], 2);
        assert_eq!(hidden_nested["sessionCount"], 5);
        assert_eq!(hidden_nested["agentAttention"], 3);
        assert_eq!(hidden_nested["barPrs"], 1);
        assert_eq!(
            hidden_nested["jira"]["rows"][0]["workers"],
            json!([0, 1, 5])
        );
        assert_eq!(
            hidden_nested["bitbucket"]["rows"][0]["workers"],
            json!([0, 1, 5])
        );
        assert_eq!(hidden_nested["feed"]["rows"][0]["issues"], json!([0]));
        assert_eq!(
            hidden_nested["feed"]["rows"][0]["issueLinks"][0]["id"],
            "EX-1"
        );

        p.options["showNested"] = json!(true);
        let mut hidden_workers = p.clone();
        hidden_workers.options["showOrchestrated"] = json!(false);
        let visible = sessions(&feed, &hidden_workers);
        assert!(visible.iter().all(|r| r["client"] != "routes"));
        assert!(visible.iter().any(|r| r["identity"] == "mcp-1"));
        let shown_nested = dashboard(&data, &feed, &p);
        assert_eq!(rows(&shown_nested["feed"]).len(), 9);
        assert_eq!(shown_nested["live"], 2);
        assert_eq!(shown_nested["sessionCount"], 5);
        assert_eq!(shown_nested["agentAttention"], 3);
        assert_eq!(shown_nested["barPrs"], 1);
        assert_eq!(
            shown_nested["jira"]["rows"][0]["workers"],
            json!([0, 1, 5, 6, 8])
        );
        assert_eq!(shown_nested["feed"]["rows"][5]["issues"], json!([0]));
        assert_eq!(
            shown_nested["feed"]["rows"][5]["issueLinks"][0]["id"],
            "EX-1"
        );
    }
    #[test]
    fn root_counts_track_visibility_and_marks() {
        let feed = json!({
            "rows": [
                {"identity": "a", "provider": "codex", "client": "codex", "live": true, "state": "waiting", "updated": 5},
                {"identity": "b", "provider": "codex", "client": "codex", "live": false, "state": "unread", "updated": 5},
                {"identity": "c", "provider": "codex", "client": "codex", "live": false, "state": "failed", "updated": 5},
                {"identity": "d", "provider": "codex", "client": "codex", "nested": true, "live": true, "state": "waiting", "updated": 5}
            ]
        });
        let mut p = ui();
        let initial = dashboard(&V::Null, &feed, &p);
        assert_eq!(initial["live"], 1);
        assert_eq!(initial["sessionCount"], 3);
        assert_eq!(initial["agentAttention"], 3);

        p.mark(&feed["rows"][1], "read").unwrap();
        let read_marked = dashboard(&V::Null, &feed, &p);
        assert_eq!(read_marked["sessionCount"], 3);
        assert_eq!(read_marked["agentAttention"], 2);

        p.mark(&feed["rows"][2], "archived").unwrap();
        let archived = dashboard(&V::Null, &feed, &p);
        assert_eq!(archived["sessionCount"], 2);
        assert_eq!(archived["agentAttention"], 1);

        p.options["showFinished"] = json!(false);
        let no_finished = dashboard(&V::Null, &feed, &p);
        assert_eq!(no_finished["live"], 1);
        assert_eq!(no_finished["sessionCount"], 1);
        assert_eq!(no_finished["agentAttention"], 1);

        p.options["hiddenStates"] = json!(["waiting"]);
        let all_hidden = dashboard(&V::Null, &feed, &p);
        assert_eq!(all_hidden["live"], 0);
        assert_eq!(all_hidden["sessionCount"], 0);
        assert_eq!(all_hidden["agentAttention"], 0);

        // Missing showNested option must still hide nested rows.
        let bare = Preferences {
            options: json!({}),
            ..Default::default()
        };
        assert_eq!(rows(&dashboard(&V::Null, &feed, &bare)["feed"]).len(), 3);
    }
    #[test]
    fn no_alerts_from_nested_or_process_rows_even_when_shown() {
        let before = json!({
            "rows": [
                {"identity": "root-done", "provider": "codex", "client": "codex", "title": "RootDone", "live": true, "state": "running"},
                {"identity": "root-wait", "provider": "codex", "client": "codex", "title": "RootWait", "live": true, "state": "running"},
                {"identity": "child-done", "provider": "claude", "client": "claude", "title": "ChildDone", "nested": true, "live": true, "state": "running"},
                {"identity": "route-wait", "provider": "hermes", "client": "routes", "title": "RouteWait", "nested": true, "live": true, "state": "running"},
                {"identity": "mcp-fail", "provider": "codex", "client": "codex", "title": "McpFail", "nested": true, "live": true, "state": "running"},
                {"identity": "proc-fail", "provider": "gemini", "client": "process", "title": "ProcFail", "live": true, "state": "running"},
                {"identity": "proc-wait", "provider": "aider", "client": "process", "title": "ProcWait", "live": true, "state": "running"},
                {"identity": "flip-nested", "provider": "codex", "client": "codex", "title": "FlipNested", "nested": true, "live": true, "state": "running"},
                {"identity": "flip-proc", "provider": "gemini", "client": "process", "title": "FlipProc", "live": true, "state": "running"}
            ]
        });
        let after = json!({
            "rows": [
                {"identity": "root-done", "provider": "codex", "client": "codex", "title": "RootDone", "live": false, "state": "ready"},
                {"identity": "root-wait", "provider": "codex", "client": "codex", "title": "RootWait", "live": true, "state": "waiting"},
                {"identity": "child-done", "provider": "claude", "client": "claude", "title": "ChildDone", "nested": true, "live": false, "state": "ready"},
                {"identity": "route-wait", "provider": "hermes", "client": "routes", "title": "RouteWait", "nested": true, "live": true, "state": "waiting"},
                {"identity": "mcp-fail", "provider": "codex", "client": "codex", "title": "McpFail", "nested": true, "live": false, "state": "failed"},
                {"identity": "proc-fail", "provider": "gemini", "client": "process", "title": "ProcFail", "live": false, "state": "failed"},
                {"identity": "proc-wait", "provider": "aider", "client": "process", "title": "ProcWait", "live": true, "state": "waiting"},
                {"identity": "flip-nested", "provider": "codex", "client": "codex", "title": "FlipNested", "nested": false, "live": false, "state": "ready"},
                {"identity": "flip-proc", "provider": "gemini", "client": "gemini", "title": "FlipProc", "live": false, "state": "ready"}
            ]
        });

        let mut p = ui();
        p.options["showNested"] = json!(true);

        let via_agent_events = agent_events(&before, &after, &p);
        assert_eq!(via_agent_events.len(), 2);
        let texts: Vec<&str> = via_agent_events
            .iter()
            .filter_map(|n| n["text"].as_str())
            .collect();
        assert_eq!(texts, ["Готово · RootDone", "Ждёт ответа · RootWait"]);

        let direct = events(
            &json!({"options": p.options, "feed": before}),
            &json!({"options": p.options, "feed": after}),
            "feed",
        );
        assert_eq!(direct, via_agent_events);
    }
}
