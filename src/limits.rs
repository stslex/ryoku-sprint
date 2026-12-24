//! Read usage from signed-in clients. Only window labels, percentages and
//! reset times are published. Never forward provider responses to the shell.
use crate::agents;
use serde_json::{Value as V, json};
use std::process::Command;

// Group names can be account-specific. Only publish known product names.
fn group_name(value: &V, index: usize) -> String {
    match value
        .as_str()
        .unwrap_or("")
        .trim()
        .to_ascii_lowercase()
        .as_str()
    {
        "codex" => "Codex".into(),
        "codex_spark" | "codex-spark" | "spark" => "Spark".into(),
        "gemini" | "gemini models" => "Gemini".into(),
        "claude and gpt models" | "claude & gpt models" => "Claude и GPT".into(),
        "claude" => "Claude".into(),
        _ => format!("Группа {}", index + 1),
    }
}

fn percent(value: f64) -> Option<u64> {
    (0.0..=100.0).contains(&value).then(|| value.round() as u64)
}

fn codex(raw: &V) -> Vec<V> {
    let mut rows = vec![];
    let entries: Vec<&V> = match raw["rateLimitsByLimitId"].as_object() {
        Some(entries) if !entries.is_empty() => entries.values().take(16).collect(),
        _ => vec![&raw["rateLimits"]],
    };
    for (index, entry) in entries.into_iter().enumerate() {
        let group = if entry["limitId"].is_null() && entry["limitName"].is_null() {
            "Codex".to_owned()
        } else {
            group_name(
                entry
                    .get("limitId")
                    .filter(|v| v.is_string())
                    .unwrap_or(&entry["limitName"]),
                index,
            )
        };
        for key in ["primary", "secondary"] {
            let item = &entry[key];
            let Some(left) = item["usedPercent"].as_f64().and_then(|u| percent(100. - u)) else {
                continue;
            };
            let window = match item["windowDurationMins"].as_u64() {
                Some(10080) => "7 д".to_string(),
                Some(m) if m > 0 && m.is_multiple_of(60) => format!("{} ч", m / 60),
                Some(m) if m > 0 => format!("{m} мин"),
                _ if key == "primary" => "Основной".into(),
                _ => "Дополнительный".into(),
            };
            let reset = item["resetsAt"]
                .as_u64()
                .filter(|v| (1..253402300800).contains(v));
            rows.push(json!({"group":group,"window":window,"remaining":left,"reset":reset}));
        }
    }
    rows
}

fn antigravity(raw: &V) -> Vec<V> {
    let mut rows = vec![];
    let data = raw
        .pointer("/command/data/groups")
        .or_else(|| raw.get("groups"));
    for (index, group) in data
        .and_then(V::as_array)
        .into_iter()
        .flatten()
        .take(12)
        .enumerate()
    {
        let name = group_name(&group["name"], index);
        for bucket in group["buckets"].as_array().into_iter().flatten().take(8) {
            let Some(left) = bucket["remaining_fraction"]
                .as_f64()
                .and_then(|v| percent(v * 100.))
            else {
                continue;
            };
            let window = match bucket["window"].as_str() {
                Some("weekly") => "7 д".to_owned(),
                Some("5h") => "5 ч".to_owned(),
                Some("daily") => "24 ч".to_owned(),
                _ => "Лимит".to_owned(),
            };
            let reset = bucket["reset_time"].as_str().filter(|s| {
                s.len() <= 40
                    && s.contains('T')
                    && s.bytes()
                        .all(|b| b.is_ascii_digit() || b"-+.TZ:".contains(&b))
            });
            rows.push(json!({"group":name,"window":window,"remaining":left,"reset":reset}));
        }
    }
    rows
}

pub fn read(provider: &str) -> Vec<V> {
    match provider {
        "codex" => agents::codex_limits()
            .map(|v| codex(&v))
            .unwrap_or_default(),
        "antigravity" => agents::output_timeout(
            Command::new("agy").args(["usage", "--json"]),
            std::time::Duration::from_secs(15),
        )
        .ok()
        .and_then(|raw| serde_json::from_slice::<V>(&raw).ok())
        .map(|v| antigravity(&v))
        .unwrap_or_default(),
        _ => vec![],
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn opaque_labels_never_reach_the_widget() {
        let hidden = "Private Workspace";
        let a = codex(&json!({"rateLimits":{"limitName":hidden,"primary":{"usedPercent":10}}}));
        let b = antigravity(
            &json!({"groups":[{"name":hidden,"buckets":[{"window":hidden,"remaining_fraction":0.5}]}]}),
        );
        assert_eq!(a[0]["remaining"], 90);
        assert_eq!(b[0]["remaining"], 50);
        assert!(!json!([a, b]).to_string().contains(hidden));
    }
    #[test]
    fn both_codex_shapes_are_projected_once() {
        let limit = json!({"limitId":"codex","primary":{"windowDurationMins":300,"usedPercent":25.0,"resetsAt":1700000000},
            "secondary":{"windowDurationMins":10080,"usedPercent":100},"account":"private"});
        let legacy = codex(&json!({"rateLimits":limit}));
        assert_eq!(legacy.len(), 2);
        assert_eq!(legacy[0]["remaining"], 75);
        assert_eq!(legacy[1]["remaining"], 0);
        assert!(!json!(legacy).to_string().contains("private"));
        assert_eq!(
            legacy,
            codex(&json!({"rateLimits":limit,"rateLimitsByLimitId":{"codex":limit}}))
        );
        assert!(codex(&json!({"rateLimits":{"primary":{"usedPercent":-1}}})).is_empty());
    }
    #[test]
    fn agy_handles_multiple_windows_without_disclosing_raw_fields() {
        let result = antigravity(
            &json!({"command":{"data":{"groups":[{"name":"Gemini","buckets":[
            {"remaining_fraction":0.558,"window":"5h","reset_time":"2027-01-03T00:00:00Z","description":"private"},
            {"remaining_fraction":1,"window":"weekly","reset_time":null},
            {"remaining_fraction":2,"window":"daily"}]}]}}}),
        );
        assert_eq!(result.len(), 2);
        assert_eq!(result[0]["remaining"], 56);
        assert_eq!(result[1]["remaining"], 100);
        assert!(!json!(result).to_string().contains("private"));
    }
}
