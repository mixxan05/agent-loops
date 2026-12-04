use crate::core::{git_output, json_get, read_utf8, write_utf8};
use chrono::Local;
use regex::Regex;
use serde_json::{json, Map, Value};
use std::fs;
use std::path::Path;

fn clean(text: &str) -> String {
    static ANSI: std::sync::OnceLock<Regex> = std::sync::OnceLock::new();
    static CTRL: std::sync::OnceLock<Regex> = std::sync::OnceLock::new();
    let ansi = ANSI.get_or_init(|| Regex::new(r"\x1b\[[0-9;]*[@-~]").unwrap());
    let ctrl = CTRL.get_or_init(|| Regex::new(r"[\x00-\x08\x0B\x0C\x0E-\x1F]").unwrap());
    ctrl.replace_all(&ansi.replace_all(text, ""), "")
        .to_string()
}

fn zahl(value: Option<&Value>) -> i64 {
    match value {
        Some(Value::Number(n)) => n.as_i64().filter(|v| *v >= 0).unwrap_or(0),
        Some(Value::String(s)) if s.chars().all(|c| c.is_ascii_digit()) => {
            s.parse::<i64>().unwrap_or(0)
        }
        _ => 0,
    }
}

fn git_trim(project: &Path, args: &[&str]) -> String {
    git_output(project, args)
        .filter(|(code, _, _)| *code == 0)
        .map(|(_, out, _)| out.trim_end_matches(['\r', '\n']).to_string())
        .unwrap_or_default()
}

#[cfg(windows)]
fn replace_file(source: &Path, target: &Path) -> std::io::Result<()> {
    use std::os::windows::ffi::OsStrExt;
    use windows_sys::Win32::Storage::FileSystem::{
        MoveFileExW, MOVEFILE_REPLACE_EXISTING, MOVEFILE_WRITE_THROUGH,
    };
    let from: Vec<u16> = source
        .as_os_str()
        .encode_wide()
        .chain(std::iter::once(0))
        .collect();
    let to: Vec<u16> = target
        .as_os_str()
        .encode_wide()
        .chain(std::iter::once(0))
        .collect();
    let ok = unsafe {
        MoveFileExW(
            from.as_ptr(),
            to.as_ptr(),
            MOVEFILE_REPLACE_EXISTING | MOVEFILE_WRITE_THROUGH,
        )
    };
    if ok == 0 {
        Err(std::io::Error::last_os_error())
    } else {
        Ok(())
    }
}

#[cfg(not(windows))]
fn replace_file(source: &Path, target: &Path) -> std::io::Result<()> {
    if target.exists() {
        let _ = fs::remove_file(target);
    }
    fs::rename(source, target)
}

pub fn generate_report(
    project_dir: &Path,
    iteration: i64,
    aktuelle_task: &str,
    versuch: i64,
    phase: &str,
    lauf_aktiv: bool,
) -> Result<Option<String>, String> {
    let loop_dir = project_dir.join("loop");
    let state_dir = loop_dir.join("state");
    let template_path = loop_dir.join("report-template.html");
    if !template_path.is_file() {
        return Ok(Some(
            "  - Report übersprungen: report-template.html fehlt.".into(),
        ));
    }

    let cfg = serde_json::from_str::<Value>(&read_utf8(&loop_dir.join("loop.config.json")))
        .unwrap_or(Value::Null);
    let agent = json_get(&cfg, "agent")
        .and_then(Value::as_str)
        .map(clean)
        .unwrap_or_default();
    let verifier_an = json_get(&cfg, "verifierEnabled")
        .map(|v| match v {
            Value::Bool(b) => *b,
            Value::String(s) => s.eq_ignore_ascii_case("true"),
            _ => false,
        })
        .unwrap_or(true);
    let verifier = if verifier_an {
        json_get(&cfg, "verifierAgent")
            .and_then(Value::as_str)
            .filter(|s| !s.trim().is_empty())
            .map(clean)
            .unwrap_or_else(|| agent.clone())
    } else {
        "deaktiviert".into()
    };

    let mut task_now = aktuelle_task.to_string();
    if task_now.is_empty() && !lauf_aktiv {
        task_now = read_utf8(&state_dir.join("current-task.txt"))
    }
    task_now = clean(&task_now).trim().to_string();
    let task_json = if task_now.is_empty() {
        Value::Null
    } else {
        Value::String(task_now)
    };
    let phase_json = if ["worker", "gates", "verifier"].contains(&phase) {
        Value::String(phase.into())
    } else {
        Value::Null
    };

    static ATTEMPTS: std::sync::OnceLock<Regex> = std::sync::OnceLock::new();
    let re = ATTEMPTS.get_or_init(|| Regex::new(r#""(T-[0-9]+)"\s*:\s*([0-9]+)"#).unwrap());
    let attempts_text = read_utf8(&state_dir.join("attempts.json"));
    let mut versuche = Map::new();
    for cap in re.captures_iter(&attempts_text) {
        versuche.insert(
            cap[1].to_string(),
            json!(cap[2].parse::<i64>().unwrap_or(0)),
        );
    }

    let mut commits = Vec::new();
    for line in git_trim(project_dir, &["log", "-n", "20", "--format=%h%x7C%s"]).lines() {
        if let Some(i) = line.find('|') {
            if i >= 1 {
                commits.push(json!({"sha": clean(&line[..i]), "titel": clean(&line[i+1..])}));
            }
        }
    }

    let mut remote = git_trim(project_dir, &["config", "--get", "remote.origin.url"])
        .trim()
        .trim_end_matches('/')
        .to_string();
    static HTTPS: std::sync::OnceLock<Regex> = std::sync::OnceLock::new();
    static SSH: std::sync::OnceLock<Regex> = std::sync::OnceLock::new();
    let https = HTTPS.get_or_init(|| Regex::new(r"^https://github\.com/(.+?)(\.git)?$").unwrap());
    let ssh = SSH.get_or_init(|| Regex::new(r"^git@github\.com:(.+?)(\.git)?$").unwrap());
    let remote_json = if let Some(c) = https.captures(&remote).or_else(|| ssh.captures(&remote)) {
        remote = format!("https://github.com/{}", &c[1]);
        Value::String(remote)
    } else {
        Value::Null
    };

    let diff_grenze = 204_800usize;
    let diff_path = state_dir.join("current-diff.patch");
    let mut diff = Value::Null;
    let mut diff_gekuerzt = false;
    if diff_path.is_file() {
        let bytes = fs::read(&diff_path).map_err(|e| e.to_string())?;
        let mut start = 0usize;
        if bytes.len() >= 3 && bytes[0] == 0xEF && bytes[1] == 0xBB && bytes[2] == 0xBF {
            start = 3
        }
        let mut end = bytes.len();
        if end > diff_grenze {
            end = diff_grenze;
            while end > start && end < bytes.len() && (bytes[end] & 0xC0) == 0x80 {
                end -= 1
            }
            diff_gekuerzt = true;
        }
        diff = Value::String(clean(&String::from_utf8_lossy(&bytes[start..end])));
    }

    let mut platzhalter = Vec::new();
    for gate in ["gates.ps1", "gates.sh"] {
        if read_utf8(&loop_dir.join(gate)).contains("Platzhalter-Gates aktiv") {
            platzhalter.push(format!("loop/{gate}"));
        }
    }
    let verdict_text = clean(&read_utf8(&state_dir.join("verdict.md")));
    let verdict = if verdict_text.is_empty() {
        Value::Null
    } else {
        Value::String(verdict_text)
    };

    let project_name = project_dir
        .file_name()
        .map(|n| n.to_string_lossy().to_string())
        .unwrap_or_else(|| project_dir.to_string_lossy().to_string());
    let data = json!({
        "erzeugt": Local::now().format("%Y-%m-%d %H:%M").to_string(),
        "projekt": clean(&project_name),
        "loopAn": state_dir.join("loop.enabled").is_file(),
        "laufAktiv": lauf_aktiv,
        "agent": agent,
        "verifier": verifier,
        "maxVersuche": zahl(json_get(&cfg, "maxAttemptsPerTask")),
        "aktuelleTask": task_json,
        "aktuellerVersuch": versuch,
        "phase": phase_json,
        "iteration": iteration,
        "maxIterationen": zahl(json_get(&cfg, "maxIterationsPerRun")),
        "timeoutMinuten": zahl(json_get(&cfg, "agentTimeoutMinutes")),
        "versuche": Value::Object(versuche),
        "remoteUrl": remote_json,
        "roh": {
            "todo": clean(&read_utf8(&loop_dir.join("tasks").join("todo.md"))),
            "done": clean(&read_utf8(&loop_dir.join("tasks").join("done.md"))),
            "eskalationen": clean(&read_utf8(&state_dir.join("escalations.md"))),
            "lessons": clean(&read_utf8(&loop_dir.join("tasks").join("lessons.md")))
        },
        "commits": commits,
        "verdict": verdict,
        "diffGekuerzt": diff_gekuerzt,
        "diff": diff,
        "platzhalterGates": platzhalter
    });
    let mut json_text = serde_json::to_string(&data).map_err(|e| e.to_string())?;
    json_text = json_text.replace('<', "\\u003c");
    let html = read_utf8(&template_path).replace("/*{{LOOP_DATA}}*/", &json_text);
    let target = loop_dir.join("report.html");
    if state_dir.is_dir() {
        let tmp = state_dir.join(format!("report-seite.{}", std::process::id()));
        write_utf8(&tmp, &html).map_err(|e| e.to_string())?;
        if replace_file(&tmp, &target).is_err() {
            write_utf8(&target, &html).map_err(|e| e.to_string())?;
            let _ = fs::remove_file(&tmp);
        }
    } else {
        write_utf8(&target, &html).map_err(|e| e.to_string())?;
    }
    Ok(None)
}
