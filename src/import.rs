//! Explicit import of one user-selected service connection. No MCP command
//! execution, browser cookies or shell interpolation.
use crate::mcp;
use crate::{
    config::{Profile, SERVICES},
    tokens::{Access, Source},
};
use serde_json::Value;
use std::{
    fs,
    path::{Path, PathBuf},
};

pub struct Connection {
    pub base: String,
    pub access: Access,
}
const MISSING: &str = "В выбранном подключении нет токена этого сервиса.";
const MULTIPLE: &str = "В подключении несколько токенов. Укажите нужный вручную.";
const WRONG_ADDRESS: &str = "У подключения указано несколько разных адресов. Проверьте получателя.";
const UNREADABLE: &str = "Не удалось прочитать конфигурацию MCP.";

const TOKEN_FIELDS: [&str; 4] = [
    "PERSONAL_TOKEN",
    "PERSONAL_ACCESS_TOKEN",
    "API_TOKEN",
    "TOKEN",
];

// Only metadata and an exact locator survive discovery. Never keep an index of secrets.
pub struct Candidate {
    pub client: &'static str,
    pub alias: String,
    pub detail: String,
    service: &'static str,
    source: Locator,
}

enum Locator {
    Record(PathBuf, &'static str, &'static str),
    EnvFile(PathBuf),
    Jenkins,
}

impl Candidate {
    pub fn select(&self, address: &str) -> Result<Connection, &'static str> {
        match &self.source {
            Locator::Jenkins => Ok(Connection {
                base: address.trim().into(),
                access: Access {
                    username: String::new(),
                    source: Source::JenkinsMcp(self.alias.clone()),
                },
            }),
            Locator::EnvFile(path) => {
                let real = path.canonicalize().map_err(|_| UNREADABLE)?;
                let home = dirs::home_dir()
                    .ok_or(UNREADABLE)?
                    .canonicalize()
                    .map_err(|_| UNREADABLE)?;
                if !real.starts_with(home) || !is_env(&real) {
                    return Err(UNREADABLE);
                }
                selected(&real, self.service, address)
            }
            Locator::Record(path, group, field) => {
                let doc = mcp::read(path).ok_or(UNREADABLE)?;
                let server = &doc[*group][&self.alias];
                let record = service_record(server, field, &self.service.to_ascii_uppercase());
                // Limit the existing importer to the one selected record.
                let one = serde_json::json!({"env": record});
                parse(&one, self.service, address)
            }
        }
    }
}

pub fn available(service: &'static str) -> Vec<Candidate> {
    let Some(home) = dirs::home_dir() else {
        return vec![];
    };
    let mut list = Vec::new();
    for (client, path) in mcp::locations() {
        if let Some(doc) = mcp::read(&path) {
            list.extend(describe(&doc, service, client, &path, &home));
        }
    }
    list
}

// A client can pass through variables without an explicit env table.
fn service_record(server: &Value, field: &str, prefix: &str) -> Value {
    let mut fields = serde_json::Map::new();
    for suffix in TOKEN_FIELDS.into_iter().chain([
        "URL",
        "BASE_URL",
        "SERVER_URL",
        "USER",
        "USERNAME",
        "EMAIL",
    ]) {
        let key = format!("{prefix}_{suffix}");
        if let Some(value) = server[field].get(&key).and_then(Value::as_str) {
            fields.insert(key, Value::String(value.to_owned()));
        } else if field == "env"
            && TOKEN_FIELDS.contains(&suffix)
            && server["env_vars"]
                .as_array()
                .is_some_and(|vars| vars.iter().any(|name| name == &key))
        {
            fields.insert(key.clone(), Value::String(format!("${{{key}}}")));
        }
    }
    Value::Object(fields)
}

#[test]
fn explicit_passthrough_only() {
    let s = serde_json::json!({"env_vars":["JIRA_API_TOKEN","OTHER_TOKEN","JIRA_HOST"],"env":{"JIRA_URL":"https://example.org"}});
    let record = service_record(&s, "env", "JIRA");
    assert_eq!(record.as_object().unwrap().len(), 2);
    assert_eq!(record["JIRA_API_TOKEN"], "${JIRA_API_TOKEN}");
    assert!(
        matches!(parse(&record,"jira","").unwrap().access.source,Source::Variable(v) if v=="JIRA_API_TOKEN")
    );
}

fn describe(
    doc: &Value,
    service: &'static str,
    client: &'static str,
    path: &Path,
    home: &Path,
) -> Vec<Candidate> {
    let mut list = Vec::new();
    let prefix = service.to_ascii_uppercase();
    for group in ["mcp_servers", "mcpServers", "mcp"] {
        let Some(servers) = doc[group].as_object() else {
            continue;
        };
        for (alias, server) in servers {
            if alias.is_empty() || alias.len() > 128 || alias.chars().any(char::is_control) {
                continue;
            }
            let mut add = |detail: String, source| {
                list.push(Candidate {
                    client,
                    alias: alias.clone(),
                    detail,
                    service,
                    source,
                })
            };
            if service == "jenkins"
                && server["enabled"] != false
                && server["disabled"] != true
                && server
                    .get("args")
                    .is_none_or(|a| a.as_array().is_some_and(Vec::is_empty))
                && server.get("env").is_none()
                && server.get("environment").is_none()
                && let Some(file) = crate::jenkins::launcher(home, alias)
                && server["command"]
                    .as_str()
                    .is_some_and(|s| Path::new(s) == file)
            {
                add(
                    "Через Jenkins MCP · без передачи токена".into(),
                    Locator::Jenkins,
                );
            }
            for field in ["env", "environment"] {
                let record = service_record(server, field, &prefix);
                if !TOKEN_FIELDS
                    .iter()
                    .any(|key| record[format!("{prefix}_{key}")].is_string())
                {
                    continue;
                }
                let address = ["URL", "BASE_URL", "SERVER_URL"]
                    .iter()
                    .find_map(|k| record[format!("{prefix}_{k}")].as_str())
                    .and_then(|s| {
                        let mut p = Profile::default();
                        p.set_base(service, s.to_string());
                        p.checked().ok().map(|p| p.base(service).to_owned())
                    })
                    .unwrap_or_else(|| "Адрес из настроек Sprint".into());
                add(
                    format!("{address} · {field}"),
                    Locator::Record(path.to_owned(), group, field),
                );
            }
            // Only display explicit file references. Never expand shell expressions,
            // search directories or open an env file while building the list.
            let name = alias.to_ascii_lowercase();
            if !(name.contains(service) || name.contains("atlassian") && service != "jenkins") {
                continue;
            }
            let args = server["args"]
                .as_array()
                .map(Vec::as_slice)
                .unwrap_or_default();
            let files = args.iter().enumerate().filter_map(|(i, a)| {
                let v = a.as_str()?;
                if v == "--env-file" {
                    args.get(i + 1)?.as_str()
                } else {
                    v.strip_prefix("--env-file=")
                }
            });
            for raw in ["envFile", "env_file"]
                .iter()
                .filter_map(|k| server[*k].as_str())
                .chain(files)
            {
                if raw.chars().any(char::is_control) || raw.contains(['$', '`', '{', '}']) {
                    continue;
                }
                let file = raw
                    .strip_prefix("~/")
                    .map(|s| home.join(s))
                    .unwrap_or_else(|| PathBuf::from(raw));
                if !file.starts_with(home)
                    || file
                        .components()
                        .any(|c| matches!(c, std::path::Component::ParentDir))
                    || !is_env(&file)
                {
                    continue;
                }
                add(raw.to_owned(), Locator::EnvFile(file));
            }
        }
    }
    list
}

fn is_env(path: &Path) -> bool {
    path.file_name()
        .and_then(|n| n.to_str())
        .is_some_and(|n| n.ends_with(".env") || n.starts_with(".env."))
}

#[test]
fn lists_metadata_per_service_without_opening_external_files() {
    let doc = serde_json::json!({"mcpServers":{
        "primary":{"environment":{"JIRA_URL":"https://example.org","JIRA_TOKEN":"example-secret"}},
        "other":{"env":{"JIRA_TOKEN":"${JIRA_API_TOKEN}","BITBUCKET_TOKEN":"other"}},
        "jira-cli":{"args":["--env-file","~/mock.env"]},
        "jira-invalid":{"envFile":"~/../arbitrary.env"},
        "jira-proxy":{"headers":{"Authorization":"Bearer ignored"}}
    }});
    let list = describe(
        &doc,
        "jira",
        "Client",
        Path::new("mock.json"),
        Path::new("/test"),
    );
    assert_eq!(list.len(), 3);
    assert!(list.iter().any(|c| c.detail == "~/mock.env"));
    assert!(
        list.iter()
            .any(|c| c.detail.starts_with("https://example.org"))
    );
    assert!(!list.iter().any(|c| c.detail.contains("secret")));
    assert_eq!(
        describe(
            &doc,
            "bitbucket",
            "Client",
            Path::new("mock.json"),
            Path::new("/test")
        )
        .len(),
        1
    );
    assert!(
        parse(
            &serde_json::json!({"JIRA_TOKEN":"${UNRELATED}"}),
            "jira",
            "https://example.org"
        )
        .is_err()
    );
    let access = parse(&doc["mcpServers"]["other"], "jira", "https://example.org")
        .unwrap()
        .access;
    assert!(matches!(access.source,Source::Variable(var) if var=="JIRA_API_TOKEN"));
}

fn selected(path: &Path, service: &str, address: &str) -> Result<Connection, &'static str> {
    let info = fs::metadata(path).map_err(|_| UNREADABLE)?;
    if !info.is_file() || info.len() > 4_000_000 {
        return Err(UNREADABLE);
    }
    let input = fs::read_to_string(path).map_err(|_| UNREADABLE)?;
    let doc = decode(path, &input, service)?;
    parse(&doc, service, address)
}

fn decode(path: &Path, input: &str, service: &str) -> Result<Value, &'static str> {
    let doc = if is_env(path) {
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
        for key in TOKEN_FIELDS {
            let Some(secret) = field(key) else { continue };
            let source = if let Some(var) = mcp::reference(secret) {
                if !TOKEN_FIELDS
                    .iter()
                    .any(|key| var == format!("{prefix}_{key}"))
                {
                    return Err("Для этой переменной укажите API-токен вручную.");
                }
                Source::Variable(var.into())
            } else if is_reference(secret) {
                return Err("Ссылка на секрет не поддерживается. Введите токен вручную.");
            } else {
                Source::Token(secret.to_owned())
            };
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
            let mut base = None;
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
            if base.is_none() && !address.trim().is_empty() {
                base = Some(normalize(address)?);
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
                source,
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
    assert_eq!(
        parse(&doc, "jira", "https://other.invalid").unwrap().base,
        "https://example.org/jira"
    );
    assert!(parse(&json!({"JIRA_TOKEN":"sample","JIRA_URL":"https://example.org","JIRA_BASE_URL":"https://other.invalid"}),"jira","").is_err());
    assert!(parse(&doc, "jenkins", "https://example.org").is_err());
    assert!(
        parse(
            &json!({"JIRA_API_TOKEN":"$(cmd)"}),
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

#[test]
fn jenkins_standalone_launcher_is_a_distinct_connection() {
    let doc = serde_json::json!({"mcp_servers":{
        "jenkins-test":{"command":"/test/.local/bin/jenkins-test-mcp","startup_timeout_sec":40},
        "jenkins-extra":{"command":"/test/.local/bin/jenkins-extra-mcp","args":["run"]},
        "jenkins-other":{"command":"/usr/bin/sh"},
        "jenkins-off":{"command":"/test/.local/bin/jenkins-off-mcp","enabled":false}
    }});
    let options = describe(
        &doc,
        "jenkins",
        "Codex",
        Path::new("mock.toml"),
        Path::new("/test"),
    );
    assert_eq!(options.len(), 1);
    let c = options[0].select("https://example.org").unwrap();
    assert!(c.access.valid("jenkins"));
    assert!(!c.access.valid("jira"));
    assert!(matches!(c.access.source, Source::JenkinsMcp(s) if s=="jenkins-test"));
}
