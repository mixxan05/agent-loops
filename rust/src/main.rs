use agent_loop_rs::core::resolve_project_path;
use agent_loop_rs::installer::install;
use agent_loop_rs::report::generate_report;
use agent_loop_rs::runner::run_loop;
use std::env;
use std::path::PathBuf;

fn usage() {
    println!("Agent Loop Rust CLI\n\nVerwendung:\n  agent-loop install --target <projekt> [--agent claude-code] [--toolkit-root <repo>]\n  agent-loop run [--project-dir <projekt>] [--agent <name>] [--max-iterations <n>] [--manual]\n  agent-loop report --project-dir <projekt> [--iteration n] [--task T-001] [--versuch n] [--phase worker|gates|verifier] [--lauf-aktiv]\n  agent-loop selftest");
}

fn arg_value(args: &[String], name: &str) -> Option<String> {
    args.iter()
        .position(|a| a == name)
        .and_then(|i| args.get(i + 1))
        .cloned()
}

fn cwd() -> PathBuf {
    env::current_dir().unwrap_or_else(|_| PathBuf::from("."))
}

fn toolkit_root(args: &[String]) -> PathBuf {
    if let Some(v) = arg_value(args, "--toolkit-root") {
        return PathBuf::from(v);
    }
    if let Ok(v) = env::var("AGENT_LOOP_TOOLKIT") {
        return PathBuf::from(v);
    }
    let mut cur = cwd();
    loop {
        if cur.join("template").join("loop").is_dir() {
            return cur;
        }
        if !cur.pop() {
            break;
        }
    }
    cwd()
}

#[cfg(windows)]
fn console_utf8() -> Option<u32> {
    use windows_sys::Win32::System::Console::{GetConsoleOutputCP, SetConsoleOutputCP};
    let old = unsafe { GetConsoleOutputCP() };
    if old != 65001 {
        unsafe { SetConsoleOutputCP(65001) };
    }
    Some(old)
}

#[cfg(windows)]
fn restore_console(cp: Option<u32>) {
    use windows_sys::Win32::System::Console::SetConsoleOutputCP;
    if let Some(cp) = cp {
        if cp != 0 && cp != 65001 {
            unsafe { SetConsoleOutputCP(cp) };
        }
    }
}

#[cfg(not(windows))]
fn console_utf8() -> Option<u32> {
    None
}

#[cfg(not(windows))]
fn restore_console(_: Option<u32>) {}

fn main() {
    let console_cp = console_utf8();
    let args: Vec<String> = env::args().skip(1).collect();
    let Some(command) = args.first() else {
        usage();
        return;
    };
    let base = cwd();
    let project = arg_value(&args, "--project-dir")
        .or_else(|| arg_value(&args, "--target"))
        .map(|p| resolve_project_path(&p, &base))
        .unwrap_or_else(|| base.clone());
    let code = match command.as_str() {
        "install" => {
            let Some(target) = arg_value(&args, "--target") else {
                println!("FEHLER: install erfordert --target <projekt>");
                usage();
                restore_console(console_cp);
                std::process::exit(2);
            };
            let project = resolve_project_path(&target, &base);
            let agent = arg_value(&args, "--agent").unwrap_or_default();
            install(&project, &agent, &toolkit_root(&args))
        }
        "run" => {
            let agent = arg_value(&args, "--agent").unwrap_or_default();
            let max_iter = arg_value(&args, "--max-iterations")
                .and_then(|v| v.parse().ok())
                .unwrap_or(0);
            run_loop(
                &project,
                &agent,
                max_iter,
                args.iter().any(|a| a == "--manual"),
            )
        }
        "report" => {
            let iteration = arg_value(&args, "--iteration")
                .and_then(|v| v.parse().ok())
                .unwrap_or(0);
            let task = arg_value(&args, "--task").unwrap_or_default();
            let versuch = arg_value(&args, "--versuch")
                .and_then(|v| v.parse().ok())
                .unwrap_or(0);
            let phase = arg_value(&args, "--phase").unwrap_or_default();
            match generate_report(
                &project,
                iteration,
                &task,
                versuch,
                &phase,
                args.iter().any(|a| a == "--lauf-aktiv"),
            ) {
                Ok(Some(note)) => {
                    println!("{note}");
                    0
                }
                Ok(None) => 0,
                Err(e) => {
                    println!("Report konnte nicht erzeugt werden: {e}");
                    1
                }
            }
        }
        "selftest" => {
            if agent_loop_rs::core::quote_process_argument("D:\\") != "\"D:\\\\\"" {
                println!("FAIL Argumentquoting Laufwerksstamm");
                std::process::exit(1)
            }
            if agent_loop_rs::core::quote_process_argument("C:\\foo bar") != "\"C:\\foo bar\"" {
                println!("FAIL Argumentquoting Leerzeichen");
                std::process::exit(1)
            }
            let bom_probe =
                env::temp_dir().join(format!("agent-loop-bom-selftest-{}", std::process::id()));
            let _ = std::fs::write(&bom_probe, [0xef, 0xbb, 0xbf, b'T', b'e', b's', b't']);
            let bom_text = agent_loop_rs::core::read_utf8(&bom_probe);
            let _ = std::fs::remove_file(&bom_probe);
            if bom_text != "Test" {
                println!("FAIL UTF-8-BOM wird nicht wie .NET ReadAllText entfernt");
                std::process::exit(1)
            }
            let probe =
                env::temp_dir().join(format!("agent-loop-rename-selftest-{}", std::process::id()));
            let _ = std::fs::remove_dir_all(&probe);
            if std::fs::create_dir_all(&probe).is_err() {
                println!("FAIL Selftest-Verzeichnis");
                std::process::exit(1)
            }
            let git_probe = |args: &[&str]| {
                std::process::Command::new("git")
                    .env_remove("GIT_DIR")
                    .env_remove("GIT_WORK_TREE")
                    .env_remove("GIT_INDEX_FILE")
                    .args(args)
                    .current_dir(&probe)
                    .output()
                    .map(|out| out.status.success())
                    .unwrap_or(false)
            };
            let _ = agent_loop_rs::core::write_utf8(&probe.join("ürsprünglich.txt"), "x");
            let setup_ok = git_probe(&["init", "-q"])
                && git_probe(&["add", "-A"])
                && git_probe(&[
                    "-c",
                    "user.email=selftest@loop",
                    "-c",
                    "user.name=selftest",
                    "commit",
                    "-qm",
                    "init",
                ])
                && std::fs::rename(probe.join("ürsprünglich.txt"), probe.join("zielö.txt")).is_ok()
                && git_probe(&["add", "-A"]);
            if !setup_ok {
                println!("FAIL Git-Rename-Selftest konnte nicht vorbereitet werden");
                std::process::exit(1)
            }
            let (git_ok, foreign) = agent_loop_rs::core::foreign_dirty_files(&probe);
            let _ = std::fs::remove_dir_all(&probe);
            if !git_ok || foreign.len() != 1 || !foreign[0].ends_with("zielö.txt") {
                println!("FAIL Git-Umbenennung mit Umlauten: {foreign:?}");
                std::process::exit(1)
            }
            println!("OK: Rust-Core, UTF-8-BOM, Git-Umlaute und Argumentquoting korrekt");
            0
        }
        _ => {
            usage();
            2
        }
    };
    restore_console(console_cp);
    std::process::exit(code);
}
