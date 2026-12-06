mod engine;
mod ipc;
mod theme;
mod ui;

use anyhow::Context;
use eframe::egui;
use std::sync::atomic::AtomicBool;
use std::sync::Arc;

fn main() {
    if let Err(err) = run() {
        eprintln!("error: {err:#}");
        std::process::exit(1);
    }
}

fn run() -> anyhow::Result<()> {
    let args = std::env::args().skip(1).collect::<Vec<_>>();
    match ipc::parse_cli(&args).map_err(|m| anyhow::anyhow!("{m}"))? {
        ipc::CliAction::Help => {
            println!("{}", ipc::main_help_text());
            return Ok(());
        }
        ipc::CliAction::Version => {
            println!("omatainer {}", env!("CARGO_PKG_VERSION"));
            return Ok(());
        }
        ipc::CliAction::CtlHelp => {
            println!("{}", ipc::ctl_help_text());
            return Ok(());
        }
        ipc::CliAction::CtlSend(payload) => return ipc::run_ctl_send(&payload),
        ipc::CliAction::CtlFollow => return ipc::run_ctl_follow(),
        ipc::CliAction::RunGui => {}
    }

    let uid = ipc::current_uid()?;
    let rt_dir = ipc::runtime_dir()?;
    let Some(lock) = ipc::acquire_instance_lock_at(&rt_dir, uid)? else {
        ipc::focus_existing();
        return Ok(());
    };
    let engine = engine::Engine::start().context("audio engine")?;
    let theme_reload = Arc::new(AtomicBool::new(false));
    let dispatch = ipc::IpcDispatch {
        rt: engine.rt.clone(),
        cmd: engine.cmd.clone(),
        snap: engine.snap.clone(),
        theme_reload: theme_reload.clone(),
    };
    let _ipc_guard = ipc::bind_ipc_with_lock(&rt_dir, lock, dispatch)?;

    let options = eframe::NativeOptions {
        viewport: egui::ViewportBuilder::default()
            .with_inner_size([1540.0, 960.0])
            .with_min_inner_size([860.0, 640.0])
            .with_title("omatainer")
            .with_app_id("org.omarchy.omatainer"),
        ..Default::default()
    };
    eframe::run_native(
        "omatainer",
        options,
        Box::new(move |cc| Ok(Box::new(ui::App::new(cc, engine, theme_reload)))),
    )
    .map_err(|e| anyhow::anyhow!("{e}"))?;
    Ok(())
}
