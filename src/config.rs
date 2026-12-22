use crate::tokens::{Access, Source};
use anyhow::{Result, ensure};
use serde::{Deserialize, Serialize};
use std::collections::BTreeMap;
use url::Url;

#[derive(Clone, Default, PartialEq, Serialize, Deserialize)]
#[serde(default, deny_unknown_fields)]
pub struct Profile {
    pub jira: String,
    pub bitbucket: String,
    pub jenkins: String,
    #[serde(skip_serializing_if = "BTreeMap::is_empty")]
    pub api: BTreeMap<String, Access>,
}

pub const SERVICES: [&str; 3] = ["jira", "bitbucket", "jenkins"];

impl Profile {
    /// Edit one connection in a draft. Call checked() on the full draft before
    /// committing it. A blank token may keep a secret already in the keyring.
    pub fn edit(
        &mut self,
        service: &str,
        address: &str,
        method: Option<Access>,
    ) -> Result<(), &'static str> {
        if !SERVICES.contains(&service) {
            return Err("Неизвестный сервис");
        }
        let address = address.trim().trim_end_matches('/');
        if let Some(mut access) = method {
            if address.is_empty() {
                return Err("Укажите адрес сервиса");
            }
            if let Source::Token(t) = &mut access.source
                && t.is_empty()
            {
                let Some(Access {
                    username,
                    source: Source::Token(saved),
                }) = self.api.get(service)
                else {
                    return Err("Вставьте API-токен");
                };
                if address != self.base(service) || access.username != *username {
                    return Err("Для другого адреса или логина введите токен заново");
                }
                t.clone_from(saved);
            }
            if !access.valid(service) {
                return Err(if service == "jenkins" && access.username.is_empty() {
                    "Укажите логин Jenkins"
                } else {
                    "Проверьте логин, токен или имя переменной"
                });
            }
            self.api.insert(service.into(), access);
        } else {
            self.api.remove(service);
        }
        self.set_base(service, address.to_owned());
        Ok(())
    }

    pub fn set_base(&mut self, service: &str, base: String) {
        match service {
            "jira" => self.jira = base,
            "bitbucket" => self.bitbucket = base,
            "jenkins" => self.jenkins = base,
            _ => unreachable!(),
        }
    }

    pub fn base(&self, service: &str) -> &str {
        match service {
            "jira" => &self.jira,
            "bitbucket" => &self.bitbucket,
            "jenkins" => &self.jenkins,
            _ => "",
        }
    }

    /// Validate the requested service, never select credentials by URL prefix.
    pub fn accepts(&self, service: &str, url: &str) -> bool {
        let base = self.base(service);
        base.starts_with("https://")
            && url
                .strip_prefix(base)
                .is_some_and(|path| path.starts_with('/'))
    }

    pub fn checked(mut self) -> Result<Self> {
        for base in [&mut self.jira, &mut self.bitbucket, &mut self.jenkins] {
            let raw = base.trim();
            if raw.is_empty() {
                base.clear();
                continue;
            }
            ensure!(!raw.contains(['\\', '@', '%']) && !raw.chars().any(char::is_whitespace));
            let url = Url::parse(raw)?;
            ensure!(
                url.scheme() == "https"
                    && url.host_str().is_some()
                    && url.username().is_empty()
                    && url.password().is_none()
                    && url.query().is_none()
                    && url.fragment().is_none()
            );
            ensure!(
                url.path()
                    .chars()
                    .all(|c| c.is_ascii_alphanumeric() || "/._-".contains(c))
            );
            *base = url.as_str().trim_end_matches('/').to_owned();
        }
        ensure!(
            SERVICES.iter().any(|k| !self.base(k).is_empty()),
            "no service"
        );
        for (i, service) in SERVICES.iter().enumerate() {
            let base = self.base(service);
            ensure!(base.is_empty() || !SERVICES[..i].iter().any(|s| self.base(s) == base));
        }
        for (service, access) in &self.api {
            ensure!(!self.base(service).is_empty() && access.valid(service));
        }
        Ok(self)
    }

    fn entry() -> keyring::Result<keyring::Entry> {
        keyring::Entry::new("sprintctl", "connections-v1")
    }

    pub fn load() -> Result<Option<Self>> {
        match Self::entry()?.get_password() {
            Ok(raw) => {
                let mut data = serde_json::from_str::<serde_json::Value>(&raw)?;
                if let Some(fields) = data.as_object_mut() {
                    fields.remove("roots");
                }
                Ok(Some(serde_json::from_value::<Self>(data)?.checked()?))
            }
            Err(keyring::Error::NoEntry) => Ok(None),
            Err(e) => Err(e.into()),
        }
    }

    pub fn save(&self) -> Result<()> {
        Self::entry()?.set_password(&serde_json::to_string(self)?)?;
        Ok(())
    }

    pub fn forget() -> Result<()> {
        match Self::entry()?.delete_credential() {
            Ok(()) | Err(keyring::Error::NoEntry) => Ok(()),
            Err(e) => Err(e.into()),
        }
    }
}

#[test]
fn profile_only_allows_https_bases() {
    for s in [
        "http://example.org",
        "https://a@b",
        "https://example.org?a",
        "file:///x",
        "https://host/#x",
        "https://example.org/%2f",
    ] {
        assert!(
            Profile {
                jira: s.into(),
                ..Default::default()
            }
            .checked()
            .is_err()
        );
    }
    let p = Profile {
        jira: "https://Example.org/jira/".into(),
        ..Default::default()
    }
    .checked()
    .unwrap();
    assert_eq!(p.jira, "https://example.org/jira");
}

#[test]
fn saved_token_is_bound_to_the_same_service_site_and_username() {
    let site = "https://example.org/jira";
    let token = |user: &str, value: &str| {
        Some(Access {
            username: user.to_owned(),
            source: Source::Token(value.into()),
        })
    };
    let mut p: Profile = serde_json::from_str(r#"{"jira":"https://example.org/jira"}"#).unwrap();
    assert!(p.api.is_empty());
    assert!(p.edit("jira", site, token("", "")).is_err());
    p.edit("jira", site, token("user", "fixture")).unwrap();
    let saved = p.clone();
    p.edit("jira", &format!("{site}/"), token("user", ""))
        .unwrap();
    assert!(
        p.edit("jira", "https://other.invalid", token("user", ""))
            .is_err()
    );
    assert!(p.edit("jira", site, token("other", "")).is_err());
    assert!(p.edit("bitbucket", site, token("user", "")).is_err());
    assert!(p == saved);
    p.edit("jira", site, None).unwrap();
    assert!(p.api.is_empty());
    assert_eq!(p.jira, site);
}

#[test]
fn switching_to_environment_keeps_only_the_name() {
    let mut p = Profile::default();
    let mut access = Access {
        username: "user".into(),
        source: Source::Token("fixture".into()),
    };
    let site = "https://example.org/ci";
    p.edit("jenkins", site, Some(access.clone())).unwrap();
    access.source = Source::Variable("EXAMPLE_API_TOKEN".into());
    p.edit("jenkins", site, Some(access)).unwrap();
    let encoded = serde_json::to_string(&p).unwrap();
    assert!(encoded.contains("EXAMPLE_API_TOKEN") && !encoded.contains("fixture"));
    assert!(
        serde_json::from_str::<Profile>(&encoded)
            .unwrap()
            .checked()
            .unwrap()
            == p
    );
}
