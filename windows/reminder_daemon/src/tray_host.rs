//! Hidden host window: tray icon, Ctrl+Shift+N, power/time/Explorer notifications.
use std::sync::atomic::{AtomicBool, AtomicU32, Ordering};

use windows::core::{w, PCWSTR};
use windows::Win32::Foundation::{HANDLE, HINSTANCE, HWND, LPARAM, LRESULT, POINT, WPARAM};
use windows::Win32::System::LibraryLoader::GetModuleHandleW;
use windows::Win32::UI::Input::KeyboardAndMouse::{RegisterHotKey, UnregisterHotKey, MOD_CONTROL, MOD_NOREPEAT, MOD_SHIFT};
use windows::Win32::UI::Shell::{
    Shell_NotifyIconW, NIF_ICON, NIF_MESSAGE, NIF_TIP, NIM_ADD, NIM_DELETE, NIM_MODIFY, NOTIFYICONDATAW,
};
use windows::Win32::UI::WindowsAndMessaging::*;

use crate::{app, ipc};

const WM_TRAY: u32 = WM_APP + 1;
const HOTKEY_ID: i32 = 71;
const TIMER_TRAY: usize = 1;
const TIMER_HOTKEY: usize = 2;
const TIMER_RESUME: usize = 3;
const RETRY_LIMIT: u32 = 20;
const CMD_OPEN: usize = 1;
const CMD_NEW: usize = 2;
const CMD_QUIT: usize = 3;

static TASKBAR_CREATED: AtomicU32 = AtomicU32::new(0);
static TRAY_ADDED: AtomicBool = AtomicBool::new(false);
static HOTKEY_OK: AtomicBool = AtomicBool::new(false);
static TRAY_TRIES: AtomicU32 = AtomicU32::new(0);
static HOTKEY_TRIES: AtomicU32 = AtomicU32::new(0);

fn data_dir_arg() -> Option<String> {
    app::with(|a| a.data_dir_arg.clone()).flatten()
}

fn open_main(uri: &str) {
    ipc::launch_main(uri, &data_dir_arg());
}

fn tray_icon(hwnd: HWND) -> NOTIFYICONDATAW {
    let mut icon = NOTIFYICONDATAW {
        cbSize: std::mem::size_of::<NOTIFYICONDATAW>() as u32,
        hWnd: hwnd,
        uID: 1,
        uFlags: NIF_ICON | NIF_TIP | NIF_MESSAGE,
        uCallbackMessage: WM_TRAY,
        ..Default::default()
    };
    unsafe {
        let module = GetModuleHandleW(None).unwrap_or_default();
        // Icon resource id 1 is embedded by build.rs.
        icon.hIcon = LoadIconW(Some(HINSTANCE(module.0)), PCWSTR(1 as *const u16)).unwrap_or_default();
    }
    for (slot, unit) in icon.szTip.iter_mut().zip("星记 · 后台提醒服务".encode_utf16()) {
        *slot = unit;
    }
    icon
}

fn add_tray(hwnd: HWND) -> bool {
    let icon = tray_icon(hwnd);
    let op = if TRAY_ADDED.load(Ordering::Relaxed) { NIM_MODIFY } else { NIM_ADD };
    let ok = unsafe { Shell_NotifyIconW(op, &icon).as_bool() };
    TRAY_ADDED.store(ok, Ordering::Relaxed);
    ok
}

fn remove_tray(hwnd: HWND) {
    let icon = tray_icon(hwnd);
    unsafe {
        let _ = Shell_NotifyIconW(NIM_DELETE, &icon);
    }
    TRAY_ADDED.store(false, Ordering::Relaxed);
}

fn try_hotkey(hwnd: HWND) -> bool {
    let ok = unsafe {
        RegisterHotKey(Some(hwnd), HOTKEY_ID, MOD_CONTROL | MOD_SHIFT | MOD_NOREPEAT, 'N' as u32).is_ok()
    };
    HOTKEY_OK.store(ok, Ordering::Relaxed);
    unsafe {
        if ok {
            let _ = SetPropW(hwnd, w!("XingJi.HotkeyOk"), Some(HANDLE(1 as *mut _)));
        } else {
            let _ = RemovePropW(hwnd, w!("XingJi.HotkeyOk"));
        }
    }
    ok
}

/// Ensures the daemon holds Ctrl+Shift+N whenever the main UI hands over
/// shell ownership (on start, reload, or resume), using a fast initial retry
/// cadence to avoid multi-second gaps.
pub fn ensure_hotkey(hwnd: HWND) {
    if HOTKEY_OK.load(Ordering::Relaxed) {
        return;
    }
    HOTKEY_TRIES.store(0, Ordering::Relaxed);
    if !try_hotkey(hwnd) {
        unsafe {
            SetTimer(Some(hwnd), TIMER_HOTKEY, 250, None);
        }
    }
}

/// Tray/hotkey registration can race with Explorer startup or with the
/// Flutter app handing its own registrations over, so both retry automatically.
fn start_registration(hwnd: HWND) {
    TRAY_TRIES.store(0, Ordering::Relaxed);
    unsafe {
        if !add_tray(hwnd) {
            SetTimer(Some(hwnd), TIMER_TRAY, 3000, None);
        }
    }
    ensure_hotkey(hwnd);
}

fn show_menu(hwnd: HWND) {
    unsafe {
        let Ok(menu) = CreatePopupMenu() else { return };
        let status = app::with(|a| a.status_text()).unwrap_or_default();
        let status: Vec<u16> = ipc::wide(&status);
        let _ = AppendMenuW(menu, MF_STRING, CMD_OPEN, w!("打开星记"));
        let _ = AppendMenuW(menu, MF_STRING, CMD_NEW, w!("快速新建  Ctrl+Shift+N"));
        let _ = AppendMenuW(menu, MF_SEPARATOR, 0, PCWSTR::null());
        let _ = AppendMenuW(menu, MF_STRING | MF_GRAYED, 0, PCWSTR(status.as_ptr()));
        let _ = AppendMenuW(menu, MF_SEPARATOR, 0, PCWSTR::null());
        let _ = AppendMenuW(menu, MF_STRING, CMD_QUIT, w!("退出后台提醒服务"));
        let mut cursor = POINT::default();
        let _ = GetCursorPos(&mut cursor);
        let _ = SetForegroundWindow(hwnd);
        let chosen = TrackPopupMenu(menu, TPM_RETURNCMD | TPM_RIGHTBUTTON, cursor.x, cursor.y, Some(0), hwnd, None);
        let _ = DestroyMenu(menu);
        match chosen.0 as usize {
            CMD_OPEN => open_main("xingji://open"),
            CMD_NEW => open_main("xingji://new"),
            CMD_QUIT => confirm_quit(hwnd),
            _ => {}
        }
    }
}

fn confirm_quit(hwnd: HWND) {
    let answer = unsafe {
        MessageBoxW(
            Some(hwnd),
            w!("退出后台提醒服务后，关闭星记窗口将不再触发定时提醒。\n\n确定要退出吗？"),
            w!("星记后台提醒服务"),
            MB_YESNO | MB_ICONQUESTION,
        )
    };
    if answer == IDYES {
        app::with(|a| unsafe {
            let _ = windows::Win32::System::Threading::SetEvent(a.quit_event);
        });
    }
}

unsafe extern "system" fn wndproc(hwnd: HWND, message: u32, wparam: WPARAM, lparam: LPARAM) -> LRESULT {
    match message {
        WM_TRAY => {
            match lparam.0 as u32 {
                WM_LBUTTONUP => open_main("xingji://open"),
                WM_RBUTTONUP => show_menu(hwnd),
                _ => {}
            }
            LRESULT(0)
        }
        WM_HOTKEY if wparam.0 as i32 == HOTKEY_ID => {
            open_main("xingji://new");
            LRESULT(0)
        }
        WM_TIMER => {
            match wparam.0 {
                TIMER_TRAY => {
                    if add_tray(hwnd) || TRAY_TRIES.fetch_add(1, Ordering::Relaxed) >= RETRY_LIMIT {
                        let _ = KillTimer(Some(hwnd), TIMER_TRAY);
                    }
                }
                TIMER_HOTKEY => {
                    let tries = HOTKEY_TRIES.fetch_add(1, Ordering::Relaxed) + 1;
                    if try_hotkey(hwnd) || tries >= RETRY_LIMIT {
                        let _ = KillTimer(Some(hwnd), TIMER_HOTKEY);
                    } else if tries == 8 {
                        // After 2s of fast 250ms retries, back off to 2s intervals.
                        SetTimer(Some(hwnd), TIMER_HOTKEY, 2000, None);
                    }
                }
                TIMER_RESUME => {
                    let _ = KillTimer(Some(hwnd), TIMER_RESUME);
                    ensure_hotkey(hwnd);
                    app::with(|a| a.reload());
                }
                _ => {}
            }
            LRESULT(0)
        }
        WM_POWERBROADCAST => {
            const RESUME_AUTOMATIC: usize = 0x12;
            const RESUME_SUSPEND: usize = 0x07;
            if wparam.0 == RESUME_AUTOMATIC || wparam.0 == RESUME_SUSPEND {
                app::with(|a| a.tick());
                // The notification platform may not be ready right after wake-up.
                SetTimer(Some(hwnd), TIMER_RESUME, 3000, None);
            }
            LRESULT(1)
        }
        WM_TIMECHANGE => {
            app::with(|a| a.tick());
            LRESULT(0)
        }
        _ if message != 0 && message == TASKBAR_CREATED.load(Ordering::Relaxed) => {
            TRAY_ADDED.store(false, Ordering::Relaxed);
            TRAY_TRIES.store(0, Ordering::Relaxed);
            if !add_tray(hwnd) {
                SetTimer(Some(hwnd), TIMER_TRAY, 3000, None);
            }
            LRESULT(0)
        }
        _ => DefWindowProcW(hwnd, message, wparam, lparam),
    }
}

pub fn create(title: &str) -> Option<HWND> {
    unsafe {
        let module = GetModuleHandleW(None).ok()?;
        let instance = HINSTANCE(module.0);
        TASKBAR_CREATED.store(RegisterWindowMessageW(w!("TaskbarCreated")), Ordering::Relaxed);
        let class = WNDCLASSW {
            lpfnWndProc: Some(wndproc),
            hInstance: instance,
            lpszClassName: w!("XingJiReminderHost"),
            ..Default::default()
        };
        if RegisterClassW(&class) == 0 {
            return None;
        }
        let title = ipc::wide(title);
        let hwnd = CreateWindowExW(
            WS_EX_TOOLWINDOW,
            w!("XingJiReminderHost"),
            PCWSTR(title.as_ptr()),
            WS_POPUP,
            0,
            0,
            0,
            0,
            None,
            None,
            Some(instance),
            None,
        )
        .ok()?;
        start_registration(hwnd);
        Some(hwnd)
    }
}

pub fn destroy(hwnd: HWND) {
    unsafe {
        let _ = KillTimer(Some(hwnd), TIMER_TRAY);
        let _ = KillTimer(Some(hwnd), TIMER_HOTKEY);
        let _ = KillTimer(Some(hwnd), TIMER_RESUME);
        if HOTKEY_OK.load(Ordering::Relaxed) {
            let _ = UnregisterHotKey(Some(hwnd), HOTKEY_ID);
        }
        let _ = RemovePropW(hwnd, w!("XingJi.HotkeyOk"));
        remove_tray(hwnd);
        let _ = DestroyWindow(hwnd);
    }
}
