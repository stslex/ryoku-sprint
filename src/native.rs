//! Native settings requests travel only over the inherited pipes. The local
//! setup socket is deliberately limited to raising the settings window.
use super::{App, Msg, Service};
use serde_json::{Value as V, json};
use sprintctl::{
    api,
    config::{Profile, SERVICES},
    import::{self, Candidate, Connection},
    tokens::{Access, Source},
};
use std::time::{Duration, Instant};

type Checked<T> = Result<T, &'static str>;
const LOCKED: &str = "Разблокируйте связку ключей и обновите список подключений";
const INVALID: &str = "Проверьте параметры подключения";
const EXPIRED: &str = "Снова выберите подключение и подтвердите адрес";
const LIFETIME: Duration = Duration::from_secs(90);

#[derive(Default)]
pub(super) struct Session {
    found: Option<(Service, Vec<Candidate>)>,
    pending: Option<(Service, usize, Instant, Connection)>,
    verifying: Option<(u64, Instant)>,
}

fn text<'a>(req: &'a V, key: &str) -> &'a str {
    req[key].as_str().unwrap_or("").trim()
}
fn summary(profile: &Profile) -> V {
    let mut services = json!({});
    for s in SERVICES {
        let access = profile.api.get(s);
        services[s] = json!({"configured":access.is_some(),"address":profile.base(s),
            "username":access.map(|a|a.username.as_str()).unwrap_or_default()});
    }
    services
}
fn reply(id: u64, response: Checked<V>) {
    let mut fields = match response {
        Ok(mut data) => {
            data["ok"] = json!(true);
            data
        }
        Err(message) => json!({"ok":false,"message":message}),
    };
    fields["id"] = json!(id);
    println!("{}", json!({"connections":fields}));
}
fn edited(mut profile: Profile, s: Service, c: Connection) -> Checked<Profile> {
    profile.edit(s, &c.base, Some(c.access))?;
    profile.checked().map_err(|_| INVALID)
}
impl Session {
    fn select(&mut self, service: Service, index: usize, address: &str) -> Checked<V> {
        self.pending = None;
        let (_, list) = self
            .found
            .as_ref()
            .filter(|(s, _)| *s == service)
            .ok_or(EXPIRED)?;
        let mut candidate = list.get(index).ok_or(EXPIRED)?.select(address)?;
        let jenkins = matches!(&candidate.access.source, Source::JenkinsMcp(_));
        if jenkins && !candidate.base.is_empty() && !candidate.base.contains("://") {
            candidate.base = format!("https://{}", candidate.base);
        }
        let profile = edited(Profile::default(), service, candidate)?;
        let base = profile.base(service).to_owned();
        let data = json!({"address":base,"jenkinsMcp":jenkins});
        self.pending = Some((
            service,
            index,
            Instant::now(),
            Connection {
                base,
                access: profile.api[service].clone(),
            },
        ));
        Ok(data)
    }
    fn take(&mut self, service: Service, req: &V) -> Checked<Connection> {
        let (s, index, created, c) = self.pending.take().ok_or(EXPIRED)?;
        if s != service
            || req["candidate"] != index
            || req["confirm"] != true
            || text(req, "address") != c.base
            || created.elapsed() >= LIFETIME
        {
            return Err(EXPIRED);
        }
        Ok(c)
    }
}

impl App {
    pub(super) fn connection(&mut self, req: V) {
        let Some(id) = req["id"].as_u64() else { return };
        match self.process_request(id, &req) {
            Ok(None) => (),
            result => reply(id, result.map(Option::unwrap)),
        }
    }

    fn process_request(&mut self, id: u64, req: &V) -> Checked<Option<V>> {
        let op = text(req, "op");
        if op == "health" {
            return if self.data["error"].is_string() {
                Err(LOCKED)
            } else {
                Ok(Some(json!({"healthy":true})))
            };
        }
        if self
            .native
            .verifying
            .is_some_and(|(_, time)| time.elapsed() < LIFETIME)
        {
            return Err("Дождитесь окончания проверки");
        }
        self.native.verifying = None;
        if op != "import" {
            self.native.pending = None;
        }
        if op == "discard" {
            self.native.found = None;
            return Ok(Some(json!({})));
        }
        if op == "list" {
            let profile = Profile::load().map_err(|_| LOCKED)?.unwrap_or_default();
            if self.profile != profile || self.data["error"].is_string() {
                self.profile = profile;
                self.reset();
                self.refresh();
            }
            return Ok(Some(json!({"services":summary(&self.profile)})));
        }
        if self.data["error"].is_string() {
            return Err(LOCKED);
        }
        if op == "forget" {
            self.replace(Profile::default()).map_err(|_| LOCKED)?;
            self.native = Session::default();
            for s in SERVICES {
                let path = self.dir.join(s);
                if path.is_dir() {
                    std::fs::remove_dir_all(path)
                        .map_err(|_| "Не удалось удалить прежний профиль")?;
                }
            }
            return Ok(Some(json!({"services":summary(&self.profile)})));
        }
        let service = SERVICES
            .into_iter()
            .find(|s| req["service"] == *s)
            .ok_or(INVALID)?;
        let address = text(req, "address");
        let draft = match op {
            "find" => {
                let list = import::available(service);
                let choices:Vec<V>=list.iter().enumerate().map(|(i,c)|
                    json!({"index":i,"client":c.client,"alias":c.alias,"detail":c.detail})).collect();
                self.native.found = Some((service, list));
                return Ok(Some(json!({"candidates":choices})));
            }
            "select" => {
                return self
                    .native
                    .select(
                        service,
                        req["candidate"].as_u64().ok_or(INVALID)? as usize,
                        address,
                    )
                    .map(Some);
            }
            "import" => edited(
                self.profile.clone(),
                service,
                self.native.take(service, req)?,
            )?,
            "save" => edited(
                self.profile.clone(),
                service,
                Connection {
                    base: address.into(),
                    access: Access {
                        username: text(req, "username").to_owned(),
                        source: Source::Token(text(req, "token").into()),
                    },
                },
            )?,
            "verify" if self.profile.api.contains_key(service) => self.profile.clone(),
            "remove" => {
                let mut next = self.profile.clone();
                next.edit(service, "", None)?;
                self.replace(next).map_err(|_| LOCKED)?;
                self.refresh();
                return Ok(Some(json!({"services":summary(&self.profile)})));
            }
            _ => return Err(INVALID),
        };
        let save = op != "verify";
        let (generation, proxy) = (self.generation, self.proxy.clone());
        self.native.verifying = Some((id, Instant::now()));
        std::thread::spawn(move || {
            let outcome = api::verify(service, &draft, &|s, url| {
                if s != service || !draft.accepts(s, url) {
                    return Err(api::OFFLINE);
                }
                draft.api[s].get(draft.base(s), url)
            })
            .map(|_| save.then(|| Box::new(draft)));
            let _ = proxy.send_event(Msg::Checked(id, generation, outcome));
        });
        Ok(None)
    }
    pub(super) fn checked(
        &mut self,
        id: u64,
        generation: u64,
        result: Checked<Option<Box<Profile>>>,
    ) {
        if self.native.verifying.map(|entry| entry.0) != Some(id) {
            return;
        }
        let (_, started) = self.native.verifying.take().unwrap();
        let outcome = result.and_then(|next| {
            if generation != self.generation || started.elapsed() >= LIFETIME {
                return Err(EXPIRED);
            }
            if let Some(profile) = next {
                self.replace(*profile).map_err(|_| LOCKED)?;
                self.refresh();
            }
            Ok(json!({"message":"Подключение проверено","services":summary(&self.profile)}))
        });
        reply(id, outcome);
    }
}

// Apply edits to the latest state on the event loop, even if the UI has
// several outstanding checkboxes based on the same dashboard.
pub(super) fn expand_patch(current: &V, patch: &mut V) {
    if let Some(fields) = patch.as_object_mut() {
        if let Some(change) = fields.remove("member") {
            let list = text(&change, "list");
            let key = text(&change, "key");
            if matches!(list, "hiddenStates" | "hiddenProviders" | "limitProviders")
                && let Some(mut items) = current[list].as_array().cloned()
            {
                items.retain(|v| v != key);
                if change["include"] == true {
                    items.push(json!(key))
                }
                fields.insert(list.into(), V::Array(items));
            }
        }
        if let Some(change) = fields.remove("channel") {
            let event = text(&change, "event");
            let key = text(&change, "key");
            let mut delivery = current["delivery"].clone();
            if delivery[event][key].is_boolean() && change["enabled"].is_boolean() {
                delivery[event][key] = change["enabled"].clone();
                fields.insert("delivery".into(), delivery);
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn edits_are_applied_in_order() {
        let mut current = sprintctl::preferences::defaults();
        for (event, key) in [
            ("notifyAgentDone", "ready"),
            ("notifyAgentWaiting", "waiting"),
        ] {
            let mut patch = json!({"channel":{"event":event,"key":"bar","enabled":false},
                "member":{"list":"hiddenStates","key":key,"include":true}});
            expand_patch(&current, &mut patch);
            current
                .as_object_mut()
                .unwrap()
                .extend(patch.as_object().unwrap().clone());
            current = sprintctl::preferences::clean(&current);
        }
        assert_eq!(current["delivery"]["notifyAgentDone"]["bar"], false);
        assert_eq!(current["delivery"]["notifyAgentWaiting"]["bar"], false);
        assert_eq!(
            current["hiddenStates"],
            json!(["ready", "waiting", "archived"])
        );
    }
    fn sample() -> Connection {
        Connection {
            base: "https://service.example".into(),
            access: Access {
                username: "".into(),
                source: Source::Token("fixture-only".into()),
            },
        }
    }
    #[test]
    fn import_consent_is_bound_to_exact_draft() {
        for (confirm, address) in [
            (false, "https://service.example"),
            (true, "https://other.example"),
            (true, "https://service.example"),
        ] {
            let mut session = Session {
                pending: Some(("jira", 2, Instant::now(), sample())),
                ..Default::default()
            };
            let req = json!({"candidate":2,"confirm":confirm,"address":address});
            assert_eq!(
                session.take("jira", &req).is_ok(),
                confirm && address == sample().base
            );
            assert!(session.take("jira", &req).is_err());
        }
    }
    #[test]
    fn metadata_never_includes_access() {
        let profile = edited(Profile::default(), "jira", sample()).unwrap();
        let preview = summary(&profile);
        assert!(preview["jira"]["configured"] == true);
        assert!(!preview.to_string().contains("fixture-only"));
    }
}
