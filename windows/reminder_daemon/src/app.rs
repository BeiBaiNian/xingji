//! Daemon state: snapshot, delivered ledger, waitable timer and toast delivery.
use std::cell::RefCell;
use std::collections::HashSet;
use std::path::PathBuf;

use windows::core::HSTRING;
use windows::Data::Xml::Dom::XmlDocument;
use windows::UI::Notifications::{ToastNotification, ToastNotificationManager};
use windows::Win32::Foundation::{FILETIME, HANDLE, SYSTEMTIME};
use windows::Win32::System::Threading::{CancelWaitableTimer, SetWaitableTimer};
use windows::Win32::System::Time::{FileTimeToSystemTime, SystemTimeToTzSpecificLocalTime};

use crate::scheduler::{self, Delivery};
use crate::schedule_store::{self, Delivered, Snapshot};

pub const APP_ID: &str = "XingJi.Desktop";

pub struct App {
    pub dir: PathBuf,
    pub snapshot: Option<Snapshot>,
    pub delivered: Delivered,
    pub timer: HANDLE,
    pub quit_event: HANDLE,
    pub data_dir_arg: Option<String>,
}

thread_local! {
    static APP: RefCell<Option<App>> = const { RefCell::new(None) };
}

pub fn install(app: App) {
    APP.with(|slot| *slot.borrow_mut() = Some(app));
}

/// The daemon is single-threaded; re-entrant calls are ignored instead of panicking.
pub fn with<R>(f: impl FnOnce(&mut App) -> R) -> Option<R> {
    APP.with(|slot| slot.try_borrow_mut().ok().and_then(|mut guard| guard.as_mut().map(f)))
}

pub fn now_ms() -> i64 {
    std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|d| d.as_millis() as i64)
        .unwrap_or(0)
}

fn local_parts(ms: i64) -> Option<SYSTEMTIME> {
    let ticks = (ms.max(0) as u64) * 10_000 + 116_444_736_000_000_000;
    let file_time = FILETIME { dwLowDateTime: ticks as u32, dwHighDateTime: (ticks >> 32) as u32 };
    let mut utc = SYSTEMTIME::default();
    let mut local = SYSTEMTIME::default();
    unsafe {
        FileTimeToSystemTime(&file_time, &mut utc).ok()?;
        SystemTimeToTzSpecificLocalTime(None, &utc, &mut local).ok()?;
    }
    Some(local)
}

fn describe_time(ms: i64) -> String {
    let (Some(then), Some(now)) = (local_parts(ms), local_parts(now_ms())) else {
        return String::new();
    };
    if (then.wYear, then.wMonth, then.wDay) == (now.wYear, now.wMonth, now.wDay) {
        format!("今天 {:02}:{:02}", then.wHour, then.wMinute)
    } else {
        format!("{:02}-{:02} {:02}:{:02}", then.wMonth, then.wDay, then.wHour, then.wMinute)
    }
}

fn show_toast(xml: &str, tag: &str) -> windows::core::Result<()> {
    let document = XmlDocument::new()?;
    document.LoadXml(&HSTRING::from(xml))?;
    let toast = ToastNotification::CreateToastNotification(&document)?;
    toast.SetTag(&HSTRING::from(tag))?;
    toast.SetGroup(&HSTRING::from("memo"))?;
    ToastNotificationManager::CreateToastNotifierWithId(&HSTRING::from(APP_ID))?.Show(&toast)
}

impl App {
    /// Re-reads the encrypted snapshot (a corrupt file keeps the previous one).
    pub fn reload(&mut self) {
        match schedule_store::load_snapshot(&self.dir) {
            Ok(snapshot) => self.snapshot = snapshot,
            Err(_) => {}
        }
        if let Some(snapshot) = &self.snapshot {
            let live: HashSet<&str> = snapshot.items.iter().map(|i| i.id.as_str()).collect();
            if self.delivered.prune(&live) {
                let _ = self.delivered.save(&self.dir);
            }
        }
        self.tick();
    }

    /// Delivers everything due, then re-arms the timer for the next reminder.
    pub fn tick(&mut self) {
        let now = now_ms();
        if let Some(snapshot) = self.snapshot.as_ref().filter(|s| s.enabled) {
            let plan = scheduler::plan_due(&snapshot.items, &self.delivered, now);
            let mut shown = true;
            for delivery in &plan.deliveries {
                let result = match delivery {
                    Delivery::Single(item) => show_toast(
                        &scheduler::toast_xml(&item.title, &item.body, &item.uri, item.actions),
                        &item.id,
                    ),
                    Delivery::Summary(count) => {
                        let (title, body) = scheduler::summary_text(*count);
                        show_toast(&scheduler::toast_xml(&title, &body, "xingji://open", false), "overdue")
                    }
                };
                shown &= result.is_ok();
            }
            // Only record success so a transient failure is retried on resume/reload.
            if shown && !plan.mark.is_empty() {
                for id in &plan.mark {
                    self.delivered.mark(id, now);
                }
                let _ = self.delivered.save(&self.dir);
            }
        }
        self.arm(now);
    }

    fn arm(&self, now: i64) {
        let next = self
            .snapshot
            .as_ref()
            .filter(|s| s.enabled)
            .and_then(|s| scheduler::next_fire(&s.items, &self.delivered, now));
        unsafe {
            match next {
                Some(at) => {
                    // Negative = relative, in 100 ns units. +30 ms avoids waking just early.
                    let due = -((at - now).max(0) + 30).saturating_mul(10_000);
                    let _ = SetWaitableTimer(self.timer, &due, 0, None, None, false);
                }
                None => {
                    let _ = CancelWaitableTimer(self.timer);
                }
            }
        }
    }

    pub fn status_text(&self) -> String {
        let now = now_ms();
        match &self.snapshot {
            Some(s) if !s.enabled => "提醒已暂停".to_string(),
            Some(s) => match scheduler::next_fire(&s.items, &self.delivered, now) {
                Some(at) => format!("下次提醒：{}", describe_time(at)),
                None => "暂无待发提醒".to_string(),
            },
            None => "暂无待发提醒".to_string(),
        }
    }
}
