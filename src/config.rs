use anyhow::{Result, ensure};
use serde::{Deserialize, Serialize};
use std::path::PathBuf;
use url::Url;

#[derive(Clone, Default, PartialEq, Serialize, Deserialize)]
#[serde(default, deny_unknown_fields)]
pub struct Profile {
    pub jira: String,
    pub bitbucket: String,
    pub jenkins: String,
    pub roots: Vec<PathBuf>,
}

pub const SERVICES: [&str; 3] = ["jira", "bitbucket", "jenkins"];

impl Profile {
    pub fn base(&self, service: &str) -> &str {
        match service {
            "jira" => &self.jira,
            "bitbucket" => &self.bitbucket,
            "jenkins" => &self.jenkins,
            _ => "",
        }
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
        for root in &mut self.roots {
            if let Ok(part) = root.strip_prefix("~") {
                *root = dirs::home_dir().unwrap().join(part);
            }
            ensure!(root.is_absolute(), "invalid directory");
        }
        self.roots.sort();
        self.roots.dedup();
        Ok(self)
    }

    fn entry() -> keyring::Result<keyring::Entry> {
        keyring::Entry::new("sprintctl", "connections-v1")
    }

    pub fn load() -> Result<Option<Self>> {
        match Self::entry()?.get_password() {
            Ok(raw) => Ok(Some(serde_json::from_str::<Self>(&raw)?.checked()?)),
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
