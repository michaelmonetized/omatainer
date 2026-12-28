use crate::engine::fx::FxId;
use crate::engine::{Command, Engine, Snapshot, DECKS, SCENES, TRACKS};
use crate::theme::{self, FontWorker, Theme};
use eframe::egui::{
    self, Align, Color32, FontId, Key, PointerButton, Pos2, Rect, RichText, Sense, Stroke, Ui, Vec2,
};
use std::collections::HashSet;
#[cfg(unix)]
use std::os::unix::fs::MetadataExt;
use std::path::PathBuf;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{mpsc, Arc};
use std::time::{Duration, Instant, SystemTime};
use walkdir::WalkDir;

pub struct App {
    engine: Engine,
    theme: Theme,
    font_worker: FontWorker,
    theme_reload: Arc<AtomicBool>,
    library: Vec<LibItem>,
    library_rev: u64,
    lib_filter: String,
    lib_sel: usize,
    filtered_cache: Vec<usize>,
    filtered_cache_query: String,
    filtered_cache_rev: u64,
    focus_search_next: bool,
    scroll_to_sel: bool,
    keys_open: bool,
    midi_open: bool,
    status: String,
    last_theme_check: Instant,
    load_tx: mpsc::Sender<(u8, PathBuf)>,
    load_rx: mpsc::Receiver<(u8, Result<crate::engine::dsp::Sample, String>)>,
    scan_tx: mpsc::Sender<u64>,
    scan_rx: mpsc::Receiver<(u64, Vec<LibItem>)>,
    scan_gen: u64,
    scanning: bool,
    manual_scan: bool,
    snap: Snapshot,
    last_play_idx: usize,
    pad_held: [bool; 16],
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub enum LibSource {
    Builtin(u8),
    File(PathBuf),
}

#[derive(Clone, Debug)]
pub struct LibItem {
    pub title: String,
    pub artist: String,
    pub bpm: f32,
    pub key: String,
    pub length: f32,
    pub last_play: Option<SystemTime>,
    pub source: LibSource,
}

#[derive(Clone, Debug, PartialEq)]
pub enum CrateLoadAction {
    Builtin { deck: u8, stem: u8 },
    Decode { deck: u8, path: PathBuf },
}

pub fn plan_crate_load(source: &LibSource, deck: u8) -> CrateLoadAction {
    match source {
        LibSource::Builtin(stem) => CrateLoadAction::Builtin { deck, stem: *stem },
        LibSource::File(path) => CrateLoadAction::Decode {
            deck,
            path: path.clone(),
        },
    }
}

pub fn builtin_crate_items() -> Vec<LibItem> {
    vec![
        LibItem {
            title: "Drums (session)".into(),
            artist: "omatainer".into(),
            bpm: 124.0,
            key: "C".into(),
            length: 16.0 * 60.0 / 124.0,
            last_play: None,
            source: LibSource::Builtin(0),
        },
        LibItem {
            title: "Harmony (session)".into(),
            artist: "omatainer".into(),
            bpm: 124.0,
            key: "C".into(),
            length: 16.0 * 60.0 / 124.0,
            last_play: None,
            source: LibSource::Builtin(1),
        },
    ]
}

pub fn default_music_roots() -> Vec<PathBuf> {
    let Some(home) = theme::home_dir() else {
        return Vec::new();
    };
    vec![home.join("Music"), home.join("music")]
}

#[derive(Hash, PartialEq, Eq)]
enum FileDedupKey {
    #[cfg(unix)]
    Inode(u64, u64),
    Path(PathBuf),
}

fn is_audio_extension(p: &std::path::Path) -> bool {
    let Some(ext) = p.extension().and_then(|x| x.to_str()) else {
        return false;
    };
    ext.eq_ignore_ascii_case("wav")
        || ext.eq_ignore_ascii_case("mp3")
        || ext.eq_ignore_ascii_case("flac")
        || ext.eq_ignore_ascii_case("ogg")
        || ext.eq_ignore_ascii_case("aiff")
        || ext.eq_ignore_ascii_case("aif")
        || ext.eq_ignore_ascii_case("m4a")
        || ext.eq_ignore_ascii_case("aac")
}

fn file_dedup_key(p: &std::path::Path, meta: &std::fs::Metadata) -> FileDedupKey {
    #[cfg(unix)]
    {
        let ino = meta.ino();
        if ino != 0 {
            return FileDedupKey::Inode(meta.dev(), ino);
        }
    }
    #[cfg(not(unix))]
    let _ = meta;
    FileDedupKey::Path(std::fs::canonicalize(p).unwrap_or_else(|_| p.to_path_buf()))
}

pub fn scan_music_dirs(roots: &[PathBuf]) -> Vec<LibItem> {
    let mut items = builtin_crate_items();
    let mut seen_roots = HashSet::new();
    let mut seen_files = HashSet::new();

    for root in roots {
        if !root.exists() {
            continue;
        }
        let canon_root = std::fs::canonicalize(root).unwrap_or_else(|_| root.clone());
        if !seen_roots.insert(canon_root) {
            continue;
        }
        for e in WalkDir::new(root)
            .max_depth(6)
            .sort_by_file_name()
            .into_iter()
            .flatten()
        {
            if e.file_type().is_dir() {
                continue;
            }
            let p = e.path();
            if !is_audio_extension(p) {
                continue;
            }
            let Ok(meta) = std::fs::metadata(p) else {
                continue;
            };
            if !meta.is_file() {
                continue;
            }
            if !seen_files.insert(file_dedup_key(p, &meta)) {
                continue;
            }
            let stem = p.file_stem().and_then(|s| s.to_str()).unwrap_or("track");
            let (artist, title) = split_artist_title(stem);
            let (bpm, key) = parse_tags(stem);
            items.push(LibItem {
                title,
                artist,
                bpm,
                key,
                length: 0.0,
                last_play: None,
                source: LibSource::File(p.to_path_buf()),
            });
        }
    }
    sort_crate(&mut items);
    items
}

#[derive(Clone, Debug)]
pub enum UiAction {
    SurrenderTextFocus,
    CloseDialogs,
    ToggleKeys,
    ToggleMidi,
    FocusSearch,
    MoveCrateSel(isize),
    LoadSelected(u8),
    Send(Command),
}

pub const SHORTCUTS: &[(&str, &str)] = &[
    ("SPACE", "Play / stop session"),
    ("1–8", "Launch scene 1 through 8"),
    ("Q / A / W", "Deck A play, cue, sync"),
    ("P / L / O", "Deck B play, cue, sync"),
    ("[ / ]", "Nudge crossfader left / right"),
    ("Up / Down", "Move crate selection"),
    ("/ or Ctrl+F", "Focus crate search"),
    ("F / Shift+F", "Load selected track to active deck / Deck B"),
    ("? or F1", "Toggle this shortcuts window"),
    ("Ctrl+M", "Toggle MIDI devices window"),
    ("ESC", "Leave search, close dialogs, or exit FX chain"),
];

pub fn format_keys_help() -> String {
    let mut out = String::new();
    for (k, desc) in SHORTCUTS {
        out.push_str(&format!("{k:<13} {desc}\n"));
    }
    out.push_str("\nMouse gestures:\n");
    out.push_str(
        "Platter       click play · right-click cue · drag scratch · shift-click unload\n",
    );
    out.push_str(
        "Loop & cues   Q quant · I/O loop in/out · x2 / 1/2 / reloop / match · cues 1-8\n",
    );
    out.push_str("Deck EQ/gain  drag adjust · click cut · right-click solo\n");
    out.push_str("Sequencer     scene click launch/stop · rclick restart · shift add · ctrl FX\n");
    out.push_str("Clip cell     click once · right-click loop · shift-click arm pad compose\n");
    out.push_str("Track gain    drag gain · click mute · right-click solo · ctrl-click track FX\n");
    out
}

#[allow(clippy::too_many_arguments)]
pub fn resolve_key_actions(
    events: &[egui::Event],
    mods: egui::Modifiers,
    wants_keyboard_input: bool,
    keys_open: bool,
    midi_open: bool,
    fx_open: bool,
    xfader: f32,
    selected_deck: usize,
) -> Vec<UiAction> {
    if wants_keyboard_input {
        for ev in events {
            if let egui::Event::Key {
                key: Key::Escape,
                pressed: true,
                ..
            } = ev
            {
                return vec![UiAction::SurrenderTextFocus];
            }
        }
        return Vec::new();
    }

    let mut actions = Vec::new();
    let mut toggled_help = false;
    let plain = !mods.ctrl && !mods.alt && !mods.command;

    for ev in events {
        match ev {
            egui::Event::Key {
                key,
                pressed: true,
                repeat,
                ..
            } => {
                if *repeat {
                    continue;
                }
                match key {
                    Key::Escape => {
                        if keys_open || midi_open {
                            actions.push(UiAction::CloseDialogs);
                        } else if fx_open {
                            actions.push(UiAction::Send(Command::CloseFx));
                        }
                    }
                    Key::F1 => {
                        if !toggled_help {
                            toggled_help = true;
                            actions.push(UiAction::ToggleKeys);
                        }
                    }
                    Key::M if mods.ctrl && !mods.alt => actions.push(UiAction::ToggleMidi),
                    Key::F if mods.ctrl && !mods.alt => actions.push(UiAction::FocusSearch),
                    Key::Questionmark if plain => {
                        if !toggled_help {
                            toggled_help = true;
                            actions.push(UiAction::ToggleKeys);
                        }
                    }
                    Key::Slash if plain && mods.shift => {
                        if !toggled_help {
                            toggled_help = true;
                            actions.push(UiAction::ToggleKeys);
                        }
                    }
                    Key::Slash if plain && !mods.shift => actions.push(UiAction::FocusSearch),
                    Key::Space if plain && !mods.shift => {
                        actions.push(UiAction::Send(Command::TogglePlay));
                    }
                    Key::Num1 if plain && !mods.shift => {
                        actions.push(UiAction::Send(Command::LaunchScene { scene: 0 }));
                    }
                    Key::Num2 if plain && !mods.shift => {
                        actions.push(UiAction::Send(Command::LaunchScene { scene: 1 }));
                    }
                    Key::Num3 if plain && !mods.shift => {
                        actions.push(UiAction::Send(Command::LaunchScene { scene: 2 }));
                    }
                    Key::Num4 if plain && !mods.shift => {
                        actions.push(UiAction::Send(Command::LaunchScene { scene: 3 }));
                    }
                    Key::Num5 if plain && !mods.shift => {
                        actions.push(UiAction::Send(Command::LaunchScene { scene: 4 }));
                    }
                    Key::Num6 if plain && !mods.shift => {
                        actions.push(UiAction::Send(Command::LaunchScene { scene: 5 }));
                    }
                    Key::Num7 if plain && !mods.shift => {
                        actions.push(UiAction::Send(Command::LaunchScene { scene: 6 }));
                    }
                    Key::Num8 if plain && !mods.shift => {
                        actions.push(UiAction::Send(Command::LaunchScene { scene: 7 }));
                    }
                    Key::Q if plain && !mods.shift => {
                        actions.push(UiAction::Send(Command::SelectDeck(0)));
                        actions.push(UiAction::Send(Command::DeckPlay { deck: 0 }));
                    }
                    Key::A if plain && !mods.shift => {
                        actions.push(UiAction::Send(Command::SelectDeck(0)));
                        actions.push(UiAction::Send(Command::DeckCue { deck: 0 }));
                    }
                    Key::W if plain && !mods.shift => {
                        actions.push(UiAction::Send(Command::SelectDeck(0)));
                        actions.push(UiAction::Send(Command::DeckSync { deck: 0 }));
                    }
                    Key::P if plain && !mods.shift => {
                        actions.push(UiAction::Send(Command::SelectDeck(1)));
                        actions.push(UiAction::Send(Command::DeckPlay { deck: 1 }));
                    }
                    Key::L if plain && !mods.shift => {
                        actions.push(UiAction::Send(Command::SelectDeck(1)));
                        actions.push(UiAction::Send(Command::DeckCue { deck: 1 }));
                    }
                    Key::O if plain && !mods.shift => {
                        actions.push(UiAction::Send(Command::SelectDeck(1)));
                        actions.push(UiAction::Send(Command::DeckSync { deck: 1 }));
                    }
                    Key::OpenBracket if plain && !mods.shift => {
                        actions.push(UiAction::Send(Command::Xfader(
                            (xfader - 0.05).clamp(0.0, 1.0),
                        )));
                    }
                    Key::CloseBracket if plain && !mods.shift => {
                        actions.push(UiAction::Send(Command::Xfader(
                            (xfader + 0.05).clamp(0.0, 1.0),
                        )));
                    }
                    Key::ArrowUp if plain => actions.push(UiAction::MoveCrateSel(-1)),
                    Key::ArrowDown if plain => actions.push(UiAction::MoveCrateSel(1)),
                    Key::F if plain => {
                        let deck = if mods.shift {
                            1
                        } else {
                            (selected_deck % DECKS) as u8
                        };
                        actions.push(UiAction::LoadSelected(deck));
                    }
                    _ => {}
                }
            }
            egui::Event::Text(text) if plain && text == "?" && !toggled_help => {
                toggled_help = true;
                actions.push(UiAction::ToggleKeys);
            }
            _ => {}
        }
    }
    actions
}

impl App {
    pub fn new(
        cc: &eframe::CreationContext<'_>,
        engine: Engine,
        theme_reload: Arc<AtomicBool>,
    ) -> Self {
        let theme = Theme::load();
        theme.apply(&cc.egui_ctx);
        let font_worker = FontWorker::spawn(cc.egui_ctx.clone(), theme.font.clone());

        let (tx, rx_paths) = mpsc::channel::<(u8, PathBuf)>();
        let (tx_done, rx_done) = mpsc::channel();
        let decode_ctx = cc.egui_ctx.clone();
        std::thread::Builder::new()
            .name("omatainer-decode".into())
            .spawn(move || {
                while let Ok((deck, path)) = rx_paths.recv() {
                    let r = crate::engine::dsp::decode_audio(&path).map_err(|e| e.to_string());
                    let _ = tx_done.send((deck, r));
                    decode_ctx.request_repaint();
                }
            })
            .ok();

        let (scan_tx, scan_rx_req) = mpsc::channel::<u64>();
        let (scan_done_tx, scan_rx) = mpsc::channel::<(u64, Vec<LibItem>)>();
        let scan_ctx = cc.egui_ctx.clone();
        std::thread::Builder::new()
            .name("omatainer-scan".into())
            .spawn(move || {
                while let Ok(mut gen_id) = scan_rx_req.recv() {
                    while let Ok(newer) = scan_rx_req.try_recv() {
                        gen_id = newer;
                    }
                    let items = scan_music_dirs(&default_music_roots());
                    if scan_done_tx.send((gen_id, items)).is_err() {
                        break;
                    }
                    scan_ctx.request_repaint();
                }
            })
            .ok();

        let initial_status = if engine.audio_active() {
            "SPACE play · click platter/pads · drop audio · ? keys".into()
        } else {
            "Silent mode (no audio output) · SPACE play · ? keys".into()
        };

        let mut library = builtin_crate_items();
        sort_crate(&mut library);

        let mut app = Self {
            engine,
            theme,
            font_worker,
            theme_reload,
            library,
            library_rev: 1,
            lib_filter: String::new(),
            lib_sel: 0,
            filtered_cache: Vec::new(),
            filtered_cache_query: String::new(),
            filtered_cache_rev: 0,
            focus_search_next: false,
            scroll_to_sel: false,
            keys_open: false,
            midi_open: false,
            status: initial_status,
            last_theme_check: Instant::now(),
            load_tx: tx,
            load_rx: rx_done,
            scan_tx,
            scan_rx,
            scan_gen: 0,
            scanning: false,
            manual_scan: false,
            snap: Snapshot::default(),
            last_play_idx: 0,
            pad_held: [false; 16],
        };
        app.request_scan(false);
        app.snap = app.engine.snapshot();
        app
    }

    fn request_scan(&mut self, manual: bool) {
        self.scan_gen = self.scan_gen.wrapping_add(1);
        self.scanning = true;
        self.manual_scan = manual;
        let _ = self.scan_tx.send(self.scan_gen);
    }

    fn ensure_filtered_cache(&mut self) {
        if self.filtered_cache_rev == self.library_rev
            && self.filtered_cache_query == self.lib_filter
        {
            return;
        }
        let q = self.lib_filter.to_lowercase();
        self.filtered_cache.clear();
        for (i, item) in self.library.iter().enumerate() {
            if q.is_empty()
                || item.title.to_lowercase().contains(&q)
                || item.artist.to_lowercase().contains(&q)
            {
                self.filtered_cache.push(i);
            }
        }
        self.filtered_cache_query.clone_from(&self.lib_filter);
        self.filtered_cache_rev = self.library_rev;
        if self.filtered_cache.is_empty() {
            self.lib_sel = 0;
        } else if self.lib_sel >= self.filtered_cache.len() {
            self.lib_sel = self.filtered_cache.len() - 1;
        }
    }

    fn send(&self, c: Command) {
        self.engine.send(c);
    }

    fn select_deck(&self, d: usize) {
        if self.snap.selected_deck != d {
            self.send(Command::SelectDeck(d));
        }
    }

    fn load_sel(&mut self, deck: u8) {
        self.ensure_filtered_cache();
        let Some(&lib_idx) = self.filtered_cache.get(self.lib_sel) else {
            self.status = "crate is empty or filter has no matches".into();
            return;
        };
        let (name, source) = {
            let item = &mut self.library[lib_idx];
            item.last_play = Some(SystemTime::now());
            (item.title.clone(), item.source.clone())
        };
        self.last_play_idx = self.lib_sel;
        let deck_ch = (b'A' + (deck % DECKS as u8)) as char;
        match plan_crate_load(&source, deck) {
            CrateLoadAction::Builtin { deck, stem } => {
                self.send(Command::LoadBuiltin { deck, stem });
                self.status = format!("loaded {name} → Deck {deck_ch}");
            }
            CrateLoadAction::Decode { deck, path } => {
                self.status = format!("loading {name} → Deck {deck_ch}...");
                let _ = self.load_tx.send((deck, path));
            }
        }
    }

    fn pad_gate(&mut self, p: usize, enabled: bool, r: &egui::Response) {
        if !enabled || p >= 16 {
            return;
        }
        let down = r.is_pointer_button_down_on();
        if down && !self.pad_held[p] {
            self.pad_held[p] = true;
            self.send(Command::SamplerPad {
                pad: p as u8,
                on: true,
            });
        } else if !down && self.pad_held[p] {
            self.pad_held[p] = false;
            self.send(Command::SamplerPad {
                pad: p as u8,
                on: false,
            });
        }
    }

    fn status_bar(&mut self, ctx: &egui::Context, t: &Theme) {
        egui::TopBottomPanel::top("status_bar")
            .exact_height(28.0)
            .frame(
                egui::Frame::new()
                    .fill(t.bg_dark)
                    .inner_margin(egui::Margin::symmetric(8, 3)),
            )
            .show(ctx, |ui| {
                ui.horizontal_centered(|ui| {
                    ui.spacing_mut().item_spacing = Vec2::splat(8.0);
                    let play_label = if self.snap.playing { "STOP" } else { "PLAY" };
                    let play_color = if self.snap.playing { t.green } else { t.accent };
                    if pill(ui, t, play_label, self.snap.playing, play_color)
                        .on_hover_text("Play / stop session (SPACE)")
                        .clicked()
                    {
                        self.send(Command::TogglePlay);
                    }

                    let beat = (self.snap.beat_in_bar.floor() as u32).min(3) + 1;
                    ui.label(
                        RichText::new(format!(
                            "{:.1} bpm · {}.{}",
                            self.snap.bpm, self.snap.bar, beat
                        ))
                        .size(11.5)
                        .color(t.fg),
                    );

                    if self.engine.audio_active() {
                        let khz = self.engine.sr() as f32 / 1000.0;
                        let audio_txt = if (khz - khz.round()).abs() < 0.05 {
                            format!("AUDIO {:.0}kHz", khz)
                        } else {
                            format!("AUDIO {:.1}kHz", khz)
                        };
                        ui.label(RichText::new(audio_txt).size(11.5).color(t.green));
                    } else {
                        let tip = self
                            .engine
                            .audio_error()
                            .unwrap_or("No PipeWire/ALSA audio output device detected");
                        ui.label(RichText::new("SILENT").size(11.5).color(t.orange))
                            .on_hover_text(format!("Silent mode: {tip}"));
                    }

                    ui.with_layout(egui::Layout::right_to_left(Align::Center), |ui| {
                        ui.spacing_mut().item_spacing = Vec2::splat(6.0);
                        if pill(ui, t, "? Keys", self.keys_open, t.accent)
                            .on_hover_text("Keyboard & mouse shortcuts (? or F1)")
                            .clicked()
                        {
                            self.keys_open = !self.keys_open;
                        }
                        if pill(ui, t, "MIDI", self.midi_open, t.cyan)
                            .on_hover_text("Connected MIDI devices (Ctrl+M)")
                            .clicked()
                        {
                            self.midi_open = !self.midi_open;
                        }
                        ui.with_layout(egui::Layout::left_to_right(Align::Center), |ui| {
                            ui.add(
                                egui::Label::new(
                                    RichText::new(&self.status).size(11.5).color(t.fg),
                                )
                                .truncate(),
                            )
                            .on_hover_text(&self.status);
                        });
                    });
                });
            });
    }
}

impl eframe::App for App {
    fn update(&mut self, ctx: &egui::Context, _frame: &mut eframe::Frame) {
        if self.theme_reload.swap(false, Ordering::AcqRel) {
            self.theme.reload();
            self.theme.apply(ctx);
            self.font_worker.request_reload();
            self.last_theme_check = Instant::now();
        } else if self.last_theme_check.elapsed().as_millis() > 800 {
            if self.theme.maybe_reload() {
                self.theme.apply(ctx);
                self.font_worker.request_reload();
            }
            self.last_theme_check = Instant::now();
        }
        self.font_worker.poll_and_apply(ctx, &mut self.theme);

        while let Ok((gen_id, items)) = self.scan_rx.try_recv() {
            if gen_id == self.scan_gen {
                let count = items.len();
                self.library = items;
                self.library_rev = self.library_rev.wrapping_add(1);
                self.scanning = false;
                if self.manual_scan {
                    self.manual_scan = false;
                    let found = count.saturating_sub(2);
                    self.status = if found > 0 {
                        format!("crate ready ({found} tracks + 2 built-in stems)")
                    } else {
                        "crate ready (2 built-in stems; drop tracks or add files to ~/Music)".into()
                    };
                }
            }
        }

        while let Ok((deck, res)) = self.load_rx.try_recv() {
            let deck_ch = (b'A' + (deck % DECKS as u8)) as char;
            match res {
                Ok(s) => {
                    self.status = format!("loaded {} ({:.1} bpm) → Deck {deck_ch}", s.name, s.bpm);
                    self.send(Command::DeckAudio {
                        deck,
                        audio: std::sync::Arc::new(s),
                    });
                }
                Err(e) => {
                    self.status = format!(
                        "load failed ({e}) — supported: wav, mp3, flac, ogg, aiff, m4a, aac"
                    );
                }
            }
        }
        self.snap = self.engine.snapshot();
        self.handle_keys(ctx);

        if let Some(p) = ctx.input(|i| i.raw.dropped_files.iter().find_map(|f| f.path.clone())) {
            let x = ctx
                .input(|i| i.pointer.latest_pos().map(|p| p.x))
                .unwrap_or(0.0);
            let deck = if x > ctx.screen_rect().center().x {
                1u8
            } else {
                0
            };
            let deck_ch = if deck == 0 { 'A' } else { 'B' };
            let name = p.file_name().and_then(|s| s.to_str()).unwrap_or("file");
            self.status = format!("loading {name} → Deck {deck_ch}...");
            let _ = self.load_tx.send((deck, p));
        }

        let t = self.theme.clone();
        self.status_bar(ctx, &t);

        egui::CentralPanel::default()
            .frame(egui::Frame::new().fill(t.bg).inner_margin(6.0))
            .show(ctx, |ui| {
                ui.spacing_mut().item_spacing.y = 0.0;
                let h = ui.available_height();
                let gap = 4.0;
                let compact = h < 700.0;
                let samp_h = if compact { 70.0 } else { 88.0 };
                let crate_h = if compact { 86.0 } else { 108.0 };
                let head_h = if compact { 22.0 } else { 26.0 };
                let gain_h = if compact { 38.0 } else { 48.0 };
                let seq_row = if compact {
                    18.0
                } else {
                    (t.font_size + 10.0).clamp(20.0, 26.0)
                };
                let seq_h =
                    head_h + gain_h + seq_row * SCENES as f32 + gap * (SCENES as f32 + 2.0) + 12.0;
                let min_scratch = if compact { 160.0 } else { 200.0 };
                let scratch_h = (h - samp_h - crate_h - seq_h - gap * 3.0).max(min_scratch);
                ui.allocate_ui(Vec2::new(ui.available_width(), scratch_h), |ui| {
                    self.scratch_row(ui, &t);
                });
                ui.add_space(gap);
                ui.allocate_ui(Vec2::new(ui.available_width(), samp_h), |ui| {
                    self.sampler_row(ui, &t);
                });
                ui.add_space(gap);
                ui.allocate_ui(Vec2::new(ui.available_width(), crate_h), |ui| {
                    self.crate_row(ui, &t);
                });
                ui.add_space(gap);
                if self.snap.fx_view >= 0 {
                    self.fx_row(ui, &t);
                } else {
                    ui.allocate_ui(Vec2::new(ui.available_width(), seq_h), |ui| {
                        self.sequencer_row(ui, &t, head_h, gain_h, seq_row);
                    });
                }
            });

        if self.keys_open {
            let mut open = self.keys_open;
            egui::Window::new("Keyboard & Mouse Shortcuts")
                .open(&mut open)
                .default_width(640.0)
                .collapsible(false)
                .resizable(true)
                .show(ctx, |ui| {
                    ui.monospace(format_keys_help());
                });
            self.keys_open = open;
        }
        if self.midi_open {
            let mut open = self.midi_open;
            egui::Window::new("MIDI Devices")
                .open(&mut open)
                .collapsible(false)
                .resizable(true)
                .show(ctx, |ui| {
                    if self.snap.midi.is_empty() {
                        ui.label("No USB MIDI devices detected — keyboard & mouse active.");
                    } else {
                        for d in &self.snap.midi {
                            ui.label(d);
                        }
                    }
                });
            self.midi_open = open;
        }

        let animating = self.snap.playing || self.snap.decks.iter().any(|d| d.playing);
        let interval = if animating && self.engine.audio_active() {
            Duration::from_millis(16)
        } else if animating {
            Duration::from_millis(33)
        } else {
            Duration::from_millis(100)
        };
        ctx.request_repaint_after(interval);
    }
}

impl App {
    fn handle_keys(&mut self, ctx: &egui::Context) {
        let wants_kb = ctx.wants_keyboard_input();
        let (mods, events) = ctx.input(|i| (i.modifiers, i.events.clone()));
        let actions = resolve_key_actions(
            &events,
            mods,
            wants_kb,
            self.keys_open,
            self.midi_open,
            self.snap.fx_view >= 0,
            self.snap.xfader,
            self.snap.selected_deck,
        );
        for action in actions {
            match action {
                UiAction::SurrenderTextFocus => {
                    ctx.memory_mut(|m| {
                        if let Some(id) = m.focused() {
                            m.surrender_focus(id);
                        }
                    });
                }
                UiAction::CloseDialogs => {
                    self.keys_open = false;
                    self.midi_open = false;
                }
                UiAction::ToggleKeys => self.keys_open = !self.keys_open,
                UiAction::ToggleMidi => self.midi_open = !self.midi_open,
                UiAction::FocusSearch => self.focus_search_next = true,
                UiAction::MoveCrateSel(delta) => {
                    self.ensure_filtered_cache();
                    let len = self.filtered_cache.len();
                    if len > 0 {
                        let next = (self.lib_sel as isize + delta).clamp(0, (len - 1) as isize);
                        self.lib_sel = next as usize;
                        self.scroll_to_sel = true;
                    }
                }
                UiAction::LoadSelected(deck) => self.load_sel(deck),
                UiAction::Send(cmd) => self.send(cmd),
            }
        }
    }

    fn scratch_row(&mut self, ui: &mut Ui, t: &Theme) {
        ui.spacing_mut().item_spacing = Vec2::splat(4.0);
        let h = ui.available_height();
        let w = ui.available_width();
        let gap = 4.0;
        let fader_h = 28.0;
        let (sq, wave_h, side_w, mid_w) = scratch_metrics(w, h, fader_h, gap);
        ui.with_layout(egui::Layout::left_to_right(Align::Min), |ui| {
            ui.spacing_mut().item_spacing = Vec2::splat(gap);
            ui.allocate_ui(Vec2::new(side_w, h), |ui| {
                ui.spacing_mut().item_spacing = Vec2::splat(gap);
                self.deck_side(ui, t, 0, wave_h, fader_h, sq);
            });
            ui.allocate_ui(Vec2::new(mid_w, h), |ui| {
                ui.with_layout(egui::Layout::top_down(Align::Min), |ui| {
                    ui.spacing_mut().item_spacing = Vec2::splat(gap);
                    let wave_w = ((mid_w - gap) / 2.0).max(56.0);
                    ui.horizontal(|ui| {
                        ui.spacing_mut().item_spacing = Vec2::splat(gap);
                        for d in 0..DECKS {
                            let snap = self.snap.decks.get(d).cloned().unwrap_or_default();
                            vertical_wave(ui, t, &snap, t.track_color(d), wave_w, wave_h, |frac| {
                                self.select_deck(d);
                                self.send(Command::DeckSeek {
                                    deck: d as u8,
                                    frac,
                                });
                            });
                        }
                    });
                    let mut x = self.snap.xfader;
                    if xfader(ui, t, mid_w, fader_h, &mut x) {
                        self.send(Command::Xfader(x));
                    }
                });
            });
            ui.allocate_ui(Vec2::new(side_w, h), |ui| {
                ui.spacing_mut().item_spacing = Vec2::splat(gap);
                self.deck_side(ui, t, 1, wave_h, fader_h, sq);
            });
        });
    }

    fn deck_side(&mut self, ui: &mut Ui, t: &Theme, d: usize, wave_h: f32, fader_h: f32, sq: f32) {
        let snap = self.snap.decks.get(d).cloned().unwrap_or_default();
        let col = t.track_color(d);
        let h = wave_h + fader_h + 4.0;
        ui.horizontal(|ui| {
            ui.spacing_mut().item_spacing = Vec2::splat(4.0);
            ui.set_min_height(h);
            if d == 0 {
                self.speed_col(ui, t, d, &snap, h, sq);
                self.cue_eq_col(ui, t, d, &snap, col, wave_h, sq);
                self.platter_col(ui, t, d, &snap, col, wave_h);
                self.btn_stack(ui, t, d, &snap, sq);
            } else {
                self.btn_stack(ui, t, d, &snap, sq);
                self.platter_col(ui, t, d, &snap, col, wave_h);
                self.cue_eq_col(ui, t, d, &snap, col, wave_h, sq);
                self.speed_col(ui, t, d, &snap, h, sq);
            }
        });
    }

    fn speed_col(
        &mut self,
        ui: &mut Ui,
        t: &Theme,
        d: usize,
        snap: &crate::engine::DeckSnap,
        h: f32,
        sq: f32,
    ) {
        ui.vertical(|ui| {
            ui.spacing_mut().item_spacing = Vec2::splat(4.0);
            ui.set_width(sq);
            ui.set_min_height(h);
            if sq_btn(ui, t, "L", snap.keylock, t.cyan, sq)
                .on_hover_text("Pitch lock (keep key while changing tempo)")
                .clicked()
            {
                self.select_deck(d);
                self.send(Command::DeckKeylock { deck: d as u8 });
            }
            let fader_h = (h - sq * 2.0 - 8.0).max(48.0);
            if let Some(v) = fader(ui, t, snap.pitch, 1.0, 0.0, t.accent, sq, fader_h) {
                self.select_deck(d);
                self.send(Command::DeckPitch {
                    deck: d as u8,
                    value: v,
                });
            }
            let lab = ["8", "16", "50"][snap.pitch_range.min(2) as usize];
            if sq_btn(ui, t, lab, false, t.orange, sq)
                .on_hover_text("Pitch fader range (±8% / ±16% / ±50%)")
                .clicked()
            {
                self.select_deck(d);
                self.send(Command::DeckPitchRange { deck: d as u8 });
            }
        });
    }

    #[allow(clippy::too_many_arguments)]
    fn cue_eq_col(
        &mut self,
        ui: &mut Ui,
        t: &Theme,
        d: usize,
        snap: &crate::engine::DeckSnap,
        col: Color32,
        wave_h: f32,
        sq: f32,
    ) {
        let cell = sq;
        ui.vertical(|ui| {
            ui.spacing_mut().item_spacing = Vec2::splat(3.0);
            ui.set_width((cell + 4.0) * 4.0 + 9.0);
            ui.set_min_height(wave_h);
            for row in 0..2 {
                ui.horizontal(|ui| {
                    ui.spacing_mut().item_spacing = Vec2::splat(3.0);
                    for c in 0..4 {
                        let i = row * 4 + c;
                        let on = snap.hotcues.get(i).copied().unwrap_or(false);
                        let r = sq_btn(ui, t, &format!("{}", i + 1), on, t.track_color(i), cell)
                            .on_hover_text("Hot cue · click set/jump · shift-click clear");
                        if r.clicked() {
                            self.select_deck(d);
                            self.send(Command::DeckHotCue {
                                deck: d as u8,
                                pad: i as u8,
                                del: ui.input(|i| i.modifiers.shift),
                            });
                        }
                    }
                });
            }
            ui.horizontal(|ui| {
                ui.spacing_mut().item_spacing = Vec2::splat(3.0);
                for (band, lab, name) in [
                    (0u8, "b", "Bass EQ"),
                    (1, "m", "Mid EQ"),
                    (2, "t", "Treble EQ"),
                    (3, "g", "Deck Gain"),
                ] {
                    let cut = snap.eq_cut.get(band as usize).copied().unwrap_or(false);
                    let solo = snap.eq_solo == band as i8;
                    let v = if band < 3 {
                        eq_to_knob(snap.eq[band as usize])
                    } else {
                        (snap.gain / 1.2).clamp(0.0, 1.0)
                    };
                    let c = if cut {
                        t.red
                    } else if solo {
                        t.yellow
                    } else {
                        col
                    };
                    let tip = format!("{name} · drag adjust · click cut · right-click solo");
                    let resp = rotary(ui, t, lab, v, c, cell + 4.0, &tip);
                    if resp.changed {
                        self.select_deck(d);
                        if band < 3 {
                            self.send(Command::DeckEq {
                                deck: d as u8,
                                band,
                                value: resp.value,
                            });
                        } else {
                            self.send(Command::DeckGain {
                                deck: d as u8,
                                value: resp.value * 1.2,
                            });
                        }
                    }
                    if resp.clicked {
                        self.select_deck(d);
                        self.send(Command::DeckEqCut {
                            deck: d as u8,
                            band,
                        });
                    }
                    if resp.secondary {
                        self.select_deck(d);
                        self.send(Command::DeckEqSolo {
                            deck: d as u8,
                            band,
                        });
                    }
                }
            });
        });
    }

    fn platter_col(
        &mut self,
        ui: &mut Ui,
        t: &Theme,
        d: usize,
        snap: &crate::engine::DeckSnap,
        col: Color32,
        wave_h: f32,
    ) {
        ui.vertical(|ui| {
            ui.set_width(wave_h);
            let hit = platter(ui, t, snap, col, wave_h, |delta, touch| {
                self.select_deck(d);
                self.send(Command::DeckTouch {
                    deck: d as u8,
                    on: touch,
                });
                self.send(Command::DeckJog {
                    deck: d as u8,
                    delta,
                });
            });
            if hit.shift_click {
                self.select_deck(d);
                self.send(Command::DeckUnload { deck: d as u8 });
            } else if hit.right_click {
                self.select_deck(d);
                self.send(Command::DeckCue { deck: d as u8 });
            } else if hit.click {
                self.select_deck(d);
                self.send(Command::DeckPlay { deck: d as u8 });
            }
        });
    }

    fn btn_stack(
        &mut self,
        ui: &mut Ui,
        t: &Theme,
        d: usize,
        snap: &crate::engine::DeckSnap,
        sq: f32,
    ) {
        ui.vertical(|ui| {
            ui.spacing_mut().item_spacing = Vec2::splat(4.0);
            ui.set_width(sq);
            let q = self.snap.quantize;
            if sq_btn(ui, t, "Q", q, t.yellow, sq)
                .on_hover_text("Quantize clips and loops")
                .clicked()
            {
                self.send(Command::ToggleQuant);
            }
            let io = sq_btn(ui, t, "I/O", snap.loop_on, t.accent, sq)
                .on_hover_text("Loop in · right-click loop out");
            if io.clicked() {
                self.select_deck(d);
                self.send(Command::DeckLoopIn { deck: d as u8 });
            }
            if io.secondary_clicked() {
                self.select_deck(d);
                self.send(Command::DeckLoopOut { deck: d as u8 });
            }
            if sq_btn(ui, t, "×2", false, t.cyan, sq)
                .on_hover_text("Double loop length")
                .clicked()
            {
                self.select_deck(d);
                self.send(Command::DeckLoopDouble { deck: d as u8 });
            }
            if sq_btn(ui, t, "½", false, t.cyan, sq)
                .on_hover_text("Halve loop length")
                .clicked()
            {
                self.select_deck(d);
                self.send(Command::DeckLoopHalf { deck: d as u8 });
            }
            if sq_btn(ui, t, "↻", snap.loop_on, t.magenta, sq)
                .on_hover_text("Reloop 4 bars")
                .clicked()
            {
                self.select_deck(d);
                self.send(Command::DeckReloop { deck: d as u8 });
            }
            if sq_btn(ui, t, "⇄", snap.sync, t.green, sq)
                .on_hover_text("Match tempo/phase to favored deck")
                .clicked()
            {
                self.select_deck(d);
                self.send(Command::DeckMatch);
            }
        });
    }

    fn sampler_row(&mut self, ui: &mut Ui, t: &Theme) {
        let h = ui.available_height();
        let w = ui.available_width();
        ui.horizontal(|ui| {
            ui.spacing_mut().item_spacing = Vec2::splat(6.0);
            ui.vertical(|ui| {
                ui.spacing_mut().item_spacing = Vec2::new(4.0, 2.0);
                ui.set_width(108.0);
                ui.set_min_height(h);
                egui::ComboBox::from_id_salt("bank")
                    .width(100.0)
                    .selected_text(
                        self.snap
                            .sampler_banks
                            .get(self.snap.sampler_bank)
                            .cloned()
                            .unwrap_or_else(|| "bank".into()),
                    )
                    .show_ui(ui, |ui| {
                        for (i, n) in self.snap.sampler_banks.iter().enumerate() {
                            if ui
                                .selectable_label(i == self.snap.sampler_bank, n)
                                .clicked()
                            {
                                self.send(Command::SamplerBank(i));
                            }
                        }
                    });
                let inst = match self.snap.sampler_inst {
                    -1 => "samples",
                    0 => "drums",
                    1 => "analog",
                    2 => "keys",
                    _ => "pad",
                };
                egui::ComboBox::from_id_salt("inst")
                    .width(100.0)
                    .selected_text(inst)
                    .show_ui(ui, |ui| {
                        for (i, n) in [
                            (-1i8, "samples"),
                            (0, "drums"),
                            (1, "analog"),
                            (2, "keys"),
                            (3, "pad"),
                        ] {
                            if ui
                                .selectable_label(self.snap.sampler_inst == i, n)
                                .clicked()
                            {
                                self.send(Command::SamplerInst(i));
                            }
                        }
                    });
                ui.horizontal(|ui| {
                    if sq_btn(ui, t, "^", false, t.accent, 20.0)
                        .on_hover_text("Octave up")
                        .clicked()
                    {
                        self.send(Command::SamplerOct(1));
                    }
                    ui.label(
                        RichText::new(format!("C{}", self.snap.sampler_oct))
                            .size(11.0)
                            .color(t.fg),
                    );
                    if sq_btn(ui, t, "v", false, t.accent, 20.0)
                        .on_hover_text("Octave down")
                        .clicked()
                    {
                        self.send(Command::SamplerOct(-1));
                    }
                });
            });
            let pad_w = ((w - 120.0 - 8.0) / 8.0).max(36.0);
            let pad_h = ((h - 4.0) / 2.0).max(26.0);
            ui.vertical(|ui| {
                ui.spacing_mut().item_spacing = Vec2::splat(4.0);
                let piano = self.snap.sampler_inst >= 0;
                let labels_top = if piano {
                    ["A#", "", "C#", "D#", "", "F#", "G#", ""]
                } else {
                    ["1", "2", "3", "4", "5", "6", "7", "8"]
                };
                let labels_bot = if piano {
                    ["A", "B", "C", "D", "E", "F", "G", "A"]
                } else {
                    ["9", "10", "11", "12", "13", "14", "15", "16"]
                };
                ui.horizontal(|ui| {
                    ui.spacing_mut().item_spacing = Vec2::splat(4.0);
                    for (c, lab) in labels_top.iter().enumerate() {
                        let p = 8 + c as u8;
                        let empty = lab.is_empty();
                        let r =
                            pad_btn(ui, t, lab, empty, t.track_color(c), Vec2::new(pad_w, pad_h));
                        self.pad_gate(p as usize, !empty, &r);
                    }
                });
                ui.horizontal(|ui| {
                    ui.spacing_mut().item_spacing = Vec2::splat(4.0);
                    for (c, lab) in labels_bot.iter().enumerate() {
                        let p = c as u8;
                        let r = pad_btn(
                            ui,
                            t,
                            lab,
                            false,
                            t.track_color(c + 8),
                            Vec2::new(pad_w, pad_h),
                        );
                        self.pad_gate(p as usize, true, &r);
                    }
                });
            });
        });
    }

    fn crate_row(&mut self, ui: &mut Ui, t: &Theme) {
        ui.vertical(|ui| {
            ui.spacing_mut().item_spacing.y = 2.0;
            ui.horizontal(|ui| {
                ui.label(RichText::new("crate").size(11.0).color(t.fg_dim));
                let search_resp = ui.add(
                    egui::TextEdit::singleline(&mut self.lib_filter)
                        .id(egui::Id::new("crate_search"))
                        .hint_text("search (/ or Ctrl+F)")
                        .desired_width(180.0),
                );
                if self.focus_search_next {
                    search_resp.request_focus();
                    self.focus_search_next = false;
                }
                let scan_label = if self.scanning { "scanning..." } else { "scan" };
                if ui
                    .button(scan_label)
                    .on_hover_text("Rescan ~/Music")
                    .clicked()
                {
                    self.request_scan(true);
                }
                if ui
                    .button("→ A")
                    .on_hover_text("Load selected track to Deck A")
                    .clicked()
                {
                    self.load_sel(0);
                }
                if ui
                    .button("→ B")
                    .on_hover_text("Load selected track to Deck B (Shift+F)")
                    .clicked()
                {
                    self.load_sel(1);
                }
                let active_ch = if self.snap.selected_deck == 0 {
                    'A'
                } else {
                    'B'
                };
                ui.label(
                    RichText::new(format!(
                        "active: Deck {active_ch}   ↓ bpm up   same bpm → key → name"
                    ))
                    .size(10.5)
                    .color(t.fg),
                );
            });
            self.ensure_filtered_cache();

            let header = ["song", "bpm", "key", "length", "last play", "artist"];
            let col_w: [f32; 6] = [280.0, 56.0, 48.0, 64.0, 140.0, 180.0];
            let (hrect, _) =
                ui.allocate_exact_size(Vec2::new(ui.available_width(), 16.0), Sense::hover());
            let mut hx = hrect.left();
            for (h, w) in header.iter().zip(col_w) {
                let clip = Rect::from_min_size(
                    Pos2::new(hx, hrect.top()),
                    Vec2::new((w - 4.0).max(8.0), hrect.height()),
                );
                ui.painter_at(clip).text(
                    Pos2::new(hx + 4.0, hrect.center().y),
                    egui::Align2::LEFT_CENTER,
                    *h,
                    FontId::proportional(10.0),
                    t.fg_dim,
                );
                hx += w;
            }

            let row_count = self.filtered_cache.len();
            let mut clicked_row: Option<usize> = None;
            let mut double_clicked_row: Option<usize> = None;
            let mut scrolled_sel = false;
            let want_scroll = self.scroll_to_sel;
            egui::ScrollArea::vertical()
                .auto_shrink([false, false])
                .show_rows(ui, 18.0, row_count, |ui, row_range| {
                    let row_step = 18.0 + ui.spacing().item_spacing.y;
                    let row_0_top = ui.cursor().top() - row_range.start as f32 * row_step;
                    let list_left = ui.cursor().left();
                    let list_w = ui.available_width();
                    for row_idx in row_range.clone() {
                        let lib_idx = self.filtered_cache[row_idx];
                        let it = &self.library[lib_idx];
                        let sel = row_idx == self.lib_sel;
                        let (rect, resp) = ui.allocate_exact_size(
                            Vec2::new(ui.available_width(), 18.0),
                            Sense::click(),
                        );
                        if sel {
                            ui.painter()
                                .rect_filled(rect, 2.0, t.accent.gamma_multiply(0.18));
                            if want_scroll {
                                ui.scroll_to_rect(rect, None);
                                scrolled_sel = true;
                            }
                        }
                        let bpm_str = if it.bpm > 1.0 {
                            format!("{:.1}", it.bpm)
                        } else {
                            "—".into()
                        };
                        let len_str = fmt_len(it.length);
                        let play_str = fmt_play(it.last_play);
                        let cols = [
                            it.title.as_str(),
                            bpm_str.as_str(),
                            it.key.as_str(),
                            len_str.as_str(),
                            play_str.as_str(),
                            it.artist.as_str(),
                        ];
                        let mut x = rect.left();
                        for (txt, w) in cols.iter().zip(col_w) {
                            let clip = Rect::from_min_size(
                                Pos2::new(x, rect.top()),
                                Vec2::new((w - 4.0).max(8.0), rect.height()),
                            );
                            ui.painter_at(clip).text(
                                Pos2::new(x + 4.0, rect.center().y),
                                egui::Align2::LEFT_CENTER,
                                *txt,
                                FontId::proportional(11.0),
                                if sel { t.accent } else { t.fg },
                            );
                            x += w;
                        }
                        if resp.clicked() {
                            clicked_row = Some(row_idx);
                        }
                        if resp.double_clicked() {
                            double_clicked_row = Some(row_idx);
                        }
                    }
                    if want_scroll && !scrolled_sel && self.lib_sel < row_count {
                        let target_top = row_0_top + self.lib_sel as f32 * row_step;
                        let target = Rect::from_min_size(
                            Pos2::new(list_left, target_top),
                            Vec2::new(list_w, 18.0),
                        );
                        ui.scroll_to_rect(target, None);
                        scrolled_sel = true;
                    }
                });
            if scrolled_sel || want_scroll {
                self.scroll_to_sel = false;
            }
            if let Some(i) = clicked_row {
                self.lib_sel = i;
            }
            if let Some(i) = double_clicked_row {
                self.lib_sel = i;
                self.load_sel(self.snap.selected_deck as u8);
            }
        });
    }

    fn sequencer_row(&mut self, ui: &mut Ui, t: &Theme, head_h: f32, gain_h: f32, row_h: f32) {
        let avail = ui.available_size();
        let gap = 4.0;
        let scene_w = 28.0;
        let cols = TRACKS as f32;
        let rows = SCENES as f32;
        let col_w = ((avail.x - scene_w - gap * (cols + 1.0)) / cols).max(36.0);
        let pack_w = scene_w + gap + cols * col_w + (cols - 1.0) * gap;
        let pack_h = head_h + gap + rows * row_h + (rows - 1.0) * gap + gap + gain_h;
        ui.spacing_mut().item_spacing = Vec2::splat(gap);
        ui.with_layout(egui::Layout::left_to_right(Align::Min), |ui| {
            ui.add_space(((avail.x - pack_w) * 0.5).max(0.0));
            ui.allocate_ui(Vec2::new(pack_w, pack_h.min(avail.y)), |ui| {
                ui.with_layout(egui::Layout::top_down(Align::Min), |ui| {
                    ui.spacing_mut().item_spacing = Vec2::splat(gap);
                    ui.horizontal(|ui| {
                        ui.spacing_mut().item_spacing = Vec2::splat(gap);
                        let _ = ui.allocate_exact_size(Vec2::new(scene_w, head_h), Sense::hover());
                        for tr in 0..TRACKS {
                            let name = self.snap.tracks.get(tr).map(|x| x.name.as_str()).unwrap_or("tr");
                            let mute = self.snap.tracks.get(tr).map(|x| x.mute).unwrap_or(false);
                            let solo = self.snap.tracks.get(tr).map(|x| x.solo).unwrap_or(false);
                            let (rect, resp) = ui.allocate_exact_size(Vec2::new(col_w, head_h), Sense::click());
                            let resp = resp.on_hover_text(format!("{name} · click mute · right-click solo"));
                            let fill = if mute {
                                t.red.gamma_multiply(0.35)
                            } else if solo {
                                t.yellow.gamma_multiply(0.35)
                            } else {
                                t.bg_dark
                            };
                            ui.painter().rect_filled(rect, 4.0, fill);
                            ui.painter().rect_stroke(rect, 4.0, st(1.0, t.track_color(tr).gamma_multiply(0.7)), egui::StrokeKind::Inside);
                            let fs = (col_w * 0.12).clamp(10.0, 13.0);
                            ui.painter().text(rect.center(), egui::Align2::CENTER_CENTER, name, FontId::proportional(fs), t.track_color(tr));
                            if resp.clicked() {
                                self.send(Command::Mute { track: tr as u8 });
                            }
                            if resp.secondary_clicked() {
                                self.send(Command::Solo { track: tr as u8 });
                            }
                        }
                    });
                    for sc in 0..SCENES {
                        ui.horizontal(|ui| {
                            ui.spacing_mut().item_spacing = Vec2::splat(gap);
                            let on = self.snap.tracks.iter().any(|tr| tr.playing_scene == sc as i8);
                            let (hr, hresp) = ui.allocate_exact_size(Vec2::new(scene_w, row_h), Sense::click());
                            let hresp = hresp.on_hover_text(format!(
                                "Scene {} · click launch/stop · right-click restart · shift add · ctrl FX",
                                sc + 1
                            ));
                            ui.painter().rect_filled(hr, 4.0, if on { t.accent.gamma_multiply(0.45) } else { t.bg_dark });
                            ui.painter().rect_stroke(hr, 4.0, st(1.0, if on { t.accent } else { t.muted.gamma_multiply(0.5) }), egui::StrokeKind::Inside);
                            ui.painter().text(hr.center(), egui::Align2::CENTER_CENTER, format!("{}", sc + 1), FontId::proportional(11.0), t.fg);
                            if hresp.clicked() {
                                if ui.input(|i| i.modifiers.shift) {
                                    self.send(Command::AddScene { scene: sc as u8 });
                                } else if ui.input(|i| i.modifiers.ctrl) {
                                    self.send(Command::OpenFxScene(sc as u8));
                                } else {
                                    self.send(Command::ToggleScene { scene: sc as u8 });
                                }
                            }
                            if hresp.secondary_clicked() {
                                self.send(Command::RestartScene { scene: sc as u8 });
                            }
                            for tr in 0..TRACKS {
                                let clip = self.snap.tracks.get(tr).and_then(|x| x.clips.get(sc));
                                let filled = clip.map(|c| c.kind != 0).unwrap_or(false);
                                let playing = self.snap.tracks.get(tr).map(|x| x.playing_scene == sc as i8).unwrap_or(false);
                                let looping = self.snap.tracks.get(tr).map(|x| x.clip_looping).unwrap_or(false);
                                let color = t.track_color(tr);
                                let (rect, resp) = ui.allocate_exact_size(Vec2::new(col_w, row_h), Sense::click());
                                let resp = resp.on_hover_text("Click: fire once · Right-click: loop · Shift-click: compose with pads");
                                let fill = if playing {
                                    color.gamma_multiply(0.55)
                                } else if filled {
                                    color.gamma_multiply(0.22)
                                } else {
                                    t.bg_dark
                                };
                                ui.painter().rect_filled(rect, 4.0, fill);
                                ui.painter().rect_stroke(
                                    rect,
                                    4.0,
                                    st(if looping && playing { 2.0 } else { 1.0 }, color.gamma_multiply(0.65)),
                                    egui::StrokeKind::Inside,
                                );
                                if filled {
                                    let fs = (row_h * 0.38).clamp(9.5, 13.0);
                                    ui.painter().text(
                                        rect.center(),
                                        egui::Align2::CENTER_CENTER,
                                        clip.map(|c| c.name.as_str()).unwrap_or(""),
                                        FontId::proportional(fs),
                                        t.fg,
                                    );
                                    if playing {
                                        let w = rect.width() * self.snap.tracks.get(tr).map(|x| x.clip_progress).unwrap_or(0.0);
                                        ui.painter().rect_filled(Rect::from_min_size(rect.min, Vec2::new(w, 3.0)), 0.0, t.fg);
                                    }
                                }
                                if resp.clicked() {
                                    if ui.input(|i| i.modifiers.shift) {
                                        self.send(Command::Select { track: tr, scene: sc });
                                        self.status = format!(
                                            "compose {} / scene {}",
                                            self.snap.tracks.get(tr).map(|x| x.name.as_str()).unwrap_or("?"),
                                            sc + 1
                                        );
                                    } else {
                                        self.send(Command::FireClip { track: tr as u8, scene: sc as u8, looping: false });
                                    }
                                }
                                if resp.secondary_clicked() {
                                    self.send(Command::FireClip { track: tr as u8, scene: sc as u8, looping: true });
                                }
                            }
                        });
                    }
                    ui.horizontal(|ui| {
                        ui.spacing_mut().item_spacing = Vec2::splat(gap);
                        let _ = ui.allocate_exact_size(Vec2::new(scene_w, gain_h), Sense::hover());
                        for tr in 0..TRACKS {
                            let g = self.snap.tracks.get(tr).map(|x| x.gain).unwrap_or(0.8);
                            let mute = self.snap.tracks.get(tr).map(|x| x.mute).unwrap_or(false);
                            let solo = self.snap.tracks.get(tr).map(|x| x.solo).unwrap_or(false);
                            let col = t.track_color(tr);
                            let c = if mute { t.red } else if solo { t.yellow } else { col };
                            let (cell, _) = ui.allocate_exact_size(Vec2::new(col_w, gain_h), Sense::hover());
                            let knob = (col_w.min(gain_h - 12.0)).clamp(22.0, 38.0);
                            let resp = rotary_in(
                                ui,
                                t,
                                "gain",
                                (g / 1.2).clamp(0.0, 1.0),
                                c,
                                knob,
                                cell,
                                tr,
                                "Track gain · drag adjust · click mute · right-click solo · ctrl-click open FX chain",
                            );
                            if resp.changed {
                                self.send(Command::TrackGain { track: tr as u8, value: resp.value * 1.2 });
                            }
                            if resp.clicked {
                                if ui.input(|i| i.modifiers.ctrl) {
                                    self.send(Command::OpenFxTrack(tr as u8));
                                } else {
                                    self.send(Command::Mute { track: tr as u8 });
                                }
                            }
                            if resp.secondary {
                                self.send(Command::Solo { track: tr as u8 });
                            }
                        }
                    });
                });
            });
        });
    }

    fn fx_row(&mut self, ui: &mut Ui, t: &Theme) {
        ui.horizontal(|ui| {
            let label = if self.snap.fx_view >= 100 {
                format!("scene {} fx", self.snap.fx_view - 99)
            } else {
                format!(
                    "{} fx",
                    self.snap
                        .tracks
                        .get(self.snap.fx_view as usize)
                        .map(|x| x.name.as_str())
                        .unwrap_or("track")
                )
            };
            ui.label(RichText::new(label).color(t.accent).strong());
            if pill(ui, t, "back (ESC)", false, t.fg).clicked() {
                self.send(Command::CloseFx);
            }
        });
        ui.horizontal_wrapped(|ui| {
            for (i, id) in FxId::all().iter().enumerate() {
                if pill(ui, t, id.name(), false, t.cyan).clicked() {
                    self.send(Command::FxAdd(i as u8));
                }
            }
        });
        egui::ScrollArea::vertical().show(ui, |ui| {
            for (i, (name, on, mix, p)) in self.snap.fx_slots.clone().into_iter().enumerate() {
                ui.horizontal(|ui| {
                    if pill(ui, t, &name, on, t.green).clicked() {
                        self.send(Command::FxToggle(i));
                    }
                    let mut m = mix;
                    if ui
                        .add(egui::Slider::new(&mut m, 0.0..=1.0).text("mix"))
                        .changed()
                    {
                        self.send(Command::FxMix { slot: i, value: m });
                    }
                    for (pi, &pval) in p.iter().enumerate().take(3) {
                        let mut v = pval;
                        if ui.add(egui::Slider::new(&mut v, 0.0..=1.0)).changed() {
                            self.send(Command::FxParam {
                                slot: i,
                                p: pi as u8,
                                value: v,
                            });
                        }
                    }
                });
            }
            if self.snap.fx_slots.is_empty() {
                ui.label(RichText::new("add a device — chain runs top to bottom").color(t.fg));
            }
        });
    }
}

fn split_artist_title(stem: &str) -> (String, String) {
    if let Some((a, b)) = stem.split_once(" - ") {
        (a.trim().into(), b.trim().into())
    } else {
        (String::new(), stem.to_string())
    }
}

fn parse_tags(stem: &str) -> (f32, String) {
    let mut bpm = 0.0f32;
    let mut key = "—".into();
    for tok in stem.split(|c: char| !c.is_ascii_alphanumeric()) {
        if let Ok(n) = tok.parse::<f32>() {
            if (60.0..200.0).contains(&n) {
                bpm = n;
            }
        }
        let u = tok.to_uppercase();
        if matches!(
            u.as_str(),
            "A" | "B"
                | "C"
                | "D"
                | "E"
                | "F"
                | "G"
                | "AM"
                | "BM"
                | "CM"
                | "DM"
                | "EM"
                | "FM"
                | "GM"
                | "A#"
                | "C#"
                | "D#"
                | "F#"
                | "G#"
                | "BB"
                | "DB"
                | "EB"
                | "GB"
                | "AB"
        ) && tok.len() <= 3
        {
            key = u;
        }
    }
    (bpm, key)
}

fn sort_crate(items: &mut [LibItem]) {
    items.sort_by(|a, b| {
        let ba = if a.bpm > 1.0 { a.bpm } else { 999.0 };
        let bb = if b.bpm > 1.0 { b.bpm } else { 999.0 };
        ba.partial_cmp(&bb)
            .unwrap_or(std::cmp::Ordering::Equal)
            .then_with(|| a.key.cmp(&b.key))
            .then_with(|| a.title.to_lowercase().cmp(&b.title.to_lowercase()))
    });
}

fn fmt_len(s: f32) -> String {
    if s <= 0.0 {
        "—".into()
    } else {
        format!("{}:{:02}", (s as u32) / 60, (s as u32) % 60)
    }
}

fn fmt_play(t: Option<SystemTime>) -> String {
    let Some(t) = t else { return "—".into() };
    let Ok(elapsed) = t.elapsed() else {
        return "just now".into();
    };
    let secs = elapsed.as_secs();
    if secs < 60 {
        "just now".into()
    } else if secs < 3600 {
        format!("{}m ago", secs / 60)
    } else if secs < 86_400 {
        format!("{}h ago", secs / 3600)
    } else {
        format!("{}d ago", secs / 86_400)
    }
}

fn scratch_metrics(w: f32, h: f32, fader_h: f32, gap: f32) -> (f32, f32, f32, f32) {
    let mut wave_h = (h - fader_h - gap).max(120.0);
    let mut sq = 26.0;
    let mut side_w = 0.0;
    let mut mid_w = 0.0;
    for _ in 0..12 {
        sq = (wave_h / 7.0).clamp(22.0, 34.0);
        let cue_w = 4.0 * (sq + 4.0) + 9.0;
        side_w = sq + gap + cue_w + gap + wave_h + gap + sq;
        mid_w = w - 2.0 * side_w - 2.0 * gap;
        if mid_w >= 120.0 {
            break;
        }
        wave_h *= 0.92;
        if wave_h < 120.0 {
            wave_h = 120.0;
            sq = (wave_h / 7.0).clamp(22.0, 34.0);
            let cue_w = 4.0 * (sq + 4.0) + 9.0;
            side_w = sq + gap + cue_w + gap + wave_h + gap + sq;
            mid_w = (w - 2.0 * side_w - 2.0 * gap).max(96.0);
            break;
        }
    }
    (sq, wave_h, side_w, mid_w.max(96.0))
}

fn st(width: f32, color: Color32) -> Stroke {
    Stroke { width, color }
}

fn pill(ui: &mut Ui, t: &Theme, text: &str, on: bool, accent: Color32) -> egui::Response {
    let fill = if on {
        accent.gamma_multiply(0.35)
    } else {
        t.bg_light
    };
    let stroke = if on {
        accent
    } else {
        t.muted.gamma_multiply(0.5)
    };
    let galley = ui.painter().layout_no_wrap(
        text.to_owned(),
        FontId::proportional(11.0),
        if on { t.fg_bright } else { t.fg },
    );
    let size = Vec2::new((galley.size().x + 12.0).max(28.0), 20.0);
    let (rect, resp) = ui.allocate_exact_size(size, Sense::click());
    ui.painter().rect_filled(rect, 4.0, fill);
    ui.painter()
        .rect_stroke(rect, 4.0, st(1.0, stroke), egui::StrokeKind::Inside);
    ui.painter().galley(
        Pos2::new(
            rect.center().x - galley.size().x * 0.5,
            rect.center().y - galley.size().y * 0.5,
        ),
        galley,
        t.fg,
    );
    resp
}

fn sq_btn(
    ui: &mut Ui,
    t: &Theme,
    text: &str,
    on: bool,
    accent: Color32,
    size: f32,
) -> egui::Response {
    let fill = if on {
        accent.gamma_multiply(0.4)
    } else {
        t.bg_light
    };
    let (rect, resp) = ui.allocate_exact_size(Vec2::splat(size), Sense::click());
    ui.painter().rect_filled(rect, 4.0, fill);
    ui.painter().rect_stroke(
        rect,
        4.0,
        st(
            1.0,
            if on {
                accent
            } else {
                t.muted.gamma_multiply(0.5)
            },
        ),
        egui::StrokeKind::Inside,
    );
    ui.painter().text(
        rect.center(),
        egui::Align2::CENTER_CENTER,
        text,
        FontId::proportional(11.0),
        t.fg,
    );
    resp
}

fn pad_btn(
    ui: &mut Ui,
    t: &Theme,
    text: &str,
    empty: bool,
    col: Color32,
    size: Vec2,
) -> egui::Response {
    let (rect, resp) = ui.allocate_exact_size(size, Sense::click_and_drag());
    ui.painter().rect_filled(
        rect,
        4.0,
        if empty {
            t.bg_darker
        } else {
            col.gamma_multiply(0.28)
        },
    );
    ui.painter().rect_stroke(
        rect,
        4.0,
        st(1.0, col.gamma_multiply(0.6)),
        egui::StrokeKind::Inside,
    );
    if !empty {
        ui.painter().text(
            rect.center(),
            egui::Align2::CENTER_CENTER,
            text,
            FontId::proportional(12.0),
            t.fg,
        );
    }
    resp
}

struct RotaryResp {
    value: f32,
    changed: bool,
    clicked: bool,
    secondary: bool,
}

#[allow(clippy::too_many_arguments)]
fn rotary_in(
    ui: &mut Ui,
    t: &Theme,
    label: &str,
    value: f32,
    col: Color32,
    size: f32,
    cell: Rect,
    id: usize,
    tooltip: &str,
) -> RotaryResp {
    let cx = cell.center().x;
    let cy = cell.center().y - 6.0;
    let knob = Rect::from_center_size(Pos2::new(cx, cy), Vec2::splat(size));
    let resp = ui
        .interact(knob, ui.id().with(("rotary", id)), Sense::click_and_drag())
        .on_hover_text(tooltip);
    let c = knob.center();
    let r = size * 0.38;
    ui.painter().circle_filled(c, r, t.bg_darker);
    ui.painter().circle_stroke(c, r, st(1.5, col));
    let ang = -2.2 + value.clamp(0.0, 1.0) * 4.4;
    let dir = Vec2::angled(ang);
    ui.painter()
        .line_segment([c, c + dir * (r - 3.0)], st(2.0, col));
    ui.painter().text(
        Pos2::new(cx, knob.bottom() + 1.0),
        egui::Align2::CENTER_TOP,
        label,
        FontId::proportional(9.0),
        t.fg_dim,
    );
    let mut out = RotaryResp {
        value,
        changed: false,
        clicked: resp.clicked(),
        secondary: resp.secondary_clicked(),
    };
    if resp.dragged() {
        out.value = (value - resp.drag_delta().y * 0.01).clamp(0.0, 1.0);
        out.changed = true;
    }
    out
}

fn rotary(
    ui: &mut Ui,
    t: &Theme,
    label: &str,
    value: f32,
    col: Color32,
    size: f32,
    tooltip: &str,
) -> RotaryResp {
    ui.vertical(|ui| {
        ui.set_width(size);
        let (rect, resp) = ui.allocate_exact_size(Vec2::splat(size), Sense::click_and_drag());
        let resp = resp.on_hover_text(tooltip);
        let c = rect.center();
        let r = size * 0.38;
        ui.painter().circle_filled(c, r, t.bg_darker);
        ui.painter().circle_stroke(c, r, st(1.5, col));
        let ang = -2.2 + value.clamp(0.0, 1.0) * 4.4;
        let dir = Vec2::angled(ang);
        ui.painter()
            .line_segment([c, c + dir * (r - 3.0)], st(2.0, col));
        ui.label(RichText::new(label).size(9.0).color(t.fg_dim));
        let mut out = RotaryResp {
            value,
            changed: false,
            clicked: resp.clicked(),
            secondary: resp.secondary_clicked(),
        };
        if resp.dragged() {
            out.value = (value - resp.drag_delta().y * 0.01).clamp(0.0, 1.0);
            out.changed = true;
        }
        out
    })
    .inner
}

struct PlatterHit {
    click: bool,
    right_click: bool,
    shift_click: bool,
}

fn platter(
    ui: &mut Ui,
    t: &Theme,
    snap: &crate::engine::DeckSnap,
    col: Color32,
    size: f32,
    mut on_jog: impl FnMut(f32, bool),
) -> PlatterHit {
    let (rect, resp) = ui.allocate_exact_size(Vec2::splat(size), Sense::click_and_drag());
    let resp = resp.on_hover_text(
        "Click: play/pause · Right-click: cue · Drag: scratch · Shift-click: unload",
    );
    let c = rect.center();
    let r = size * 0.47;
    let p = ui.painter();
    p.circle_filled(c, r, t.bg_darker);
    p.circle_stroke(c, r, st(2.0, col.gamma_multiply(0.85)));
    for i in 6..16 {
        p.circle_stroke(
            c,
            r * i as f32 / 18.0,
            st(0.5, t.muted.gamma_multiply(0.35)),
        );
    }
    p.circle_filled(c, r * 0.38, col.gamma_multiply(0.28));
    let bpm = platter_bpm(snap);
    let remain = platter_remain(snap);
    p.text(
        c + Vec2::new(0.0, -8.0),
        egui::Align2::CENTER_CENTER,
        format!("{bpm:.1}"),
        FontId::proportional((size * 0.11).clamp(12.0, 18.0)),
        t.fg_bright,
    );
    p.text(
        c + Vec2::new(0.0, 10.0),
        egui::Align2::CENTER_CENTER,
        remain,
        FontId::monospace((size * 0.08).clamp(10.0, 14.0)),
        t.accent,
    );
    let angle = if snap.frames > 1.0 {
        (snap.pos / snap.frames) as f32 * std::f32::consts::TAU * 18.0
    } else {
        0.0
    };
    let dir = Vec2::angled(angle);
    p.line_segment([c + dir * 10.0, c + dir * (r - 4.0)], st(2.0, t.accent));
    if snap.playing {
        p.circle_filled(c + dir * (r - 7.0), 3.0, t.green);
    }
    let dragging = resp.dragged_by(PointerButton::Primary) && resp.drag_delta().length() > 1.5;
    if dragging {
        if let Some(pos) = resp.interact_pointer_pos() {
            let v = pos - c;
            if v.length() > 4.0 {
                let tangent = Vec2::new(-v.y, v.x).normalized();
                on_jog(resp.drag_delta().dot(tangent) / r, true);
            }
        }
    } else if resp.drag_stopped() {
        on_jog(0.0, false);
    }
    let shift = ui.input(|i| i.modifiers.shift);
    PlatterHit {
        click: resp.clicked() && !shift,
        right_click: resp.secondary_clicked(),
        shift_click: resp.clicked() && shift,
    }
}

fn vertical_wave(
    ui: &mut Ui,
    t: &Theme,
    snap: &crate::engine::DeckSnap,
    col: Color32,
    w: f32,
    h: f32,
    mut on_seek: impl FnMut(f32),
) {
    let (rect, resp) = ui.allocate_exact_size(Vec2::new(w, h), Sense::click_and_drag());
    let p = ui.painter_at(rect);
    p.rect_filled(rect, 4.0, t.bg_darker);
    if snap.peaks.is_empty() || snap.frames < 1.0 || snap.duration <= 0.01 {
        p.text(
            rect.center(),
            egui::Align2::CENTER_CENTER,
            "wave",
            FontId::proportional(10.0),
            t.muted,
        );
        return;
    }
    let pos_s = (snap.pos / snap.frames) as f32 * snap.duration;
    let half = 3.5;
    let start_s = (pos_s - half).max(0.0);
    let end_s = (start_s + half * 2.0).min(snap.duration);
    let n = snap.peaks.len() as f32;
    let a = ((start_s / snap.duration) * n) as usize;
    let b = (((end_s / snap.duration) * n) as usize)
        .max(a + 1)
        .min(snap.peaks.len());
    let mid = rect.center().x;
    let hw = rect.width() * 0.46;
    let span = (b - a).max(1);
    let step = (span as f32 / rect.height().max(1.0)).ceil().max(1.0) as usize;
    let mut k = 0usize;
    let mut i = a;
    while i < b {
        let y = rect.top() + k as f32 * step as f32 / span as f32 * rect.height();
        let pk = snap.peaks[i];
        p.line_segment(
            [Pos2::new(mid, y), Pos2::new(mid - pk[0] * hw, y)],
            st(1.0, t.red.gamma_multiply(0.9)),
        );
        p.line_segment(
            [Pos2::new(mid, y), Pos2::new(mid + pk[1] * hw, y)],
            st(1.0, t.green.gamma_multiply(0.85)),
        );
        p.line_segment(
            [
                Pos2::new(mid - pk[2] * hw * 0.35, y),
                Pos2::new(mid + pk[2] * hw * 0.35, y),
            ],
            st(1.0, col.gamma_multiply(0.5)),
        );
        i += step;
        k += 1;
    }
    let play_y = rect.top() + ((pos_s - start_s) / (end_s - start_s).max(0.001)) * rect.height();
    p.line_segment(
        [
            Pos2::new(rect.left(), play_y),
            Pos2::new(rect.right(), play_y),
        ],
        st(1.6, t.accent),
    );
    if resp.clicked() || resp.dragged() {
        if let Some(pos) = resp.interact_pointer_pos() {
            let u = ((pos.y - rect.top()) / rect.height()).clamp(0.0, 1.0);
            let tsec = start_s + u * (end_s - start_s);
            on_seek((tsec / snap.duration).clamp(0.0, 1.0));
        }
    }
}

#[allow(clippy::too_many_arguments)]
fn fader(
    ui: &mut Ui,
    t: &Theme,
    value: f32,
    max: f32,
    meter: f32,
    col: Color32,
    width: f32,
    height: f32,
) -> Option<f32> {
    let (rect, resp) = ui.allocate_exact_size(Vec2::new(width, height), Sense::click_and_drag());
    let p = ui.painter();
    let track = Rect::from_center_size(rect.center(), Vec2::new(7.0, rect.height() - 8.0));
    p.rect_filled(track, 3.0, t.bg_darker);
    let mh = track.height() * meter.clamp(0.0, 1.0);
    p.rect_filled(
        Rect::from_min_max(
            Pos2::new(track.right() + 2.0, track.bottom() - mh),
            Pos2::new(track.right() + 5.0, track.bottom()),
        ),
        1.0,
        t.green,
    );
    let y = track.bottom() - (value / max.max(0.001)).clamp(0.0, 1.0) * track.height();
    p.rect_filled(
        Rect::from_center_size(Pos2::new(rect.center().x, y), Vec2::new(16.0, 7.0)),
        2.0,
        col,
    );
    if resp.clicked() || resp.dragged() {
        if let Some(pos) = resp.interact_pointer_pos() {
            return Some((1.0 - (pos.y - track.top()) / track.height()).clamp(0.0, 1.0) * max);
        }
    }
    None
}

fn xfader(ui: &mut Ui, t: &Theme, width: f32, height: f32, value: &mut f32) -> bool {
    let (rect, resp) = ui.allocate_exact_size(Vec2::new(width, height), Sense::click_and_drag());
    let resp = resp.on_hover_text("Crossfader A / B (keyboard: [ and ])");
    let p = ui.painter();
    p.rect_filled(rect, 4.0, t.bg_darker);
    p.text(
        rect.left_center() + Vec2::new(6.0, 0.0),
        egui::Align2::LEFT_CENTER,
        "A",
        FontId::proportional(10.0),
        t.track_color(0),
    );
    p.text(
        rect.right_center() - Vec2::new(6.0, 0.0),
        egui::Align2::RIGHT_CENTER,
        "B",
        FontId::proportional(10.0),
        t.track_color(1),
    );
    let x = rect.left() + 16.0 + value.clamp(0.0, 1.0) * (rect.width() - 32.0);
    p.rect_filled(
        Rect::from_center_size(Pos2::new(x, rect.center().y), Vec2::new(12.0, 14.0)),
        2.0,
        t.accent,
    );
    if resp.clicked() || resp.dragged() {
        if let Some(pos) = resp.interact_pointer_pos() {
            *value = ((pos.x - rect.left() - 16.0) / (rect.width() - 32.0)).clamp(0.0, 1.0);
            return true;
        }
    }
    false
}

fn platter_bpm(snap: &crate::engine::DeckSnap) -> f32 {
    let span = match snap.pitch_range {
        1 => 0.16,
        2 => 0.50,
        _ => 0.08,
    };
    let rate = 1.0 + (snap.pitch - 0.5) * 2.0 * span;
    snap.bpm.max(0.0) * rate
}

fn platter_remain(snap: &crate::engine::DeckSnap) -> String {
    if snap.frames < 1.0 || snap.duration <= 0.01 {
        return "—:——".into();
    }
    let left = snap.duration * (1.0 - (snap.pos / snap.frames) as f32).clamp(0.0, 1.0);
    let span = match snap.pitch_range {
        1 => 0.16,
        2 => 0.50,
        _ => 0.08,
    };
    let rate = (1.0 + (snap.pitch - 0.5) * 2.0 * span).max(0.05);
    let s = left / rate;
    let m = (s as u32) / 60;
    let sec = s % 60.0;
    format!("-{m}:{sec:04.1}")
}

fn eq_to_knob(g: f32) -> f32 {
    if g <= 1.0 {
        (g.max(0.0)).powf(1.0 / 1.4) * 0.5
    } else {
        0.5 + (g - 1.0) / 2.4 * 0.5
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[cfg(unix)]
    use std::os::unix::fs::symlink;

    fn key_ev(key: Key, mods: egui::Modifiers) -> egui::Event {
        egui::Event::Key {
            key,
            physical_key: None,
            pressed: true,
            repeat: false,
            modifiers: mods,
        }
    }

    #[test]
    fn builtin_crate_source_dispatches_load_builtin_not_file_decode() {
        let items = builtin_crate_items();
        assert_eq!(items.len(), 2);
        assert_eq!(
            plan_crate_load(&items[0].source, 0),
            CrateLoadAction::Builtin { deck: 0, stem: 0 }
        );
        assert_eq!(
            plan_crate_load(&items[1].source, 1),
            CrateLoadAction::Builtin { deck: 1, stem: 1 }
        );
        let p = PathBuf::from("/music/test.wav");
        assert_eq!(
            plan_crate_load(&LibSource::File(p.clone()), 0),
            CrateLoadAction::Decode { deck: 0, path: p }
        );
    }

    #[cfg(unix)]
    #[test]
    fn scan_music_dirs_deduplicates_symlinked_roots_and_sorts() {
        let nanos = SystemTime::now()
            .duration_since(SystemTime::UNIX_EPOCH)
            .unwrap()
            .as_nanos();
        let base =
            std::env::temp_dir().join(format!("omatainer-scan-{}-{nanos}", std::process::id()));
        let music = base.join("Music");
        let link = base.join("music");
        std::fs::create_dir_all(&music).unwrap();
        std::fs::write(music.join("Artist - Fast Track 132 Am.wav"), b"fake").unwrap();
        std::fs::write(music.join("Artist - Warmup 118 C.wav"), b"fake").unwrap();
        std::fs::write(music.join("notes.txt"), b"ignore").unwrap();
        symlink(&music, &link).unwrap();

        let items = scan_music_dirs(&[music, link]);
        // 2 builtins (124 bpm) + 2 deduplicated wavs (118 bpm, 132 bpm)
        assert_eq!(items.len(), 4);
        let bpms: Vec<i32> = items.iter().map(|i| i.bpm.round() as i32).collect();
        assert_eq!(bpms, vec![118, 124, 124, 132]);

        let _ = std::fs::remove_dir_all(&base);
    }

    #[cfg(unix)]
    #[test]
    fn scan_music_dirs_handles_symlinks_loops_hardlinks_deterministically() {
        let nanos = SystemTime::now()
            .duration_since(SystemTime::UNIX_EPOCH)
            .unwrap()
            .as_nanos();
        let base = std::env::temp_dir().join(format!(
            "omatainer-scan-edge-{}-{nanos}",
            std::process::id()
        ));
        let music = base.join("Music");
        let sub = music.join("sub");
        std::fs::create_dir_all(&sub).unwrap();

        // Hardlink pair in same dir -> deterministic lexicographically first winner ("Alpha")
        let alpha = music.join("Artist - Alpha 128 Am.wav");
        let zeta_hl = music.join("Artist - Zeta 128 Am.wav");
        std::fs::write(&alpha, b"audio-1").unwrap();
        std::fs::hard_link(&alpha, &zeta_hl).unwrap();

        // File + symlink to same file -> deterministic lexicographically first winner ("Beta")
        let beta = music.join("Artist - Beta 130 C.wav");
        let sym_beta = music.join("Artist - SymBeta 130 C.wav");
        std::fs::write(&beta, b"audio-2").unwrap();
        symlink(&beta, &sym_beta).unwrap();

        // Case-insensitive extension
        let upper = music.join("Artist - Upper 126 Dm.WAV");
        std::fs::write(&upper, b"audio-3").unwrap();

        // Broken symlink, file symlink cycle, directory symlink cycle, and symlink-to-dir named *.wav
        symlink(music.join("missing.wav"), music.join("broken.wav")).unwrap();
        symlink(music.join("loop_b.wav"), music.join("loop_a.wav")).unwrap();
        symlink(music.join("loop_a.wav"), music.join("loop_b.wav")).unwrap();
        symlink(&music, sub.join("dir_cycle")).unwrap();
        symlink(&sub, music.join("dir_alias.wav")).unwrap();

        let items = scan_music_dirs(&[music]);
        let files: Vec<&PathBuf> = items
            .iter()
            .filter_map(|i| match &i.source {
                LibSource::File(p) => Some(p),
                LibSource::Builtin(_) => None,
            })
            .collect();
        assert_eq!(files.len(), 3, "unexpected scanned files: {files:?}");
        assert!(files.contains(&&alpha), "hardlink dedup must pick Alpha");
        assert!(!files.contains(&&zeta_hl), "hardlink duplicate Zeta leaked");
        assert!(files.contains(&&beta), "symlink dedup must pick Beta");
        assert!(
            !files.contains(&&sym_beta),
            "symlink duplicate SymBeta leaked"
        );
        assert!(files.contains(&&upper), "uppercase .WAV should be scanned");

        let _ = std::fs::remove_dir_all(&base);
    }

    #[test]
    fn fmt_play_renders_human_readable_relative_time() {
        assert_eq!(fmt_play(None), "—");
        assert_eq!(fmt_play(Some(SystemTime::now())), "just now");
        assert_eq!(
            fmt_play(Some(SystemTime::now() - Duration::from_secs(125))),
            "2m ago"
        );
        assert_eq!(
            fmt_play(Some(SystemTime::now() - Duration::from_secs(7300))),
            "2h ago"
        );
        assert_eq!(
            fmt_play(Some(SystemTime::now() - Duration::from_secs(172_900))),
            "2d ago"
        );
    }

    #[test]
    fn shortcuts_suppressed_while_typing_except_escape_focus_surrender() {
        let none = egui::Modifiers::NONE;
        let typing_events = vec![
            key_ev(Key::Space, none),
            key_ev(Key::Q, none),
            key_ev(Key::P, none),
            key_ev(Key::Num1, none),
        ];
        assert!(
            resolve_key_actions(&typing_events, none, true, false, false, false, 0.5, 0).is_empty()
        );

        let esc = vec![key_ev(Key::Escape, none)];
        assert!(matches!(
            resolve_key_actions(&esc, none, true, true, false, true, 0.5, 0).as_slice(),
            [UiAction::SurrenderTextFocus]
        ));
    }

    #[test]
    fn escape_priority_closes_dialogs_before_fx() {
        let none = egui::Modifiers::NONE;
        let esc = vec![key_ev(Key::Escape, none)];
        assert!(matches!(
            resolve_key_actions(&esc, none, false, true, false, true, 0.5, 0).as_slice(),
            [UiAction::CloseDialogs]
        ));
        let fx_actions = resolve_key_actions(&esc, none, false, false, false, true, 0.5, 0);
        assert!(matches!(
            fx_actions.as_slice(),
            [UiAction::Send(Command::CloseFx)]
        ));
    }

    #[test]
    fn question_mark_does_not_double_toggle_in_same_frame() {
        let shift = egui::Modifiers {
            shift: true,
            ..egui::Modifiers::NONE
        };
        let events = vec![key_ev(Key::Slash, shift), egui::Event::Text("?".into())];
        let actions = resolve_key_actions(&events, shift, false, false, false, false, 0.5, 0);
        assert!(matches!(actions.as_slice(), [UiAction::ToggleKeys]));
    }

    #[test]
    fn restored_shortcuts_cover_scenes_sync_xfader_and_deck_load() {
        let none = egui::Modifiers::NONE;
        let shift = egui::Modifiers {
            shift: true,
            ..none
        };

        let s1 = resolve_key_actions(
            &[key_ev(Key::Num1, none)],
            none,
            false,
            false,
            false,
            false,
            0.5,
            0,
        );
        assert!(matches!(
            s1.as_slice(),
            [UiAction::Send(Command::LaunchScene { scene: 0 })]
        ));

        let s8 = resolve_key_actions(
            &[key_ev(Key::Num8, none)],
            none,
            false,
            false,
            false,
            false,
            0.5,
            0,
        );
        assert!(matches!(
            s8.as_slice(),
            [UiAction::Send(Command::LaunchScene { scene: 7 })]
        ));

        let sync_a = resolve_key_actions(
            &[key_ev(Key::W, none)],
            none,
            false,
            false,
            false,
            false,
            0.5,
            1,
        );
        assert!(matches!(
            sync_a.as_slice(),
            [
                UiAction::Send(Command::SelectDeck(0)),
                UiAction::Send(Command::DeckSync { deck: 0 })
            ]
        ));

        let sync_b = resolve_key_actions(
            &[key_ev(Key::O, none)],
            none,
            false,
            false,
            false,
            false,
            0.5,
            0,
        );
        assert!(matches!(
            sync_b.as_slice(),
            [
                UiAction::Send(Command::SelectDeck(1)),
                UiAction::Send(Command::DeckSync { deck: 1 })
            ]
        ));

        let xf_l = resolve_key_actions(
            &[key_ev(Key::OpenBracket, none)],
            none,
            false,
            false,
            false,
            false,
            0.5,
            0,
        );
        assert!(
            matches!(xf_l.as_slice(), [UiAction::Send(Command::Xfader(v))] if (*v - 0.45).abs() < 1e-4)
        );

        let xf_r = resolve_key_actions(
            &[key_ev(Key::CloseBracket, none)],
            none,
            false,
            false,
            false,
            false,
            0.5,
            0,
        );
        assert!(
            matches!(xf_r.as_slice(), [UiAction::Send(Command::Xfader(v))] if (*v - 0.55).abs() < 1e-4)
        );

        let load_active = resolve_key_actions(
            &[key_ev(Key::F, none)],
            none,
            false,
            false,
            false,
            false,
            0.5,
            0,
        );
        assert!(matches!(
            load_active.as_slice(),
            [UiAction::LoadSelected(0)]
        ));

        let load_b = resolve_key_actions(
            &[key_ev(Key::F, shift)],
            shift,
            false,
            false,
            false,
            false,
            0.5,
            0,
        );
        assert!(matches!(load_b.as_slice(), [UiAction::LoadSelected(1)]));
    }

    #[test]
    fn plugin_manifest_version_matches_cargo_pkg_version() {
        let manifest_path =
            std::path::Path::new(env!("CARGO_MANIFEST_DIR")).join("plugin/manifest.json");
        let raw = std::fs::read_to_string(manifest_path).unwrap();
        let v: serde_json::Value = serde_json::from_str(&raw).unwrap();
        assert_eq!(v["version"].as_str(), Some(env!("CARGO_PKG_VERSION")));
    }

    #[test]
    fn readme_documents_core_shortcuts_and_screenshots() {
        let readme_path = std::path::Path::new(env!("CARGO_MANIFEST_DIR")).join("README.md");
        let raw = std::fs::read_to_string(readme_path).unwrap();
        for token in [
            "SPACE",
            "1–8",
            "Q",
            "P",
            "F1",
            "Ctrl+M",
            "Ctrl+F",
            "Shift+F",
            "ESC",
            "docs/screenshots/omatainer-main.png",
            "docs/screenshots/omatainer-fx.png",
            "docs/screenshots/omatainer-bar-widget.png",
        ] {
            assert!(
                raw.contains(token),
                "README.md missing expected token: {token}"
            );
        }
    }
}
