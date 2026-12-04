use crate::core::{
    append_utf8, decode_console_bytes, json_get, read_console_file, read_utf8, write_utf8,
};
use crate::report::generate_report;
use chrono::Local;
use regex::Regex;
use serde_json::Value;
use std::collections::HashMap;
use std::fs;
use std::io::{self, BufRead};
use std::os::windows::process::CommandExt;
use std::path::{Path, PathBuf};
use std::process::Command;
use std::thread::sleep;
use std::time::{Duration, Instant};

const KOPF_ANFANG: &str = r"(?m)^##[ \t]+";
const KOPF_TITEL: &str = r":[ \t]*\S[^\r\n]*?[ \t]*\[status:[ \t]*";
const CRITICAL_REST: &str = r"[ \t]*(?:\[critical:[^\]\r\n]*\])?[ \t\r]*$";

struct RunState {
    project_dir: PathBuf,
    loop_dir: PathBuf,
    state_dir: PathBuf,
    iteration: i32,
    lauf_gestartet: bool,
}

fn timestamp() -> String {
    Local::now().format("%Y-%m-%d %H:%M").to_string()
}
fn kurz(sha: &str) -> String {
    sha.chars().take(8).collect()
}

fn git(project: &Path, args: &[String]) -> (i32, String, String, String) {
    match Command::new("git").args(args).current_dir(project).output() {
        Ok(out) => {
            let stdout = String::from_utf8_lossy(&out.stdout)
                .trim_end_matches(['\r', '\n'])
                .to_string();
            let stderr = String::from_utf8_lossy(&out.stderr)
                .trim_end_matches(['\r', '\n'])
                .to_string();
            let code = out.status.code().unwrap_or(-1);
            let text = format!("{}{}", stdout, stderr).trim().to_string();
            (code, stdout, stderr, text)
        }
        Err(e) => (-1, String::new(), e.to_string(), e.to_string()),
    }
}

fn git_str(project: &Path, args: &[&str]) -> (i32, String, String, String) {
    let owned: Vec<String> = args.iter().map(|s| s.to_string()).collect();
    git(project, &owned)
}

fn head(project: &Path) -> String {
    git_str(project, &["rev-parse", "HEAD"])
        .1
        .trim()
        .to_string()
}

fn read_loop_config(loop_dir: &Path) -> Result<Value, String> {
    let cfg_path = loop_dir.join("loop.config.json");
    if !cfg_path.is_file() {
        return Err(format!(
            "loop.config.json fehlt unter {}",
            loop_dir.display()
        ));
    }
    let cfg: Value = serde_json::from_str(&read_utf8(&cfg_path))
        .map_err(|e| format!("loop.config.json ist ungültig: {e}"))?;
    for field in [
        "agent",
        "maxAttemptsPerTask",
        "maxIterationsPerRun",
        "agentTimeoutMinutes",
        "agents",
    ] {
        if cfg.get(field).is_none() {
            return Err(format!("Pflichtfeld '{field}' fehlt in loop.config.json"));
        }
    }
    for field in [
        "maxAttemptsPerTask",
        "maxIterationsPerRun",
        "agentTimeoutMinutes",
    ] {
        let valid = match cfg.get(field) {
            Some(Value::Number(n)) => n.as_u64().map(|v| v >= 1).unwrap_or(false),
            Some(Value::String(s)) => {
                s.chars().all(|c| c.is_ascii_digit())
                    && s.parse::<u64>().map(|v| v >= 1).unwrap_or(false)
            }
            _ => false,
        };
        if !valid {
            return Err(format!(
                "Pflichtfeld '{field}' muss eine ganze Zahl ≥ 1 sein (ist: '{}')",
                cfg.get(field).unwrap()
            ));
        }
    }
    Ok(cfg)
}

fn numeric(cfg: &Value, key: &str) -> i32 {
    match cfg.get(key) {
        Some(Value::Number(n)) => n.as_i64().unwrap_or(1) as i32,
        Some(Value::String(s)) => s.parse().unwrap_or(1),
        _ => 1,
    }
}

fn next_task(todo: &Path) -> Option<(String, String, String)> {
    let pattern = format!("{KOPF_ANFANG}(T-[0-9]+):[ \t]*(\\S[^\\r\\n]*?)[ \t]*\\[status:[ \t]*(open|in-progress)\\]{CRITICAL_REST}");
    let re = Regex::new(&pattern).unwrap();
    let text = read_utf8(todo);
    re.captures(&text)
        .map(|m| (m[1].to_string(), m[2].to_string(), m[3].to_string()))
}

fn task_status(todo: &Path, id: &str) -> String {
    let pattern = format!(
        "{KOPF_ANFANG}{}{KOPF_TITEL}([a-zA-Z-]+)\\]{CRITICAL_REST}",
        regex::escape(id)
    );
    Regex::new(&pattern)
        .unwrap()
        .captures(&read_utf8(todo))
        .map(|m| m[1].to_string())
        .unwrap_or_default()
}

fn task_block(todo: &Path, id: &str) -> String {
    let text = read_utf8(todo);
    let start_re = Regex::new(&format!("{KOPF_ANFANG}{}:", regex::escape(id))).unwrap();
    let Some(start) = start_re.find(&text) else {
        return String::new();
    };
    let rest = &text[start.start() + 1..];
    let next_re = Regex::new(&format!("{KOPF_ANFANG}T-[0-9]+:")).unwrap();
    if let Some(next) = next_re.find(rest) {
        text[start.start()..start.start() + 1 + next.start()].to_string()
    } else {
        text[start.start()..].to_string()
    }
}

fn headlines(todo: &Path) -> HashMap<String, String> {
    let mut result = HashMap::new();
    let re = Regex::new(&format!("{KOPF_ANFANG}(T-[0-9]+):[^\\r\\n]*")).unwrap();
    for cap in re.captures_iter(&read_utf8(todo)) {
        result
            .entry(cap[1].to_string())
            .or_insert_with(|| cap[0].to_string());
    }
    result
}

fn set_headline(todo: &Path, id: &str, line: &str) -> bool {
    let content = read_utf8(todo);
    let re = Regex::new(&format!("{KOPF_ANFANG}{}:[^\\r\\n]*", regex::escape(id))).unwrap();
    let Some(m) = re.find(&content) else {
        return false;
    };
    let updated = format!("{}{}{}", &content[..m.start()], line, &content[m.end()..]);
    write_utf8(todo, &updated).is_ok()
}

fn set_task_status(
    todo: &Path,
    id: &str,
    new_status: &str,
    kopf_vorher: &str,
) -> Result<(), String> {
    let text = read_utf8(todo);
    let pattern = format!("(?m)^(##[ \\t]+{}:[ \\t]*\\S[^\\r\\n]*?[ \\t]*\\[status:[ \\t]*)([a-zA-Z-]+)(\\](?:[ \\t]*\\[critical:[^\\]\\r\\n]*\\])?[ \\t\\r]*)$", regex::escape(id));
    let re = Regex::new(&pattern).unwrap();
    let replaced = re
        .replace(&text, format!("${{1}}{new_status}${{3}}"))
        .to_string();
    let _ = write_utf8(todo, &replaced);
    if task_status(todo, id) == new_status {
        return Ok(());
    }
    if !kopf_vorher.is_empty() {
        let re2 = Regex::new(r"^(.*)\[status:[ \t]*[a-zA-Z-]+\]").unwrap();
        let neu = re2
            .replace(kopf_vorher, format!("${{1}}[status: {new_status}]"))
            .to_string();
        let _ = set_headline(todo, id, &neu);
    }
    if task_status(todo, id) != new_status {
        return Err(format!("Kopfzeile von {id} ist nicht reparierbar (Status '{new_status}' ließ sich nicht setzen) — bitte loop/tasks/todo.md prüfen."));
    }
    Ok(())
}

fn add_task_feedback(todo: &Path, id: &str, versuch: i32, quelle: &str, text: &str) {
    let mut body = text.to_string();
    if body.chars().count() > 4000 {
        let first: String = body.chars().take(800).collect();
        let skip = body.chars().count().saturating_sub(3200);
        let last: String = body.chars().skip(skip).collect();
        body = format!("{}\n... (gekürzt) ...\n{}", first, last);
    }
    let indented = body
        .lines()
        .map(|l| format!("  {l}"))
        .collect::<Vec<_>>()
        .join("\n");
    let feedback = format!("\n**Feedback Versuch {versuch} (Quelle: {quelle}):**\n{indented}\n");
    let content = read_utf8(todo);
    let start_re = Regex::new(&format!("{KOPF_ANFANG}{}:", regex::escape(id))).unwrap();
    let Some(start) = start_re.find(&content) else {
        return;
    };
    let rest = &content[start.start() + 1..];
    let next_re = Regex::new(&format!("{KOPF_ANFANG}T-[0-9]+:")).unwrap();
    let pos = if let Some(next) = next_re.find(rest) {
        start.start() + 1 + next.start()
    } else {
        content.len()
    };
    let updated = format!("{}{}{}", &content[..pos], feedback, &content[pos..]);
    let _ = write_utf8(todo, &updated);
}

fn read_pairs(path: &Path, pattern: &str) -> Vec<(String, String)> {
    Regex::new(pattern)
        .unwrap()
        .captures_iter(&read_utf8(path))
        .map(|m| (m[1].to_string(), m[2].to_string()))
        .collect()
}

fn save_attempts(path: &Path, attempts: &HashMap<String, i32>) {
    let mut keys: Vec<_> = attempts.keys().collect();
    keys.sort();
    let text = format!(
        "{{{}}}",
        keys.iter()
            .map(|k| format!("\"{k}\": {}", attempts[*k]))
            .collect::<Vec<_>>()
            .join(", ")
    );
    let _ = write_utf8(path, &text);
}

fn save_basen(path: &Path, basen: &HashMap<String, String>) {
    let mut keys: Vec<_> = basen.keys().collect();
    keys.sort();
    let text = keys
        .iter()
        .map(|k| format!("{k} {}", basen[*k]))
        .collect::<Vec<_>>()
        .join("\n")
        + "\n";
    let _ = write_utf8(path, &text);
}

fn log_end(log_path: &Path) -> String {
    let mut parts = Vec::new();
    for p in [
        log_path.to_path_buf(),
        PathBuf::from(format!("{}.err", log_path.display())),
    ] {
        if p.is_file() {
            let lines: Vec<_> = read_console_file(&p)
                .lines()
                .filter(|l| !l.trim().is_empty())
                .map(str::to_string)
                .collect();
            parts.extend(
                lines
                    .into_iter()
                    .rev()
                    .take(15)
                    .collect::<Vec<_>>()
                    .into_iter()
                    .rev(),
            );
        }
    }
    parts.join("\n")
}

fn invoke_agent_command(
    cmd_template: &str,
    prompt_path: &Path,
    timeout_min: i32,
    log_path: &Path,
    project_dir: &Path,
    loop_dir: &Path,
    role: &str,
) -> i32 {
    let cmd = cmd_template
        .replace("{PROMPT_FILE}", &prompt_path.to_string_lossy())
        .replace("{PROJECT_DIR}", &project_dir.to_string_lossy())
        .replace("{LOOP_DIR}", &loop_dir.to_string_lossy());
    let err_path = format!("{}.err", log_path.display());
    let full = format!(
        "chcp 65001 >nul & {cmd} > \"{}\" 2> \"{err_path}\"",
        log_path.display()
    );
    let child = Command::new("cmd.exe")
        .raw_arg(format!("/d /s /c \"{full}\""))
        .current_dir(project_dir)
        .env("AGENT_LOOP_ROLLE", role)
        .spawn();
    let mut child = match child {
        Ok(c) => c,
        Err(_) => return 9009,
    };
    let deadline = Instant::now() + Duration::from_secs((timeout_min.max(1) as u64) * 60);
    loop {
        match child.try_wait() {
            Ok(Some(status)) => return status.code().unwrap_or(-1),
            Ok(None) => {
                if Instant::now() >= deadline {
                    let _ = Command::new("cmd")
                        .args([
                            "/c",
                            &format!("taskkill /T /F /PID {} >nul 2>&1", child.id()),
                        ])
                        .status();
                    return 124;
                }
                sleep(Duration::from_millis(100));
            }
            Err(_) => return -1,
        }
    }
}

fn invoke_gates(project_dir: &Path, loop_dir: &Path, state_dir: &Path) -> (bool, String) {
    let ps1 = loop_dir.join("gates.ps1");
    if !ps1.is_file() {
        return (false, "loop/gates.ps1 fehlt (fail-closed: rot).".into());
    }
    let inner = format!(
        "chcp 65001 >nul & powershell -NoProfile -ExecutionPolicy Bypass -File \"{}\" 2>&1",
        ps1.display()
    );
    match Command::new("cmd")
        .raw_arg(format!("/c {inner}"))
        .current_dir(project_dir)
        .output()
    {
        Ok(out) => {
            let text = decode_console_bytes(&out.stdout);
            let _ = write_utf8(&state_dir.join("gates-output.log"), &text);
            (out.status.code().unwrap_or(-1) == 0, text)
        }
        Err(e) => (false, e.to_string()),
    }
}

fn verdict(state_dir: &Path) -> (bool, String) {
    let path = state_dir.join("verdict.md");
    if !path.is_file() {
        return (
            false,
            "Verifier hat kein verdict.md geschrieben (fail-closed: FAIL).".into(),
        );
    }
    let text = read_utf8(&path);
    let lines: Vec<_> = text.lines().filter(|l| !l.trim().is_empty()).collect();
    if lines.is_empty() {
        return (false, "verdict.md ist leer (fail-closed: FAIL).".into());
    }
    let re = Regex::new(r"(?i)^VERDICT:\s*(PASS|FAIL)\b").unwrap();
    let Some(m) = re.captures(lines[0]) else {
        return (
            false,
            format!(
                "verdict.md ohne gültige VERDICT-Zeile (fail-closed: FAIL). Erste Zeile: {}",
                lines[0]
            ),
        );
    };
    (
        m[1].eq_ignore_ascii_case("pass"),
        lines.iter().skip(1).copied().collect::<Vec<_>>().join(" "),
    )
}

fn git_commit_all(project: &Path, message: &str) -> (bool, String) {
    let status = git_str(project, &["status", "--porcelain"]).1;
    if status.trim().is_empty() {
        return (true, String::new());
    }
    let _ = git_str(project, &["add", "-A"]);
    let result = git_str(project, &["commit", "--quiet", "-m", message]);
    (result.0 == 0, result.3)
}

fn foreign_changes(project: &Path) -> Vec<String> {
    let out = git_str(project, &["status", "--porcelain", "-z"]).1;
    let mut foreign = Vec::new();
    let fields: Vec<&str> = out.split('\0').collect();
    let mut i = 0usize;
    while i < fields.len() {
        let f = fields[i];
        if f.len() >= 4 {
            if f[..2].contains('R') || f[..2].contains('C') {
                i += 1
            }
            let path = &f[3..];
            if !path.starts_with("loop/tasks/") {
                foreign.push(path.to_string())
            }
        }
        i += 1;
    }
    foreign
}

fn arbeitsstand(project: &Path) -> String {
    format!(
        "{}\n{}",
        git_str(project, &["status", "--porcelain", "-uall"]).1,
        git_str(project, &["diff", "HEAD"]).1
    )
}

fn manual_step(role: &str, prompt_path: &Path) {
    println!("\n>>> MANUELLER MODUS ({role}) — für IDEs ohne Headless-CLI (z. B. Antigravity):");
    println!(">>> 1. Öffne: {}", prompt_path.display());
    println!(">>> 2. Füge den Inhalt als Prompt in deine IDE ein und lass den Agenten arbeiten.");
    println!(">>> 3. Wenn der Agent fertig ist, hier Enter drücken.");
    print!("    Bereit? ");
    let _ = io::stdin().lock().lines().next();
}

fn new_prompt(vorlage: &str, zeile: &str) -> String {
    let mut parts = vorlage.splitn(2, '\n');
    let first = parts.next().unwrap_or("");
    match parts.next() {
        Some(rest) => format!("{first}\n\n{zeile}\n{rest}"),
        None => format!("{zeile}\n\n{vorlage}"),
    }
}

fn update_report(
    state: &RunState,
    iter: i32,
    task_id: &str,
    versuch: i32,
    aktiv: bool,
    phase: &str,
    notes: &mut HashMap<String, bool>,
) {
    match generate_report(
        &state.project_dir,
        iter as i64,
        task_id,
        versuch as i64,
        phase,
        aktiv,
    ) {
        Ok(Some(note)) if !notes.contains_key(&note) => {
            notes.insert(note.clone(), true);
            println!("{note}")
        }
        Err(e) => {
            let note = format!("  - Hinweis: Report konnte nicht erzeugt werden ({e}).");
            if !notes.contains_key(&note) {
                notes.insert(note.clone(), true);
                println!("{note}")
            }
        }
        _ => {}
    }
}

fn cleanup(state: &RunState) {
    if state.lauf_gestartet {
        let _ = fs::remove_file(state.state_dir.join("current-task.txt"));
        let _ = generate_report(&state.project_dir, state.iteration as i64, "", 0, "", false);
    }
}

pub fn run_loop(
    project_dir: &Path,
    agent_override: &str,
    max_iterations_override: i32,
    manual: bool,
) -> i32 {
    let mut state = RunState {
        project_dir: project_dir.to_path_buf(),
        loop_dir: project_dir.join("loop"),
        state_dir: project_dir.join("loop").join("state"),
        iteration: 0,
        lauf_gestartet: false,
    };
    let code = run_loop_impl(&mut state, agent_override, max_iterations_override, manual);
    cleanup(&state);
    code
}

fn fail(state: &RunState, message: &str, code: i32) -> i32 {
    println!("FEHLER: {message}");
    let _ = state;
    code
}

fn run_loop_impl(
    state: &mut RunState,
    agent_override: &str,
    max_iterations_override: i32,
    manual: bool,
) -> i32 {
    let project_dir = state.project_dir.clone();
    let loop_dir = state.loop_dir.clone();
    let state_dir = state.state_dir.clone();
    let todo_path = loop_dir.join("tasks").join("todo.md");
    let done_path = loop_dir.join("tasks").join("done.md");
    if !project_dir.is_dir() {
        return fail(
            state,
            &format!(
                "Projektverzeichnis '{}' existiert nicht.",
                project_dir.display()
            ),
            5,
        );
    }
    if !state_dir.join("loop.enabled").is_file() {
        println!("Agent Loop ist AUS (Standard). Aktivieren: loop\\loop-on.cmd (oder loop-on.sh) — dann erneut starten.");
        return 3;
    }
    if git_str(&project_dir, &["rev-parse", "HEAD"]).0 != 0 {
        println!("FEHLER: '{}' ist kein Git-Repository mit mindestens einem Commit (oder git fehlt im PATH). Der Loop braucht Git (Diffs, Checkpoints).", project_dir.display());
        return 4;
    }
    let cfg = match read_loop_config(&loop_dir) {
        Ok(c) => c,
        Err(e) => return fail(state, &e, 5),
    };
    if !todo_path.is_file() {
        return fail(state, &format!("{} fehlt.", todo_path.display()), 5);
    }

    let mut agent_name = json_get(&cfg, "agent")
        .and_then(Value::as_str)
        .unwrap_or("")
        .to_string();
    if !agent_override.is_empty() {
        agent_name = agent_override.to_string()
    }
    let agents = json_get(&cfg, "agents").cloned().unwrap_or(Value::Null);
    let agent_cmd = json_get(&agents, &agent_name)
        .and_then(|v| json_get(v, "cmd"))
        .and_then(Value::as_str)
        .unwrap_or("")
        .to_string();
    if agent_cmd.trim().is_empty() && !manual {
        println!("FEHLER: Agent-Preset '{agent_name}' fehlt oder hat kein cmd (loop.config.json). Alternativ: -Manual verwenden.");
        return 5;
    }
    let verifier_name = json_get(&cfg, "verifierAgent")
        .and_then(Value::as_str)
        .filter(|s| !s.trim().is_empty())
        .unwrap_or(&agent_name)
        .to_string();
    let verifier_cmd = json_get(&agents, &verifier_name)
        .and_then(|v| json_get(v, "cmd"))
        .and_then(Value::as_str)
        .unwrap_or("")
        .to_string();
    let verifier_enabled = match json_get(&cfg, "verifierEnabled") {
        None => true,
        Some(Value::Bool(b)) => *b,
        Some(Value::String(s)) if s.eq_ignore_ascii_case("true") => true,
        Some(Value::String(s)) if s.eq_ignore_ascii_case("false") => false,
        Some(other) => {
            println!("FEHLER: verifierEnabled muss true oder false sein (ist: '{other}').");
            return 5;
        }
    };
    if verifier_enabled && !manual && verifier_cmd.trim().is_empty() {
        println!(
            "FEHLER: Verifier-Preset '{verifier_name}' fehlt oder hat kein cmd (loop.config.json)."
        );
        return 5;
    }
    for (name, cmd) in [(&agent_name, &agent_cmd), (&verifier_name, &verifier_cmd)] {
        if cmd.contains("{PROMPT_TEXT}") {
            println!("FEHLER: Preset '{name}' verwendet {{PROMPT_TEXT}} — das ist nicht mehr unterstützt (verstümmelt mehrzeilige Prompts bzw. öffnet Shell-Injection).");
            println!("Bitte auf {{PROMPT_FILE}} umstellen.");
            return 5;
        }
    }

    let mut max_iter = numeric(&cfg, "maxIterationsPerRun");
    if max_iterations_override > 0 {
        max_iter = max_iterations_override
    }
    let max_attempts = numeric(&cfg, "maxAttemptsPerTask");
    let timeout_min = numeric(&cfg, "agentTimeoutMinutes");
    let _ = fs::create_dir_all(&state_dir);
    let attempts_path = state_dir.join("attempts.json");
    let basen_path = state_dir.join("task-base.txt");
    let in_flight_path = state_dir.join("in-flight.txt");
    let sha_path = state_dir.join("last-verified-sha");

    let start_sha = head(&project_dir);
    let worker_vorlage = read_utf8(&loop_dir.join("PROMPT.md"));
    let verifier_vorlage = read_utf8(&loop_dir.join("VERIFIER.md"));

    if in_flight_path.is_file() {
        let offen = read_utf8(&in_flight_path).trim().to_string();
        if Regex::new(r"^T-[0-9]+$").unwrap().is_match(&offen) {
            let rest = git_commit_all(
                &project_dir,
                &format!("loop({offen}): Reste eines abgebrochenen Versuchs [wip]"),
            );
            if !rest.0 {
                println!("FEHLER: Reste des abgebrochenen Versuchs von {offen} ließen sich nicht committen: {}", rest.1);
                return 5;
            }
            if task_status(&todo_path, &offen) == "done" {
                let _ = set_task_status(&todo_path, &offen, "open", "");
                println!("HINWEIS: Der vorige Lauf wurde während {offen} abgebrochen — die Task war abgehakt, aber nie verifiziert. Sie wird erneut bearbeitet und geprüft.");
            }
        }
        let _ = fs::remove_file(&in_flight_path);
    }

    let foreign = foreign_changes(&project_dir);
    if !foreign.is_empty() {
        println!("FEHLER: Nicht committete Änderungen außerhalb von loop/tasks/. Der Loop committet mit 'git add -A' —");
        println!("sie landeten sonst ungeprüft im Commit und im Verifier-Diff der ersten Task:");
        for f in foreign.iter().take(10) {
            println!("  {f}")
        }
        if foreign.len() > 10 {
            println!("  … und {} weitere", foreign.len() - 10)
        }
        println!("Bitte committen, verwerfen oder in .gitignore aufnehmen — dann erneut starten.");
        return 5;
    }

    if !sha_path.is_file() {
        let _ = write_utf8(&sha_path, &head(&project_dir));
    }
    let mut attempts = HashMap::new();
    for (k, v) in read_pairs(&attempts_path, r#""(T-[0-9]+)"\s*:\s*([0-9]+)"#) {
        attempts.insert(k, v.parse::<i32>().unwrap_or(0));
    }
    let mut basen: HashMap<String, String> = read_pairs(
        &basen_path,
        r"(?m)^(T-[0-9]+)[ \t]+([0-9a-f]{7,64})[ \t\r]*$",
    )
    .into_iter()
    .collect();
    let mut report_notes = HashMap::new();

    println!(
        "Agent Loop gestartet — Projekt: {} | Agent: {} | Verifier: {} | max. {} Iterationen",
        project_dir.display(),
        agent_name,
        if verifier_enabled {
            &verifier_name
        } else {
            "deaktiviert"
        },
        max_iter
    );
    if read_utf8(&loop_dir.join("gates.ps1")).contains("Platzhalter-Gates aktiv") {
        println!("WARNUNG: loop/gates.ps1 enthält noch die Platzhalter-Gates — geprüft wird dann nur vom Verifier. Checks eintragen (siehe loop/GATES.md).");
    }

    state.iteration = 0;
    let mut erledigt: Vec<String> = Vec::new();
    let mut eskaliert: Vec<String> = Vec::new();
    state.lauf_gestartet = true;
    update_report(state, 0, "", 0, true, "", &mut report_notes);

    while let Some((task_id, task_title, _)) = next_task(&todo_path) {
        state.iteration += 1;
        let iteration = state.iteration;
        if iteration > max_iter {
            println!("ABBRUCH: Iterationslimit ({max_iter}) erreicht — Sicherheitsnetz gegen Endlosschleifen.");
            return 2;
        }
        let bisher = *attempts.get(&task_id).unwrap_or(&0);
        if bisher >= max_attempts {
            attempts.remove(&task_id);
            save_attempts(&attempts_path, &attempts);
            println!("  (Versuchszähler für {task_id} zurückgesetzt — die Task wurde nach einer Eskalation wieder geöffnet)");
        }
        let versuch = if bisher >= max_attempts {
            1
        } else {
            bisher + 1
        };
        println!("[Iteration {iteration}] {task_id} '{task_title}' — Versuch {versuch}");
        if !basen.contains_key(&task_id) {
            basen.insert(task_id.clone(), head(&project_dir));
            save_basen(&basen_path, &basen);
        }
        let basis = basen.get(&task_id).cloned().unwrap_or_default();

        let _ = write_utf8(&in_flight_path, &task_id);
        let _ = write_utf8(&state_dir.join("current-task.txt"), &task_id);
        update_report(
            state,
            iteration,
            &task_id,
            versuch,
            true,
            "worker",
            &mut report_notes,
        );
        let kopf_vorher = headlines(&todo_path);
        let prompt_path = state_dir.join("current-prompt.md");
        let zeile = format!("**Runner:** Deine Task in diesem Durchlauf ist **{task_id}** („{task_title}“) — bearbeite genau diese eine Task.");
        let _ = write_utf8(&prompt_path, &new_prompt(&worker_vorlage, &zeile));
        let worker_log = state_dir.join("worker-output.log");
        let mut timeout_hit = false;
        if manual {
            manual_step("WORKER", &prompt_path)
        } else {
            let code = invoke_agent_command(
                &agent_cmd,
                &prompt_path,
                timeout_min,
                &worker_log,
                &project_dir,
                &loop_dir,
                "worker",
            );
            if code == 124 {
                timeout_hit = true
            }
            if !timeout_hit
                && code != 0
                && (code == 9009
                    || git_str(&project_dir, &["status", "--porcelain"])
                        .1
                        .trim()
                        .is_empty())
            {
                println!("ABBRUCH: Die Agent-CLI '{agent_name}' ist mit Exit-Code {code} gescheitert, ohne etwas zu ändern — vermutlich nicht installiert, nicht angemeldet oder ein Limit erreicht. Der Versuch zählt nicht.");
                let end = log_end(&worker_log);
                if !end.is_empty() {
                    println!("Letzte Ausgabe:");
                    for l in end.lines() {
                        println!("  {l}")
                    }
                }
                return 5;
            }
        }

        let wip = git_commit_all(
            &project_dir,
            &format!("loop({task_id}): Versuch {versuch} [wip]"),
        );
        let mut fehler_quelle = String::new();
        let mut fehler_text = String::new();
        if timeout_hit {
            fehler_quelle = "runner".into();
            fehler_text = format!("Agent-Timeout nach {timeout_min} Minuten — Prozessbaum beendet.")
        }
        if fehler_quelle.is_empty() && !wip.0 {
            fehler_quelle = "runner".into();
            fehler_text = format!(
                "WIP-Commit fehlgeschlagen (z. B. pre-commit-Hook): {}",
                wip.1
            )
        }

        if fehler_quelle.is_empty() {
            let diff_args = vec![
                "diff".into(),
                "--name-only".into(),
                "-z".into(),
                start_sha.clone(),
                "HEAD".into(),
                "--".into(),
                "loop".into(),
                ":(exclude)loop/tasks".into(),
            ];
            let def: Vec<String> = git(&project_dir, &diff_args)
                .1
                .split('\0')
                .filter(|s| !s.is_empty())
                .map(str::to_string)
                .collect();
            if !def.is_empty() {
                for d in &def {
                    let object = format!("{start_sha}:{d}");
                    if git_str(&project_dir, &["cat-file", "-e", &object]).0 == 0 {
                        let _ = git_str(&project_dir, &["checkout", &start_sha, "--", d]);
                    } else {
                        let _ = git_str(&project_dir, &["rm", "-q", "-f", "--", d]);
                    }
                }
                let _ = git_commit_all(
                    &project_dir,
                    &format!("loop({task_id}): Loop-Definition wiederhergestellt"),
                );
                fehler_quelle = "runner".into();
                fehler_text = format!("Protokollverstoß: Der Worker hat die Loop-Definition verändert ({}) — zurückgesetzt. Gates, Prompts, Config und Skripte unter loop/ pflegt ausschließlich der Mensch.", def.join(", "));
            }
        }

        if fehler_quelle.is_empty() {
            let kopf_nachher = headlines(&todo_path);
            let mut verletzt: Vec<String> = kopf_vorher
                .keys()
                .filter(|id| **id != task_id && kopf_nachher.get(*id) != kopf_vorher.get(*id))
                .cloned()
                .collect();
            verletzt.sort();
            if !verletzt.is_empty() {
                for id in &verletzt {
                    if let Some(line) = kopf_vorher.get(id) {
                        let _ = set_headline(&todo_path, id, line);
                    }
                }
                fehler_quelle = "runner".into();
                fehler_text = format!("Protokollverstoß: Der Worker hat fremde Task(s) verändert ({}) — Kopfzeilen zurückgesetzt. Bearbeite ausschließlich die zugewiesene Task.", verletzt.join(", "));
            }
        }

        if fehler_quelle.is_empty() {
            let status_now = task_status(&todo_path, &task_id);
            if status_now != "done" {
                fehler_quelle = "runner".into();
                fehler_text = format!("Task wurde nicht abgeschlossen (Status ist '{status_now}' statt 'done'). Entweder Blocker oder Abbruch — siehe loop/state/worker-output.log (Fehlerausgabe: worker-output.log.err).");
                let end = log_end(&worker_log);
                if !end.is_empty() {
                    fehler_text.push_str(&format!("\nLetzte Ausgabe des Agenten:\n{end}"))
                }
            }
        }

        if fehler_quelle.is_empty() {
            update_report(
                state,
                iteration,
                &task_id,
                versuch,
                true,
                "gates",
                &mut report_notes,
            );
            let (ok, output) = invoke_gates(&project_dir, &loop_dir, &state_dir);
            if !ok {
                fehler_quelle = "gates".into();
                fehler_text = output;
            }
        }

        if fehler_quelle.is_empty() {
            let patch_path = state_dir.join("current-diff.patch");
            let _ = fs::remove_file(&patch_path);
            let output_arg = format!("--output={}", patch_path.display());
            let diff_args = vec!["diff".into(), basis.clone(), "HEAD".into(), output_arg];
            let diff_res = git(&project_dir, &diff_args);
            let quiet_args = vec![
                "diff".into(),
                "--quiet".into(),
                basis.clone(),
                "HEAD".into(),
                "--".into(),
                ".".into(),
                ":(exclude)loop/tasks".into(),
            ];
            let quiet_res = git(&project_dir, &quiet_args);
            if diff_res.0 != 0 || !patch_path.is_file() || quiet_res.0 > 1 {
                fehler_quelle = "runner".into();
                fehler_text = format!(
                    "git diff fehlgeschlagen (fail-closed): {} {}",
                    diff_res.3, quiet_res.3
                );
            } else if quiet_res.0 == 0 {
                fehler_quelle = "runner".into();
                fehler_text = "Leerer Diff — außerhalb von loop/tasks/ wurde nichts geändert. Eine Task ohne Änderung kann nicht 'done' sein.".into();
            }
        }

        if fehler_quelle.is_empty() && verifier_enabled {
            let verdict_path = state_dir.join("verdict.md");
            if verdict_path.exists() && fs::remove_file(&verdict_path).is_err() {
                fehler_quelle = "runner".into();
                fehler_text =
                    "Vorheriges Verifier-Urteil konnte nicht entfernt werden (fail-closed).".into();
            }
        }

        if fehler_quelle.is_empty() && verifier_enabled {
            let _ = write_utf8(&state_dir.join("current-task.txt"), &task_id);
            let zeile = format!("**Runner:** Zu prüfen ist **{task_id}** („{task_title}“); der Diff liegt in loop/state/current-diff.patch.");
            let _ = write_utf8(&prompt_path, &new_prompt(&verifier_vorlage, &zeile));
            let verifier_log = state_dir.join("verifier-output.log");
            update_report(
                state,
                iteration,
                &task_id,
                versuch,
                true,
                "verifier",
                &mut report_notes,
            );
            let stand_vorher = arbeitsstand(&project_dir);
            let verifier_code = if manual {
                manual_step("VERIFIER", &prompt_path);
                0
            } else {
                invoke_agent_command(
                    &verifier_cmd,
                    &prompt_path,
                    timeout_min,
                    &verifier_log,
                    &project_dir,
                    &loop_dir,
                    "verifier",
                )
            };
            if !manual && verifier_code == 124 {
                fehler_quelle = "runner".into();
                fehler_text = format!("Verifier hat Timeout ({timeout_min} min) erreicht (fail-closed) — sein Urteil zählt nicht.");
            } else if arbeitsstand(&project_dir) != stand_vorher {
                let stash_msg = format!("loop({task_id}): Änderungen des Verifiers");
                let _ = git_str(
                    &project_dir,
                    &["stash", "push", "--include-untracked", "-m", &stash_msg],
                );
                fehler_quelle = "runner".into();
                fehler_text = "Der Verifier hat Dateien verändert (fail-closed) — sein Urteil zählt nicht. Die Änderungen liegen in 'git stash list'.".into();
            } else {
                let (pass, reason) = verdict(&state_dir);
                if !pass {
                    fehler_quelle = "verifier".into();
                    fehler_text = reason;
                }
            }
        }

        if fehler_quelle.is_empty() {
            let head_sha = head(&project_dir);
            let _ = write_utf8(&sha_path, &head_sha);
            let _ = append_utf8(
                &done_path,
                &format!(
                    "- {task_id} | {task_title} | {head_sha} | {}\n",
                    timestamp()
                ),
            );
            if attempts.remove(&task_id).is_some() {
                save_attempts(&attempts_path, &attempts);
            }
            basen.remove(&task_id);
            save_basen(&basen_path, &basen);
            erledigt.push(task_id.clone());
            println!(
                "  -> ERFOLG: Gates grün, {} — verifiziert bei {}",
                if verifier_enabled {
                    "Verifier PASS"
                } else {
                    "Verifier deaktiviert"
                },
                kurz(&head_sha)
            );
        } else {
            add_task_feedback(&todo_path, &task_id, versuch, &fehler_quelle, &fehler_text);
            attempts.insert(task_id.clone(), versuch);
            save_attempts(&attempts_path, &attempts);
            let vorher = kopf_vorher.get(&task_id).cloned().unwrap_or_default();
            if versuch >= max_attempts {
                if let Err(e) = set_task_status(&todo_path, &task_id, "escalated", &vorher) {
                    println!("FEHLER: {e}");
                    return 5;
                }
                let head_sha = head(&project_dir);
                let _ = write_utf8(&sha_path, &head_sha);
                let escalation = format!("\n---\nEskaliert am {} (Quelle: {}):\nNicht verifizierte Reste in Commits {}..{} — bei Bedarf zurücksetzen.\n\n{}\n", timestamp(), fehler_quelle, kurz(&basis), kurz(&head_sha), task_block(&todo_path, &task_id));
                let _ = append_utf8(&state_dir.join("escalations.md"), &escalation);
                basen.remove(&task_id);
                save_basen(&basen_path, &basen);
                eskaliert.push(task_id.clone());
                println!("  -> FEHLVERSUCH ({fehler_quelle}), Versuch {versuch}/{max_attempts} — ESKALIERT");
            } else {
                if let Err(e) = set_task_status(&todo_path, &task_id, "open", &vorher) {
                    println!("FEHLER: {e}");
                    return 5;
                }
                println!("  -> FEHLVERSUCH ({fehler_quelle}), Versuch {versuch}/{max_attempts} — Feedback in todo.md geschrieben");
            }
        }
        let _ = fs::remove_file(&in_flight_path);
    }

    println!("\n==============================================");
    println!(" Agent Loop beendet nach {} Iteration(en)", state.iteration);
    println!(
        "   Verifiziert erledigt: {}",
        if erledigt.is_empty() {
            "keine".into()
        } else {
            erledigt.join(", ")
        }
    );
    println!(
        "   Eskaliert (deine Inbox: loop/state/escalations.md): {}",
        if eskaliert.is_empty() {
            "keine".into()
        } else {
            eskaliert.join(", ")
        }
    );
    println!("==============================================");
    0
}
