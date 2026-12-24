//! Read-only Jenkins MCP transport. The selected launcher owns authentication.
//! No commands, arguments or environment overrides are copied from MCP settings.
use crate::{api::Reply, config::Profile, tokens::Source};
use serde_json::{Value, json};
use std::{
    fs,
    io::{BufRead, BufReader, Read, Write},
    os::unix::fs::MetadataExt,
    path::{Path, PathBuf},
    process::{Child, Command, Stdio},
    sync::mpsc::{self, Receiver},
    thread,
    time::{Duration, Instant},
};

const UNAVAILABLE: &str = "Нет ответа от Jenkins MCP";
const FAILED: &str = "Jenkins MCP не вернул данные";
const MAX_FRAME: u64 = 1_048_576;

pub(crate) fn launcher(home: &Path, alias: &str) -> Option<PathBuf> {
    if !(alias == "jenkins" || alias.starts_with("jenkins-"))
        || alias.len() > 80
        || !alias
            .bytes()
            .all(|c| c.is_ascii_alphanumeric() || matches!(c, b'-' | b'_'))
    {
        return None;
    }
    Some(home.join("./.local/bin").join(format!("{alias}-mcp")))
}

pub(crate) fn selected(profile: &Profile) -> Option<&str> {
    match &profile.api.get("jenkins")?.source {
        Source::JenkinsMcp(alias) => Some(alias),
        _ => None,
    }
}

pub(crate) struct Client {
    child: Child,
    replies: Receiver<Value>,
    seq: u64,
    unresponsive: bool,
}
impl Drop for Client {
    fn drop(&mut self) {
        drop(self.child.stdin.take());
        if self.child.try_wait().ok().flatten().is_none() {
            let _ = self.child.kill();
        }
        let _ = self.child.wait();
    }
}

impl Client {
    pub fn connect(alias: &str) -> Result<Self, &'static str> {
        let home = dirs::home_dir().ok_or(UNAVAILABLE)?;
        let file = launcher(&home, alias).ok_or(UNAVAILABLE)?;
        let info = fs::symlink_metadata(&file).map_err(|_| UNAVAILABLE)?;
        if !info.is_file()
            || info.mode() & 0o122 != 0o100
            || info.uid() != fs::metadata(&home).map_err(|_| UNAVAILABLE)?.uid()
        {
            return Err("Проверьте файл запуска Jenkins MCP");
        }
        let mut command = Command::new(file);
        #[cfg(target_os = "macos")]
        crate::agents::local_environment(&mut command);
        let mut child = command
            .current_dir(home)
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .stderr(Stdio::null())
            .spawn()
            .map_err(|_| UNAVAILABLE)?;
        let mut reader = BufReader::new(child.stdout.take().ok_or(UNAVAILABLE)?);
        let (tx, replies) = mpsc::sync_channel(4);
        thread::spawn(move || {
            let mut line = Vec::new();
            loop {
                line.clear();
                let Ok(1..) = reader.by_ref().take(MAX_FRAME).read_until(b'\n', &mut line) else {
                    break;
                };
                if !line.ends_with(b"\n") {
                    break;
                }
                let Ok(msg) = serde_json::from_slice::<Value>(&line) else {
                    continue;
                };
                if tx.send(msg).is_err() {
                    break;
                }
            }
        });
        let mut client = Self {
            child,
            replies,
            seq: 0,
            unresponsive: false,
        };
        let hello = client.request(
            "initialize",
            json!({
                "protocolVersion":"2025-06-18","capabilities":{},
                "clientInfo":{"name":"sprintctl","version":env!("CARGO_PKG_VERSION")}
            }),
        )?;
        if !matches!(
            hello["protocolVersion"].as_str(),
            Some("2024-11-05" | "2025-03-26" | "2025-06-18" | "2025-11-25")
        ) {
            return Err("Несовместимая версия Jenkins MCP");
        }
        client.send(json!({"jsonrpc":"2.0","method":"notifications/initialized"}))?;
        Ok(client)
    }

    fn send(&mut self, msg: Value) -> Result<(), &'static str> {
        let input = self.child.stdin.as_mut().ok_or(UNAVAILABLE)?;
        writeln!(input, "{msg}").map_err(|_| UNAVAILABLE)
    }
    fn request(&mut self, method: &str, params: Value) -> Reply {
        // One stalled launcher must not cost another timeout per PR.
        if self.unresponsive {
            return Err(UNAVAILABLE);
        }
        self.unresponsive = true;
        self.seq += 1;
        self.send(json!({"jsonrpc":"2.0","id":self.seq,"method":method,"params":params}))?;
        let deadline = Instant::now() + Duration::from_secs(14);
        loop {
            let left = deadline
                .checked_duration_since(Instant::now())
                .ok_or(UNAVAILABLE)?;
            let mut msg = self.replies.recv_timeout(left).map_err(|_| UNAVAILABLE)?;
            if msg["method"] == "ping" && msg.get("id").is_some() {
                self.send(json!({"jsonrpc":"2.0","id":msg["id"],"result":{}}))?;
                continue;
            }
            if msg.get("method").is_some() || msg["id"] != self.seq {
                continue;
            }
            self.unresponsive = false;
            if msg.get("error").is_some() || !msg["result"].is_object() {
                return Err(FAILED);
            }
            return Ok(msg["result"].take());
        }
    }

    pub fn check(&mut self) -> Result<(), &'static str> {
        let reply = self.request("tools/call", json!({"name":"getStatus","arguments":{}}))?;
        let data = payload(reply)?;
        if !data.is_object() || data.as_object().is_none_or(|o| o.is_empty()) {
            return Err(FAILED);
        }
        Ok(())
    }

    #[cfg(target_os = "macos")]
    pub fn confirm_controller(&mut self, base: &str) -> Result<(), &'static str> {
        // getStatus does not identify a Jenkins controller. Request a URL
        // without disclosing a Bitbucket job name, branch, or build number.
        let jobs = payload(self.request(
            "tools/call",
            json!({
                "name":"getJobs", "arguments":{"limit":1,"tree":"url"}
            }),
        )?)?;
        if !matches_controller(base, &jobs) {
            return Err(
                "Не удалось подтвердить адрес Jenkins по URL задания. Проверьте адрес и права MCP.",
            );
        }
        Ok(())
    }

    pub fn build(&mut self, base: &str, build_url: &str) -> Reply {
        let args = job(base, build_url).ok_or(FAILED)?;
        let data =
            payload(self.request("tools/call", json!({"name":"getBuild","arguments":args}))?)?;
        checked_result(base, build_url, &data)
    }
}

#[cfg(target_os = "macos")]
fn matches_controller(base: &str, data: &Value) -> bool {
    let jobs = data.get("result").unwrap_or(data);
    let first = jobs.get(0).unwrap_or(jobs);
    first["url"]
        .as_str()
        .and_then(|url| url.strip_prefix(base))
        .and_then(|rest| rest.strip_prefix("/job/"))
        .is_some_and(|job| !job.is_empty() && !job.contains("/../"))
}

#[cfg(target_os = "macos")]
#[test]
fn confirms_controller_before_job_lookup() {
    let base = "https://example.org/ci";
    let jobs = json!([{"url":"https://example.org/ci/job/Sample/"}]);
    assert!(matches_controller(base, &jobs));
    assert!(matches_controller(base, &json!({"result":jobs})));
    assert!(!matches_controller("https://example.org", &jobs));
    assert!(!matches_controller("https://other.invalid/ci", &jobs));
    assert!(!matches_controller(base, &json!([])));
}

fn checked_result(base: &str, link: &str, data: &Value) -> Reply {
    // A configured launcher may point at a different controller.
    let actual = crate::api::build_url(base, data["url"].as_str().ok_or(FAILED)?).ok_or(FAILED)?;
    if actual != link.trim_end_matches('/') {
        return Err(FAILED);
    }
    Ok(json!({"building":data["building"],"result":data["result"]}))
}

#[test]
fn rejects_another_controller_or_build() {
    let base = "https://example.org";
    let link = "https://example.org/job/App/12";
    assert!(
        checked_result(
            base,
            link,
            &json!({"url":format!("{link}/"),"building":true})
        )
        .is_ok()
    );
    for url in [
        "https://other.invalid/job/App/12/",
        "https://example.org/job/App/13/",
        "",
    ] {
        assert!(checked_result(base, link, &json!({"url":url,"result":"SUCCESS"})).is_err());
    }
}

fn job(base: &str, link: &str) -> Option<Value> {
    if link.len() > 2048 {
        return None;
    }
    let verified = crate::api::build_url(base, link)?;
    let (path, num) = verified
        .strip_prefix(base)?
        .strip_prefix("/job/")?
        .rsplit_once('/')?;
    let name = path
        .replace("/job/", "/")
        .replace("%20", " ")
        .replace("%252F", "%2F")
        .replace("%252f", "%2f");
    Some(
        json!({"jobFullName":name,"buildNumber":num.parse::<u32>().ok()?,"tree":"url,building,result"}),
    )
}

fn payload(mut reply: Value) -> Reply {
    if reply["isError"] == true {
        return Err(FAILED);
    }
    let mut value = if reply["structuredContent"].is_object() {
        reply["structuredContent"].take()
    } else {
        reply["content"]
            .as_array()
            .ok_or(FAILED)?
            .iter()
            .filter_map(|v| v["text"].as_str())
            .find_map(|s| serde_json::from_str::<Value>(s).ok())
            .ok_or(FAILED)?
    };
    if let Some(state) = value["status"].as_str() {
        if !matches!(state, "COMPLETED" | "SUCCESS" | "OK") {
            return Err(FAILED);
        }
        if value["result"].is_object() || value["result"].is_array() {
            return Ok(value["result"].take());
        }
    }
    Ok(value)
}

#[test]
fn jenkins_calls_only_use_numbered_builds_on_the_selected_server() {
    let base = "https://example.org/ci";
    assert_eq!(
        job(base, "https://example.org/ci/job/A%20B/job/f%252Fx/73/").unwrap(),
        json!({"jobFullName":"A B/f%2Fx","buildNumber":73,"tree":"url,building,result"})
    );
    assert!(job(base, "https://other.invalid/job/app/1").is_none());
    assert!(job(base, "https://example.org/ci/job/app/lastBuild").is_none());
    assert!(launcher(Path::new("/test"), "jenkins-../bad").is_none());
}

#[test]
fn reads_jenkins_tool_envelopes() {
    let text =
        json!({"status":"COMPLETED","result":{"building":false,"result":"FAILURE"}}).to_string();
    assert_eq!(
        payload(json!({"content":[{"type":"text","text":text}]})).unwrap()["result"],
        "FAILURE"
    );
    assert_eq!(
        payload(json!({"structuredContent":{"building":true}})).unwrap()["building"],
        true
    );
    assert!(payload(json!({"isError":true,"content":[]})).is_err());
    assert!(payload(json!({"structuredContent":{"status":"FAILED","result":{}}})).is_err());
}
