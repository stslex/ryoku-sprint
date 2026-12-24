//! User-supplied service credentials. This type is serialized only into the
//! system keyring. It deliberately has no Debug or Display implementation.
use crate::api::{LOGIN, OFFLINE, Reply};
use base64::{Engine, engine::general_purpose::STANDARD};
use serde::{Deserialize, Serialize};
use std::{
    io::{Read, Write},
    process::{Command, Stdio},
};

#[derive(Clone, PartialEq, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Access {
    pub username: String,
    pub source: Source,
}
#[derive(Clone, PartialEq, Serialize, Deserialize)]
pub enum Source {
    Token(String),
    Variable(String),
    JenkinsMcp(String),
}
pub const NO_VARIABLE: &str = "Переменная недоступна процессу Sprint";
pub const BAD_TOKEN: &str = "Проверьте API-токен и логин";

pub fn variable_name(name: &str) -> bool {
    name.len() <= 128
        && name.starts_with(|c: char| c.is_ascii_alphabetic() || c == '_')
        && name.bytes().all(|b| b.is_ascii_alphanumeric() || b == b'_')
}
fn valid_token(token: &str) -> bool {
    !token.is_empty()
        && token.len() <= 4096
        && token
            .bytes()
            .all(|b| b.is_ascii_graphic() && !matches!(b, b'"' | b'\\'))
}

impl Access {
    pub fn valid(&self, service: &str) -> bool {
        if let Source::JenkinsMcp(alias) = &self.source {
            return service == "jenkins"
                && self.username.is_empty()
                && crate::jenkins::launcher(std::path::Path::new(""), alias).is_some();
        }
        if (service == "jenkins" && self.username.is_empty())
            || self.username.contains(':')
            || self.username.chars().any(char::is_control)
        {
            return false;
        }
        match &self.source {
            Source::Token(t) => valid_token(t),
            Source::Variable(v) => variable_name(v),
            Source::JenkinsMcp(_) => false,
        }
    }

    fn header(&self) -> Result<String, &'static str> {
        let token = match &self.source {
            Source::Variable(var) => std::env::var(var).map_err(|_| NO_VARIABLE)?,
            Source::Token(s) => s.clone(),
            Source::JenkinsMcp(_) => return Err(BAD_TOKEN),
        };
        if !valid_token(&token) {
            return Err(BAD_TOKEN);
        }
        if self.username.is_empty() {
            Ok(format!("Bearer {token}"))
        } else {
            Ok(format!(
                "Basic {}",
                STANDARD.encode(format!("{}:{token}", self.username))
            ))
        }
    }

    pub fn get(&self, base: &str, url: &str) -> Reply {
        if !base.starts_with("https://")
            || !url.strip_prefix(base).is_some_and(|s| s.starts_with('/'))
            || url.contains(['"', '\\'])
            || url.chars().any(char::is_control)
        {
            return Err(OFFLINE);
        }
        let header = self.header()?;
        // Never put a secret or a host in argv. Ignore .curlrc, do not follow
        // redirects, keep system TLS verification and cap both time and size.
        let mut command = Command::new("curl");
        #[cfg(target_os = "macos")]
        crate::agents::local_environment(&mut command);
        command
            .args([
                "-q",
                "--silent",
                "--globoff",
                "--proto",
                "=https",
                "--max-time",
                "13",
                "--max-filesize",
                "8000000",
                "--write-out",
                "\n%{http_code}\t%{content_type}",
                "--config",
                "-",
            ])
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .stderr(Stdio::null());
        if let Source::Variable(name) = &self.source {
            command.env_remove(name);
        }
        let mut child = command.spawn().map_err(|_| OFFLINE)?;
        let written = writeln!(
            child.stdin.take().unwrap(),
            "url = \"{url}\"\nheader = \"Accept: application/json\"\nheader = \"Authorization: {header}\""
        );
        let mut body = Vec::new();
        let read = child
            .stdout
            .take()
            .unwrap()
            .take(8_002_000)
            .read_to_end(&mut body);
        let status = child.wait().map_err(|_| OFFLINE)?;
        if !status.success() || written.is_err() || read.is_err() {
            return Err(OFFLINE);
        }
        parse(&body)
    }
}

fn parse(body: &[u8]) -> Reply {
    let sep = body.iter().rposition(|b| *b == b'\n').ok_or(OFFLINE)?;
    let last = std::str::from_utf8(&body[sep + 1..]).map_err(|_| OFFLINE)?;
    let (code, mime) = last.split_once('\t').ok_or(OFFLINE)?;
    if code.starts_with('3') || matches!(code, "401" | "403") {
        return Err(BAD_TOKEN);
    }
    if code != "200" {
        return Err(OFFLINE);
    }
    if !mime
        .split(';')
        .next()
        .is_some_and(|s| s.trim().eq_ignore_ascii_case("application/json"))
    {
        return Err(LOGIN);
    }
    serde_json::from_slice(&body[..sep]).map_err(|_| OFFLINE)
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn auth_and_service_scope() {
        let mut access = Access {
            username: String::new(),
            source: Source::Token("fixture".into()),
        };
        assert!(access.valid("jira"));
        assert!(!access.valid("jenkins"));
        assert_eq!(access.header().unwrap(), "Bearer fixture");
        access.username = "example".into();
        assert_eq!(
            access.header().unwrap(),
            format!("Basic {}", STANDARD.encode("example:fixture"))
        );
        assert!(
            access
                .get("https://example.org", "https://example.org.other/api")
                .is_err()
        );
        assert_eq!(parse(b"<html>\n302\ttext/html"), Err(BAD_TOKEN));
        assert_eq!(parse(b"\xff\n401\ttext/html"), Err(BAD_TOKEN));
        assert_eq!(
            parse(b"{}\n200\tapplication/json;charset=utf-8").unwrap(),
            serde_json::json!({})
        );
    }
    #[test]
    fn never_interpret_curl_options() {
        for value in ["", "a b", "a\"", "line\nheader", "\\"] {
            assert!(!valid_token(value))
        }
        for name in ["", "9VAR", "VAR-1", "A\n", "$VAR"] {
            assert!(!variable_name(name))
        }
        assert!(variable_name("EXAMPLE_API_TOKEN"));
    }
}
