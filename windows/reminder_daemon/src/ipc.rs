//! Profile isolation, named kernel objects, argument parsing and main-app launch.
use std::ffi::OsString;
use std::path::PathBuf;

use windows::core::PCWSTR;
use windows::Win32::Foundation::{CloseHandle, GetLastError, ERROR_ALREADY_EXISTS, HANDLE};
use windows::Win32::System::Threading::{
    CreateEventW, CreateMutexW, OpenEventW, OpenMutexW, SetEvent, EVENT_MODIFY_STATE, SYNCHRONIZATION_SYNCHRONIZE,
};
use windows::Win32::UI::Shell::ShellExecuteW;
use windows::Win32::UI::WindowsAndMessaging::SW_SHOWNORMAL;

#[derive(Debug, Default, PartialEq)]
pub struct Args {
    pub autostart: bool,
    pub quit: bool,
    pub status: bool,
    pub data_dir: Option<String>,
}

pub fn parse_args<I: IntoIterator<Item = OsString>>(args: I) -> Args {
    let mut parsed = Args::default();
    for arg in args {
        let arg = arg.to_string_lossy();
        match arg.as_ref() {
            "--autostart" => parsed.autostart = true,
            "--quit" => parsed.quit = true,
            "--status" => parsed.status = true,
            other => {
                if let Some(dir) = other.strip_prefix("--data-dir=") {
                    if !dir.is_empty() {
                        parsed.data_dir = Some(dir.to_string());
                    }
                }
            }
        }
    }
    parsed
}

/// FNV-1a 64. The Flutter runner (desktop_bridge.cpp) computes the same hash.
pub fn fnv1a(text: &str) -> u64 {
    let mut hash: u64 = 0xcbf29ce484222325;
    for byte in text.bytes() {
        hash ^= u64::from(byte);
        hash = hash.wrapping_mul(0x100000001b3);
    }
    hash
}

pub fn profile_hash(data_dir: &Option<String>) -> String {
    let profile = match data_dir {
        Some(dir) => dir.to_ascii_lowercase(),
        None => "default".to_string(),
    };
    format!("{:016x}", fnv1a(&profile))
}

pub struct Names {
    pub mutex: String,
    pub reload: String,
    pub quit: String,
    pub window_title: String,
}

pub fn names(data_dir: &Option<String>) -> Names {
    let hash = profile_hash(data_dir);
    Names {
        mutex: format!("Local\\XingJi.Reminder.Mutex.{hash}"),
        reload: format!("Local\\XingJi.Reminder.Reload.{hash}"),
        quit: format!("Local\\XingJi.Reminder.Quit.{hash}"),
        window_title: format!("XingJi.Reminder.Window.{hash}"),
    }
}

pub fn data_dir(arg: &Option<String>) -> PathBuf {
    match arg {
        Some(dir) => PathBuf::from(dir),
        None => PathBuf::from(std::env::var_os("LOCALAPPDATA").unwrap_or_default()).join("XingJi"),
    }
}

pub fn wide(text: &str) -> Vec<u16> {
    text.encode_utf16().chain(std::iter::once(0)).collect()
}

pub struct Handle(pub HANDLE);
impl Drop for Handle {
    fn drop(&mut self) {
        if !self.0.is_invalid() {
            unsafe {
                let _ = CloseHandle(self.0);
            }
        }
    }
}

/// Takes the single-instance mutex. `None` means another daemon already owns it.
pub fn acquire_instance(name: &str) -> Option<Handle> {
    let name = wide(name);
    unsafe {
        let handle = CreateMutexW(None, true, PCWSTR(name.as_ptr())).ok()?;
        if GetLastError() == ERROR_ALREADY_EXISTS {
            let _ = CloseHandle(handle);
            return None;
        }
        Some(Handle(handle))
    }
}

pub fn create_event(name: &str, manual_reset: bool) -> Option<Handle> {
    let name = wide(name);
    unsafe { CreateEventW(None, manual_reset, false, PCWSTR(name.as_ptr())).ok().map(Handle) }
}

pub fn instance_running(mutex: &str) -> bool {
    let name = wide(mutex);
    unsafe {
        match OpenMutexW(SYNCHRONIZATION_SYNCHRONIZE, false, PCWSTR(name.as_ptr())) {
            Ok(handle) => {
                let _ = CloseHandle(handle);
                true
            }
            Err(_) => false,
        }
    }
}

pub fn signal(event: &str) -> bool {
    let name = wide(event);
    unsafe {
        match OpenEventW(EVENT_MODIFY_STATE, false, PCWSTR(name.as_ptr())) {
            Ok(handle) => {
                let ok = SetEvent(handle).is_ok();
                let _ = CloseHandle(handle);
                ok
            }
            Err(_) => false,
        }
    }
}

/// `--quit`: asks the running daemon to exit and waits until it released the mutex.
pub fn quit_running(names: &Names) {
    if !signal(&names.quit) {
        return;
    }
    for _ in 0..50 {
        if !instance_running(&names.mutex) {
            return;
        }
        std::thread::sleep(std::time::Duration::from_millis(100));
    }
}

/// Starts `xingji.exe` (next to this executable). A running instance is
/// activated through the app's own single-instance forwarding.
pub fn launch_main(uri: &str, data_dir: &Option<String>) {
    let Ok(exe) = std::env::current_exe() else { return };
    let Some(folder) = exe.parent() else { return };
    let main = folder.join("xingji.exe");
    if !main.exists() {
        return;
    }
    let mut params = format!("\"{uri}\"");
    if let Some(dir) = data_dir {
        params = format!("\"--data-dir={dir}\" {params}");
    }
    let (file, params, dir) = (
        wide(&main.to_string_lossy()),
        wide(&params),
        wide(&folder.to_string_lossy()),
    );
    unsafe {
        ShellExecuteW(
            None,
            windows::core::w!("open"),
            PCWSTR(file.as_ptr()),
            PCWSTR(params.as_ptr()),
            PCWSTR(dir.as_ptr()),
            SW_SHOWNORMAL,
        );
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parses_known_arguments() {
        let args = parse_args(
            ["--autostart", "--data-dir=C:\\Dev Data", "--quit", "--status", "--data-dir="]
                .map(OsString::from),
        );
        assert!(args.autostart && args.quit && args.status);
        assert_eq!(args.data_dir.as_deref(), Some("C:\\Dev Data"));
        assert_eq!(parse_args(Vec::<OsString>::new()), Args::default());
    }

    #[test]
    fn profile_hash_is_stable_and_isolated() {
        // Must stay identical to the C++ implementation in desktop_bridge.cpp.
        assert_eq!(fnv1a(""), 0xcbf29ce484222325);
        assert_eq!(fnv1a("a"), 0xaf63dc4c8601ec8c);
        let a = profile_hash(&None);
        let b = profile_hash(&Some("C:\\Dev".into()));
        assert_ne!(a, b);
        assert_eq!(b, profile_hash(&Some("c:\\dev".into())));
        assert_eq!(a.len(), 16);
        assert!(names(&None).mutex.starts_with("Local\\XingJi.Reminder.Mutex."));
    }
}
