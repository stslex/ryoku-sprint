//! Shared view model. Clients only render rows, styles and user actions.
use serde_json::{Value as V, json};

fn rows(v: &V) -> &[V] {
    v["rows"].as_array().map(Vec::as_slice).unwrap_or_default()
}
fn matches(a: &V, b: &V) -> bool {
    a["keys"].as_array().is_some_and(|keys| {
        keys.iter().any(|key| {
            key == &b["id"]
                || b["keys"]
                    .as_array()
                    .is_some_and(|other| other.contains(key))
        })
    })
}

pub fn dashboard(data: &V, feed: &V) -> V {
    let mut model = data.clone();
    let tasks = rows(&data["jira"]);
    let prs = rows(&data["bitbucket"]);
    let agents = rows(feed);
    let done = tasks.iter().filter(|t| t["group"] == "done").count();
    model["done"] = json!(done);
    model["remaining"] = json!(tasks.len() - done);
    model["live"] = json!(agents.iter().filter(|a| a["live"] == true).count());
    model["feed"] = feed.clone();
    for (i, t) in tasks.iter().enumerate() {
        let row = &mut model["jira"]["rows"][i];
        row["prs"] = json!(
            prs.iter()
                .enumerate()
                .filter(|(_, p)| matches(p, t))
                .map(|(i, _)| i)
                .collect::<Vec<_>>()
        );
        row["workers"] = json!(
            agents
                .iter()
                .enumerate()
                .filter(|(_, a)| matches(a, t))
                .map(|(i, _)| i)
                .collect::<Vec<_>>()
        );
    }
    for (i, p) in prs.iter().enumerate() {
        let row = &mut model["bitbucket"]["rows"][i];
        row["workers"] = json!(
            agents
                .iter()
                .enumerate()
                .filter(|(_, a)| matches(a, p))
                .map(|(i, _)| i)
                .collect::<Vec<_>>()
        );
        row["issues"] = json!(
            tasks
                .iter()
                .enumerate()
                .filter(|(_, t)| matches(p, t))
                .map(|(i, _)| i)
                .collect::<Vec<_>>()
        );
    }
    for (i, a) in agents.iter().enumerate() {
        model["feed"]["rows"][i]["issues"] = json!(
            tasks
                .iter()
                .enumerate()
                .filter(|(_, t)| matches(a, t))
                .map(|(i, _)| i)
                .collect::<Vec<_>>()
        );
    }
    model
}
#[test]
fn joins_by_issue_key() {
    let data = json!({"jira":{"rows":[{"id":"EX-2","group":"done"},{"id":"EX-3"}]},
        "bitbucket":{"rows":[{"keys":["EX-3"]}]}});
    let view = dashboard(&data, &json!({"rows":[{"keys":["EX-3"],"live":true}]}));
    assert_eq!(view["remaining"], 1);
    assert_eq!(view["live"], 1);
    assert_eq!(view["jira"]["rows"][1]["prs"], json!([0]));
    assert_eq!(view["bitbucket"]["rows"][0]["workers"], json!([0]));
    assert_eq!(view["feed"]["rows"][0]["issues"], json!([1]));
    assert_eq!(view["jira"]["rows"][0]["workers"], json!([]));
}
