//! CLI parsing, private runtime directory management, single-instance locking,
//! and bounded Unix-socket IPC server/client.

use crate::engine::fx::FxId;
use crate::engine::{Command, RtEngine, Snapshot, DECKS, SCENES, TRACKS};
use anyhow::Context;
use parking_lot::Mutex;
use std::ffi::OsStr;
use std::fs::{self, DirBuilder, File, OpenOptions, Permissions};
use std::io::{self, BufRead, BufReader, ErrorKind, Read, Write};
use std::os::unix::fs::{DirBuilderExt, FileTypeExt, MetadataExt, OpenOptionsExt, PermissionsExt};
use std::os::unix::net::{UnixListener, UnixStream};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, AtomicUsize, Ordering};
use std::sync::Arc;
use std::time::{Duration, Instant};

pub const MAX_LINE_BYTES: usize = 8192;
pub const MAX_CONCURRENT_CLIENTS: usize = 32;
pub const IO_TIMEOUT: Duration = Duration::from_secs(5);
const PROBE_TIMEOUT: Duration = Duration::from_millis(200);

#[cfg(any(
    target_arch = "aarch64",
    target_arch = "arm",
    target_arch = "powerpc",
    target_arch = "powerpc64",
    target_arch = "m68k"
))]
const O_NOFOLLOW: i32 = 0o100000;
#[cfg(any(
    target_arch = "mips",
    target_arch = "mips64",
    target_arch = "sparc",
    target_arch = "sparc64"
))]
const O_NOFOLLOW: i32 = 0x20000;
#[cfg(not(any(
    target_arch = "aarch64",
    target_arch = "arm",
    target_arch = "powerpc",
    target_arch = "powerpc64",
    target_arch = "m68k",
    target_arch = "mips",
    target_arch = "mips64",
    target_arch = "sparc",
    target_arch = "sparc64"
)))]
const O_NOFOLLOW: i32 = 0o400000;

#[derive(Clone, Debug, PartialEq, Eq)]
pub enum CliAction {
    RunGui,
    Help,
    Version,
    CtlHelp,
    CtlSend(String),
    CtlFollow,
}

pub fn parse_cli(args: &[String]) -> Result<CliAction, String> {
    let Some(first) = args.first().map(|s| s.as_str()) else {
        return Ok(CliAction::RunGui);
    };
    match first {
        "-h" | "--help" | "help" => {
            if args.len() > 1 {
                return Err(format!(
                    "unexpected argument '{}' after '{}'",
                    args[1], first
                ));
            }
            Ok(CliAction::Help)
        }
        "-V" | "--version" | "version" => {
            if args.len() > 1 {
                return Err(format!(
                    "unexpected argument '{}' after '{}'",
                    args[1], first
                ));
            }
            Ok(CliAction::Version)
        }
        "ctl" => parse_ctl(&args[1..]),
        other => Err(format!(
            "unknown argument '{other}' (run `omatainer --help` for usage)"
        )),
    }
}

pub fn parse_ctl(args: &[String]) -> Result<CliAction, String> {
    let op = args.first().map(|s| s.as_str()).unwrap_or("status");
    let extra = args.get(1..).unwrap_or(&[]);
    let no_extra = |name: &str| -> Result<(), String> {
        if extra.is_empty() {
            Ok(())
        } else {
            Err(format!("ctl '{name}' does not take extra arguments"))
        }
    };
    match op {
        "-h" | "--help" | "help" => {
            no_extra(op)?;
            Ok(CliAction::CtlHelp)
        }
        "follow" => {
            no_extra("follow")?;
            Ok(CliAction::CtlFollow)
        }
        "play" => {
            no_extra("play")?;
            Ok(CliAction::CtlSend(r#"{"op":"play"}"#.into()))
        }
        "stop" => {
            no_extra("stop")?;
            Ok(CliAction::CtlSend(r#"{"op":"stop"}"#.into()))
        }
        "togglePlay" | "toggle" | "toggle-play" => {
            no_extra(op)?;
            Ok(CliAction::CtlSend(r#"{"op":"togglePlay"}"#.into()))
        }
        "record" => {
            no_extra("record")?;
            Ok(CliAction::CtlSend(r#"{"op":"record"}"#.into()))
        }
        "tap" => {
            no_extra("tap")?;
            Ok(CliAction::CtlSend(r#"{"op":"tap"}"#.into()))
        }
        "status" => {
            no_extra("status")?;
            Ok(CliAction::CtlSend(r#"{"op":"status"}"#.into()))
        }
        "deckA" => {
            no_extra("deckA")?;
            Ok(CliAction::CtlSend(r#"{"op":"deckPlay","deck":0}"#.into()))
        }
        "deckB" => {
            no_extra("deckB")?;
            Ok(CliAction::CtlSend(r#"{"op":"deckPlay","deck":1}"#.into()))
        }
        "cueA" => {
            no_extra("cueA")?;
            Ok(CliAction::CtlSend(r#"{"op":"deckCue","deck":0}"#.into()))
        }
        "cueB" => {
            no_extra("cueB")?;
            Ok(CliAction::CtlSend(r#"{"op":"deckCue","deck":1}"#.into()))
        }
        "reload-theme" => {
            no_extra("reload-theme")?;
            Ok(CliAction::CtlSend(r#"{"op":"reloadTheme"}"#.into()))
        }
        "scene" => {
            if extra.len() != 1 {
                return Err(format!("usage: omatainer ctl scene <1..={SCENES}>"));
            }
            let n = extra[0].parse::<u8>().map_err(|_| {
                format!(
                    "invalid scene '{}': expected integer 1..={SCENES}",
                    extra[0]
                )
            })?;
            if !(1..=SCENES as u8).contains(&n) {
                return Err(format!("scene {n} out of range: expected 1..={SCENES}"));
            }
            Ok(CliAction::CtlSend(format!(
                r#"{{"op":"scene","n":{}}}"#,
                n - 1
            )))
        }
        "fx-track" => {
            if extra.len() != 1 {
                return Err(format!("usage: omatainer ctl fx-track <1..={TRACKS}>"));
            }
            let t = extra[0].parse::<u8>().map_err(|_| {
                format!(
                    "invalid track '{}': expected integer 1..={TRACKS}",
                    extra[0]
                )
            })?;
            if !(1..=TRACKS as u8).contains(&t) {
                return Err(format!("track {t} out of range: expected 1..={TRACKS}"));
            }
            Ok(CliAction::CtlSend(format!(
                r#"{{"op":"openFxTrack","track":{}}}"#,
                t - 1
            )))
        }
        "fx-close" => {
            no_extra("fx-close")?;
            Ok(CliAction::CtlSend(r#"{"op":"closeFx"}"#.into()))
        }
        "fx-add" => {
            if extra.len() != 1 {
                return Err("usage: omatainer ctl fx-add <device-name>".into());
            }
            let idx = fx_kind_index(&extra[0]).ok_or_else(|| {
                let valid: Vec<&str> = FxId::all().iter().map(|id| id.name()).collect();
                format!(
                    "unknown fx device '{}': expected one of {}",
                    extra[0],
                    valid.join(", ")
                )
            })?;
            Ok(CliAction::CtlSend(format!(
                r#"{{"op":"fxAdd","kind":{idx}}}"#
            )))
        }
        other => Err(format!(
            "unknown ctl op '{other}' (run `omatainer ctl --help` for usage)"
        )),
    }
}

pub fn fx_kind_index(name: &str) -> Option<u8> {
    let lower = name.trim().to_ascii_lowercase();
    FxId::all()
        .iter()
        .position(|id| id.name() == lower)
        .map(|i| i as u8)
}

pub fn main_help_text() -> String {
    format!(
        "omatainer {} — Linux DAW, clip launcher, and dual-deck live DJ surface

USAGE:
    omatainer                Launch the GUI (or focus an existing instance)
    omatainer ctl <OP>       Control a running instance over its Unix socket
    omatainer --help | -h    Show this help message
    omatainer --version | -V Show version information

ENVIRONMENT:
    OMATAINER_RUNTIME_DIR    Override private runtime directory for socket/lock
    XDG_RUNTIME_DIR          Default private runtime directory on Linux

Run `omatainer ctl --help` for IPC control commands.",
        env!("CARGO_PKG_VERSION")
    )
}

pub fn ctl_help_text() -> &'static str {
    "USAGE:
    omatainer ctl <OP> [ARGS]

OPERATIONS:
    status                   Print current transport and deck state as JSON
    follow                   Stream JSON status updates over a persistent connection
    play | stop | togglePlay Control session transport
    record                   Toggle recording arm
    tap                      Tap tempo
    scene <1..=8>            Launch scene 1 through 8
    deckA | deckB            Toggle Deck A / Deck B playback
    cueA | cueB              Cue Deck A / Deck B
    fx-track <1..=8>         Open/toggle FX chain view for track 1..8
    fx-add <name>            Add an FX device to the active FX chain
    fx-close                 Close the FX chain view
    reload-theme             Reload Omarchy theme colors and font"
}

pub fn current_uid() -> anyhow::Result<u32> {
    Ok(fs::metadata("/proc/self")
        .context("stat /proc/self for current UID")?
        .uid())
}

fn normalize_abs_no_parent(path: &Path, label: &str) -> anyhow::Result<PathBuf> {
    if !path.is_absolute() {
        anyhow::bail!("{label} must be an absolute path: {}", path.display());
    }
    let mut out = PathBuf::new();
    for comp in path.components() {
        if matches!(comp, std::path::Component::ParentDir) {
            anyhow::bail!("refusing '..' component in {label}: {}", path.display());
        }
        out.push(comp.as_os_str());
    }
    Ok(out)
}

pub fn ensure_private_dir(path: &Path, expected_uid: u32) -> anyhow::Result<PathBuf> {
    let path = normalize_abs_no_parent(path, "runtime dir")?;
    match DirBuilder::new().mode(0o700).create(&path) {
        Ok(()) => {}
        Err(e) if e.kind() == ErrorKind::AlreadyExists => {}
        Err(e) => {
            return Err(e).with_context(|| format!("create private runtime dir {}", path.display()))
        }
    }
    let meta = fs::symlink_metadata(&path)
        .with_context(|| format!("inspect runtime dir {}", path.display()))?;
    if meta.file_type().is_symlink() {
        anyhow::bail!("refusing symlinked runtime dir {}", path.display());
    }
    if !meta.is_dir() {
        anyhow::bail!("runtime path {} is not a directory", path.display());
    }
    if meta.uid() != expected_uid {
        anyhow::bail!(
            "runtime dir {} is owned by uid {}, expected {}",
            path.display(),
            meta.uid(),
            expected_uid
        );
    }
    if (meta.mode() & 0o077) != 0 {
        anyhow::bail!(
            "runtime dir {} has insecure permissions {:o} (must be 0700)",
            path.display(),
            meta.mode() & 0o777
        );
    }
    Ok(path)
}

pub fn resolve_runtime_dir_from(
    omatainer_rt: Option<&OsStr>,
    xdg_rt: Option<&OsStr>,
    tmp_base: &Path,
    uid: u32,
) -> anyhow::Result<PathBuf> {
    if let Some(dir) = omatainer_rt.filter(|v| !v.is_empty()) {
        return ensure_private_dir(Path::new(dir), uid);
    }
    if let Some(dir) = xdg_rt.filter(|v| !v.is_empty()) {
        let p = normalize_abs_no_parent(Path::new(dir), "XDG_RUNTIME_DIR")?;
        let meta = fs::symlink_metadata(&p)
            .with_context(|| format!("inspect XDG_RUNTIME_DIR {}", p.display()))?;
        if meta.file_type().is_symlink() || !meta.is_dir() || meta.uid() != uid {
            anyhow::bail!(
                "XDG_RUNTIME_DIR {} is not a private user directory",
                p.display()
            );
        }
        if (meta.mode() & 0o022) != 0 {
            anyhow::bail!(
                "XDG_RUNTIME_DIR {} is group/world writable ({:o})",
                p.display(),
                meta.mode() & 0o777
            );
        }
        if (meta.mode() & 0o077) == 0 {
            return Ok(p);
        }
        return ensure_private_dir(&p.join("omatainer"), uid);
    }
    ensure_private_dir(&tmp_base.join(format!("omatainer-{uid}")), uid)
}

pub fn runtime_dir() -> anyhow::Result<PathBuf> {
    let uid = current_uid()?;
    let oma = std::env::var_os("OMATAINER_RUNTIME_DIR");
    let xdg = std::env::var_os("XDG_RUNTIME_DIR");
    resolve_runtime_dir_from(oma.as_deref(), xdg.as_deref(), Path::new("/tmp"), uid)
}

pub fn socket_path_in(dir: &Path) -> PathBuf {
    dir.join("omatainer.sock")
}

pub fn lock_path_in(dir: &Path) -> PathBuf {
    dir.join("omatainer.lock")
}

pub struct IpcGuard {
    _lock: File,
    socket_path: PathBuf,
}

impl Drop for IpcGuard {
    fn drop(&mut self) {
        let _ = fs::remove_file(&self.socket_path);
    }
}

pub enum InstanceLock {
    Acquired(File),
    AlreadyRunning,
}

pub fn try_acquire_instance_lock(dir: &Path, uid: u32) -> anyhow::Result<InstanceLock> {
    let lock_path = lock_path_in(dir);
    let file = OpenOptions::new()
        .read(true)
        .write(true)
        .create(true)
        .mode(0o600)
        .custom_flags(O_NOFOLLOW)
        .open(&lock_path)
        .with_context(|| format!("open instance lock {}", lock_path.display()))?;

    let sym = fs::symlink_metadata(&lock_path)
        .with_context(|| format!("stat instance lock {}", lock_path.display()))?;
    if sym.file_type().is_symlink() {
        anyhow::bail!("refusing symlinked instance lock {}", lock_path.display());
    }
    let meta = file.metadata().context("fstat instance lock")?;
    if !meta.is_file() || meta.uid() != uid {
        anyhow::bail!(
            "instance lock {} is not a private regular file",
            lock_path.display()
        );
    }
    match file.try_lock() {
        Ok(()) => Ok(InstanceLock::Acquired(file)),
        Err(fs::TryLockError::WouldBlock) => Ok(InstanceLock::AlreadyRunning),
        Err(fs::TryLockError::Error(e)) => {
            Err(e).with_context(|| format!("lock {}", lock_path.display()))
        }
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum SocketProbe {
    Absent,
    Live,
    Stale,
}

pub fn probe_socket(sock_path: &Path) -> anyhow::Result<SocketProbe> {
    let meta = match fs::symlink_metadata(sock_path) {
        Ok(m) => m,
        Err(e) if e.kind() == ErrorKind::NotFound => return Ok(SocketProbe::Absent),
        Err(e) => return Err(e).with_context(|| format!("stat {}", sock_path.display())),
    };
    if meta.file_type().is_symlink() {
        anyhow::bail!("refusing symlinked control socket {}", sock_path.display());
    }
    if !meta.file_type().is_socket() {
        anyhow::bail!("refusing non-socket path {}", sock_path.display());
    }
    match UnixStream::connect(sock_path) {
        Ok(mut stream) => {
            let _ = stream.set_read_timeout(Some(PROBE_TIMEOUT));
            let _ = stream.set_write_timeout(Some(PROBE_TIMEOUT));
            let _ = writeln!(stream, r#"{{"op":"ping"}}"#);
            // Connection succeeded: never unlink a live socket even if its reply times out.
            Ok(SocketProbe::Live)
        }
        Err(e) if matches!(e.kind(), ErrorKind::ConnectionRefused | ErrorKind::NotFound) => {
            Ok(SocketProbe::Stale)
        }
        Err(e) if matches!(e.kind(), ErrorKind::TimedOut | ErrorKind::WouldBlock) => {
            Ok(SocketProbe::Live)
        }
        Err(e) => Err(e).with_context(|| format!("probe {}", sock_path.display())),
    }
}

#[derive(Clone)]
pub struct IpcDispatch {
    pub rt: Arc<Mutex<RtEngine>>,
    pub cmd: crossbeam_channel::Sender<Command>,
    pub snap: Arc<Mutex<Snapshot>>,
    pub theme_reload: Arc<AtomicBool>,
}

impl IpcDispatch {
    fn send_cmd(&self, c: Command) -> Result<(), &'static str> {
        crate::engine::dispatch_rt_command(&self.rt, &self.cmd, c, Some(Duration::from_millis(15)))
    }

    fn status_json(&self) -> String {
        let s = self.snap.lock();
        serde_json::json!({
            "ok": true,
            "event": "state",
            "playing": s.playing,
            "recording": s.recording,
            "bpm": s.bpm,
            "bar": s.bar,
            "beat": s.beat_in_bar,
            "xfader": s.xfader,
            "midi": s.midi,
            "deckA": s.decks.first().map(|d| d.title.as_str()).unwrap_or(""),
            "deckB": s.decks.get(1).map(|d| d.title.as_str()).unwrap_or(""),
            "deckAPlaying": s.decks.first().map(|d| d.playing).unwrap_or(false),
            "deckBPlaying": s.decks.get(1).map(|d| d.playing).unwrap_or(false),
        })
        .to_string()
    }
}

#[cfg(test)]
pub enum StartIpcResult {
    Started(IpcGuard),
    AlreadyRunning,
}

pub fn acquire_instance_lock_at(dir: &Path, uid: u32) -> anyhow::Result<Option<File>> {
    let lock = match try_acquire_instance_lock(dir, uid)? {
        InstanceLock::AlreadyRunning => return Ok(None),
        InstanceLock::Acquired(f) => f,
    };
    let sock_path = socket_path_in(dir);
    match probe_socket(&sock_path)? {
        SocketProbe::Live => Ok(None),
        SocketProbe::Stale => {
            let _ = fs::remove_file(&sock_path);
            Ok(Some(lock))
        }
        SocketProbe::Absent => Ok(Some(lock)),
    }
}

pub fn bind_ipc_with_lock(
    dir: &Path,
    lock: File,
    dispatch: IpcDispatch,
) -> anyhow::Result<IpcGuard> {
    let sock_path = socket_path_in(dir);
    let listener = UnixListener::bind(&sock_path)
        .with_context(|| format!("bind IPC socket {}", sock_path.display()))?;
    fs::set_permissions(&sock_path, Permissions::from_mode(0o600))
        .with_context(|| format!("chmod 0600 {}", sock_path.display()))?;

    let active_clients = Arc::new(AtomicUsize::new(0));
    std::thread::Builder::new()
        .name("omatainer-ipc".into())
        .spawn(move || {
            for stream in listener.incoming().flatten() {
                let Some(slot) = try_acquire_slot(&active_clients, MAX_CONCURRENT_CLIENTS) else {
                    let mut s = stream;
                    let _ = s.set_write_timeout(Some(Duration::from_millis(200)));
                    let _ = writeln!(
                        s,
                        r#"{{"ok":false,"error":"too many concurrent IPC clients"}}"#
                    );
                    continue;
                };
                let d = dispatch.clone();
                if std::thread::Builder::new()
                    .name("omatainer-ipc-client".into())
                    .spawn(move || {
                        let _slot = slot;
                        let _ = handle_client_stream(stream, &d);
                    })
                    .is_err()
                {
                    // `slot` drops here and decrements `active_clients`.
                }
            }
        })
        .context("spawn IPC listener thread")?;

    Ok(IpcGuard {
        _lock: lock,
        socket_path: sock_path,
    })
}

#[cfg(test)]
pub fn start_ipc_at(dir: &Path, uid: u32, dispatch: IpcDispatch) -> anyhow::Result<StartIpcResult> {
    let Some(lock) = acquire_instance_lock_at(dir, uid)? else {
        return Ok(StartIpcResult::AlreadyRunning);
    };
    Ok(StartIpcResult::Started(bind_ipc_with_lock(
        dir, lock, dispatch,
    )?))
}

struct SlotGuard(Arc<AtomicUsize>);

impl Drop for SlotGuard {
    fn drop(&mut self) {
        self.0.fetch_sub(1, Ordering::AcqRel);
    }
}

fn try_acquire_slot(active: &Arc<AtomicUsize>, limit: usize) -> Option<SlotGuard> {
    let mut cur = active.load(Ordering::Acquire);
    loop {
        if cur >= limit {
            return None;
        }
        match active.compare_exchange_weak(cur, cur + 1, Ordering::AcqRel, Ordering::Acquire) {
            Ok(_) => return Some(SlotGuard(Arc::clone(active))),
            Err(next) => cur = next,
        }
    }
}

#[derive(Debug, PartialEq, Eq)]
pub enum BoundedLine {
    Eof,
    Line(String),
    TooLong,
}

pub fn read_bounded_line(reader: &mut impl BufRead, max_bytes: usize) -> io::Result<BoundedLine> {
    let mut bytes = Vec::new();
    let n = reader
        .take(max_bytes.saturating_add(1) as u64)
        .read_until(b'\n', &mut bytes)?;
    if n == 0 {
        return Ok(BoundedLine::Eof);
    }
    if bytes.len() > max_bytes || (bytes.len() == max_bytes && !bytes.ends_with(b"\n")) {
        return Ok(BoundedLine::TooLong);
    }
    let line = String::from_utf8(bytes).map_err(|e| io::Error::new(ErrorKind::InvalidData, e))?;
    Ok(BoundedLine::Line(line))
}

fn err_json(msg: &str) -> String {
    serde_json::json!({ "ok": false, "error": msg }).to_string()
}

fn req_u8_in_range(
    obj: &serde_json::Map<String, serde_json::Value>,
    field: &str,
    upper_exclusive: usize,
) -> Result<u8, String> {
    let val = obj
        .get(field)
        .ok_or_else(|| format!("missing integer field '{field}'"))?;
    let n = val
        .as_u64()
        .ok_or_else(|| format!("field '{field}' must be a non-negative integer"))?;
    if n >= upper_exclusive as u64 {
        return Err(format!(
            "field '{field}' value {n} out of range (expected 0..{upper_exclusive})"
        ));
    }
    Ok(n as u8)
}

pub fn handle_ipc_line(line: &str, dispatch: &IpcDispatch) -> String {
    let trimmed = line.trim();
    let parsed: serde_json::Value = match serde_json::from_str(trimmed) {
        Ok(v) => v,
        Err(_) => return err_json("invalid JSON request"),
    };
    let Some(obj) = parsed.as_object() else {
        return err_json("request must be a JSON object");
    };
    let Some(op) = obj.get("op").and_then(|v| v.as_str()) else {
        return err_json("missing string field 'op'");
    };

    let cmd = match op {
        "ping" | "status" => None,
        "play" => Some(Command::Play),
        "stop" => Some(Command::Stop),
        "togglePlay" => Some(Command::TogglePlay),
        "record" => Some(Command::Record),
        "tap" => Some(Command::Tap(Instant::now())),
        "scene" => match req_u8_in_range(obj, "n", SCENES) {
            Ok(scene) => Some(Command::LaunchScene { scene }),
            Err(msg) => return err_json(&msg),
        },
        "deckPlay" => match req_u8_in_range(obj, "deck", DECKS) {
            Ok(deck) => Some(Command::DeckPlay { deck }),
            Err(msg) => return err_json(&msg),
        },
        "deckCue" => match req_u8_in_range(obj, "deck", DECKS) {
            Ok(deck) => Some(Command::DeckCue { deck }),
            Err(msg) => return err_json(&msg),
        },
        "reloadTheme" => {
            dispatch.theme_reload.store(true, Ordering::Release);
            None
        }
        "openFxTrack" => match req_u8_in_range(obj, "track", TRACKS) {
            Ok(track) => Some(Command::OpenFxTrack(track)),
            Err(msg) => return err_json(&msg),
        },
        "closeFx" => Some(Command::CloseFx),
        "fxAdd" => {
            let idx = match obj.get("kind") {
                Some(serde_json::Value::Number(n)) => match n.as_u64() {
                    Some(i) if i < FxId::all().len() as u64 => i as u8,
                    _ => {
                        return err_json(&format!(
                            "field 'kind' out of range (expected 0..{})",
                            FxId::all().len()
                        ))
                    }
                },
                Some(serde_json::Value::String(name)) => match fx_kind_index(name) {
                    Some(i) => i,
                    None => return err_json(&format!("unknown fx device '{name}'")),
                },
                _ => return err_json("missing valid 'kind' field for fxAdd"),
            };
            Some(Command::FxAdd(idx))
        }
        other => return err_json(&format!("unknown op '{other}'")),
    };

    if let Some(c) = cmd {
        if let Err(msg) = dispatch.send_cmd(c) {
            return err_json(msg);
        }
    }
    dispatch.status_json()
}

pub fn handle_client_stream(stream: UnixStream, dispatch: &IpcDispatch) -> anyhow::Result<()> {
    stream.set_read_timeout(Some(IO_TIMEOUT))?;
    stream.set_write_timeout(Some(IO_TIMEOUT))?;
    let mut reader = BufReader::new(stream.try_clone()?);
    let mut writer = stream;
    loop {
        match read_bounded_line(&mut reader, MAX_LINE_BYTES) {
            Ok(BoundedLine::Eof) => break,
            Ok(BoundedLine::TooLong) => {
                let _ = writeln!(writer, "{}", err_json("request exceeds 8192 byte limit"));
                let _ = writer.flush();
                break;
            }
            Ok(BoundedLine::Line(line)) => {
                let out = handle_ipc_line(&line, dispatch);
                writeln!(writer, "{out}")?;
                writer.flush()?;
            }
            Err(e) if e.kind() == ErrorKind::InvalidData => {
                let _ = writeln!(writer, "{}", err_json("invalid UTF-8 request"));
                let _ = writer.flush();
                break;
            }
            Err(e) => return Err(e.into()),
        }
    }
    Ok(())
}

pub fn send_op_at(sock: &Path, payload: &str) -> anyhow::Result<String> {
    if payload.contains(['\n', '\r']) {
        anyhow::bail!("IPC payload must not contain CR/LF characters");
    }
    if payload.len() >= MAX_LINE_BYTES {
        anyhow::bail!("IPC payload exceeds {} byte limit", MAX_LINE_BYTES - 1);
    }
    let mut stream = UnixStream::connect(sock).context("omatainer is not running")?;
    stream.set_read_timeout(Some(IO_TIMEOUT))?;
    stream.set_write_timeout(Some(IO_TIMEOUT))?;
    writeln!(stream, "{payload}")?;
    stream.flush()?;
    let mut reader = BufReader::new(stream);
    match read_bounded_line(&mut reader, MAX_LINE_BYTES)? {
        BoundedLine::Line(line) => Ok(line.trim().to_string()),
        BoundedLine::Eof => anyhow::bail!("empty response from omatainer"),
        BoundedLine::TooLong => anyhow::bail!("IPC response exceeded 8192 byte limit"),
    }
}

pub fn validate_ctl_response(resp: &str) -> anyhow::Result<()> {
    let v: serde_json::Value =
        serde_json::from_str(resp).context("invalid JSON response from omatainer")?;
    if v.get("ok").and_then(|x| x.as_bool()) == Some(true) {
        return Ok(());
    }
    let msg = v
        .get("error")
        .and_then(|x| x.as_str())
        .unwrap_or("command failed");
    anyhow::bail!("{msg}");
}

fn write_stdout_line(line: &str) -> io::Result<bool> {
    let stdout = io::stdout();
    let mut handle = stdout.lock();
    match writeln!(handle, "{line}").and_then(|_| handle.flush()) {
        Ok(()) => Ok(true),
        Err(e) if e.kind() == ErrorKind::BrokenPipe => Ok(false),
        Err(e) => Err(e),
    }
}

pub fn run_ctl_send(payload: &str) -> anyhow::Result<()> {
    let dir = runtime_dir()?;
    let sock = socket_path_in(&dir);
    let resp = send_op_at(&sock, payload)?;
    if !write_stdout_line(&resp)? {
        return Ok(());
    }
    validate_ctl_response(&resp)
}

pub fn run_ctl_follow() -> anyhow::Result<()> {
    let dir = runtime_dir()?;
    let sock = socket_path_in(&dir);
    let mut conn: Option<(BufReader<UnixStream>, UnixStream)> = None;

    loop {
        if conn.is_none() {
            match UnixStream::connect(&sock) {
                Ok(stream) => {
                    let _ = stream.set_read_timeout(Some(IO_TIMEOUT));
                    let _ = stream.set_write_timeout(Some(IO_TIMEOUT));
                    if let Ok(read_half) = stream.try_clone() {
                        conn = Some((BufReader::new(read_half), stream));
                    }
                }
                Err(e) => {
                    let out = serde_json::json!({
                        "ok": false,
                        "error": format!("omatainer is not running: {e}"),
                        "playing": false
                    })
                    .to_string();
                    if !write_stdout_line(&out)? {
                        return Ok(());
                    }
                    std::thread::sleep(Duration::from_secs(1));
                    continue;
                }
            }
        }

        let poll_res = if let Some((reader, writer)) = conn.as_mut() {
            writeln!(writer, r#"{{"op":"status"}}"#)
                .and_then(|_| writer.flush())
                .and_then(|_| read_bounded_line(reader, MAX_LINE_BYTES))
        } else {
            Err(io::Error::new(ErrorKind::NotConnected, "not connected"))
        };

        match poll_res {
            Ok(BoundedLine::Line(line)) => {
                if !write_stdout_line(line.trim())? {
                    return Ok(());
                }
                std::thread::sleep(Duration::from_millis(250));
            }
            Ok(BoundedLine::Eof | BoundedLine::TooLong) | Err(_) => {
                conn = None;
                let out = serde_json::json!({
                    "ok": false,
                    "error": "omatainer connection closed",
                    "playing": false
                })
                .to_string();
                if !write_stdout_line(&out)? {
                    return Ok(());
                }
                std::thread::sleep(Duration::from_secs(1));
            }
        }
    }
}

pub fn focus_existing() {
    let has_hypr = std::env::var_os("HYPRLAND_INSTANCE_SIGNATURE")
        .filter(|v| !v.is_empty())
        .is_some();
    if has_hypr {
        if let Ok(status) = std::process::Command::new("hyprctl")
            .args(["dispatch", "focuswindow", "class:org.omarchy.omatainer"])
            .status()
        {
            if status.success() {
                return;
            }
        }
    }
    eprintln!("info: omatainer is already running");
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::os::unix::fs::symlink;

    fn test_dispatch() -> (IpcDispatch, crossbeam_channel::Receiver<Command>) {
        let (tx, rx) = crossbeam_channel::bounded(4);
        let snap = Arc::new(Mutex::new(Snapshot::default()));
        let rt = Arc::new(Mutex::new(RtEngine::new(48000.0, rx.clone(), snap.clone())));
        (
            IpcDispatch {
                rt,
                cmd: tx,
                snap,
                theme_reload: Arc::new(AtomicBool::new(false)),
            },
            rx,
        )
    }

    fn unique_temp_dir(tag: &str) -> PathBuf {
        static COUNTER: AtomicUsize = AtomicUsize::new(0);
        let seq = COUNTER.fetch_add(1, Ordering::Relaxed);
        let nanos = std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .unwrap()
            .as_nanos();
        let p = std::env::temp_dir().join(format!(
            "omatainer-test-{tag}-{}-{seq}-{nanos}",
            std::process::id()
        ));
        fs::create_dir_all(&p).unwrap();
        p
    }

    #[test]
    fn cli_parsing_handles_help_version_and_strict_ctl() {
        let s = |xs: &[&str]| xs.iter().map(|x| x.to_string()).collect::<Vec<_>>();
        assert_eq!(parse_cli(&s(&[])), Ok(CliAction::RunGui));
        assert_eq!(parse_cli(&s(&["--help"])), Ok(CliAction::Help));
        assert_eq!(parse_cli(&s(&["-h"])), Ok(CliAction::Help));
        assert_eq!(parse_cli(&s(&["--version"])), Ok(CliAction::Version));
        assert_eq!(parse_cli(&s(&["-V"])), Ok(CliAction::Version));
        assert!(parse_cli(&s(&["--bogus"])).is_err());

        assert_eq!(parse_cli(&s(&["ctl", "--help"])), Ok(CliAction::CtlHelp));
        assert_eq!(parse_cli(&s(&["ctl", "follow"])), Ok(CliAction::CtlFollow));
        assert_eq!(
            parse_cli(&s(&["ctl", "reload-theme"])),
            Ok(CliAction::CtlSend(r#"{"op":"reloadTheme"}"#.into()))
        );
        assert_eq!(
            parse_cli(&s(&["ctl", "scene", "1"])),
            Ok(CliAction::CtlSend(r#"{"op":"scene","n":0}"#.into()))
        );
        assert_eq!(
            parse_cli(&s(&["ctl", "scene", "8"])),
            Ok(CliAction::CtlSend(r#"{"op":"scene","n":7}"#.into()))
        );
        assert!(parse_cli(&s(&["ctl", "scene"])).is_err());
        assert!(parse_cli(&s(&["ctl", "scene", "0"])).is_err());
        assert!(parse_cli(&s(&["ctl", "scene", "9"])).is_err());
        assert!(parse_cli(&s(&["ctl", "scene", "abc"])).is_err());
        assert!(parse_cli(&s(&["ctl", "unknown"])).is_err());
        assert!(parse_cli(&s(&["ctl", "fx-track", "0"])).is_err());
        assert!(parse_cli(&s(&["ctl", "fx-track", "9"])).is_err());
        assert_eq!(
            parse_cli(&s(&["ctl", "fx-track", "2"])),
            Ok(CliAction::CtlSend(
                r#"{"op":"openFxTrack","track":1}"#.into()
            ))
        );
        assert!(parse_cli(&s(&["ctl", "fx-add", "delay"])).is_ok());
        assert!(parse_cli(&s(&["ctl", "fx-add", "nope"])).is_err());
    }

    #[test]
    fn ctl_response_validator_propagates_errors() {
        assert!(validate_ctl_response(r#"{"ok":true,"playing":false}"#).is_ok());
        assert!(validate_ctl_response(r#"{"ok":false,"error":"bad op"}"#).is_err());
        assert!(validate_ctl_response("not json").is_err());
    }

    #[test]
    fn ipc_rejects_malformed_unknown_and_out_of_range_requests() {
        let (d, _rx) = test_dispatch();
        let bad_cases = [
            "status",
            "not json",
            "[]",
            "{}",
            r#"{"op":123}"#,
            r#"{"op":"bogus"}"#,
            r#"{"op":"scene"}"#,
            r#"{"op":"scene","n":"0"}"#,
            r#"{"op":"scene","n":-1}"#,
            r#"{"op":"scene","n":8}"#,
            r#"{"op":"deckPlay","deck":2}"#,
            r#"{"op":"deckCue","deck":"0"}"#,
            r#"{"op":"openFxTrack","track":8}"#,
            r#"{"op":"fxAdd","kind":99}"#,
            r#"{"op":"fxAdd","kind":"nonexistent"}"#,
        ];
        for req in bad_cases {
            let out = handle_ipc_line(req, &d);
            let v: serde_json::Value = serde_json::from_str(&out).unwrap();
            assert_eq!(v["ok"], false, "expected ok:false for {req}, got {out}");
        }

        // Valid reloadTheme sets the atomic flag
        let out = handle_ipc_line(r#"{"op":"reloadTheme"}"#, &d);
        let v: serde_json::Value = serde_json::from_str(&out).unwrap();
        assert_eq!(v["ok"], true);
        assert!(d.theme_reload.load(Ordering::Acquire));

        // Valid openFxTrack + fxAdd
        let out = handle_ipc_line(r#"{"op":"openFxTrack","track":1}"#, &d);
        assert_eq!(
            serde_json::from_str::<serde_json::Value>(&out).unwrap()["ok"],
            true
        );
        let out = handle_ipc_line(r#"{"op":"fxAdd","kind":"delay"}"#, &d);
        assert_eq!(
            serde_json::from_str::<serde_json::Value>(&out).unwrap()["ok"],
            true
        );
        assert_eq!(d.snap.lock().fx_view, 1);
        assert_eq!(d.snap.lock().fx_slots.len(), 1);
    }

    #[test]
    fn ipc_returns_error_when_engine_command_queue_is_full() {
        let (d, _rx) = test_dispatch();
        // Hold rt mutex so try_lock fails and fill bounded channel (capacity 4)
        let _guard = d.rt.lock();
        for _ in 0..4 {
            let out = handle_ipc_line(r#"{"op":"play"}"#, &d);
            assert_eq!(
                serde_json::from_str::<serde_json::Value>(&out).unwrap()["ok"],
                true
            );
        }
        let overflow = handle_ipc_line(r#"{"op":"play"}"#, &d);
        let v: serde_json::Value = serde_json::from_str(&overflow).unwrap();
        assert_eq!(v["ok"], false);
        assert!(v["error"].as_str().unwrap().contains("queue full"));
    }

    #[test]
    fn ipc_stream_disconnects_oversized_lines_without_newline() {
        let (d, _rx) = test_dispatch();
        let (mut client, server) = UnixStream::pair().unwrap();
        let d_c = d.clone();
        let t = std::thread::spawn(move || handle_client_stream(server, &d_c));

        let big = "a".repeat(MAX_LINE_BYTES + 128);
        let _ = client.write_all(big.as_bytes());
        let _ = client.flush();

        let mut reader = BufReader::new(client);
        let mut resp = String::new();
        reader.read_line(&mut resp).unwrap();
        let v: serde_json::Value = serde_json::from_str(resp.trim()).unwrap();
        assert_eq!(v["ok"], false);
        assert!(v["error"].as_str().unwrap().contains("8192"));

        // Server must close connection after oversized line
        let mut extra = String::new();
        assert_eq!(reader.read_line(&mut extra).unwrap(), 0);
        t.join().unwrap().unwrap();
    }

    #[test]
    fn slot_guard_enforces_concurrent_client_cap() {
        let active = Arc::new(AtomicUsize::new(0));
        let mut guards = Vec::new();
        for _ in 0..MAX_CONCURRENT_CLIENTS {
            guards.push(try_acquire_slot(&active, MAX_CONCURRENT_CLIENTS).unwrap());
        }
        assert!(try_acquire_slot(&active, MAX_CONCURRENT_CLIENTS).is_none());
        guards.pop();
        assert!(try_acquire_slot(&active, MAX_CONCURRENT_CLIENTS).is_some());
    }

    #[test]
    fn runtime_dir_enforces_0700_and_rejects_symlinks() {
        let uid = current_uid().unwrap();
        let base = unique_temp_dir("rtdir");

        // Fallback creates private 0700 directory
        let rt = resolve_runtime_dir_from(None, None, &base, uid).unwrap();
        assert_eq!(fs::symlink_metadata(&rt).unwrap().mode() & 0o777, 0o700);

        // Reject symlinked OMATAINER_RUNTIME_DIR
        let link = base.join("link-rt");
        symlink(&rt, &link).unwrap();
        assert!(resolve_runtime_dir_from(Some(link.as_os_str()), None, &base, uid).is_err());

        // Reject world-readable OMATAINER_RUNTIME_DIR
        let wide = base.join("wide-rt");
        fs::create_dir(&wide).unwrap();
        fs::set_permissions(&wide, Permissions::from_mode(0o755)).unwrap();
        assert!(resolve_runtime_dir_from(Some(wide.as_os_str()), None, &base, uid).is_err());

        // Wide XDG_RUNTIME_DIR creates private 0700 omatainer subdir
        let sub = resolve_runtime_dir_from(None, Some(wide.as_os_str()), &base, uid).unwrap();
        assert_eq!(sub, wide.join("omatainer"));
        assert_eq!(fs::symlink_metadata(&sub).unwrap().mode() & 0o777, 0o700);

        let _ = fs::remove_dir_all(&base);
    }

    #[test]
    fn ipc_guard_preserves_live_socket_and_owns_cleanup() {
        let uid = current_uid().unwrap();
        let base = unique_temp_dir("guard");
        let rt_dir = ensure_private_dir(&base.join("rt"), uid).unwrap();
        let (d, _rx) = test_dispatch();

        let guard = match start_ipc_at(&rt_dir, uid, d.clone()).unwrap() {
            StartIpcResult::Started(g) => g,
            StartIpcResult::AlreadyRunning => panic!("expected first start to acquire lock"),
        };
        let sock = socket_path_in(&rt_dir);
        assert_eq!(fs::symlink_metadata(&sock).unwrap().mode() & 0o777, 0o600);

        // Second instance sees AlreadyRunning and NEVER unlinks the live socket
        assert!(matches!(
            start_ipc_at(&rt_dir, uid, d.clone()).unwrap(),
            StartIpcResult::AlreadyRunning
        ));
        assert!(sock.exists());

        // Live IPC request succeeds
        let resp = send_op_at(&sock, r#"{"op":"status"}"#).unwrap();
        assert!(validate_ctl_response(&resp).is_ok());

        // Dropping guard removes socket (not lockfile)
        drop(guard);
        assert!(!sock.exists());
        assert!(lock_path_in(&rt_dir).exists());

        let _ = fs::remove_dir_all(&base);
    }

    #[test]
    fn probe_socket_preserves_slow_live_listener() {
        let base = unique_temp_dir("slow");
        let sock = base.join("omatainer.sock");
        // Bind listener that accepts but does not reply (simulating delayed live instance)
        let listener = UnixListener::bind(&sock).unwrap();
        assert_eq!(probe_socket(&sock).unwrap(), SocketProbe::Live);
        assert!(sock.exists(), "slow live socket must never be unlinked");
        drop(listener);
        assert_eq!(probe_socket(&sock).unwrap(), SocketProbe::Stale);
        let _ = fs::remove_dir_all(&base);
    }

    #[test]
    fn ipc_persistent_stream_handles_multiple_sequential_requests() {
        let (d, _rx) = test_dispatch();
        let (mut client, server) = UnixStream::pair().unwrap();
        let d_c = d.clone();
        let t = std::thread::spawn(move || handle_client_stream(server, &d_c));
        let mut reader = BufReader::new(client.try_clone().unwrap());

        for (req, expect_ok) in [
            (r#"{"op":"status"}"#, true),
            (r#"{"op":"play"}"#, true),
            (r#"{"op":"scene","n":9}"#, false),
            (r#"{"op":"stop"}"#, true),
        ] {
            writeln!(client, "{req}").unwrap();
            client.flush().unwrap();
            let mut resp = String::new();
            reader.read_line(&mut resp).unwrap();
            let v: serde_json::Value = serde_json::from_str(resp.trim()).unwrap();
            assert_eq!(v["ok"], expect_ok, "req={req} resp={resp}");
        }
        drop(client);
        drop(reader);
        t.join().unwrap().unwrap();
    }

    #[test]
    fn runtime_security_rejects_trailing_slash_symlink_writable_xdg_and_non_socket() {
        let uid = current_uid().unwrap();
        let base = unique_temp_dir("sec");
        let target_dir = ensure_private_dir(&base.join("real"), uid).unwrap();
        let link = base.join("symlink");
        symlink(&target_dir, &link).unwrap();

        // Trailing slash symlink bypass must fail closed
        let link_with_slash = format!("{}/", link.display());
        assert!(
            resolve_runtime_dir_from(Some(OsStr::new(&link_with_slash)), None, &base, uid).is_err()
        );

        // Group/world-writable XDG_RUNTIME_DIR must be rejected
        let writable = base.join("writable");
        fs::create_dir(&writable).unwrap();
        fs::set_permissions(&writable, Permissions::from_mode(0o775)).unwrap();
        assert!(resolve_runtime_dir_from(None, Some(writable.as_os_str()), &base, uid).is_err());

        // Non-socket regular file at omatainer.sock must not be unlinked
        let rt_dir = ensure_private_dir(&base.join("rt"), uid).unwrap();
        let reg = socket_path_in(&rt_dir);
        fs::write(&reg, b"important").unwrap();
        assert!(probe_socket(&reg).is_err());
        assert!(reg.exists());

        // Symlinked lockfile must be rejected by O_NOFOLLOW
        let rt_dir2 = ensure_private_dir(&base.join("rt2"), uid).unwrap();
        let decoy = base.join("decoy");
        fs::write(&decoy, b"").unwrap();
        symlink(&decoy, lock_path_in(&rt_dir2)).unwrap();
        assert!(try_acquire_instance_lock(&rt_dir2, uid).is_err());

        // Stale socket recovery succeeds cleanly
        let rt_dir3 = ensure_private_dir(&base.join("rt3"), uid).unwrap();
        let stale_sock = socket_path_in(&rt_dir3);
        let dead = UnixListener::bind(&stale_sock).unwrap();
        drop(dead);
        assert!(stale_sock.exists());
        let (d, _rx) = test_dispatch();
        let guard = match start_ipc_at(&rt_dir3, uid, d).unwrap() {
            StartIpcResult::Started(g) => g,
            StartIpcResult::AlreadyRunning => panic!("expected stale socket recovery"),
        };
        drop(guard);

        let _ = fs::remove_dir_all(&base);
    }

    #[test]
    fn ipc_framing_handles_multibyte_utf8_overflow_invalid_utf8_and_bad_json_types() {
        // Multi-byte UTF-8 line straddling MAX_LINE_BYTES must return TooLong, not InvalidData
        let mut multibyte = "é".repeat((MAX_LINE_BYTES / 2) + 4);
        multibyte.push('\n');
        let mut cursor = io::Cursor::new(multibyte.as_bytes());
        assert_eq!(
            read_bounded_line(&mut cursor, MAX_LINE_BYTES).unwrap(),
            BoundedLine::TooLong
        );

        // Invalid UTF-8 bytes sent over client stream must yield clean JSON error and close
        let (d, _rx) = test_dispatch();
        let (mut client, server) = UnixStream::pair().unwrap();
        let d_c = d.clone();
        let t = std::thread::spawn(move || handle_client_stream(server, &d_c));
        client.write_all(b"\xff\xfe\n").unwrap();
        client.flush().unwrap();
        let mut reader = BufReader::new(client);
        let mut resp = String::new();
        reader.read_line(&mut resp).unwrap();
        let v: serde_json::Value = serde_json::from_str(resp.trim()).unwrap();
        assert_eq!(v["ok"], false);
        assert!(v["error"].as_str().unwrap().contains("UTF-8"));
        let mut extra = String::new();
        assert_eq!(reader.read_line(&mut extra).unwrap(), 0);
        t.join().unwrap().unwrap();

        // Empty/whitespace and bad JSON types (float/null/bool/u64::MAX) fail cleanly
        for req in [
            "",
            "   ",
            r#"{"op":"scene","n":0.0}"#,
            r#"{"op":"scene","n":null}"#,
            r#"{"op":"deckPlay","deck":true}"#,
            r#"{"op":"fxAdd","kind":18446744073709551615}"#,
            r#"{"op":"fxAdd","kind":4294967296}"#,
            r#"{"op":"fxAdd","kind":0.5}"#,
        ] {
            let out = handle_ipc_line(req, &d);
            let parsed: serde_json::Value = serde_json::from_str(&out).unwrap();
            assert_eq!(parsed["ok"], false, "expected ok:false for {req}");
        }
    }

    #[test]
    fn runtime_dir_rejects_relative_and_parent_traversal_and_send_op_guards_payload() {
        let uid = current_uid().unwrap();
        let base = unique_temp_dir("pathguard");

        assert!(
            resolve_runtime_dir_from(Some(OsStr::new("relative/rt")), None, &base, uid).is_err()
        );
        assert!(
            resolve_runtime_dir_from(None, Some(OsStr::new("relative/xdg")), &base, uid).is_err()
        );
        let dotdot = base.join("a/../b");
        assert!(resolve_runtime_dir_from(Some(dotdot.as_os_str()), None, &base, uid).is_err());
        assert!(resolve_runtime_dir_from(None, Some(dotdot.as_os_str()), &base, uid).is_err());

        // Default `ctl` with no op resolves to status
        assert_eq!(
            parse_ctl(&[]),
            Ok(CliAction::CtlSend(r#"{"op":"status"}"#.into()))
        );

        // send_op_at rejects newline smuggling and >= MAX_LINE_BYTES payloads before connecting
        let fake_sock = base.join("nope.sock");
        assert!(send_op_at(&fake_sock, "{\"op\":\"status\"}\n{\"op\":\"play\"}").is_err());
        assert!(send_op_at(&fake_sock, "{\"op\":\"status\"}\r").is_err());
        let exact_max = "x".repeat(MAX_LINE_BYTES);
        assert!(send_op_at(&fake_sock, &exact_max).is_err());

        let _ = fs::remove_dir_all(&base);
    }
}
