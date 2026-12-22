//! Explicit import of one user-selected service connection. No MCP command
//! execution, profile discovery, browser cookies, interpolation or file includes.
use crate::{
    config::{Profile, SERVICES},
    tokens::{Access, Source},
};
use serde_json::Value;
use std::{fs, path::Path};

pub struct Connection {
    pub base: String,
    pub access: Access,
}
const MISSING: &str =
    "В файле нет токена выбранного сервиса. Выберите его JSON, TOML или отдельный файл .env.";
const MULTIPLE: &str = "Найдено несколько подходящих записей. Выберите файл с одним подключением.";
const WRONG_ADDRESS: &str = "Адрес в файле отличается от адреса в Sprint. Проверьте получателя.";
const UNREADABLE: &str = "Не удалось прочитать конфигурацию MCP.";

pub fn selected(path: &Path, service: &str, address: &str) -> Result<Connection, &'static str> {
    let info = fs::metadata(path).map_err(|_| UNREADABLE)?;
    if !info.is_file() || info.len() > 4_000_000 {
        return Err(UNREADABLE);
    }
    let input = fs::read_to_string(path).map_err(|_| UNREADABLE)?;
    let doc = decode(path, &input, service)?;
    parse(&doc, service, address)
}

fn decode(path: &Path, input: &str, service: &str) -> Result<Value, &'static str> {
    let doc = if path
        .file_name()
        .and_then(|n| n.to_str())
        .is_some_and(|n| n.ends_with(".env") || n.starts_with(".env."))
    {
        let mut map = serde_json::Map::new();
        let prefix = format!("{}_", service.to_ascii_uppercase());
        for line in input
            .lines()
            .map(str::trim)
            .filter(|l| !l.is_empty() && !l.starts_with('#'))
        {
            let Some((key, value)) = line.strip_prefix("export ").unwrap_or(line).split_once('=')
            else {
                continue;
            };
            if !key.trim().starts_with(&prefix) {
                continue;
            }
            let value = value.trim();
            let text = ['\'', '"']
                .iter()
                .find_map(|q| value.strip_prefix(*q)?.strip_suffix(*q))
                .unwrap_or(value);
            if map
                .insert(key.trim().to_owned(), Value::String(text.to_owned()))
                .is_some()
            {
                return Err(MULTIPLE);
            }
        }
        Value::Object(map)
    } else if path.extension().is_some_and(|s| s == "toml") {
        let data = toml::from_str::<toml::Value>(input).map_err(|_| UNREADABLE)?;
        serde_json::to_value(data).map_err(|_| UNREADABLE)?
    } else {
        serde_json::from_str::<Value>(input).map_err(|_| UNREADABLE)?
    };
    Ok(doc)
}

fn is_reference(value: &str) -> bool {
    value.contains(['$', '{', '}', '`']) || value.starts_with('@')
}

fn parse(doc: &Value, service: &str, address: &str) -> Result<Connection, &'static str> {
    if !SERVICES.contains(&service) {
        return Err(MISSING);
    }
    let prefix = service.to_ascii_uppercase();
    let mut records = vec![doc, &doc["env"], &doc["environment"]];
    for servers in ["mcp_servers", "mcpServers", "mcp"] {
        if let Some(servers) = doc[servers].as_object() {
            for conf in servers.values() {
                records.extend([&conf["env"], &conf["environment"]]);
            }
        }
    }
    let mut result = None;
    for record in records {
        let field = |key: &str| {
            record[format!("{prefix}_{key}")]
                .as_str()
                .map(str::trim)
                .filter(|s| !s.is_empty())
        };
        // A server's generic Authorization header authenticates the MCP server,
        // not necessarily the service. Only accept service-specific fields.
        for key in [
            "PERSONAL_TOKEN",
            "PERSONAL_ACCESS_TOKEN",
            "API_TOKEN",
            "TOKEN",
        ] {
            let Some(secret) = field(key) else { continue };
            if is_reference(secret) {
                return Err(
                    "Указана ссылка на секрет. Используйте режим «Переменная» или вставьте токен вручную.",
                );
            }
            if result.is_some() {
                return Err(MULTIPLE);
            }
            let normalize = |url: &str| {
                let mut p = Profile::default();
                p.set_base(service, url.to_string());
                p.checked()
                    .map(|p| p.base(service).to_owned())
                    .map_err(|_| "Укажите HTTPS-адрес сервиса и повторите импорт.")
            };
            let mut base = if address.trim().is_empty() {
                None
            } else {
                Some(normalize(address)?)
            };
            for url in ["URL", "BASE_URL", "SERVER_URL"]
                .into_iter()
                .filter_map(field)
            {
                let target = normalize(url)?;
                if base.as_ref().is_some_and(|v| *v != target) {
                    return Err(WRONG_ADDRESS);
                }
                base = Some(target);
            }
            let base =
                base.ok_or("В файле нет адреса. Укажите адрес сервиса и повторите импорт.")?;
            let username = if service == "jenkins" || (key == "API_TOKEN" && service == "jira") {
                field("USERNAME")
                    .or_else(|| field("USER"))
                    .or_else(|| field("EMAIL"))
                    .unwrap_or_default()
            } else {
                ""
            };
            if is_reference(username) {
                return Err("Вместо логина указана ссылка. Укажите логин вручную.");
            }
            let access = Access {
                username: username.to_owned(),
                source: Source::Token(secret.to_owned()),
            };
            if !access.valid(service) {
                return Err("Проверьте токен и логин в конфигурации. Для Jenkins нужен логин.");
            }
            result = Some(Connection { base, access });
        }
    }
    result.ok_or(MISSING)
}

#[test]
fn service_env_and_toml_formats() {
    let env = decode(
        Path::new("jira.env"),
        "# local\nexport JIRA_PERSONAL_TOKEN='sample== '\nJIRA_URL=https://example.org/jira/\n",
        "jira",
    )
    .unwrap();
    let jira = parse(&env, "jira", "https://example.org/jira").unwrap();
    assert!(matches!(jira.access.source,Source::Token(t) if t=="sample=="));
    let file = decode(
        Path::new("config.toml"),
        r#"
        [mcp_servers.build.env]
        JENKINS_USERNAME="example"
        JENKINS_URL="https://example.org/build"
        JENKINS_API_TOKEN="sample"
    "#,
        "jenkins",
    )
    .unwrap();
    let ci = parse(&file, "jenkins", "").unwrap();
    assert_eq!(ci.access.username, "example");
    assert_eq!(ci.base, "https://example.org/build");
    assert!(decode(Path::new(".env"), "JIRA_TOKEN=a\nJIRA_TOKEN=b", "jira").is_err());
    let scm = decode(
        Path::new("bitbucket.env"),
        "LOG=info\nLOG=debug\nBITBUCKET_API_TOKEN=example",
        "bitbucket",
    )
    .unwrap();
    assert!(scm.get("LOG").is_none());
    assert!(parse(&scm, "bitbucket", "").is_err());
    assert!(parse(&scm, "bitbucket", "https://example.org").is_ok());
}

#[test]
fn rejects_login_references() {
    for login in ["$USER", "${USER}", "@file", "`whoami`"] {
        let config = serde_json::json!({"JENKINS_USER":login, "JENKINS_API_TOKEN":"sample"});
        assert!(parse(&config, "jenkins", "https://example.org").is_err());
    }
}

#[test]
fn explicit_service_and_target_only() {
    use serde_json::json;
    let doc = json!({"mcpServers":{"shared":{"env":{"JIRA_URL":"https://example.org/jira/","JIRA_PERSONAL_TOKEN":"fixture","BITBUCKET_API_TOKEN":"other"}}}});
    let c = parse(&doc, "jira", "").unwrap();
    assert_eq!(c.base, "https://example.org/jira");
    assert!(matches!(c.access.source, Source::Token(ref s) if s=="fixture"));
    assert!(parse(&doc, "jira", "https://other.invalid").is_err());
    assert!(parse(&doc, "jenkins", "https://example.org").is_err());
    assert!(
        parse(
            &json!({"JIRA_API_TOKEN":"${VAR}"}),
            "jira",
            "https://example.org"
        )
        .is_err()
    );
    assert!(
        parse(
            &json!({"JIRA_API_TOKEN":"a","JIRA_PERSONAL_TOKEN":"b"}),
            "jira",
            "https://example.org"
        )
        .is_err()
    );
    assert!(
        parse(
            &json!({"env":{"JENKINS_API_TOKEN":"x","JENKINS_USERNAME":"demo"}}),
            "jenkins",
            "https://example.org"
        )
        .is_ok()
    );
}
