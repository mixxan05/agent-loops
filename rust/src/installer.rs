use crate::core::{read_utf8, write_utf8};
use regex::Regex;
use serde_json::Value;
use std::fs;
use std::io::Write;
use std::path::{Path, PathBuf};
use std::process::Command;

fn copy_dir_all(src: &Path, dst: &Path) -> std::io::Result<()> {
    fs::create_dir_all(dst)?;
    for entry in fs::read_dir(src)? {
        let entry = entry?;
        let ty = entry.file_type()?;
        let target = dst.join(entry.file_name());
        if ty.is_dir() {
            copy_dir_all(&entry.path(), &target)?;
        } else {
            fs::copy(entry.path(), target)?;
        }
    }
    Ok(())
}

fn read_bytes_latin1(path: &Path) -> String {
    fs::read(path)
        .unwrap_or_default()
        .iter()
        .map(|b| *b as char)
        .collect()
}

fn add_text(path: &Path, text: &str) -> std::io::Result<()> {
    if !path.exists() {
        return write_utf8(path, text);
    }
    let bytes = fs::read(path).unwrap_or_default();
    let separator = if bytes.is_empty() {
        ""
    } else if bytes.last() == Some(&10) {
        "\n"
    } else {
        "\n\n"
    };
    // Only append, never re-encode the existing file; bytes stay preserved.
    // patterns stay byte-preserved even in ANSI/Latin-1 files.
    let mut file = fs::OpenOptions::new().append(true).open(path)?;
    file.write_all(separator.as_bytes())?;
    file.write_all(text.as_bytes())
}

fn add_marked_section(path: &Path, section_file: &Path) {
    let section = read_utf8(section_file);
    if path.exists() {
        if read_bytes_latin1(path).contains("<!-- agent-loop:start -->") {
            println!(
                "  - {}: Agent-Loop-Abschnitt existiert bereits — übersprungen.",
                path.file_name().unwrap_or_default().to_string_lossy()
            );
            return;
        }
        let _ = add_text(path, &section);
    } else {
        let _ = write_utf8(path, &section);
    }
    println!(
        "  - {}: Agent-Loop-Abschnitt ergänzt.",
        path.file_name().unwrap_or_default().to_string_lossy()
    );
}

fn settings_key_problem(settings: &Value) -> Option<String> {
    if !settings.is_object() {
        return Some("kein JSON-Objekt".into());
    }
    let obj = settings.as_object()?;
    if let Some((name, hooks)) = obj
        .iter()
        .find(|(name, _)| name.eq_ignore_ascii_case("hooks"))
    {
        if name != "hooks" {
            return Some(format!("Schlüssel '{name}' statt 'hooks'"));
        }
        if !hooks.is_null() && !hooks.is_object() {
            return Some("'hooks' ist kein Objekt".into());
        }
        if let Some(hooks_obj) = hooks.as_object() {
            if let Some((stop_name, _)) = hooks_obj
                .iter()
                .find(|(name, _)| name.eq_ignore_ascii_case("stop"))
            {
                if stop_name != "Stop" {
                    return Some(format!("Schlüssel '{stop_name}' statt 'Stop'"));
                }
            }
        }
    }
    None
}

fn bash_found() -> bool {
    if let Ok(custom) = std::env::var("CLAUDE_CODE_GIT_BASH_PATH") {
        if Path::new(&custom).is_file() {
            return true;
        }
    }
    if Path::new(r"C:\Program Files\Git\bin\bash.exe").is_file() {
        return true;
    }
    if let Ok(out) = Command::new("where").arg("git").output() {
        for line in String::from_utf8_lossy(&out.stdout).lines() {
            let git = PathBuf::from(line.trim());
            let mut dir = git.parent().map(Path::to_path_buf);
            for _ in 0..3 {
                if let Some(d) = &dir {
                    let bash = d.join("bin").join("bash.exe");
                    if bash.is_file() {
                        return true;
                    }
                    dir = d.parent().map(Path::to_path_buf);
                }
            }
        }
    }
    false
}

pub fn install(target: &Path, agent: &str, toolkit_root: &Path) -> i32 {
    let eingabe = target.to_string_lossy().to_string();
    if eingabe.contains('"') {
        println!("FEHLER: Zielpfad '{eingabe}' enthält ein Anführungszeichen — den abschließenden Backslash weglassen");
        return 5;
    }
    if !target.is_dir() {
        println!("FEHLER: Zielpfad '{eingabe}' existiert nicht.");
        return 5;
    }
    let target = fs::canonicalize(target).unwrap_or_else(|_| target.to_path_buf());
    let mut target_text = target.to_string_lossy().to_string();
    if target_text.starts_with("\\\\?\\") {
        target_text = target_text.trim_start_matches("\\\\?\\").to_string()
    }
    while target_text.len() > 3 && target_text.ends_with('\\') {
        target_text.pop();
    }
    let target = PathBuf::from(target_text);

    let probe = Command::new("git")
        .args(["-C", &target.to_string_lossy(), "rev-parse", "HEAD"])
        .output();
    if probe.map(|o| !o.status.success()).unwrap_or(true) {
        println!(
            "FEHLER: '{}' ist kein Git-Repository mit mindestens einem Commit.",
            target.display()
        );
        println!("Der Loop braucht Git (Diffs für den Verifier, Commits als Checkpoints).");
        return 4;
    }
    let ziel_loop = target.join("loop");
    if ziel_loop.exists() {
        println!(
            "FEHLER: '{}' existiert bereits — Installation abgebrochen (nichts überschrieben).",
            ziel_loop.display()
        );
        return 5;
    }

    let template_cfg = read_utf8(
        &toolkit_root
            .join("template")
            .join("loop")
            .join("loop.config.json"),
    );
    let presets: Vec<String> = serde_json::from_str::<Value>(&template_cfg)
        .ok()
        .and_then(|v| {
            v.get("agents")
                .and_then(Value::as_object)
                .map(|o| o.keys().cloned().collect())
        })
        .unwrap_or_default();
    if !agent.is_empty() && !presets.iter().any(|p| p == agent) {
        println!(
            "FEHLER: Unbekannter Agent '{agent}'. Verfügbar: {}",
            presets.join(", ")
        );
        return 5;
    }

    let settings_path = target.join(".claude").join("settings.json");
    let mut settings: Option<Value> = None;
    if agent == "claude-code" && settings_path.is_file() {
        match serde_json::from_str::<Value>(&read_utf8(&settings_path)) {
            Ok(v) => {
                if let Some(problem) = settings_key_problem(&v) {
                    println!("FEHLER: .claude/settings.json: {problem}. Bitte korrigieren und erneut installieren — es wurde nichts verändert.");
                    return 5;
                }
                settings = Some(v);
            }
            Err(_) => {
                println!("FEHLER: .claude/settings.json: kein gültiges JSON. Bitte korrigieren und erneut installieren — es wurde nichts verändert.");
                return 5;
            }
        }
    }

    println!("Agent Loop wird installiert nach: {}", target.display());
    if copy_dir_all(&toolkit_root.join("template").join("loop"), &ziel_loop).is_err() {
        println!("FEHLER: loop/ konnte nicht kopiert werden.");
        return 5;
    }
    for file in ["run-loop.ps1", "run-loop.sh"] {
        let _ = fs::copy(
            toolkit_root.join("runners").join("generic").join(file),
            ziel_loop.join(file),
        );
    }
    println!("  - loop/ mit Protokoll, Gates, Toggle und Runnern angelegt.");

    if !agent.is_empty() {
        let cfg_path = ziel_loop.join("loop.config.json");
        let cfg = read_utf8(&cfg_path);
        let re = Regex::new(r#"("agent"\s*:\s*")[^"]*(")"#).unwrap();
        let updated = re
            .replacen(&cfg, 1, format!("${{1}}{agent}${{2}}"))
            .to_string();
        let _ = write_utf8(&cfg_path, &updated);
        println!("  - Standard-Agent auf '{agent}' gesetzt.");
    }

    add_marked_section(
        &target.join("AGENTS.md"),
        &toolkit_root.join("template").join("AGENTS-abschnitt.md"),
    );
    add_marked_section(
        &target.join("CLAUDE.md"),
        &toolkit_root.join("template").join("CLAUDE-abschnitt.md"),
    );

    let gi = target.join(".gitignore");
    let snippet = read_utf8(&toolkit_root.join("template").join("gitignore-snippet.txt"));
    if gi.exists() {
        let content = read_bytes_latin1(&gi);
        let state_re = Regex::new(r"(?m)^/?loop/state/?\s*$").unwrap();
        let report_re = Regex::new(r"(?m)^/?loop/report\.html\s*$").unwrap();
        if !state_re.is_match(&content) {
            let _ = add_text(&gi, &snippet);
            println!("  - .gitignore: loop/state/ und loop/report.html ergänzt.");
        } else if !report_re.is_match(&content) {
            let _ = add_text(
                &gi,
                "# Agent Loop — erzeugte Übersichtsseite\nloop/report.html\n",
            );
            println!("  - .gitignore: loop/report.html ergänzt.");
        } else {
            println!("  - .gitignore: Einträge bereits vorhanden.")
        }
    } else {
        let _ = write_utf8(&gi, &snippet);
        println!("  - .gitignore angelegt (loop/state/, loop/report.html).");
    }
    let geschriebene_gitignore = read_bytes_latin1(&gi);
    if !Regex::new(r"(?m)^/?loop/state/?\s*$")
        .unwrap()
        .is_match(&geschriebene_gitignore)
        || !Regex::new(r"(?m)^/?loop/report\.html\s*$")
            .unwrap()
            .is_match(&geschriebene_gitignore)
    {
        println!("  FEHLER: .gitignore konnte nicht wirksam geschrieben werden.");
        return 5;
    }

    let ga = target.join(".gitattributes");
    let ga_snippet = read_utf8(
        &toolkit_root
            .join("template")
            .join("gitattributes-snippet.txt"),
    );
    if !ga.exists() {
        let _ = write_utf8(&ga, &ga_snippet);
        println!("  - .gitattributes angelegt (Zeilenenden der Loop-Skripte).");
    } else if !Regex::new(r"(?m)^/?loop/\*\.sh\s")
        .unwrap()
        .is_match(&read_bytes_latin1(&ga))
    {
        let _ = add_text(&ga, &ga_snippet);
        println!("  - .gitattributes: Zeilenenden der Loop-Skripte ergänzt.");
    } else {
        println!("  - .gitattributes: Einträge bereits vorhanden.")
    }

    if agent == "claude-code" {
        let _ = fs::copy(
            toolkit_root
                .join("runners")
                .join("claude-code")
                .join("stop-gate.sh"),
            ziel_loop.join("stop-gate.sh"),
        );
        let agents_dir = target.join(".claude").join("agents");
        let _ = fs::create_dir_all(&agents_dir);
        let verifier_target = agents_dir.join("loop-verifier.md");
        if verifier_target.exists() {
            println!("  - HINWEIS: .claude/agents/loop-verifier.md existiert bereits — NICHT überschrieben.");
        } else {
            let _ = fs::copy(
                toolkit_root
                    .join("runners")
                    .join("claude-code")
                    .join("agents")
                    .join("loop-verifier.md"),
                &verifier_target,
            );
            println!("  - Subagent loop-verifier nach .claude/agents/ installiert.");
        }

        let backup = ziel_loop.join("state").join("settings.json.bak");
        let hook_template = serde_json::from_str::<Value>(&read_utf8(
            &toolkit_root
                .join("runners")
                .join("claude-code")
                .join("settings-template.json"),
        ))
        .unwrap_or(Value::Null);
        if settings.is_none() {
            if let Some(parent) = settings_path.parent() {
                let _ = fs::create_dir_all(parent);
            }
            let _ = fs::copy(
                toolkit_root
                    .join("runners")
                    .join("claude-code")
                    .join("settings-template.json"),
                &settings_path,
            );
            println!("  - .claude/settings.json mit Stop-Hook angelegt.");
        } else if let Some(mut existing) = settings {
            let mut changed = false;
            let hooks_template = hook_template.get("hooks").cloned().unwrap_or(Value::Null);
            if existing.get("hooks").is_none() || existing.get("hooks").is_some_and(Value::is_null)
            {
                existing["hooks"] = hooks_template;
                changed = true;
                println!("  - .claude/settings.json: hooks-Block ergänzt (Backup: loop/state/settings.json.bak; die Datei wird dabei neu formatiert).");
            } else if existing
                .get("hooks")
                .and_then(|h| h.get("Stop"))
                .map(|s| !s.is_array() || s.as_array().is_some_and(|a| a.is_empty()))
                .unwrap_or(true)
            {
                if let Some(hooks) = existing.get_mut("hooks").and_then(Value::as_object_mut) {
                    hooks.insert(
                        "Stop".into(),
                        hook_template
                            .get("hooks")
                            .and_then(|h| h.get("Stop"))
                            .cloned()
                            .unwrap_or(Value::Null),
                    );
                    changed = true;
                    println!("  - .claude/settings.json: Stop-Hook ergänzt (Backup: loop/state/settings.json.bak; die Datei wird dabei neu formatiert).");
                }
            }
            if changed {
                let _ = fs::create_dir_all(ziel_loop.join("state"));
                let _ = fs::copy(&settings_path, &backup);
                let _ = write_utf8(
                    &settings_path,
                    &serde_json::to_string_pretty(&existing).unwrap_or_default(),
                );
            } else {
                println!("  - HINWEIS: .claude/settings.json hat bereits einen Stop-Hook — NICHT verändert.");
                println!("    Bitte manuell ergänzen (Vorlage: runners/claude-code/settings-template.json im Toolkit).");
            }
        }
        if !bash_found() {
            println!("  - WARNUNG: Git Bash nicht gefunden. Claude Code braucht sie unter Windows, um Hooks auszuführen —");
            println!("    ohne sie scheitert der Stop-Hook bei jedem Session-Ende. Git for Windows installieren");
            println!("    oder den Stop-Eintrag aus .claude/settings.json wieder entfernen.");
        }
    }

    println!("\nInstallation abgeschlossen. Der Agent Loop ist AUS (Standard).");
    println!("  Nächste Schritte:");
    println!(
        "  1. loop\\gates.ps1 + gates.sh mit deinen Projekt-Checks befüllen (siehe loop\\GATES.md)"
    );
    println!("  2. Tasks in loop\\tasks\\todo.md eintragen");
    println!(
        "  3. Installation committen — der Runner startet nur mit sauberem Arbeitsverzeichnis:"
    );
    println!("       git -C \"{}\" add -A", target.display());
    println!(
        "       git -C \"{}\" commit -m \"Agent Loop installiert\"",
        target.display()
    );
    println!(
        "  4. Einschalten:  {}\\loop-on.cmd   (Doppelklick; Ausschalten: loop-off.cmd)",
        ziel_loop.display()
    );
    println!(
        "     Starten:      agent-loop run --project-dir \"{}\"",
        target.display()
    );
    0
}
