//! Same role order as Ryoku.PluginKit.Scheme. Only hex colours enter GTK CSS.
use serde_json::Value;
use std::path::PathBuf;

fn load(path: Option<PathBuf>, name: &str) -> Value {
    path.and_then(|p| std::fs::read(p.join("ryoku").join(name)).ok())
        .and_then(|v| serde_json::from_slice(&v).ok())
        .unwrap_or_default()
}

fn color(v: &Value) -> Option<&str> {
    v.as_str().filter(|s| {
        s.len() == 7 && s.starts_with('#') && s.bytes().skip(1).all(|b| b.is_ascii_hexdigit())
    })
}

pub fn css() -> String {
    let conf = dirs::config_dir();
    let shell = load(conf.clone(), "shell.json");
    let wall = if load(conf, "theme.json")["followWallpaper"] == false {
        Value::Null
    } else {
        load(dirs::cache_dir(), "colors.json")
    };
    let role = |k: &str, default: &str| {
        color(&shell["themePalette"][k])
            .or_else(|| color(&wall[k]))
            .unwrap_or(default)
            .to_owned()
    };
    let bg = role("surface", "#171717");
    let side = role("surfaceContainerLowest", "#101010");
    let raised = role("surfaceContainer", "#222222");
    let fg = role("onSurface", "#eeeeee");
    let muted = role("onSurfaceVariant", "#bbbbbb");
    let accent = role("primary", "#dedede");
    let ink = role("onPrimary", "#181818");
    // Scope the theme to Sprint windows.
    let rules = r#"
& { background: $bg; color: $fg; font: 14px "Geologica", "Inter", sans-serif; }
window& { background:$raised; border: 1px solid alpha($fg,.24); padding:12px; }
& label { color: inherit; }
& .dim-label { color: alpha($muted,.82); opacity: 1; }
& .title { font: 600 29px "Fraunces", serif; letter-spacing: -0.5px; }
& .symbol { font: 20px "Material Symbols Rounded"; }
& .logo { background:$accent; color:$ink; border-radius:11px; padding:7px; font-size:22px; }
& .word { font: 600 24px "Fraunces", serif; }
& .brand-icon { color:$accent; }
& .sprint-side { background: $side; padding: 8px; }
& .sprint-card { background: $raised; border-radius: 17px; }
& .sprint-card > border { border: 1px solid alpha($fg,.065); border-radius: 17px; }
& separator { background:alpha($fg,.08); min-height:1px; min-width:1px; }
& viewport, & scrolledwindow, & stack { background:transparent; color:$fg; border:none; }
& entry, & button, & spinbutton, & switch, & check { background:$bg; color:$fg; box-shadow:none; text-shadow:none; border:1px solid alpha($fg,.12); border-radius:10px; outline:none; }
& button, & entry { min-height:34px; padding:0 12px; font-size:13px; }
& entry { background: $side; min-width:80px; }
& entry placeholder { color:alpha($muted,.69); }
& button.flat, & button.nav { background:transparent; border-color:transparent; color:$muted; }
& button.nav { border-radius:12px; min-height:44px; font-size:14px; padding:0 13px; }
& button:hover { background:alpha($fg,.095); color:$fg; }
& button.nav.active { background:alpha($accent,.14); color:$accent; font-weight:600; }
& button.suggested-action { background:$accent; color:$ink; border-color:transparent; font-weight:600; min-height:38px; padding:0 18px; border-radius:19px; }
& button.suggested-action:hover { background: mix($accent, $fg, .25); }
& button.destructive-action { background:#b83136; color:white; }
& button:focus, & entry:focus, & switch:focus { border-color:$accent; }
& switch { min-width:40px; min-height:21px; background:alpha($fg,.17); border-radius:15px; padding:2px; }
& switch image { color:transparent; -gtk-icon-shadow:none; }
& switch slider { background:$fg; border:0; border-radius:50%; min-width:19px; min-height:19px; box-shadow:none; }
& switch:checked, & check:checked { background:$accent; color:$ink; }
& switch:checked slider { background:$ink; }
& checkbutton { color:$fg; padding:3px; }
& check { border-radius:5px; margin-right:6px; }
& scrollbar slider { background:alpha($fg,.24); }
& button:disabled, & entry:disabled, & switch:disabled, & checkbutton:disabled { opacity:.66; }
"#;
    rules
        .replace('&', "#sprint-settings")
        .replace("$bg", &bg)
        .replace("$side", &side)
        .replace("$raised", &raised)
        .replace("$fg", &fg)
        .replace("$muted", &muted)
        .replace("$accent", &accent)
        .replace("$ink", &ink)
}

#[test]
fn palette_is_data() {
    assert!(color(&Value::from("#111111")).is_some());
    assert!(color(&Value::from("#fff; }")).is_none());
}
