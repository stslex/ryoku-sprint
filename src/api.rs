use crate::config::Profile;
use regex::Regex;
use serde_json::{Value as V, json};
use std::sync::LazyLock;
use std::time::{SystemTime, UNIX_EPOCH};
use url::Url;

pub type Reply = Result<V, &'static str>;
pub type Get<'a> = dyn Fn(&str) -> Reply + 'a;
pub const LOGIN: &str = "Войдите в сервис";
pub const OFFLINE: &str = "Нет связи";
const INVALID: &str = "Неожиданный ответ";
const JQL: &str = "assignee = currentUser() AND sprint in openSprints() ORDER BY updated DESC";

pub fn keys(text: &str) -> Vec<String> {
    static RE: LazyLock<Regex> =
        LazyLock::new(|| Regex::new(r"(?i)\b[A-Z][A-Z0-9_]*-\d+\b").unwrap());
    let mut keys = vec![];
    for m in RE.find_iter(text) {
        let key = m.as_str().to_ascii_uppercase();
        if !keys.contains(&key) {
            keys.push(key);
        }
    }
    keys
}
fn query(base: &str, path: &str, params: &[(&str, &str)]) -> String {
    let mut u = Url::parse(&format!("{base}{path}")).expect("validated service URL");
    u.query_pairs_mut().extend_pairs(params);
    u.into()
}
fn group(status: &V) -> &'static str {
    let name = status["name"].as_str().unwrap_or("").to_lowercase();
    let category = &status["statusCategory"]["key"];
    if category == "done" {
        "done"
    } else if ["block", "блокир", "on hold"]
        .iter()
        .any(|s| name.contains(s))
    {
        "blocked"
    } else if ["review", "ревью", "проверке кода"]
        .iter()
        .any(|s| name.contains(s))
    {
        "review"
    } else if category == "new" {
        "todo"
    } else {
        "active"
    }
}

fn sprint_name(s: &V) -> Option<&str> {
    if let Some(raw) = s.as_str() {
        let field = |key: &str| raw.split(['[', ',', ']']).find_map(|s| s.strip_prefix(key));
        if field("state=")? == "ACTIVE" {
            return field("name=");
        }
    } else if s["state"].as_str()?.eq_ignore_ascii_case("active") {
        return s["name"].as_str();
    }
    None
}

fn jira(base: &str, get: &Get) -> Reply {
    let mut rows = vec![];
    let mut names = vec![];
    let field_list = get(&format!("{base}/rest/api/2/field")).unwrap_or_default();
    let sprint = field_list
        .as_array()
        .and_then(|list| {
            list.iter().find(|f| {
                f["schema"]["custom"] == "com.pyxis.greenhopper.jira:gh-sprint"
                    || f["name"] == "Sprint"
            })
        })
        .and_then(|f| f["id"].as_str())
        .filter(|id| {
            id.strip_prefix("customfield_")
                .is_some_and(|s| s.parse::<u64>().is_ok())
        });
    let fields = sprint
        .map(|name| format!("summary,status,{name}"))
        .unwrap_or_else(|| "summary,status".into());
    let mut offset = 0;
    loop {
        let page = get(&query(
            base,
            "/rest/api/2/search",
            &[
                ("jql", JQL),
                ("fields", &fields),
                ("startAt", &offset.to_string()),
                ("maxResults", "100"),
            ],
        ))?;
        let items = page["issues"].as_array().ok_or(INVALID)?;
        for item in items {
            let f = &item["fields"];
            let id = item["key"].as_str().ok_or(INVALID)?;
            if rows.iter().any(|r: &V| r["id"] == id) {
                continue;
            }
            if let Some(sprints) = sprint.and_then(|key| f[key].as_array()) {
                for name in sprints.iter().filter_map(sprint_name) {
                    if !names.iter().any(|n| n == name) {
                        names.push(name.to_owned());
                    }
                }
            }
            rows.push(
                json!({"id":id,"title":f["summary"],"status":f["status"]["name"],
                "group":group(&f["status"]),"url":format!("{base}/browse/{id}")}),
            );
        }
        offset += items.len();
        if offset as u64 >= page["total"].as_u64().ok_or(INVALID)? {
            break;
        }
        if items.is_empty() || offset >= 5000 {
            return Err(INVALID);
        }
    }
    Ok(json!({"rows":rows,"names":names,"url":query(base,"/issues/",&[("jql",JQL)])}))
}

fn pull(p: &V, base: &str) -> Reply {
    let reviewer = p["reviewers"]
        .as_array()
        .map(Vec::as_slice)
        .unwrap_or_default();
    let approved = reviewer
        .iter()
        .filter(|r| r["approved"] == true || r["status"] == "APPROVED")
        .count();
    let changes = reviewer.iter().any(|r| r["status"] == "NEEDS_WORK");
    let props = &p["properties"];
    let conflict =
        props["mergeResult"]["current"] != false && props["mergeResult"]["outcome"] == "CONFLICTED";
    let tasks = props["openTaskCount"].as_u64().unwrap_or(0);
    let status = if conflict {
        "Конфликт"
    } else if changes {
        "Нужны правки"
    } else if p["draft"] == true {
        "Черновик"
    } else if reviewer.is_empty() {
        "Без ревьюеров"
    } else if approved == reviewer.len() {
        "Одобрен"
    } else {
        "На ревью"
    };
    let repo = &p["toRef"]["repository"];
    let slug = repo["slug"].as_str().ok_or(INVALID)?;
    let project = repo["project"]["key"].as_str().ok_or(INVALID)?;
    let number = p["id"].as_u64().ok_or(INVALID)?;
    let branch = p["fromRef"]["displayId"].as_str().ok_or(INVALID)?;
    let title = p["title"].as_str().ok_or(INVALID)?;
    let mut url = Url::parse(base).map_err(|_| INVALID)?;
    url.path_segments_mut()
        .map_err(|_| INVALID)?
        .pop_if_empty()
        .extend([
            "projects",
            project,
            "repos",
            slug,
            "pull-requests",
            &number.to_string(),
            "overview",
        ]);
    Ok(
        json!({"id":format!("#{number}"),"title":title,"status":status,"url":url.as_str(),"attention":conflict||changes||tasks>0,
        "repo":slug,"approved":approved,"reviewers":reviewer.len(),"tasks":tasks,"comments":props["commentCount"].as_u64().unwrap_or(0),
        "branch":branch,"target":p["toRef"]["displayId"],"keys":keys(&format!("{branch} {title}"))}),
    )
}

// Only use a Jenkins job's numbered build URL. Never follow arbitrary links supplied by PRs.
fn build_url(base: &str, link: &str) -> Option<String> {
    // Jenkins multibranch encodes a branch separator as %252F inside a job segment.
    static JOB: LazyLock<Regex> = LazyLock::new(|| {
        Regex::new(r"^(/job/([a-zA-Z0-9_.@-]|%20|%252[Ff])+)+/[0-9]+/?$").unwrap()
    });
    let tail = link.strip_prefix(base)?;
    if base.is_empty()
        || !JOB.is_match(tail)
        || tail
            .replace("%252F", "/")
            .replace("%252f", "/")
            .split('/')
            .any(|s| matches!(s, "." | ".."))
    {
        return None;
    }
    Some(link.trim_end_matches('/').into())
}
fn build(profile: &Profile, p: &V, get: &Get) -> Option<V> {
    let sha = p["fromRef"]["latestCommit"].as_str()?;
    if profile.jenkins.is_empty()
        || !(7..=64).contains(&sha.len())
        || !sha.bytes().all(|c| c.is_ascii_hexdigit())
    {
        return None;
    }
    let summary = get(&format!(
        "{}/rest/build-status/1.0/commits/{sha}?limit=50",
        profile.bitbucket
    ))
    .ok()?;
    let item = summary["values"]
        .as_array()?
        .iter()
        .filter_map(|b| Some((b, build_url(&profile.jenkins, b["url"].as_str()?)?)))
        .max_by_key(|(b, _)| b["dateAdded"].as_u64())?;
    let (b, url) = item;
    let details = get(&format!("{url}/api/json?tree=building,result")).unwrap_or_default();
    let result = if details["building"] == true {
        "INPROGRESS"
    } else {
        details["result"]
            .as_str()
            .or_else(|| b["state"].as_str())
            .unwrap_or("UNKNOWN")
    };
    let label = match result {
        "SUCCESS" | "SUCCESSFUL" => "Успешно",
        "FAILURE" | "FAILED" => "Ошибка",
        "INPROGRESS" => "Сборка",
        "UNSTABLE" => "Нестабильно",
        "ABORTED" | "CANCELLED" => "Отменено",
        _ => "Нет статуса",
    };
    Some(json!({"url":url,"status":label,"failed":matches!(result,"FAILURE"|"FAILED"|"UNSTABLE")}))
}
fn pulls(profile: &Profile, get: &Get) -> Reply {
    let mut offset = 0;
    let mut rows = vec![];
    let base = &profile.bitbucket;
    loop {
        let page = get(&format!(
            "{base}/rest/api/1.0/dashboard/pull-requests?role=AUTHOR&state=OPEN&limit=100&start={offset}"
        ))?;
        for p in page["values"].as_array().ok_or(INVALID)? {
            let mut row = pull(p, base)?;
            if rows.iter().any(|r: &V| r["url"] == row["url"]) {
                continue;
            }
            if let Some(ci) = build(profile, p, get) {
                if ci["failed"] == true {
                    row["attention"] = json!(true);
                }
                row["ci"] = ci;
            }
            rows.push(row);
        }
        if page["isLastPage"] == true {
            break;
        }
        offset = page["nextPageStart"]
            .as_u64()
            .filter(|&n| n > offset && n < 5000)
            .ok_or(INVALID)?;
    }
    rows.sort_by_key(|r| r["attention"] != true);
    Ok(json!({"url":format!("{base}/dashboard"),"rows":rows}))
}

pub fn verify(service: &str, profile: &Profile, get: &Get) -> Reply {
    let base = profile.base(service);
    let ok = match service {
        "jira" => get(&format!("{base}/rest/api/2/myself"))?["self"].is_string(),
        "bitbucket" => get(&format!(
            "{base}/rest/api/1.0/dashboard/pull-requests?role=AUTHOR&state=OPEN&limit=1"
        ))?["values"]
            .is_array(),
        "jenkins" => {
            let who = get(&format!(
                "{base}/whoAmI/api/json?tree=authenticated,anonymous"
            ))?;
            who["authenticated"] == true && who["anonymous"] == false
        }
        _ => false,
    };
    if ok {
        Ok(json!({"url":base}))
    } else {
        Err(LOGIN)
    }
}

pub fn fetch(service: &str, profile: &Profile, get: &Get) -> Reply {
    let mut data = match service {
        "jira" => jira(&profile.jira, get)?,
        "bitbucket" => pulls(profile, get)?,
        "jenkins" => verify(service, profile, get)?,
        _ => return Err(INVALID),
    };
    data["synced"] = json!(
        SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .unwrap_or_default()
            .as_secs()
    );
    Ok(data)
}

pub fn update(previous: &mut V, result: Reply) {
    match result {
        Ok(v) => *previous = v,
        Err(OFFLINE) if previous["synced"].is_number() => previous["error"] = json!(OFFLINE),
        Err(e) => *previous = json!({"error":e}),
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn statuses() {
        for (name, category, want) in [
            ("Review", "new", "review"),
            ("Blocked", "indeterminate", "blocked"),
            ("Backlog", "new", "todo"),
            ("Develop", "indeterminate", "active"),
            ("Review", "done", "done"),
        ] {
            assert_eq!(
                group(&json!({"name":name,"statusCategory":{"key":category}})),
                want
            );
        }
        assert_eq!(keys("feature/ab-1 AB-1 + ABC-22"), ["AB-1", "ABC-22"]);
    }
    #[test]
    fn sprint_pages() {
        let result=jira("https://example.org",&|url|{
            if url.ends_with("/field"){return Ok(json!([{"id":"customfield_1","name":"Sprint"}]));}
            assert!(url.contains("openSprints") && url.contains("currentUser"));
            let id=if url.contains("startAt=0"){"T-1"}else{"T-2"};
            Ok(json!({"total":2,"issues":[{"key":id,"fields":{"customfield_1":["Sprint[state=ACTIVE,name=Week]"]}}]}))
        }).unwrap();
        assert_eq!(result["rows"].as_array().unwrap().len(), 2);
        assert_eq!(result["names"], json!(["Week"]));
    }
    #[test]
    fn no_partial() {
        assert!(
            jira("https://example.org", &|_| Ok(
                json!({"total":1,"issues":[]})
            ))
            .is_err()
        );
    }
    #[test]
    fn pulls_and_ci() {
        let p = Profile {
            bitbucket: "https://scm.example.org".into(),
            jenkins: "https://ci.example.org".into(),
            ..Default::default()
        };
        let result=pulls(&p,&|url|{
            if url.contains("build-status"){return Ok(json!({"values":[{"url":"https://ci.example.org/job/test/19/"}]}));}
            if url.starts_with(&p.jenkins){return Ok(json!({"result":"FAILURE"}));}
            assert!(url.contains("role=AUTHOR&state=OPEN"));
            Ok(json!({"isLastPage":true,"values":[{"id":7,"title":"AB-2","reviewers":[{"approved":true},{"status":"NEEDS_WORK"}],
            "fromRef":{"displayId":"feature/ab-1","latestCommit":"01234abc"},"toRef":{"repository":{"slug":"app","project":{"key":"AA"}}}}]}))
        }).unwrap();
        let pr = &result["rows"][0];
        assert_eq!(pr["keys"], json!(["AB-1", "AB-2"]));
        assert_eq!(pr["status"], "Нужны правки");
        assert_eq!(pr["approved"], 1);
        assert_eq!(pr["ci"]["failed"], true);
    }
    #[test]
    fn rejects_external_builds() {
        for link in [
            "https://ci.example.org.bad/job/x/1",
            "https://ci.example.org/job/../1",
            "https://ci.example.org/job/demo%252F..%252Ftmp/1",
            "https://ci.example.org/job/demo%252F%2E%2E/1",
            "https://ci.example.org/manage",
            "https://ci.example.org/job/x/1?query",
        ] {
            assert!(build_url("https://ci.example.org", link).is_none());
        }
    }
    #[test]
    fn nested_builds() {
        let link = "https://ci.example.org/jenkins/job/App%20Demo/job/feature%252FEX-42/123";
        assert_eq!(
            build_url("https://ci.example.org/jenkins", link).as_deref(),
            Some(link)
        );
    }
    #[test]
    fn anonymous_jenkins_is_logged_out() {
        let p = Profile {
            jenkins: "https://ci.example.org".into(),
            ..Default::default()
        };
        assert_eq!(
            verify("jenkins", &p, &|_| Ok(
                json!({"authenticated":true,"anonymous":true})
            )),
            Err(LOGIN)
        );
    }
    #[test]
    fn no_rows_after_logout() {
        let mut v = json!({"synced":1,"rows":[{}]});
        update(&mut v, Err(OFFLINE));
        assert_eq!(v["synced"], 1);
        update(&mut v, Err(LOGIN));
        assert!(v["rows"].is_null());
    }
}
