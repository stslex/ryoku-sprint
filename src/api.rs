use crate::config::Profile;
use regex::Regex;
use serde_json::{Value as V, json};
use std::sync::LazyLock;
use std::time::{SystemTime, UNIX_EPOCH};
use url::Url;

pub type Reply = Result<V, &'static str>;
pub type Get<'a> = dyn Fn(&'static str, &str) -> Reply + 'a;
pub const LOGIN: &str = "Проверьте API-токен";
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
    } else if matches!(name.trim(), "waiting" | "в ожидании")
        || ["block", "блокир", "on hold"]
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

fn assigned(me: &V, user: &V) -> bool {
    for key in ["accountId", "key", "name"] {
        if let (Some(a), Some(b)) = (me[key].as_str(), user[key].as_str())
            && !a.is_empty()
            && !b.is_empty()
        {
            return if key == "name" {
                a.eq_ignore_ascii_case(b)
            } else {
                a == b
            };
        }
    }
    false
}

fn jira(base: &str, get: &Get) -> Reply {
    let me = get("jira", &format!("{base}/rest/api/2/myself"))?;
    if !assigned(&me, &me) {
        return Err(LOGIN);
    }
    let mut rows = vec![];
    let mut names = vec![];
    let field_list = get("jira", &format!("{base}/rest/api/2/field")).unwrap_or_default();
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
    let mut fields = String::from("summary,status,assignee,parent,issuetype");
    if let Some(name) = sprint {
        fields.push(',');
        fields.push_str(name);
    }
    let mut offset = 0;
    loop {
        let page = get(
            "jira",
            &query(
                base,
                "/rest/api/2/search",
                &[
                    ("jql", JQL),
                    ("fields", &fields),
                    ("startAt", &offset.to_string()),
                    ("maxResults", "100"),
                ],
            ),
        )?;
        let items = page["issues"].as_array().ok_or(INVALID)?;
        for item in items {
            let f = &item["fields"];
            if !assigned(&me, &f["assignee"]) {
                continue;
            }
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
            let subtask = f["issuetype"]["subtask"] == true;
            let parent = if subtask {
                f["parent"]["key"].as_str().unwrap_or("")
            } else {
                ""
            };
            rows.push(
                json!({"id":id,"title":f["summary"],"status":f["status"]["name"],
                "parent":parent,"subtask":subtask,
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
        json!({"id":format!("#{number}"),"title":title,"draft":p["draft"]==true,"status":status,"url":url.as_str(),"attention":conflict||changes||tasks>0,
        "reviewBlocked":conflict||changes,"repo":slug,"approved":approved,"reviewers":reviewer.len(),"tasks":tasks,"comments":props["commentCount"].as_u64().unwrap_or(0),
        "branch":branch,"target":p["toRef"]["displayId"],"keys":keys(&format!("{branch} {title}"))}),
    )
}

// Only use a Jenkins job's numbered build URL. Never follow arbitrary links supplied by PRs.
pub(crate) fn build_url(base: &str, link: &str) -> Option<String> {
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
fn build(
    profile: &Profile,
    p: &V,
    get: &Get,
    client: &mut Option<Result<crate::jenkins::Client, &'static str>>,
) -> Option<V> {
    let sha = p["fromRef"]["latestCommit"].as_str()?;
    if !(7..=64).contains(&sha.len()) || !sha.bytes().all(|c| c.is_ascii_hexdigit()) {
        return None;
    }
    let summary = get(
        "bitbucket",
        &format!(
            "{}/rest/build-status/1.0/commits/{sha}?limit=50",
            profile.bitbucket
        ),
    )
    .ok()?;
    let checks = summary["values"].as_array()?;
    // Drop earlier attempts of the same check before ranking competing checks.
    let b = checks
        .iter()
        .filter(|b| {
            let Some(key) = b["key"].as_str().filter(|k| !k.is_empty()) else {
                return true;
            };
            !checks.iter().any(|other| {
                other["key"] == key && other["dateAdded"].as_u64() > b["dateAdded"].as_u64()
            })
        })
        .max_by_key(|b| {
            let jenkins = b["url"]
                .as_str()
                .and_then(|u| build_url(&profile.jenkins, u))
                .is_some();
            let severity = match b["state"].as_str() {
                Some("FAILED" | "FAILURE" | "UNSTABLE") => 2,
                Some("INPROGRESS") => 1,
                _ => 0,
            };
            (jenkins, severity, b["dateAdded"].as_u64())
        })?;
    let url = b["url"]
        .as_str()
        .and_then(|link| build_url(&profile.jenkins, link))
        .unwrap_or_default();
    let details = if url.is_empty() {
        V::Null
    } else if let Some(alias) = crate::jenkins::selected(profile) {
        client
            .get_or_insert_with(|| {
                let client = crate::jenkins::Client::connect(alias)?;
                #[cfg(target_os = "macos")]
                let client = {
                    let mut client = client;
                    client.confirm_controller(&profile.jenkins)?;
                    client
                };
                Ok(client)
            })
            .as_mut()
            .ok()
            .and_then(|c| c.build(&profile.jenkins, &url).ok())
            .unwrap_or_default()
    } else {
        get("jenkins", &format!("{url}/api/json?tree=building,result")).unwrap_or_default()
    };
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
    let state = match result {
        "SUCCESS" | "SUCCESSFUL" => "success",
        "FAILURE" | "FAILED" | "UNSTABLE" => "failed",
        "INPROGRESS" => "running",
        "ABORTED" | "CANCELLED" => "cancelled",
        _ => "unknown",
    };
    let build_key = if url.is_empty() {
        b["key"].as_str().unwrap_or("")
    } else {
        &url
    };
    Some(
        json!({"url":url,"status":label,"state":state,"failed":state=="failed",
        "id":format!("{sha}-{build_key}")}),
    )
}
fn pulls(profile: &Profile, get: &Get) -> Reply {
    let mut client = None;
    let mut offset = 0;
    let mut rows = vec![];
    let base = &profile.bitbucket;
    loop {
        let page = get(
            "bitbucket",
            &format!(
                "{base}/rest/api/1.0/dashboard/pull-requests?role=AUTHOR&state=OPEN&limit=100&start={offset}"
            ),
        )?;
        for p in page["values"].as_array().ok_or(INVALID)? {
            let mut row = pull(p, base)?;
            if rows.iter().any(|r: &V| r["url"] == row["url"]) {
                continue;
            }
            if let Some(ci) = build(profile, p, get, &mut client) {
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
        "jira" => get("jira", &format!("{base}/rest/api/2/myself"))?["self"].is_string(),
        "bitbucket" => get(
            "bitbucket",
            &format!("{base}/rest/api/1.0/dashboard/pull-requests?role=AUTHOR&state=OPEN&limit=1"),
        )?["values"]
            .is_array(),
        "jenkins" => {
            if let Some(alias) = crate::jenkins::selected(profile) {
                let mut client = crate::jenkins::Client::connect(alias)?;
                client.check()?;
                #[cfg(target_os = "macos")]
                client.confirm_controller(base)?;
                return Ok(json!({"url":base}));
            }
            let who = get(
                "jenkins",
                &format!("{base}/whoAmI/api/json?tree=authenticated,anonymous"),
            )?;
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
    fn verification_keeps_service_identity_on_overlapping_paths() {
        let p = Profile {
            jira: "https://example.org".into(),
            jenkins: "https://example.org/rest".into(),
            ..Default::default()
        }
        .checked()
        .unwrap();
        verify("jira", &p, &|service, url| {
            assert_eq!(service, "jira");
            assert!(p.accepts(service, url));
            assert!(p.accepts("jenkins", url));
            Ok(json!({"self":"ok"}))
        })
        .unwrap();
        assert!(!p.accepts("jira", "https://example.org.invalid/api"));
        assert!(!p.accepts("jenkins", "https://example.org/restful/api"));
        assert!(!p.accepts("bitbucket", "https://example.org/api"));
    }
    #[test]
    fn statuses() {
        for (name, category, want) in [
            ("Review", "new", "review"),
            ("Blocked", "indeterminate", "blocked"),
            ("В ожидании", "new", "blocked"),
            ("Waiting", "indeterminate", "blocked"),
            ("Waiting for review", "indeterminate", "review"),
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
        let result=jira("https://example.org",&|_,url|{
            if url.ends_with("/myself"){return Ok(json!({"key":"mine"}));}
            if url.ends_with("/field"){return Ok(json!([{"id":"customfield_1","name":"Sprint"}]));}
            assert!(url.contains("openSprints") && url.contains("currentUser"));
            let id=if url.contains("startAt=0"){"T-1"}else{"T-2"};
            Ok(json!({"total":2,"issues":[{"key":id,"fields":{"assignee":{"key":"mine"},"customfield_1":["Sprint[state=ACTIVE,name=Week]"]}}]}))
        }).unwrap();
        assert_eq!(result["rows"].as_array().unwrap().len(), 2);
        assert_eq!(result["names"], json!(["Week"]));
    }
    #[test]
    fn no_partial() {
        assert!(
            jira(
                "https://example.org",
                &|_, url| if url.ends_with("/myself") {
                    Ok(json!({"name":"me"}))
                } else {
                    Ok(json!({"total":1,"issues":[]}))
                }
            )
            .is_err()
        );
    }
    #[test]
    fn reporter_and_parent_are_not_assignees() {
        let rows=jira("https://example.org",&|_,url|{
            if url.ends_with("/myself"){return Ok(json!({"key":"mine","name":"me"}));}
            if url.ends_with("/field"){return Ok(json!([]));}
            Ok(json!({"total":4,"issues":[
                {"key":"A-1","fields":{"reporter":{"key":"mine"},"assignee":{"key":"other","name":"me"}}},
                {"key":"A-2","fields":{"reporter":{"key":"mine"},"assignee":null}},
                {"key":"A-3","fields":{"assignee":{"displayName":"me"}}},
                {"key":"A-4","fields":{"assignee":{"key":"mine"},"parent":{"key":"A-1"},"issuetype":{"subtask":true}}}
            ]}))
        }).unwrap();
        assert_eq!(rows["rows"].as_array().unwrap().len(), 1);
        assert_eq!(rows["rows"][0]["id"], "A-4");
        assert_eq!(rows["rows"][0]["parent"], "A-1");
    }
    #[test]
    fn jenkins_build_survives_other_checks_and_timestamp_changes() {
        let p = Profile {
            jenkins: "https://ci.example.org".into(),
            ..Default::default()
        };
        let sample = |date| {
            build(&p,&json!({"fromRef":{"latestCommit":"abcdef123"}}),&|_,u|{
            if u.contains("build-status"){return Ok(json!({"values":[
                {"url":"https://ci.example.org/job/test/42","dateAdded":date,"state":"FAILED"},
                {"url":"https://other.example.org","dateAdded":42,"state":"SUCCESSFUL"}
            ]}));}
            assert!(u.starts_with("https://ci.example.org/job/test/42/api/json"));
            Ok(json!({"result":"FAILURE"}))
        },&mut None).unwrap()
        };
        assert_eq!(sample(1)["state"], "failed");
        assert_eq!(sample(1)["id"], sample(2)["id"]);
    }
    #[test]
    fn successful_rerun_replaces_failure() {
        let ci = build(
            &Profile::default(),
            &json!({"fromRef":{"latestCommit":"abcdef123"}}),
            &|_, _| {
                Ok(
                    json!({"values":[{"key":"build","state":"FAILED","dateAdded":1},
            {"key":"build","state":"SUCCESSFUL","dateAdded":2}]}),
                )
            },
            &mut None,
        )
        .unwrap();
        assert_eq!(ci["state"], "success");
    }
    #[test]
    fn ci_without_jenkins() {
        let ci = build(
            &Profile::default(),
            &json!({"fromRef":{"latestCommit":"abcdef123"}}),
            &|_, url| {
                assert!(url.contains("/rest/build-status/"));
                Ok(json!({"values":[{"state":"INPROGRESS","url":"https://external.example.org"}]}))
            },
            &mut None,
        )
        .unwrap();
        assert_eq!(ci["state"], "running");
        assert_eq!(ci["url"], "");
    }
    #[test]
    fn pulls_and_ci() {
        let p = Profile {
            bitbucket: "https://scm.example.org".into(),
            jenkins: "https://ci.example.org".into(),
            ..Default::default()
        };
        let result=pulls(&p,&|service,url|{
            assert_eq!(service, if url.starts_with(&p.jenkins) {"jenkins"} else {"bitbucket"});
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
            verify("jenkins", &p, &|_, _| Ok(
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
