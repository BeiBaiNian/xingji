#![cfg_attr(not(test), windows_subsystem = "windows")]
//! 星记后台提醒服务: a tiny native daemon that keeps reminders and the tray
//! alive after the Flutter UI exits. It never touches the vault key; it only
//! reads a DPAPI-protected schedule snapshot written by xingji.exe.

mod app;
mod ipc;
mod schedule_store;
mod scheduler;
mod tray_host;

use windows::core::PCWSTR;
use windows::Win32::Foundation::{HANDLE, WAIT_OBJECT_0};
use windows::Win32::System::Threading::{
    CreateWaitableTimerExW, CREATE_WAITABLE_TIMER_HIGH_RESOLUTION,
    INFINITE, TIMER_ALL_ACCESS,
};
use windows::Win32::System::WinRT::{RoInitialize, RO_INIT_SINGLETHREADED};
use windows::Win32::UI::Shell::SetCurrentProcessExplicitAppUserModelID;
use windows::Win32::UI::WindowsAndMessaging::{
    DispatchMessageW, MsgWaitForMultipleObjects, PeekMessageW, TranslateMessage, MSG, PM_REMOVE,
    QS_ALLINPUT, WM_QUIT,
};

fn main() {
    let args = ipc::parse_args(std::env::args_os().skip(1));
    let names = ipc::names(&args.data_dir);
    if args.quit {
        ipc::quit_running(&names);
        return;
    }
    if args.status {
        std::process::exit(if ipc::instance_running(&names.mutex) { 0 } else { 1 });
    }
    let Some(_instance) = ipc::acquire_instance(&names.mutex) else { return };
    let (Some(reload), Some(quit)) = (
        ipc::create_event(&names.reload, false),
        ipc::create_event(&names.quit, true),
    ) else {
        return;
    };
    let timer = unsafe {
        CreateWaitableTimerExW(None, PCWSTR::null(), CREATE_WAITABLE_TIMER_HIGH_RESOLUTION, TIMER_ALL_ACCESS.0)
            .or_else(|_| CreateWaitableTimerExW(None, PCWSTR::null(), 0, TIMER_ALL_ACCESS.0))
    };
    let Ok(timer) = timer else { return };
    let timer = ipc::Handle(timer);

    unsafe {
        let _ = RoInitialize(RO_INIT_SINGLETHREADED);
        // Share the toast identity and xingji:// protocol registration of xingji.exe.
        let _ = SetCurrentProcessExplicitAppUserModelID(windows::core::w!("XingJi.Desktop"));
    }

    let dir = ipc::data_dir(&args.data_dir);
    let _ = std::fs::create_dir_all(&dir);
    app::install(app::App {
        delivered: schedule_store::Delivered::load(&dir),
        dir,
        snapshot: None,
        timer: timer.0,
        quit_event: quit.0,
        data_dir_arg: args.data_dir.clone(),
    });
    let Some(window) = tray_host::create(&names.window_title) else { return };
    app::with(|a| a.reload());

    let handles: [HANDLE; 3] = [timer.0, reload.0, quit.0];
    'outer: loop {
        let signalled = unsafe { MsgWaitForMultipleObjects(Some(&handles), false, INFINITE, QS_ALLINPUT) };
        let index = signalled.0.wrapping_sub(WAIT_OBJECT_0.0);
        match index {
            0 => {
                app::with(|a| a.tick());
            }
            1 => {
                tray_host::ensure_hotkey(window);
                app::with(|a| a.reload());
            }
            2 => break,
            3 => unsafe {
                let mut message = MSG::default();
                while PeekMessageW(&mut message, None, 0, 0, PM_REMOVE).as_bool() {
                    if message.message == WM_QUIT {
                        break 'outer;
                    }
                    let _ = TranslateMessage(&message);
                    DispatchMessageW(&message);
                }
            },
            _ => break,
        }
    }
    tray_host::destroy(window);
}
