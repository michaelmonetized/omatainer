use egui::{Color32, CornerRadius, FontData, FontDefinitions, FontFamily, Stroke, Style, Visuals};
use std::fs;
use std::io::Read;
use std::path::{Path, PathBuf};
use std::sync::mpsc;
use std::sync::Arc;
use std::time::SystemTime;

const MAX_FONT_BYTES: u64 = 32 * 1024 * 1024;

#[derive(Clone, Debug)]
pub struct Theme {
    pub bg: Color32,
    pub bg_dark: Color32,
    pub bg_darker: Color32,
    pub bg_light: Color32,
    pub fg: Color32,
    pub fg_dim: Color32,
    pub fg_bright: Color32,
    pub accent: Color32,
    pub red: Color32,
    pub green: Color32,
    pub yellow: Color32,
    pub blue: Color32,
    pub magenta: Color32,
    pub cyan: Color32,
    pub orange: Color32,
    pub selection: Color32,
    pub muted: Color32,
    pub font: String,
    pub font_size: f32,
    pub rounding: f32,
    pub path: Option<PathBuf>,
    canonical_dir: Option<PathBuf>,
    colors_mtime: Option<SystemTime>,
    shell_mtime: Option<SystemTime>,
}

impl Default for Theme {
    fn default() -> Self {
        Self {
            bg: rgb(0x1e, 0x1e, 0x2e),
            bg_dark: rgb(0x16, 0x16, 0x22),
            bg_darker: rgb(0x10, 0x10, 0x19),
            bg_light: rgb(0x31, 0x32, 0x44),
            fg: rgb(0xcd, 0xd6, 0xf4),
            fg_dim: rgb(0x6c, 0x70, 0x86),
            fg_bright: rgb(0xcd, 0xd6, 0xf4),
            accent: rgb(0x89, 0xb4, 0xfa),
            red: rgb(0xf3, 0x8b, 0xa8),
            green: rgb(0xa6, 0xe3, 0xa1),
            yellow: rgb(0xf9, 0xe2, 0xaf),
            blue: rgb(0x89, 0xb4, 0xfa),
            magenta: rgb(0xf5, 0xc2, 0xe7),
            cyan: rgb(0x94, 0xe2, 0xd5),
            orange: rgb(0xf6, 0xb6, 0xab),
            selection: rgb(0x45, 0x47, 0x5a),
            muted: rgb(0x58, 0x5b, 0x70),
            font: "JetBrainsMono Nerd Font".into(),
            font_size: 12.0,
            rounding: 6.0,
            path: theme_dir().map(|d| d.join("colors.toml")),
            canonical_dir: None,
            colors_mtime: None,
            shell_mtime: None,
        }
    }
}

impl Theme {
    pub fn load() -> Self {
        let mut t = Self::default();
        t.reload();
        t
    }

    pub fn maybe_reload(&mut self) -> bool {
        let dir = theme_dir();
        self.maybe_reload_from(dir.as_deref())
    }

    pub fn maybe_reload_from(&mut self, dir: Option<&Path>) -> bool {
        let Some(dir) = dir else {
            return false;
        };
        let canonical = fs::canonicalize(dir).ok();
        let colors_path = dir.join("colors.toml");
        let shell_path = dir.join("shell.toml");
        let colors_mtime = fs::metadata(&colors_path)
            .ok()
            .and_then(|m| m.modified().ok());
        let shell_mtime = fs::metadata(&shell_path)
            .ok()
            .and_then(|m| m.modified().ok());
        if canonical != self.canonical_dir
            || colors_mtime != self.colors_mtime
            || shell_mtime != self.shell_mtime
        {
            self.reload_from(Some(dir));
            true
        } else {
            false
        }
    }

    pub fn reload(&mut self) {
        let dir = theme_dir();
        self.reload_from(dir.as_deref());
    }

    pub fn reload_from(&mut self, dir: Option<&Path>) {
        let prev_font = self.font.clone();
        *self = Self::default();
        self.font = prev_font;

        let Some(dir) = dir else {
            self.path = None;
            return;
        };
        self.canonical_dir = fs::canonicalize(dir).ok();
        let colors_path = dir.join("colors.toml");
        let shell_path = dir.join("shell.toml");
        self.path = Some(colors_path.clone());
        self.colors_mtime = fs::metadata(&colors_path)
            .ok()
            .and_then(|m| m.modified().ok());
        self.shell_mtime = fs::metadata(&shell_path)
            .ok()
            .and_then(|m| m.modified().ok());

        if let Ok(raw) = fs::read_to_string(&colors_path) {
            if let Ok(v) = raw.parse::<toml::Value>() {
                self.bg = hex_of(&v, "background", self.bg);
                self.bg_dark = hex_of(&v, "dark_background", self.bg_dark);
                self.bg_darker = hex_of(&v, "darker_background", self.bg_darker);
                self.bg_light = hex_of(&v, "lighter_background", self.bg_light);
                self.fg = hex_of(&v, "foreground", self.fg);
                self.fg_dim = hex_of(&v, "dark_foreground", self.fg_dim);
                self.fg_bright = hex_of(&v, "bright_foreground", self.fg_bright);
                self.accent = hex_of(&v, "accent", self.accent);
                self.red = hex_of(&v, "red", self.red);
                self.green = hex_of(&v, "green", self.green);
                self.yellow = hex_of(&v, "yellow", self.yellow);
                self.blue = hex_of(&v, "blue", self.blue);
                self.magenta = hex_of(&v, "magenta", self.magenta);
                self.cyan = hex_of(&v, "cyan", self.cyan);
                self.orange = hex_of(&v, "orange", self.orange);
                self.selection = hex_of(&v, "selection", self.selection);
                self.muted = hex_of(&v, "muted", self.muted);
            }
        }
        if let Ok(raw) = fs::read_to_string(&shell_path) {
            if let Ok(v) = raw.parse::<toml::Value>() {
                if let Some(n) = v
                    .get("font")
                    .and_then(|f| f.get("base-size"))
                    .and_then(|x| x.as_float().or_else(|| x.as_integer().map(|i| i as f64)))
                {
                    if n > 0.0 {
                        self.font_size = n as f32;
                    }
                }
            }
        }
    }

    pub fn apply(&self, ctx: &egui::Context) {
        let mut style = Style {
            visuals: Visuals {
                dark_mode: true,
                override_text_color: Some(self.fg),
                panel_fill: self.bg,
                window_fill: self.bg,
                faint_bg_color: self.bg_dark,
                extreme_bg_color: self.bg_darker,
                code_bg_color: self.bg_dark,
                hyperlink_color: self.accent,
                selection: egui::style::Selection {
                    bg_fill: self.accent.gamma_multiply(0.35),
                    stroke: st(1.0, self.accent),
                },
                widgets: egui::style::Widgets {
                    noninteractive: widget(self.bg_dark, self.fg_dim, self.muted),
                    inactive: widget(self.bg_light, self.fg, self.muted),
                    hovered: widget(self.selection, self.fg_bright, self.accent),
                    active: widget(
                        self.accent.gamma_multiply(0.25),
                        self.fg_bright,
                        self.accent,
                    ),
                    open: widget(self.bg_light, self.fg, self.accent),
                },
                window_corner_radius: CornerRadius::same(0),
                window_stroke: st(0.0, self.bg),
                menu_corner_radius: CornerRadius::same(self.rounding as u8),
                ..Visuals::dark()
            },
            ..Style::default()
        };
        style.spacing.item_spacing = egui::vec2(6.0, 4.0);
        style.spacing.button_padding = egui::vec2(8.0, 4.0);
        style.spacing.window_margin = egui::Margin::same(8);
        style.visuals.widgets.inactive.corner_radius = CornerRadius::same(self.rounding as u8);
        style.visuals.widgets.hovered.corner_radius = CornerRadius::same(self.rounding as u8);
        style.visuals.widgets.active.corner_radius = CornerRadius::same(self.rounding as u8);
        ctx.set_style(style);
    }

    pub fn track_color(&self, i: usize) -> Color32 {
        const ORDER: [&str; 8] = [
            "accent", "red", "green", "yellow", "magenta", "cyan", "orange", "blue",
        ];
        match ORDER[i % 8] {
            "accent" => self.accent,
            "red" => self.red,
            "green" => self.green,
            "yellow" => self.yellow,
            "magenta" => self.magenta,
            "cyan" => self.cyan,
            "orange" => self.orange,
            _ => self.blue,
        }
    }
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct LoadedFont {
    pub path: PathBuf,
    pub index: u32,
    pub bytes: Vec<u8>,
}

#[derive(Clone, Debug)]
pub struct FontBundle {
    pub font_name: String,
    pub primary: Option<LoadedFont>,
    pub symbol_fallback: Option<LoadedFont>,
}

pub struct FontWorker {
    req_tx: mpsc::SyncSender<()>,
    res_rx: mpsc::Receiver<FontBundle>,
    installed_key: Option<(PathBuf, u32)>,
}

impl FontWorker {
    pub fn spawn(ctx: egui::Context, default_font: String) -> Self {
        let (req_tx, req_rx) = mpsc::sync_channel::<()>(1);
        let (res_tx, res_rx) = mpsc::channel::<FontBundle>();
        let _ = std::thread::Builder::new()
            .name("omatainer-font".into())
            .spawn(move || {
                while req_rx.recv().is_ok() {
                    while req_rx.try_recv().is_ok() {}
                    let bundle = resolve_font_bundle(&default_font);
                    if res_tx.send(bundle).is_err() {
                        break;
                    }
                    ctx.request_repaint();
                }
            });
        let worker = Self {
            req_tx,
            res_rx,
            installed_key: None,
        };
        worker.request_reload();
        worker
    }

    pub fn request_reload(&self) {
        let _ = self.req_tx.try_send(());
    }

    pub fn poll_and_apply(&mut self, ctx: &egui::Context, theme: &mut Theme) {
        let mut latest = None;
        while let Ok(bundle) = self.res_rx.try_recv() {
            latest = Some(bundle);
        }
        let Some(bundle) = latest else {
            return;
        };
        if !bundle.font_name.is_empty() {
            theme.font.clone_from(&bundle.font_name);
        }
        let next_key = bundle.primary.as_ref().map(|f| (f.path.clone(), f.index));
        if next_key == self.installed_key && self.installed_key.is_some() {
            return;
        }
        apply_font_bundle(ctx, &bundle);
        self.installed_key = next_key;
    }
}

fn apply_font_bundle(ctx: &egui::Context, bundle: &FontBundle) {
    let mut fonts = FontDefinitions::default();
    if let Some(primary) = &bundle.primary {
        let mut data = FontData::from_owned(primary.bytes.clone());
        data.index = primary.index;
        fonts.font_data.insert("omarchy-ui".into(), Arc::new(data));
        if let Some(fam) = fonts.families.get_mut(&FontFamily::Proportional) {
            fam.insert(0, "omarchy-ui".into());
        }
        if let Some(fam) = fonts.families.get_mut(&FontFamily::Monospace) {
            fam.insert(0, "omarchy-ui".into());
        }
    }
    if let Some(sym) = &bundle.symbol_fallback {
        let mut data = FontData::from_owned(sym.bytes.clone());
        data.index = sym.index;
        fonts.font_data.insert("omarchy-sym".into(), Arc::new(data));
        if let Some(fam) = fonts.families.get_mut(&FontFamily::Proportional) {
            fam.push("omarchy-sym".into());
        }
        if let Some(fam) = fonts.families.get_mut(&FontFamily::Monospace) {
            fam.push("omarchy-sym".into());
        }
    }
    if fonts.font_data.contains_key("Hack") {
        if let Some(fam) = fonts.families.get_mut(&FontFamily::Proportional) {
            if !fam.iter().any(|name| name == "Hack") {
                fam.push("Hack".into());
            }
        }
    }
    ctx.set_fonts(fonts);
}

fn resolve_font_bundle(default_font: &str) -> FontBundle {
    let mut font_name = default_font.to_string();
    if let Ok(out) = std::process::Command::new("omarchy")
        .args(["font", "current"])
        .output()
    {
        if out.status.success() {
            let s = String::from_utf8_lossy(&out.stdout).trim().to_string();
            if is_valid_font_name(&s) {
                font_name = s;
            }
        }
    }

    let primary = load_font_by_family(&font_name)
        .or_else(|| load_font_by_family("JetBrainsMono Nerd Font"))
        .or_else(|| load_font_by_family("DejaVu Sans Mono"))
        .or_else(|| {
            load_validated_font_file(
                Path::new("/usr/share/fonts/TTF/JetBrainsMonoNerdFont-Regular.ttf"),
                0,
            )
        });

    let primary_path = primary.as_ref().map(|f| f.path.as_path());
    let symbol_fallback = load_font_by_charset(":charset=21bb,21c4")
        .filter(|f| primary_path != Some(f.path.as_path()))
        .or_else(|| load_font_by_family("Adwaita Mono"))
        .or_else(|| load_font_by_family("Noto Sans Symbols 2"))
        .or_else(|| load_font_by_family("DejaVu Sans"))
        .filter(|f| primary_path != Some(f.path.as_path()));

    FontBundle {
        font_name,
        primary,
        symbol_fallback,
    }
}

pub fn is_valid_font_name(name: &str) -> bool {
    let s = name.trim();
    if s.is_empty() || s.len() > 128 || s.starts_with('-') {
        return false;
    }
    !s.chars()
        .any(|c| c.is_control() || matches!(c, '\0' | ':' | '=' | ','))
}

pub fn is_supported_font_format(fmt: &str) -> bool {
    matches!(fmt.trim().to_ascii_lowercase().as_str(), "truetype" | "cff")
}

#[cfg(test)]
pub fn is_valid_sfnt_bytes(bytes: &[u8]) -> bool {
    is_valid_sfnt_bytes_for_index(bytes, 0)
}

pub fn is_valid_sfnt_bytes_for_index(bytes: &[u8], index: u32) -> bool {
    if bytes.len() < 12 || bytes.len() as u64 > MAX_FONT_BYTES {
        return false;
    }
    match &bytes[0..4] {
        b"ttcf" => {
            let num_fonts = u32::from_be_bytes([bytes[8], bytes[9], bytes[10], bytes[11]]);
            index < num_fonts
        }
        [0x00, 0x01, 0x00, 0x00] | b"OTTO" | b"true" => index == 0,
        _ => false,
    }
}

fn parse_fc_match_output(raw: &str) -> Option<(PathBuf, u32)> {
    let mut lines = raw.lines();
    let path_str = lines.next()?.trim();
    let fmt_str = lines.next()?.trim();
    let index_str = lines.next().unwrap_or("0").trim();
    if path_str.is_empty() || !is_supported_font_format(fmt_str) {
        return None;
    }
    let raw_index = index_str.parse::<u32>().ok()?;
    // Fontconfig stores variable-font named-instance IDs in the upper 16 bits.
    let face_index = raw_index & 0xFFFF;
    Some((PathBuf::from(path_str), face_index))
}

fn load_font_by_pattern(pattern: &str) -> Option<LoadedFont> {
    let out = std::process::Command::new("fc-match")
        .args(["--format=%{file}\n%{fontformat}\n%{index}\n", "--", pattern])
        .output()
        .ok()?;
    if !out.status.success() {
        return None;
    }
    let stdout = String::from_utf8(out.stdout).ok()?;
    let (path, index) = parse_fc_match_output(&stdout)?;
    load_validated_font_file(&path, index)
}

fn load_font_by_family(family: &str) -> Option<LoadedFont> {
    if !is_valid_font_name(family) {
        return None;
    }
    load_font_by_pattern(family)
}

fn load_font_by_charset(static_pattern: &'static str) -> Option<LoadedFont> {
    load_font_by_pattern(static_pattern)
}

fn load_validated_font_file(path: &Path, index: u32) -> Option<LoadedFont> {
    let file = fs::File::open(path).ok()?;
    let meta = file.metadata().ok()?;
    if !meta.is_file() || meta.len() == 0 || meta.len() > MAX_FONT_BYTES {
        return None;
    }
    let mut bytes = Vec::with_capacity(meta.len().min(MAX_FONT_BYTES) as usize);
    file.take(MAX_FONT_BYTES + 1).read_to_end(&mut bytes).ok()?;
    if bytes.len() as u64 > MAX_FONT_BYTES || !is_valid_sfnt_bytes_for_index(&bytes, index) {
        return None;
    }
    Some(LoadedFont {
        path: path.to_path_buf(),
        index,
        bytes,
    })
}

fn st(width: f32, color: Color32) -> Stroke {
    Stroke { width, color }
}

fn widget(bg: Color32, fg: Color32, stroke: Color32) -> egui::style::WidgetVisuals {
    egui::style::WidgetVisuals {
        bg_fill: bg,
        weak_bg_fill: bg,
        bg_stroke: st(1.0, stroke.gamma_multiply(0.4)),
        fg_stroke: st(1.0, fg),
        corner_radius: CornerRadius::same(6),
        expansion: 0.0,
    }
}

fn rgb(r: u8, g: u8, b: u8) -> Color32 {
    Color32::from_rgb(r, g, b)
}

fn hex_of(v: &toml::Value, key: &str, fallback: Color32) -> Color32 {
    v.get(key)
        .and_then(|x| x.as_str())
        .and_then(parse_hex)
        .unwrap_or(fallback)
}

pub fn parse_hex(s: &str) -> Option<Color32> {
    let s = s.trim();
    let s = s.strip_prefix('#').unwrap_or(s);
    if !s.is_ascii() {
        return None;
    }
    match s.len() {
        6 => {
            let r = u8::from_str_radix(&s[0..2], 16).ok()?;
            let g = u8::from_str_radix(&s[2..4], 16).ok()?;
            let b = u8::from_str_radix(&s[4..6], 16).ok()?;
            Some(Color32::from_rgb(r, g, b))
        }
        8 => {
            let r = u8::from_str_radix(&s[0..2], 16).ok()?;
            let g = u8::from_str_radix(&s[2..4], 16).ok()?;
            let b = u8::from_str_radix(&s[4..6], 16).ok()?;
            let a = u8::from_str_radix(&s[6..8], 16).ok()?;
            Some(Color32::from_rgba_unmultiplied(r, g, b, a))
        }
        _ => None,
    }
}

pub fn home_dir() -> Option<PathBuf> {
    let raw = std::env::var_os("HOME")?;
    if raw.is_empty() {
        return None;
    }
    Some(PathBuf::from(raw))
}

pub fn theme_dir() -> Option<PathBuf> {
    home_dir().map(|h| h.join(".local/state/omarchy/current/theme"))
}

#[allow(dead_code)]
pub fn config_dir() -> Option<PathBuf> {
    home_dir().map(|h| h.join(".config/omatainer"))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parse_hex_rejects_multibyte_utf8_and_trailing_junk() {
        assert_eq!(
            parse_hex("#89b4fa"),
            Some(Color32::from_rgb(0x89, 0xb4, 0xfa))
        );
        assert_eq!(
            parse_hex(" 1e1e2e "),
            Some(Color32::from_rgb(0x1e, 0x1e, 0x2e))
        );
        assert_eq!(
            parse_hex("#89b4fa80"),
            Some(Color32::from_rgba_unmultiplied(0x89, 0xb4, 0xfa, 0x80))
        );
        // Previously panicked on byte slicing at non-char boundary:
        assert_eq!(parse_hex("🎨12345"), None);
        assert_eq!(parse_hex("#éééé"), None);
        assert_eq!(parse_hex("123456xyz"), None);
        assert_eq!(parse_hex("#12345"), None);
        assert_eq!(parse_hex("##89b4fa"), None);
        assert_eq!(parse_hex(""), None);
    }

    #[test]
    fn font_name_and_sfnt_validation_reject_unsafe_inputs() {
        assert!(is_valid_font_name("JetBrainsMono Nerd Font"));
        assert!(is_valid_font_name("NotoSansM Nerd Font Mono"));
        assert!(!is_valid_font_name(""));
        assert!(!is_valid_font_name("   "));
        assert!(!is_valid_font_name("--help"));
        assert!(!is_valid_font_name("Font:size=12"));
        assert!(!is_valid_font_name("Font,Fallback"));
        assert!(!is_valid_font_name("Font\nInject"));
        assert!(!is_valid_font_name(&"a".repeat(129)));

        assert!(is_supported_font_format("TrueType"));
        assert!(is_supported_font_format("CFF"));
        assert!(!is_supported_font_format("PCF"));
        assert!(!is_supported_font_format("BDF"));

        let mut ttf = vec![0x00, 0x01, 0x00, 0x00];
        ttf.extend_from_slice(&[0u8; 16]);
        assert!(is_valid_sfnt_bytes(&ttf));

        let mut otf = b"OTTO".to_vec();
        otf.extend_from_slice(&[0u8; 16]);
        assert!(is_valid_sfnt_bytes(&otf));

        let mut ttc = b"ttcf".to_vec();
        ttc.extend_from_slice(&[0x00, 0x01, 0x00, 0x00]); // version 1.0
        ttc.extend_from_slice(&2u32.to_be_bytes()); // numFonts = 2
        ttc.extend_from_slice(&[0u8; 8]);
        assert!(is_valid_sfnt_bytes(&ttc));
        assert!(is_valid_sfnt_bytes_for_index(&ttc, 1));
        assert!(!is_valid_sfnt_bytes_for_index(&ttc, 2));
        assert!(!is_valid_sfnt_bytes_for_index(&ttf, 1));

        assert!(!is_valid_sfnt_bytes(b"short"));
        assert!(!is_valid_sfnt_bytes(b"\x1f\x8b\x08\x00gzippedbitmapfont"));
    }

    #[test]
    fn parse_fc_match_output_accepts_truetype_and_masks_variable_font_index() {
        assert_eq!(
            parse_fc_match_output("/usr/share/fonts/a.ttf\nTrueType\n0\n"),
            Some((PathBuf::from("/usr/share/fonts/a.ttf"), 0))
        );
        assert_eq!(
            parse_fc_match_output("/usr/share/fonts/a.ttc\nCFF\n2\n"),
            Some((PathBuf::from("/usr/share/fonts/a.ttc"), 2))
        );
        assert_eq!(
            parse_fc_match_output("/usr/share/fonts/var.ttf\nTrueType\n65536\n"),
            Some((PathBuf::from("/usr/share/fonts/var.ttf"), 0))
        );
        assert_eq!(
            parse_fc_match_output("/usr/share/fonts/var.ttc\nTrueType\n65538\n"),
            Some((PathBuf::from("/usr/share/fonts/var.ttc"), 2))
        );
        assert_eq!(
            parse_fc_match_output("/usr/share/fonts/a.pcf.gz\nPCF\n0\n"),
            None
        );
    }

    #[test]
    fn theme_reload_detects_symlink_swap_mtime_and_resets_stale_keys() {
        use std::os::unix::fs::symlink;

        let nanos = SystemTime::now()
            .duration_since(SystemTime::UNIX_EPOCH)
            .unwrap()
            .as_nanos();
        let base =
            std::env::temp_dir().join(format!("omatainer-theme-{}-{nanos}", std::process::id()));
        let dir_a = base.join("theme_a");
        let dir_b = base.join("theme_b");
        let current = base.join("current");
        fs::create_dir_all(&dir_a).unwrap();
        fs::create_dir_all(&dir_b).unwrap();

        fs::write(
            dir_a.join("colors.toml"),
            "background = \"#112233\"\naccent = \"#ff00aa\"\n",
        )
        .unwrap();
        fs::write(dir_a.join("shell.toml"), "[font]\nbase-size = 14\n").unwrap();

        fs::write(dir_b.join("colors.toml"), "background = \"#223344\"\n").unwrap();
        symlink(&dir_a, &current).unwrap();

        let mut theme = Theme::default();
        theme.reload_from(Some(&current));
        assert_eq!(theme.bg, Color32::from_rgb(0x11, 0x22, 0x33));
        assert_eq!(theme.accent, Color32::from_rgb(0xff, 0x00, 0xaa));
        assert!((theme.font_size - 14.0).abs() < 0.01);
        assert!(!theme.maybe_reload_from(Some(&current)));

        // Swap symlink to theme_b (accent removed -> resets to default accent; shell.toml removed -> font_size resets)
        fs::remove_file(&current).unwrap();
        symlink(&dir_b, &current).unwrap();
        assert!(theme.maybe_reload_from(Some(&current)));
        assert_eq!(theme.bg, Color32::from_rgb(0x22, 0x33, 0x44));
        assert_eq!(theme.accent, Theme::default().accent);
        assert!((theme.font_size - Theme::default().font_size).abs() < 0.01);

        // Update shell.toml mtime and verify maybe_reload_from picks it up
        std::thread::sleep(std::time::Duration::from_millis(20));
        fs::write(dir_b.join("shell.toml"), "[font]\nbase-size = 15.5\n").unwrap();
        assert!(theme.maybe_reload_from(Some(&current)));
        assert!((theme.font_size - 15.5).abs() < 0.01);

        let _ = fs::remove_dir_all(&base);
    }
}
