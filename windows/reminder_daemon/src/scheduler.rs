//! Pure scheduling logic (unit-testable): what to show now and when to wake next.
use crate::schedule_store::{Delivered, Item};

pub const OVERDUE_WINDOW_MS: i64 = 5 * 60 * 1000;
pub const MAX_INDIVIDUAL: usize = 2;

#[derive(Debug, PartialEq)]
pub enum Delivery {
    Single(Item),
    /// One summary toast replaces a backlog of overdue reminders.
    Summary(usize),
}

#[derive(Debug, Default, PartialEq)]
pub struct Plan {
    pub deliveries: Vec<Delivery>,
    /// Every due id is recorded as delivered, including summarised ones.
    pub mark: Vec<String>,
}

pub fn plan_due(items: &[Item], delivered: &Delivered, now_ms: i64) -> Plan {
    let mut due: Vec<&Item> = items
        .iter()
        .filter(|i| i.fire_at_ms <= now_ms && !delivered.contains(&i.id))
        .collect();
    if due.is_empty() {
        return Plan::default();
    }
    due.sort_by_key(|i| i.fire_at_ms);
    let fresh = due.len() <= MAX_INDIVIDUAL
        && due.iter().all(|i| now_ms - i.fire_at_ms < OVERDUE_WINDOW_MS);
    let deliveries = if fresh {
        due.iter().map(|i| Delivery::Single((*i).clone())).collect()
    } else {
        vec![Delivery::Summary(due.len())]
    };
    Plan { deliveries, mark: due.iter().map(|i| i.id.clone()).collect() }
}

/// Earliest not-yet-delivered fire time strictly after `now_ms`.
pub fn next_fire(items: &[Item], delivered: &Delivered, now_ms: i64) -> Option<i64> {
    items
        .iter()
        .filter(|i| i.fire_at_ms > now_ms && !delivered.contains(&i.id))
        .map(|i| i.fire_at_ms)
        .min()
}

pub fn xml_escape(text: &str) -> String {
    let mut out = String::with_capacity(text.len());
    for c in text.chars() {
        match c {
            '&' => out.push_str("&amp;"),
            '<' => out.push_str("&lt;"),
            '>' => out.push_str("&gt;"),
            '"' => out.push_str("&quot;"),
            '\'' => out.push_str("&apos;"),
            _ => out.push(c),
        }
    }
    out
}

fn action_uri(uri: &str, name: &str, minutes: Option<u32>) -> String {
    let rest = uri.strip_prefix("xingji://open").unwrap_or("");
    let mut out = format!("xingji://{name}{rest}");
    if let Some(m) = minutes {
        out.push(if out.contains('?') { '&' } else { '?' });
        out.push_str(&format!("minutes={m}"));
    }
    out
}

/// Mirrors `DesktopService.toastXml` in the Flutter app.
pub fn toast_xml(title: &str, body: &str, uri: &str, actions: bool) -> String {
    let uri = if uri.starts_with("xingji://") { uri } else { "xingji://open" };
    let buttons = if actions {
        format!(
            "<actions><action content=\"完成本次\" activationType=\"protocol\" arguments=\"{}\"/>\
             <action content=\"稍后 10 分钟\" activationType=\"protocol\" arguments=\"{}\"/></actions>",
            xml_escape(&action_uri(uri, "complete", None)),
            xml_escape(&action_uri(uri, "snooze", Some(10)))
        )
    } else {
        String::new()
    };
    format!(
        "<toast activationType=\"protocol\" launch=\"{}\"><visual><binding template=\"ToastGeneric\">\
         <text>{}</text><text>{}</text></binding></visual>{}\
         <audio src=\"ms-winsoundevent:Notification.Reminder\"/></toast>",
        xml_escape(uri),
        xml_escape(title),
        xml_escape(body),
        buttons
    )
}

pub fn summary_text(count: usize) -> (String, String) {
    (
        "星记 · 逾期提醒".to_string(),
        format!("有 {count} 项备忘录需要处理，打开星记查看。"),
    )
}

#[cfg(test)]
mod tests {
    use super::*;

    fn item(id: &str, at: i64) -> Item {
        Item { id: id.into(), fire_at_ms: at, title: "t".into(), ..Default::default() }
    }

    #[test]
    fn nearest_future_item_ignores_delivered_and_past() {
        let mut d = Delivered::default();
        d.mark("b", 0);
        let items = [item("a", 900), item("b", 1_500), item("c", 3_000), item("d", 2_000)];
        assert_eq!(next_fire(&items, &d, 1_000), Some(2_000));
        assert_eq!(next_fire(&items, &d, 5_000), None);
        assert_eq!(next_fire(&[], &d, 0), None);
    }

    #[test]
    fn fresh_due_items_fire_individually() {
        let items = [item("a", 10_000), item("b", 20_000), item("c", 999_999)];
        let plan = plan_due(&items, &Delivered::default(), 30_000);
        assert_eq!(plan.deliveries.len(), 2);
        assert!(matches!(&plan.deliveries[0], Delivery::Single(i) if i.id == "a"));
        assert_eq!(plan.mark, vec!["a", "b"]);
    }

    #[test]
    fn backlog_or_stale_items_collapse_into_one_summary() {
        let many = [item("a", 1), item("b", 2), item("c", 3)];
        let plan = plan_due(&many, &Delivered::default(), 60_000);
        assert_eq!(plan.deliveries, vec![Delivery::Summary(3)]);
        assert_eq!(plan.mark.len(), 3);
        let stale = [item("a", 0)];
        let plan = plan_due(&stale, &Delivered::default(), OVERDUE_WINDOW_MS);
        assert_eq!(plan.deliveries, vec![Delivery::Summary(1)]);
        let edge = plan_due(&stale, &Delivered::default(), OVERDUE_WINDOW_MS - 1);
        assert!(matches!(edge.deliveries[0], Delivery::Single(_)));
    }

    #[test]
    fn delivered_items_never_repeat() {
        let mut d = Delivered::default();
        d.mark("a", 1);
        assert_eq!(plan_due(&[item("a", 1)], &d, 2), Plan::default());
    }

    #[test]
    fn xml_special_characters_are_escaped() {
        assert_eq!(xml_escape("a&b<c>d\"e'f"), "a&amp;b&lt;c&gt;d&quot;e&apos;f");
        let xml = toast_xml("<x>&", "\"'", "xingji://open?id=1&occurrence=2", true);
        assert!(xml.contains("&lt;x&gt;&amp;"));
        assert!(xml.contains("xingji://complete?id=1&amp;occurrence=2"));
        assert!(xml.contains("xingji://snooze?id=1&amp;occurrence=2&amp;minutes=10"));
        assert!(!xml.contains("<x>"));
    }

    #[test]
    fn foreign_uri_falls_back_to_open() {
        let xml = toast_xml("t", "b", "javascript:alert(1)", false);
        assert!(xml.contains("launch=\"xingji://open\""));
        assert!(!xml.contains("<actions>"));
    }
}
