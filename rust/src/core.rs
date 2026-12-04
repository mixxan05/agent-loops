use chrono::{Local, NaiveDateTime};
use regex::Regex;
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use std::collections::HashMap;
use std::fs;
use std::os::windows::process::CommandExt;
use std::path::{Path, PathBuf};
use std::process::Command;
use std::sync::OnceLock;

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct LoopTask {
    pub id: String,
    pub title: String,
    pub status: String,
    pub critical: bool,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct EscalationEntry {
    pub date: String,
    pub source: String,
    pub id: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct LoopSnapshot {
    pub project_path: String,
    pub loop_dir: String,
    pub state_dir: String,
    pub installed: bool,
    pub enabled: bool,
    pub config_valid: bool,
    pub agent: String,
    pub verifier: String,
    pub tasks: Vec<LoopTask>,
    pub open_count: usize,
    pub in_progress_count: usize,
    pub done_count: usize,
    pub escalations: Vec<EscalationEntry>,
    pub gates_placeholder: bool,
    pub git_available: bool,
    pub git_dirty_foreign: Vec<String>,
    pub current_task: String,
    pub report_path: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct Recommendation {
    pub severity: i32,
    pub key: String,
    pub text: String,
    #[serde(default)]
    pub score: i32,
}

pub fn read_utf8(path: &Path) -> String {
    fs::read(path)
        .map(|bytes| {
            String::from_utf8_lossy(&bytes)
                .trim_start_matches('\u{feff}')
                .to_string()
        })
        .unwrap_or_default()
}

pub fn json_get<'a>(value: &'a Value, key: &str) -> Option<&'a Value> {
    value
        .as_object()?
        .iter()
        .find(|(k, _)| k.eq_ignore_ascii_case(key))
        .map(|(_, v)| v)
}

pub fn decode_console_bytes(bytes: &[u8]) -> String {
    match std::str::from_utf8(bytes) {
        Ok(text) => text.to_string(),
        Err(_) => {
            oem_cp::decode_string_complete_table(bytes, &oem_cp::code_table::DECODING_TABLE_CP850)
        }
    }
}

pub fn read_console_file(path: &Path) -> String {
    fs::read(path)
        .map(|bytes| decode_console_bytes(&bytes))
        .unwrap_or_default()
}

pub fn write_utf8(path: &Path, text: &str) -> std::io::Result<()> {
    if let Some(parent) = path.parent() {
        fs::create_dir_all(parent)?;
    }
    fs::write(path, text)
}

pub fn append_utf8(path: &Path, text: &str) -> std::io::Result<()> {
    let mut existing = if path.exists() {
        read_utf8(path)
    } else {
        String::new()
    };
    existing.push_str(text);
    write_utf8(path, &existing)
}

pub fn resolve_project_path(input: &str, base: &Path) -> PathBuf {
    let mut value = input.trim().to_string();
    if value.is_empty() {
        value = base.to_string_lossy().to_string();
    }
    if value == "~" || value.starts_with("~/") || value.starts_with("~\\") {
        if let Some(home) = std::env::var_os("USERPROFILE").or_else(|| std::env::var_os("HOME")) {
            value = PathBuf::from(home)
                .join(
                    value
                        .chars()
                        .skip(1)
                        .collect::<String>()
                        .trim_start_matches(['/', '\\']),
                )
                .to_string_lossy()
                .to_string();
        }
    }
    let mut path = PathBuf::from(&value);
    if path.is_relative() {
        path = base.join(path);
    }
    let path = fs::canonicalize(&path).unwrap_or(path);
    let mut s = path.to_string_lossy().to_string();
    if let Some(rest) = s.strip_prefix("\\\\?\\UNC\\") {
        s = format!("\\\\{rest}");
    } else if let Some(rest) = s.strip_prefix("\\\\?\\") {
        s = rest.to_string();
    }
    while s.len() > 3 && s.ends_with('\\') {
        s.pop();
    }
    PathBuf::from(s)
}

fn task_re() -> &'static Regex {
    static RE: OnceLock<Regex> = OnceLock::new();
    RE.get_or_init(|| Regex::new(r"(?m)^##\s+(T-[0-9]+):\s*(\S[^\r\n]*?)\s*\[status:\s*([A-Za-z-]+)\]\s*(?:\[critical:([^\]]*)\])?\s*$").unwrap())
}

pub fn get_loop_tasks(todo_path: &Path) -> Vec<LoopTask> {
    let text = read_utf8(todo_path);
    task_re()
        .captures_iter(&text)
        .map(|m| LoopTask {
            id: m[1].to_string(),
            title: m[2].trim().to_string(),
            status: m[3].to_string(),
            critical: m
                .get(4)
                .map(|v| {
                    matches!(
                        v.as_str().to_ascii_lowercase().as_str(),
                        "yes" | "ja" | "true"
                    )
                })
                .unwrap_or(false),
        })
        .collect()
}

pub fn get_done_count(done_path: &Path) -> usize {
    static RE: OnceLock<Regex> = OnceLock::new();
    let re = RE.get_or_init(|| Regex::new(r"(?m)^-\s+T-[0-9]+\s*\|").unwrap());
    re.find_iter(&read_utf8(done_path)).count()
}

pub fn get_escalation_entries(path: &Path) -> Vec<EscalationEntry> {
    static RE: OnceLock<Regex> = OnceLock::new();
    let re = RE.get_or_init(|| {
        Regex::new(r"(?s)Eskaliert am ([^\r\n(]*?)\s*\(Quelle:\s*([^)\r\n]*)\):.*?##\s+(T-[0-9]+):")
            .unwrap()
    });
    re.captures_iter(&read_utf8(path))
        .map(|m| EscalationEntry {
            date: m[1].to_string(),
            source: m[2].to_string(),
            id: m[3].to_string(),
        })
        .collect()
}

pub fn git_output(project: &Path, args: &[&str]) -> Option<(i32, String, String)> {
    let out = Command::new("git")
        .args(args)
        .current_dir(project)
        .output()
        .ok()?;
    Some((
        out.status.code().unwrap_or(-1),
        String::from_utf8_lossy(&out.stdout).to_string(),
        String::from_utf8_lossy(&out.stderr).to_string(),
    ))
}

pub fn foreign_dirty_files(project: &Path) -> (bool, Vec<String>) {
    let Some((code, out, _)) = git_output(project, &["status", "--porcelain", "-z"]) else {
        return (false, vec![]);
    };
    if code != 0 {
        return (false, vec![]);
    }
    let mut foreign = Vec::new();
    let mut skip_rename_source = false;
    for field in out.split('\0') {
        if skip_rename_source {
            skip_rename_source = false;
            continue;
        }
        if field.len() >= 4 && field.is_char_boundary(3) {
            let status = &field[..2];
            let path = &field[3..];
            if status.contains('R') || status.contains('C') {
                skip_rename_source = true;
            }
            if !path.starts_with("loop/tasks/") {
                foreign.push(path.to_string())
            }
        }
    }
    (true, foreign)
}

pub fn get_loop_snapshot(project_path: &Path) -> LoopSnapshot {
    let loop_dir = project_path.join("loop");
    let state_dir = loop_dir.join("state");
    let todo_path = loop_dir.join("tasks").join("todo.md");
    let done_path = loop_dir.join("tasks").join("done.md");
    let installed = loop_dir.is_dir();
    let mut snap = LoopSnapshot {
        project_path: project_path.to_string_lossy().to_string(),
        loop_dir: loop_dir.to_string_lossy().to_string(),
        state_dir: state_dir.to_string_lossy().to_string(),
        installed,
        enabled: state_dir.join("loop.enabled").is_file(),
        config_valid: false,
        agent: "—".into(),
        verifier: "—".into(),
        tasks: vec![],
        open_count: 0,
        in_progress_count: 0,
        done_count: 0,
        escalations: vec![],
        gates_placeholder: false,
        git_available: false,
        git_dirty_foreign: vec![],
        current_task: "—".into(),
        report_path: loop_dir.join("report.html").to_string_lossy().to_string(),
    };
    if installed {
        snap.tasks = get_loop_tasks(&todo_path);
        snap.open_count = snap.tasks.iter().filter(|t| t.status == "open").count();
        snap.in_progress_count = snap
            .tasks
            .iter()
            .filter(|t| t.status == "in-progress")
            .count();
        snap.done_count = get_done_count(&done_path);
        snap.escalations = get_escalation_entries(&state_dir.join("escalations.md"));
        if let Some(cur) = snap.tasks.iter().find(|t| t.status == "in-progress") {
            snap.current_task = format!("{} — {}", cur.id, cur.title);
        }
        snap.gates_placeholder =
            read_utf8(&loop_dir.join("gates.ps1")).contains("Platzhalter-Gates aktiv");
        if let Ok(cfg) =
            serde_json::from_str::<Value>(&read_utf8(&loop_dir.join("loop.config.json")))
        {
            snap.config_valid =
                json_get(&cfg, "agent").is_some() && json_get(&cfg, "agents").is_some();
            if snap.config_valid {
                snap.agent = json_get(&cfg, "agent")
                    .and_then(Value::as_str)
                    .unwrap_or("—")
                    .to_string();
                let verifier = json_get(&cfg, "verifierAgent")
                    .and_then(Value::as_str)
                    .unwrap_or("");
                snap.verifier = if verifier.trim().is_empty() {
                    snap.agent.clone()
                } else {
                    verifier.to_string()
                };
            }
        }
    }
    let (available, foreign) = foreign_dirty_files(project_path);
    snap.git_available = available;
    snap.git_dirty_foreign = foreign;
    snap
}

pub fn get_recommendations(snapshot: &LoopSnapshot) -> Vec<Recommendation> {
    let mut items = Vec::new();
    macro_rules! add {
        ($severity:expr, $key:expr, $text:expr) => {
            items.push(Recommendation {
                severity: $severity,
                key: $key.into(),
                text: $text,
                score: 0,
            })
        };
    }
    if !snapshot.installed {
        add!(3, "not-installed", "Agent Loop ist in diesem Projekt noch nicht installiert. Installation über install.ps1 ausführen.".into());
        return items;
    }
    if !snapshot.config_valid {
        add!(3, "config-invalid", "loop.config.json ist ungültig oder unvollständig — Runner würde fail-closed abbrechen.".into())
    }
    if snapshot.gates_placeholder {
        add!(3, "placeholder-gates", "Gates sind noch Platzhalter. Tests, Lint, Typprüfung und Build eintragen — sonst prüft nur der Verifier.".into())
    }
    if !snapshot.git_dirty_foreign.is_empty() {
        add!(
            2,
            "dirty-worktree",
            format!(
                "Uncommittete Änderungen außerhalb von loop/tasks/ blockieren den Runner: {}",
                snapshot.git_dirty_foreign.join(", ")
            )
        )
    }
    if !snapshot.escalations.is_empty() {
        add!(
            3,
            "escalations",
            format!(
                "{} Eskalation(en) warten auf menschliche Entscheidung.",
                snapshot.escalations.len()
            )
        )
    }
    if snapshot.open_count + snapshot.in_progress_count == 0 {
        add!(
            1,
            "empty-backlog",
            "Kein offener Task im Backlog. Neue präzise Tasks in loop/tasks/todo.md einplanen."
                .into()
        )
    }
    if !Path::new(&snapshot.loop_dir)
        .join("tasks")
        .join("lessons.md")
        .is_file()
    {
        add!(1, "missing-lessons", "lessons.md fehlt — wiederkehrende Agentenfehler können nicht als organisiertes Wissen gesammelt werden.".into())
    }
    if items.is_empty() {
        add!(
            0,
            "healthy",
            "Kein Handlungsbedarf erkannt. Der Loop ist sauber konfiguriert.".into()
        )
    }
    items
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct HealthEntry {
    pub at: String,
    pub keys: Vec<String>,
    pub open: usize,
    pub done: usize,
    pub escalated: usize,
}

pub fn health_memory_path(snapshot: &LoopSnapshot) -> PathBuf {
    Path::new(&snapshot.state_dir).join("control-center-health.json")
}

fn health_signature(entry: &HealthEntry) -> String {
    let mut keys = entry.keys.clone();
    keys.sort();
    format!(
        "{}#{}/{}/{}",
        keys.join("|"),
        entry.open,
        entry.done,
        entry.escalated
    )
}

pub fn update_health_memory(
    snapshot: &LoopSnapshot,
    recommendations: &[Recommendation],
) -> HashMap<String, usize> {
    let mut frequency = HashMap::new();
    if !snapshot.installed {
        return frequency;
    }
    let path = health_memory_path(snapshot);
    let mut history: Vec<HealthEntry> = if path.is_file() {
        serde_json::from_str::<Value>(&read_utf8(&path))
            .ok()
            .and_then(|v| v.get("entries").cloned())
            .and_then(|v| serde_json::from_value(v).ok())
            .unwrap_or_default()
    } else {
        vec![]
    };
    let entry = HealthEntry {
        at: Local::now().format("%Y-%m-%d %H:%M:%S").to_string(),
        keys: recommendations.iter().map(|r| r.key.clone()).collect(),
        open: snapshot.open_count,
        done: snapshot.done_count,
        escalated: snapshot.escalations.len(),
    };
    let signature = health_signature(&entry);
    let mut append = true;
    if let Some(last) = history.last() {
        if health_signature(last) == signature {
            if let Ok(last_at) = NaiveDateTime::parse_from_str(&last.at, "%Y-%m-%d %H:%M:%S") {
                let now = Local::now().naive_local();
                if (now - last_at).num_minutes() < 15 {
                    append = false
                }
            }
        }
    }
    if append {
        history.push(entry);
        if history.len() > 80 {
            history = history.split_off(history.len() - 80)
        }
        let _ = write_utf8(
            &path,
            &serde_json::to_string_pretty(&json!({"entries": history}))
                .unwrap_or_else(|_| "{\"entries\":[]}".into()),
        );
    }
    for item in &history {
        for key in &item.keys {
            *frequency.entry(key.clone()).or_insert(0) += 1
        }
    }
    frequency
}

pub fn repair_safe_loop_state(snapshot: &LoopSnapshot) -> Vec<String> {
    let mut repaired = Vec::new();
    if !snapshot.installed {
        return repaired;
    }
    for dir in [
        PathBuf::from(&snapshot.state_dir),
        Path::new(&snapshot.loop_dir).join("tasks"),
    ] {
        if !dir.is_dir() {
            let _ = fs::create_dir_all(&dir);
            repaired.push(format!("Verzeichnis angelegt: {}", dir.display()));
        }
    }
    let lessons = Path::new(&snapshot.loop_dir)
        .join("tasks")
        .join("lessons.md");
    if !lessons.is_file() {
        let _ = write_utf8(&lessons, "# Lessons\n\nHier sammelt der Loop wiederkehrende Fehlerbilder und wirksame Korrekturen.\n");
        repaired.push("lessons.md angelegt".into());
    }
    let escalations = Path::new(&snapshot.state_dir).join("escalations.md");
    if !escalations.is_file() {
        let _ = write_utf8(&escalations, "# Eskalationen\n");
        repaired.push("escalations.md angelegt".into());
    }
    repaired
}

pub fn set_loop_enabled(snapshot: &LoopSnapshot, enabled: bool) -> std::io::Result<()> {
    let state = Path::new(&snapshot.state_dir);
    fs::create_dir_all(state)?;
    let flag = state.join("loop.enabled");
    if enabled {
        write_utf8(
            &flag,
            &format!("enabled {}", Local::now().format("%Y-%m-%d %H:%M:%S")),
        )?;
    } else if flag.exists() {
        fs::remove_file(flag)?;
    }
    Ok(())
}

pub fn controlled_process_path(snapshot: &LoopSnapshot, prefix: &str) -> PathBuf {
    Path::new(&snapshot.state_dir).join(format!("control-center-{prefix}.pid"))
}

pub fn remove_controlled_process_file(snapshot: &LoopSnapshot, prefix: &str) {
    let path = controlled_process_path(snapshot, prefix);
    if path.exists() {
        let _ = fs::remove_file(path);
    }
}

pub fn quote_process_argument(value: &str) -> String {
    let trailing = value.chars().rev().take_while(|c| *c == '\\').count();
    let mut v = value.to_string();
    for _ in 0..trailing {
        v.push('\\')
    }
    format!("\"{v}\"")
}

pub fn start_logged_process(
    file_path: &str,
    arguments: &str,
    working_directory: &Path,
    prefix: &str,
) -> std::io::Result<std::process::Child> {
    let snapshot = get_loop_snapshot(working_directory);
    fs::create_dir_all(&snapshot.state_dir)?;
    let out_log = Path::new(&snapshot.state_dir).join(format!("control-center-{prefix}.out.log"));
    let err_log = Path::new(&snapshot.state_dir).join(format!("control-center-{prefix}.err.log"));
    for log in [&out_log, &err_log] {
        if log.exists() {
            let _ = fs::remove_file(log);
        }
    }
    let exe = if file_path.contains(char::is_whitespace) {
        format!("\"{file_path}\"")
    } else {
        file_path.to_string()
    };
    let cmdline = format!(
        "{exe} {arguments} > \"{}\" 2> \"{}\"",
        out_log.display(),
        err_log.display()
    );
    let child = Command::new("cmd.exe")
        .raw_arg(format!("/d /s /c \"{cmdline}\""))
        .current_dir(working_directory)
        .spawn()?;
    let _ = write_utf8(
        &controlled_process_path(&snapshot, prefix),
        &child.id().to_string(),
    );
    Ok(child)
}
