use agent_loop_rs::core::{
    controlled_process_path, decode_console_bytes, get_loop_snapshot, get_recommendations,
    quote_process_argument, read_utf8, repair_safe_loop_state, resolve_project_path,
    set_loop_enabled, start_logged_process, update_health_memory, write_utf8, LoopSnapshot,
};
use agent_loop_rs::installer::install;
use agent_loop_rs::report::generate_report;
use chrono::Local;
use eframe::egui::{
    self, Align, Color32, CornerRadius, FontId, Frame, Layout, Margin, Pos2, Rect, RichText, Sense,
    Stroke, Vec2,
};
use std::collections::HashMap;
use std::env;
use std::fs::{self, OpenOptions};
use std::io::{Read, Seek, SeekFrom};
use std::path::{Path, PathBuf};
use std::process::Command;
use std::time::{Duration, Instant};
use sysinfo::{Pid, ProcessRefreshKind, ProcessesToUpdate, System};

fn rgb(hex: u32) -> Color32 {
    Color32::from_rgb(
        ((hex >> 16) & 255) as u8,
        ((hex >> 8) & 255) as u8,
        (hex & 255) as u8,
    )
}
fn invert(color: Color32) -> Color32 {
    Color32::from_rgb(255 - color.r(), 255 - color.g(), 255 - color.b())
}

#[derive(Clone, Copy)]
struct Palette {
    bg: Color32,
    ink: Color32,
    muted: Color32,
    card: Color32,
    stroke: Color32,
    rail: Color32,
    rail_stroke: Color32,
    rail_text: Color32,
    rail_icon: Color32,
    subtle: Color32,
    terminal_bg: Color32,
    terminal_panel: Color32,
    terminal_text: Color32,
}
impl Palette {
    fn light() -> Self {
        Self {
            bg: rgb(0xFFFFFF),
            ink: rgb(0x1C1C1C),
            muted: rgb(0x737373),
            card: rgb(0xFFFFFF),
            stroke: rgb(0xD0D0D0),
            rail: rgb(0x171717),
            rail_stroke: rgb(0x2B2B2B),
            rail_text: rgb(0xE8E8E8),
            rail_icon: rgb(0xD9D9D9),
            subtle: rgb(0xF5F5F5),
            terminal_bg: rgb(0x171717),
            terminal_panel: rgb(0x101010),
            terminal_text: rgb(0xFFFFFF),
        }
    }
    fn dark() -> Self {
        let l = Self::light();
        Self {
            bg: invert(l.bg),
            ink: invert(l.ink),
            muted: invert(l.muted),
            card: invert(l.card),
            stroke: invert(l.stroke),
            rail: invert(l.rail),
            rail_stroke: invert(l.rail_stroke),
            rail_text: invert(l.rail_text),
            rail_icon: invert(l.rail_icon),
            subtle: invert(l.subtle),
            terminal_bg: invert(l.terminal_bg),
            terminal_panel: invert(l.terminal_panel),
            terminal_text: invert(l.terminal_text),
        }
    }
}

#[derive(Clone, Copy, PartialEq)]
enum Theme {
    Light,
    Dark,
}
impl Theme {
    fn palette(self) -> Palette {
        match self {
            Theme::Light => Palette::light(),
            Theme::Dark => Palette::dark(),
        }
    }
    fn label(self) -> &'static str {
        match self {
            Theme::Light => "Dunkel",
            Theme::Dark => "Hell",
        }
    }
}

#[derive(Clone, Copy)]
enum IconKind {
    Brand,
    Power,
    Play,
    Stop,
    Shield,
    Report,
    Folder,
    Tune,
    Terminal,
    Install,
    Theme,
    Spark,
}

fn line(painter: &egui::Painter, points: &[Pos2], stroke: Stroke) {
    painter.add(egui::Shape::line(points.to_vec(), stroke));
}
fn draw_icon(painter: &egui::Painter, rect: Rect, kind: IconKind, color: Color32, width: f32) {
    let c = rect.center();
    let s = rect.width().min(rect.height()) / 24.0;
    let p = |x: f32, y: f32| Pos2::new(c.x + (x - 12.0) * s, c.y + (y - 12.0) * s);
    let st = Stroke::new(width * s.max(0.8), color);
    match kind {
        IconKind::Brand => {
            let outer = [
                p(12.0, 2.8),
                p(20.0, 7.4),
                p(20.0, 16.6),
                p(12.0, 21.2),
                p(4.0, 16.6),
                p(4.0, 7.4),
                p(12.0, 2.8),
            ];
            line(painter, &outer, st);
            let inner = [
                p(12.0, 7.5),
                p(16.2, 9.9),
                p(16.2, 14.7),
                p(12.0, 17.1),
                p(7.8, 14.7),
                p(7.8, 9.9),
                p(12.0, 7.5),
            ];
            line(painter, &inner, st);
        }
        IconKind::Power => {
            line(painter, &[p(12.0, 4.0), p(12.0, 11.0)], st);
            painter.circle_stroke(c, 6.0 * s, st);
        }
        IconKind::Play => {
            painter.add(egui::Shape::convex_polygon(
                vec![p(9.0, 6.0), p(17.0, 12.0), p(9.0, 18.0)],
                Color32::TRANSPARENT,
                st,
            ));
        }
        IconKind::Stop => {
            painter.rect_stroke(
                Rect::from_center_size(c, Vec2::splat(12.0 * s)),
                0.0,
                st,
                egui::StrokeKind::Inside,
            );
        }
        IconKind::Shield => {
            line(
                painter,
                &[
                    p(12.0, 3.0),
                    p(19.0, 6.0),
                    p(19.0, 11.0),
                    p(12.0, 21.0),
                    p(5.0, 11.0),
                    p(5.0, 6.0),
                    p(12.0, 3.0),
                ],
                st,
            );
            line(painter, &[p(9.0, 12.0), p(11.0, 14.0), p(15.0, 9.0)], st);
        }
        IconKind::Report => {
            line(painter, &[p(4.0, 19.0), p(20.0, 19.0)], st);
            for (x, y) in [(6.0, 12.0), (10.0, 8.0), (14.0, 10.0), (18.0, 5.0)] {
                line(painter, &[p(x, 16.0), p(x, y)], st);
            }
        }
        IconKind::Folder => line(
            painter,
            &[
                p(4.0, 7.0),
                p(10.0, 7.0),
                p(12.0, 9.0),
                p(20.0, 9.0),
                p(20.0, 18.0),
                p(4.0, 18.0),
                p(4.0, 7.0),
            ],
            st,
        ),
        IconKind::Tune => {
            line(painter, &[p(4.0, 8.0), p(20.0, 8.0)], st);
            line(painter, &[p(8.0, 5.0), p(8.0, 11.0)], st);
            line(painter, &[p(4.0, 16.0), p(20.0, 16.0)], st);
            line(painter, &[p(16.0, 13.0), p(16.0, 19.0)], st);
        }
        IconKind::Terminal => {
            let _ = painter.rect_stroke(
                Rect::from_center_size(c, Vec2::splat(14.0 * s)),
                0.0,
                st,
                egui::StrokeKind::Inside,
            );
            line(painter, &[p(8.0, 9.0), p(11.0, 12.0), p(8.0, 15.0)], st);
            line(painter, &[p(13.0, 15.0), p(17.0, 15.0)], st);
        }
        IconKind::Install => {
            line(painter, &[p(12.0, 4.0), p(12.0, 14.0)], st);
            line(painter, &[p(8.0, 10.0), p(12.0, 14.0), p(16.0, 10.0)], st);
            line(painter, &[p(5.0, 18.0), p(19.0, 18.0)], st);
        }
        IconKind::Theme => {
            painter.circle_stroke(c, 8.0 * s, st);
            line(painter, &[p(12.0, 6.0), p(12.0, 18.0)], st);
        }
        IconKind::Spark => line(
            painter,
            &[
                p(12.0, 3.0),
                p(14.0, 9.0),
                p(20.0, 11.0),
                p(14.0, 13.0),
                p(12.0, 19.0),
                p(10.0, 13.0),
                p(4.0, 11.0),
                p(10.0, 9.0),
                p(12.0, 3.0),
            ],
            st,
        ),
    }
}

struct ControlledProcess {
    pid: u32,
    pid_path: PathBuf,
}

struct ControlCenterApp {
    project_path: String,
    theme: Theme,
    auto_optimize: bool,
    last_snapshot: Option<LoopSnapshot>,
    recommendations: Vec<agent_loop_rs::core::Recommendation>,
    frequency: HashMap<String, usize>,
    runner: Option<ControlledProcess>,
    gates: Option<ControlledProcess>,
    log_offsets: HashMap<String, u64>,
    log_text: String,
    last_refresh: String,
    last_update: Instant,
    toolkit_root: PathBuf,
}

fn theme_path() -> PathBuf {
    env::temp_dir().join("agent-loop-control-center-theme.txt")
}

fn arg_value(args: &[String], name: &str) -> Option<String> {
    args.iter()
        .position(|a| a == name)
        .and_then(|i| args.get(i + 1))
        .cloned()
}

fn process_commandline(pid: u32) -> Option<String> {
    let pid = Pid::from_u32(pid);
    let Ok(mut system) = System::new() else {
        return None;
    };
    system.refresh_processes_specifics(
        ProcessesToUpdate::Some(&[pid]),
        true,
        ProcessRefreshKind::everything(),
    );
    system.process(pid).map(|p| {
        p.cmd()
            .iter()
            .map(|s| s.to_string_lossy())
            .collect::<Vec<_>>()
            .join(" ")
    })
}

fn process_running(pid: u32) -> bool {
    process_commandline(pid).is_some()
}

fn current_exe_dir() -> PathBuf {
    env::current_exe()
        .ok()
        .and_then(|p| p.parent().map(Path::to_path_buf))
        .unwrap_or_else(|| PathBuf::from("."))
}

fn cli_path() -> PathBuf {
    let sibling = current_exe_dir().join(if cfg!(windows) {
        "agent-loop.exe"
    } else {
        "agent-loop"
    });
    if sibling.is_file() {
        sibling
    } else {
        PathBuf::from("agent-loop")
    }
}

impl ControlCenterApp {
    fn new(project_dir: String, theme: Theme) -> Self {
        let mut toolkit = env::current_dir().unwrap_or_else(|_| PathBuf::from("."));
        loop {
            if toolkit.join("template").join("loop").is_dir() {
                break;
            }
            if !toolkit.pop() {
                break;
            }
        }
        let demo = toolkit.join("demo-run");
        let project = if !project_dir.is_empty() {
            project_dir
        } else if demo.join("loop").is_dir() {
            demo.to_string_lossy().to_string()
        } else {
            env::current_dir()
                .unwrap_or_else(|_| PathBuf::from("."))
                .to_string_lossy()
                .to_string()
        };
        let mut app = Self {
            project_path: project,
            theme,
            auto_optimize: true,
            last_snapshot: None,
            recommendations: vec![],
            frequency: HashMap::new(),
            runner: None,
            gates: None,
            log_offsets: HashMap::new(),
            log_text: String::new(),
            last_refresh: String::new(),
            last_update: Instant::now() - Duration::from_secs(10),
            toolkit_root: toolkit,
        };
        app.append_log("Control Center bereit. Native Rust-UI ohne PowerShell-Host.");
        app.update_dashboard();
        app
    }

    fn append_log(&mut self, message: &str) {
        self.log_text.push_str(&format!(
            "[{}] {}\n",
            Local::now().format("%H:%M:%S"),
            message
        ));
        const MAX: usize = 120_000;
        if self.log_text.len() > MAX {
            let mut cut = self.log_text.len() - MAX;
            while !self.log_text.is_char_boundary(cut) {
                cut += 1;
            }
            self.log_text = self.log_text.split_off(cut);
        }
    }

    fn current_project_path(&self) -> PathBuf {
        let base = env::current_dir().unwrap_or_else(|_| PathBuf::from("."));
        resolve_project_path(self.project_path.trim(), &base)
    }

    fn restore_process(&mut self, snapshot: &LoopSnapshot, prefix: &str, expected_fragment: &str) {
        let pid_path = controlled_process_path(snapshot, prefix);
        if !pid_path.is_file() {
            return;
        }
        let Ok(pid) = read_utf8(&pid_path).trim().parse::<u32>() else {
            let _ = fs::remove_file(pid_path);
            return;
        };
        let Some(cmd) = process_commandline(pid) else {
            let _ = fs::remove_file(pid_path);
            return;
        };
        let matches_runner = prefix == "runner" && cmd.contains("run-loop.ps1");
        if !cmd.contains(expected_fragment) && !matches_runner {
            let _ = fs::remove_file(pid_path);
            return;
        }
        let target = if prefix == "runner" {
            &mut self.runner
        } else {
            &mut self.gates
        };
        if target.is_none() {
            *target = Some(ControlledProcess { pid, pid_path });
            self.append_log(&format!(
                "Laufenden {} übernommen (PID {pid}).",
                if prefix == "runner" {
                    "Runner"
                } else {
                    "Gates-Prozess"
                }
            ));
        }
    }

    fn update_process_state(&mut self) {
        for prefix in ["runner", "gates"] {
            let process = if prefix == "runner" {
                &mut self.runner
            } else {
                &mut self.gates
            };
            if let Some(cp) = process.take() {
                if !process_running(cp.pid) {
                    self.append_log(&format!(
                        "{} beendet.",
                        if prefix == "runner" {
                            "Runner"
                        } else {
                            "Gates"
                        }
                    ));
                    let _ = fs::remove_file(cp.pid_path);
                } else {
                    *process = Some(cp);
                }
            }
        }
    }

    fn update_dashboard(&mut self) {
        let project = self.current_project_path();
        let snapshot = get_loop_snapshot(&project);
        self.restore_process(&snapshot, "runner", "agent-loop");
        self.restore_process(&snapshot, "gates", "gates.ps1");
        self.update_process_state();
        let mut recommendations = get_recommendations(&snapshot);
        self.frequency = update_health_memory(&snapshot, &recommendations);
        for item in &mut recommendations {
            item.score = item.severity * 1000 + *self.frequency.get(&item.key).unwrap_or(&0) as i32;
        }
        recommendations.sort_by_key(|item| std::cmp::Reverse(item.score));
        self.recommendations = recommendations;
        self.last_snapshot = Some(snapshot.clone());
        self.last_refresh = format!("aktualisiert {}", Local::now().format("%H:%M:%S"));
        for log in [
            Path::new(&snapshot.state_dir).join("control-center-runner.out.log"),
            Path::new(&snapshot.state_dir).join("control-center-runner.err.log"),
            Path::new(&snapshot.state_dir).join("control-center-gates.out.log"),
            Path::new(&snapshot.state_dir).join("control-center-gates.err.log"),
        ] {
            self.append_new_log_content(&log);
        }
        self.last_update = Instant::now();
    }

    fn append_new_log_content(&mut self, path: &Path) {
        if !path.is_file() {
            return;
        }
        let key = path.to_string_lossy().to_string();
        let Ok(meta) = fs::metadata(path) else { return };
        let length = meta.len();
        let mut offset = *self.log_offsets.get(&key).unwrap_or(&0);
        if length < offset {
            offset = 0
        }
        if length == offset {
            return;
        }
        let Ok(mut file) = OpenOptions::new().read(true).open(path) else {
            return;
        };
        let _ = file.seek(SeekFrom::Start(offset));
        let mut bytes = Vec::new();
        if file.read_to_end(&mut bytes).is_err() {
            return;
        }
        self.log_offsets.insert(key, length);
        let chunk = decode_console_bytes(&bytes);
        for line in chunk.lines().filter(|l| !l.trim().is_empty()) {
            self.append_log(&format!("  {}", line.trim_end()));
        }
    }

    fn set_loop(&mut self, enabled: bool) {
        if let Some(snapshot) = &self.last_snapshot {
            if !snapshot.installed {
                self.append_log("Kein installiertes Loop-Verzeichnis gefunden.");
                return;
            }
            match set_loop_enabled(snapshot, enabled) {
                Ok(_) => self.append_log(if enabled {
                    "Loop eingeschaltet."
                } else {
                    "Loop ausgeschaltet."
                }),
                Err(e) => self.append_log(&format!("Loop-Schalter fehlgeschlagen: {e}")),
            }
            self.update_dashboard();
        }
    }

    fn start_runner(&mut self) {
        let Some(snapshot) = self.last_snapshot.clone() else {
            return;
        };
        if !snapshot.installed {
            self.append_log("Start abgebrochen: Agent Loop ist nicht installiert.");
            return;
        }
        if !snapshot.enabled {
            self.append_log("Start abgebrochen: Loop ist aus. Erst einschalten.");
            return;
        }
        if self.runner.is_some() {
            self.append_log("Runner läuft bereits.");
            return;
        }
        let cli = cli_path();
        let args = format!(
            "run --project-dir {}",
            quote_process_argument(&snapshot.project_path)
        );
        match start_logged_process(
            &cli.to_string_lossy(),
            &args,
            Path::new(&snapshot.project_path),
            "runner",
        ) {
            Ok(child) => {
                let pid = child.id();
                self.runner = Some(ControlledProcess {
                    pid,
                    pid_path: controlled_process_path(&snapshot, "runner"),
                });
                self.append_log(&format!("Autonomer Rust-Lauf gestartet (PID {pid})."));
            }
            Err(e) => self.append_log(&format!("Runner konnte nicht gestartet werden: {e}")),
        }
        self.update_dashboard();
    }

    fn stop_runner(&mut self) {
        let Some(cp) = self.runner.take() else {
            self.append_log("Kein Runner aktiv.");
            return;
        };
        let _ = Command::new("cmd")
            .args(["/c", &format!("taskkill /T /F /PID {} >nul 2>&1", cp.pid)])
            .status();
        self.append_log("Runner-Prozessbaum gestoppt.");
        let _ = fs::remove_file(cp.pid_path);
        self.update_dashboard();
    }

    fn start_gates(&mut self) {
        let Some(snapshot) = self.last_snapshot.clone() else {
            return;
        };
        if !snapshot.installed {
            self.append_log("Gates nicht gefunden.");
            return;
        }
        if self.gates.is_some() {
            self.append_log("Gates laufen bereits.");
            return;
        }
        let gates = Path::new(&snapshot.loop_dir).join("gates.ps1");
        let args = format!(
            "-NoProfile -ExecutionPolicy Bypass -File {}",
            quote_process_argument(&gates.to_string_lossy())
        );
        match start_logged_process(
            "powershell",
            &args,
            Path::new(&snapshot.project_path),
            "gates",
        ) {
            Ok(child) => {
                self.gates = Some(ControlledProcess {
                    pid: child.id(),
                    pid_path: controlled_process_path(&snapshot, "gates"),
                });
                self.append_log("Quality Gates gestartet.");
            }
            Err(e) => self.append_log(&format!("Gates konnten nicht gestartet werden: {e}")),
        }
        self.update_dashboard();
    }

    fn report(&mut self) {
        if let Some(snapshot) = self.last_snapshot.clone() {
            if !snapshot.installed {
                self.append_log("Report nicht möglich: loop/ fehlt.");
                return;
            }
            match generate_report(Path::new(&snapshot.project_path), 0, "", 0, "", false) {
                Ok(_) => self.append_log("Report erzeugt."),
                Err(e) => self.append_log(&format!("Report fehlgeschlagen: {e}")),
            }
            self.update_dashboard();
        }
    }

    fn open_report(&mut self) {
        if let Some(snapshot) = &self.last_snapshot {
            if Path::new(&snapshot.report_path).is_file() {
                let _ = Command::new("rundll32.exe")
                    .args(["url.dll,FileProtocolHandler", &snapshot.report_path])
                    .spawn();
                self.append_log("Report geöffnet.");
            } else {
                self.append_log("Noch kein report.html vorhanden — erst erzeugen.")
            }
        }
    }

    fn open_config(&mut self) {
        if let Some(snapshot) = &self.last_snapshot {
            let config = Path::new(&snapshot.loop_dir).join("loop.config.json");
            if config.is_file() {
                let _ = Command::new("notepad.exe").arg(config).spawn();
                self.append_log("Konfiguration in Notepad geöffnet.");
            } else {
                self.append_log("loop.config.json fehlt.")
            }
        }
    }

    fn install_project(&mut self) {
        let project = self.current_project_path();
        if project.join("loop").exists() {
            self.append_log("Installation übersprungen: loop/ existiert bereits.");
            return;
        }
        self.append_log(&format!(
            "Rust-Installation gestartet: {}",
            project.display()
        ));
        let code = install(&project, "claude-code", &self.toolkit_root);
        if code == 0 {
            self.append_log("Installation abgeschlossen. Gates befüllen, Tasks schreiben, committen — dann einschalten.");
        } else {
            self.append_log(&format!("Installation fehlgeschlagen (Exit {code})."))
        }
        self.update_dashboard();
    }

    fn optimize(&mut self) {
        if let Some(snapshot) = &self.last_snapshot {
            let repairs = repair_safe_loop_state(snapshot);
            if repairs.is_empty() {
                self.append_log("Selbstoptimierung: keine sicheren Reparaturen nötig; Empfehlungen wurden neu priorisiert.")
            } else {
                for r in repairs {
                    self.append_log(&format!("Repariert: {r}"))
                }
            }
            self.update_dashboard();
        }
    }
}

fn nav_button(
    ui: &mut egui::Ui,
    palette: Palette,
    icon: IconKind,
    label: &str,
    primary: bool,
) -> bool {
    let desired = Vec2::new(ui.available_width().max(80.0), 58.0);
    let (rect, response) = ui.allocate_exact_size(desired, Sense::click());
    let hover = response.hovered();
    let fill = if primary {
        palette.rail_text
    } else if hover {
        palette.rail_stroke
    } else {
        Color32::TRANSPARENT
    };
    ui.painter()
        .rect_filled(rect.shrink(2.0), CornerRadius::same(10), fill);
    let icon_rect =
        Rect::from_center_size(rect.center_top() + Vec2::new(0.0, 19.0), Vec2::splat(22.0));
    let icon_color = if primary {
        palette.rail
    } else {
        palette.rail_icon
    };
    draw_icon(ui.painter(), icon_rect, icon, icon_color, 1.8);
    let text_color = if primary {
        palette.rail
    } else {
        palette.rail_text
    };
    ui.painter().text(
        rect.center_bottom() + Vec2::new(0.0, -9.0),
        egui::Align2::CENTER_BOTTOM,
        label,
        FontId::proportional(10.0),
        text_color,
    );
    response.clicked()
}

fn card(ui: &mut egui::Ui, palette: Palette, add: impl FnOnce(&mut egui::Ui)) {
    Frame::new()
        .fill(palette.card)
        .stroke(Stroke::new(1.0, palette.stroke))
        .corner_radius(CornerRadius::same(16))
        .inner_margin(Margin::same(18))
        .outer_margin(Margin::same(6))
        .show(ui, |ui| add(ui));
}

fn icon_button(ui: &mut egui::Ui, palette: Palette, icon: IconKind, label: &str) -> bool {
    let (rect, response) = ui.allocate_exact_size(Vec2::new(106.0, 42.0), Sense::click());
    let fill = if response.hovered() {
        palette.subtle
    } else {
        palette.card
    };
    ui.painter().rect_filled(rect, CornerRadius::same(10), fill);
    ui.painter().rect_stroke(
        rect,
        CornerRadius::same(10),
        Stroke::new(1.0, palette.stroke),
        egui::StrokeKind::Inside,
    );
    let icon_rect = Rect::from_center_size(
        Pos2::new(rect.min.x + 21.0, rect.center().y),
        Vec2::new(17.0, 17.0),
    );
    draw_icon(ui.painter(), icon_rect, icon, palette.ink, 1.8);
    ui.painter().text(
        Pos2::new(rect.min.x + 39.0, rect.center().y),
        egui::Align2::LEFT_CENTER,
        label,
        FontId::proportional(13.0),
        palette.ink,
    );
    response.clicked()
}

fn state_panel(ui: &mut egui::Ui, palette: Palette, title: &str, detail: &str, accent: Color32) {
    Frame::new()
        .fill(palette.subtle)
        .corner_radius(CornerRadius::same(8))
        .inner_margin(Margin::symmetric(10, 7))
        .show(ui, |ui| {
            ui.horizontal(|ui| {
                ui.painter().rect_filled(
                    Rect::from_min_size(ui.cursor().min, Vec2::new(2.0, 28.0)),
                    0.0,
                    accent,
                );
                ui.add_space(7.0);
                ui.vertical(|ui| {
                    ui.label(RichText::new(title).color(palette.ink).strong().size(13.0));
                    if !detail.trim().is_empty() {
                        ui.label(RichText::new(detail).color(palette.muted).size(11.5));
                    }
                });
            });
        });
}

fn metric_card(
    ui: &mut egui::Ui,
    palette: Palette,
    title: &str,
    value: &str,
    detail: &str,
    color: Color32,
) {
    card(ui, palette, |ui| {
        ui.label(
            RichText::new(title)
                .color(palette.muted)
                .size(12.0)
                .strong(),
        );
        ui.label(RichText::new(value).color(color).size(24.0).strong());
        ui.label(RichText::new(detail).color(palette.muted).size(12.0));
    });
}

impl eframe::App for ControlCenterApp {
    fn ui(&mut self, ui: &mut egui::Ui, _frame: &mut eframe::Frame) {
        let ctx = ui.ctx().clone();
        if self.last_update.elapsed() >= Duration::from_secs(4) {
            if self.auto_optimize {
                if let Some(snapshot) = &self.last_snapshot {
                    if snapshot.enabled {
                        let _ = repair_safe_loop_state(snapshot);
                    }
                }
            }
            self.update_dashboard();
        }
        ctx.request_repaint_after(Duration::from_millis(4000));
        let palette = self.theme.palette();
        let mut visuals = if self.theme == Theme::Dark {
            egui::Visuals::dark()
        } else {
            egui::Visuals::light()
        };
        visuals.panel_fill = palette.bg;
        visuals.window_fill = palette.card;
        visuals.extreme_bg_color = palette.subtle;
        visuals.override_text_color = Some(palette.ink);
        visuals.widgets.noninteractive.fg_stroke.color = palette.ink;
        visuals.widgets.inactive.fg_stroke.color = palette.ink;
        visuals.widgets.active.fg_stroke.color = palette.ink;
        visuals.selection.bg_fill = palette.ink;
        ctx.set_visuals(visuals);

        egui::panel::Panel::left("rail")
            .exact_size(126.0)
            .resizable(false)
            .frame(
                Frame::new()
                    .fill(palette.rail)
                    .inner_margin(Margin::same(12)),
            )
            .show(ui, |ui| {
                ui.vertical_centered(|ui| {
                    let brand_rect = Rect::from_center_size(
                        ui.cursor().center_top() + Vec2::new(0.0, 28.0),
                        Vec2::splat(46.0),
                    );
                    ui.allocate_rect(brand_rect, Sense::hover());
                    ui.painter()
                        .rect_filled(brand_rect, CornerRadius::same(15), palette.rail_text);
                    draw_icon(
                        ui.painter(),
                        brand_rect.shrink(8.0),
                        IconKind::Brand,
                        palette.rail,
                        2.5,
                    );
                    ui.add_space(52.0);
                    ui.label(
                        RichText::new("Agent Loop")
                            .color(palette.rail_text)
                            .strong()
                            .size(13.0),
                    );
                    ui.label(
                        RichText::new("STUDIO")
                            .color(palette.rail_icon)
                            .size(8.0)
                            .strong(),
                    );
                    ui.add_space(20.0);
                    ui.label(
                        RichText::new("STEUERUNG")
                            .color(palette.muted)
                            .size(8.0)
                            .strong(),
                    );
                    let enabled = self
                        .last_snapshot
                        .as_ref()
                        .map(|s| s.enabled)
                        .unwrap_or(false);
                    if nav_button(
                        ui,
                        palette,
                        IconKind::Power,
                        if enabled { "Loop aus" } else { "Loop ein" },
                        false,
                    ) {
                        self.set_loop(!enabled);
                    }
                    if nav_button(ui, palette, IconKind::Play, "Start", true) {
                        self.start_runner();
                    }
                    if nav_button(ui, palette, IconKind::Stop, "Stop", false) {
                        self.stop_runner();
                    }
                    if nav_button(ui, palette, IconKind::Shield, "Gates", false) {
                        self.start_gates();
                    }
                    if nav_button(ui, palette, IconKind::Report, "Report", false) {
                        self.report();
                    }
                    if nav_button(ui, palette, IconKind::Spark, "Optim.", false) {
                        self.optimize();
                    }
                    if nav_button(ui, palette, IconKind::Install, "Install", false) {
                        self.install_project();
                    }
                    if nav_button(ui, palette, IconKind::Theme, self.theme.label(), false) {
                        self.theme = if self.theme == Theme::Dark {
                            Theme::Light
                        } else {
                            Theme::Dark
                        };
                        let value = if self.theme == Theme::Dark {
                            "dark"
                        } else {
                            "light"
                        };
                        let _ = write_utf8(&theme_path(), value);
                    }
                    ui.add_space(ui.available_height().max(0.0));
                    Frame::new()
                        .fill(palette.rail_stroke)
                        .corner_radius(CornerRadius::same(14))
                        .inner_margin(Margin::same(8))
                        .show(ui, |ui| {
                            ui.vertical_centered(|ui| {
                                ui.checkbox(&mut self.auto_optimize, "");
                                ui.label(
                                    RichText::new("Autopilot · sichere Reparaturen")
                                        .color(palette.rail_icon)
                                        .size(9.0),
                                );
                            });
                        });
                });
            });

        egui::CentralPanel::default().frame(Frame::new().fill(palette.bg).inner_margin(Margin::same(10))).show(ui, |ui| {
            egui::ScrollArea::vertical().show(ui, |ui| {
                card(ui, palette, |ui| {
                    ui.horizontal(|ui| {
                        ui.vertical(|ui| {
                            ui.label(RichText::new("AGENT LOOP CONTROL STUDIO").color(palette.ink).size(11.0).strong());
                            ui.label(RichText::new("Loop Operations").size(27.0).strong());
                            ui.label(RichText::new("Datei-Protokoll, Gates und Verifier in einer reduzierten Rust-Operations-Ansicht.").color(palette.muted).size(14.0));
                        });
                        ui.with_layout(Layout::right_to_left(Align::Center), |ui| {
                            Frame::new().fill(palette.card).stroke(Stroke::new(1.0,palette.stroke)).corner_radius(CornerRadius::same(14)).inner_margin(Margin::symmetric(14,10)).show(ui, |ui| {
                                ui.horizontal(|ui| {
                                    let running = self.runner.is_some() || self.gates.is_some();
                                    ui.painter().circle(ui.cursor().center() + Vec2::new(6.0,0.0), 6.0, if running { palette.ink } else { palette.muted }, Stroke::NONE);
                                    ui.add_space(15.0);
                                    ui.label(RichText::new("live").color(palette.muted).size(12.0));
                                });
                            });
                            let brand_rect = Rect::from_center_size(ui.cursor().center(), Vec2::new(150.0,100.0));
                            draw_icon(ui.painter(), brand_rect, IconKind::Brand, palette.ink.gamma_multiply(0.08), 6.0);
                        });
                    });
                });

                card(ui, palette, |ui| {
                    ui.horizontal_wrapped(|ui| {
                        let action_width = 3.0 * 106.0 + 4.0 * ui.spacing().item_spacing.x;
                        let edit_width = (ui.available_width() - action_width).max(180.0);
                        let edit = egui::TextEdit::singleline(&mut self.project_path).desired_width(edit_width);
                        let response = ui.add(edit);
                        if response.lost_focus() { self.update_dashboard(); }
                        if icon_button(ui, palette, IconKind::Folder, "Projekt") {
                            if let Some(folder) = rfd::FileDialog::new().set_title("Projekt mit installiertem Agent Loop auswählen").pick_folder() {
                                self.project_path = folder.to_string_lossy().to_string();
                                self.append_log(&format!("Projekt gewechselt: {}", self.project_path));
                                self.update_dashboard();
                            }
                        }
                        if icon_button(ui, palette, IconKind::Tune, "Config") { self.open_config(); }
                        if icon_button(ui, palette, IconKind::Report, "Report") { self.open_report(); }
                    });
                });

                let snapshot = self.last_snapshot.clone();
                ui.columns(4, |cols| {
                    let (status, runner_state) = if let Some(s) = &snapshot {
                        let status = if !s.installed { "Nicht installiert" } else if s.enabled { "Loop aktiv" } else { "Loop aus" };
                        let run = if let Some(r) = &self.runner { format!("Runner läuft (PID {})", r.pid) } else if self.gates.is_some() { "Gates laufen".into() } else { "kein Lauf aktiv".into() };
                        (status, run)
                    } else { ("Unbekannt", "kein Lauf aktiv".into()) };
                    metric_card(&mut cols[0], palette, "Status", status, &runner_state, palette.ink);
                    metric_card(&mut cols[1], palette, "Backlog", &snapshot.as_ref().map(|s| (s.open_count+s.in_progress_count).to_string()).unwrap_or_else(||"0".into()), "offene Tasks", palette.ink);
                    metric_card(&mut cols[2], palette, "Verifiziert", &snapshot.as_ref().map(|s| s.done_count.to_string()).unwrap_or_else(||"0".into()), "nach Gates + Verifier", palette.ink);
                    metric_card(&mut cols[3], palette, "Eskalationen", &snapshot.as_ref().map(|s| s.escalations.len().to_string()).unwrap_or_else(||"0".into()), "menschliche Entscheidung", palette.ink);
                });

                ui.columns(2, |cols| {
                    card(&mut cols[0], palette, |ui| {
                        ui.horizontal(|ui| {
                            ui.label(RichText::new("Task-Orchestrierung").size(19.0).strong());
                            ui.with_layout(Layout::right_to_left(Align::Center), |ui| {
                                if let Some(s) = &snapshot { ui.label(RichText::new(format!("Worker: {} · Verifier: {}", s.agent, s.verifier)).color(palette.muted)); }
                            });
                        });
                        if let Some(s) = &snapshot { ui.label(RichText::new(format!("Aktuell: {}", s.current_task)).color(palette.ink).strong()); }
                        if let Some(s) = &snapshot {
                            if !s.installed { state_panel(ui, palette, "Kein Loop gefunden", "Wähle ein Projekt mit installiertem loop/ oder installiere Agent Loop zuerst.", palette.muted); }
                            else if s.tasks.is_empty() { state_panel(ui, palette, "Backlog leer", "Trage Tasks in loop/tasks/todo.md ein.", palette.muted); }
                            else {
                                for task in s.tasks.iter().take(8) {
                                    let detail = format!("Status: {}{}", task.status, if task.critical { " · critical" } else { "" });
                                    state_panel(ui, palette, &format!("{} — {}", task.id, task.title), &detail, if task.status == "open" { palette.muted } else { palette.ink });
                                }
                            }
                        }
                    });
                    card(&mut cols[1], palette, |ui| {
                        ui.label(RichText::new("Autonome Optimierung").size(19.0).strong());
                        ui.label(RichText::new("Heuristiken aus Gates, Verifier, Git-Zustand und Lessons").color(palette.muted).size(12.0));
                        for item in self.recommendations.iter().take(5) {
                            let repeat = self.frequency.get(&item.key).copied().unwrap_or(0);
                            let detail = if repeat > 3 { format!(" · wiederkehrend ({repeat}×)") } else { String::new() };
                            state_panel(ui, palette, &item.text, &detail, palette.ink);
                        }
                        ui.separator();
                        ui.label(RichText::new("Eskalationen").size(16.0).strong());
                        if let Some(s) = &snapshot {
                            if s.escalations.is_empty() { state_panel(ui, palette, "Keine Eskalationen", "Der Loop bleibt autonom.", palette.ink); }
                            else { for esc in s.escalations.iter().rev().take(4) { state_panel(ui, palette, &format!("{} eskaliert", esc.id), &format!("{} · Quelle: {}", esc.date, esc.source), palette.ink); } }
                        }
                    });
                });

                Frame::new().fill(palette.terminal_bg).corner_radius(CornerRadius::same(16)).inner_margin(Margin::same(18)).outer_margin(Margin::same(6)).show(ui, |ui| {
                    ui.horizontal(|ui| {
                        let icon_rect = Rect::from_center_size(ui.cursor().center() + Vec2::new(9.0,7.0), Vec2::splat(20.0));
                        draw_icon(ui.painter(), icon_rect, IconKind::Terminal, palette.terminal_text, 1.8);
                        ui.add_space(24.0);
                        ui.label(RichText::new("Live Operations").color(palette.terminal_text).size(18.0).strong());
                        ui.with_layout(Layout::right_to_left(Align::Center), |ui| ui.label(RichText::new(&self.last_refresh).color(palette.muted).size(11.0)));
                    });
                    ui.add_space(8.0);
                    egui::ScrollArea::vertical().max_height(190.0).stick_to_bottom(true).show(ui, |ui| {
                        ui.label(RichText::new(&self.log_text).color(palette.terminal_text).monospace());
                    });
                });
            });
        });
    }
}

fn selftest() -> i32 {
    let sample = env::temp_dir().join("agent-loop-ui-selftest.md");
    let _ = write_utf8(
        &sample,
        "## T-001: Beispiel [status: open] [critical: no]\n\n**Ziel:** Test\n",
    );
    let parsed = agent_loop_rs::core::get_loop_tasks(&sample);
    let _ = fs::remove_file(&sample);
    if parsed.len() != 1 || parsed[0].id != "T-001" || parsed[0].status != "open" {
        println!("FAIL Parser");
        return 1;
    }
    if quote_process_argument("D:\\") != "\"D:\\\\\"" {
        println!("FAIL Argumentquoting Laufwerksstamm");
        return 1;
    }
    if quote_process_argument("C:\\foo bar") != "\"C:\\foo bar\"" {
        println!("FAIL Argumentquoting Leerzeichen");
        return 1;
    }
    println!("OK: Rust Control Center Parser, Theme-Logik und Argumentquoting");
    0
}

fn main() -> eframe::Result<()> {
    let args: Vec<String> = env::args().skip(1).collect();
    if args.iter().any(|a| a == "--selftest" || a == "-SelfTest") {
        std::process::exit(selftest())
    }
    let theme = arg_value(&args, "--theme")
        .or_else(|| arg_value(&args, "-Theme"))
        .unwrap_or_else(|| read_utf8(&theme_path()).trim().to_string());
    let theme = if theme == "dark" {
        Theme::Dark
    } else {
        Theme::Light
    };
    let project = arg_value(&args, "--project-dir")
        .or_else(|| arg_value(&args, "-ProjectDir"))
        .unwrap_or_default();
    let options = eframe::NativeOptions {
        viewport: egui::ViewportBuilder::default()
            .with_title("Agent Loop Control Center")
            .with_inner_size([980.0, 720.0])
            .with_min_inner_size([800.0, 620.0]),
        ..Default::default()
    };
    eframe::run_native(
        "Agent Loop Control Center",
        options,
        Box::new(move |_cc| Ok(Box::new(ControlCenterApp::new(project, theme)))),
    )
}
