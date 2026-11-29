use rem_core::Collection;
use serde::Serialize;
use tauri::State;

#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct ReminderDispatchResult {
    pub sent: bool,
    pub due_count: u64,
}

pub fn format_due_notification(due_count: u64) -> Option<(&'static str, String)> {
    if due_count == 0 {
        return None;
    }
    let body = if due_count == 1 {
        "1 card due for review.".to_owned()
    } else {
        format!("{due_count} cards due for review.")
    };
    Some(("rem", body))
}

pub(crate) fn handle_notify_due_with<F>(
    collection: &Collection,
    now: i64,
    send: F,
) -> Result<ReminderDispatchResult, String>
where
    F: FnOnce(&str, &str) -> Result<(), String>,
{
    let summary = collection
        .compute_today_summary(now)
        .map_err(|err| err.to_string())?;
    let due_count = u64::from(summary.total_due);
    let Some((title, body)) = format_due_notification(due_count) else {
        return Ok(ReminderDispatchResult {
            sent: false,
            due_count: 0,
        });
    };
    send(title, &body)?;
    Ok(ReminderDispatchResult {
        sent: true,
        due_count,
    })
}

#[cfg(target_os = "macos")]
fn send_os_notification(title: &str, body: &str) -> Result<(), String> {
    let status = std::process::Command::new("/usr/bin/osascript")
        .arg("-e")
        .arg("on run argv")
        .arg("-e")
        .arg("display notification (item 2 of argv) with title (item 1 of argv)")
        .arg("-e")
        .arg("end run")
        .arg("--")
        .arg(title)
        .arg(body)
        .status()
        .map_err(|err| format!("failed to launch osascript: {err}"))?;
    if !status.success() {
        return Err(format!("osascript exited with status {status}"));
    }
    Ok(())
}

#[cfg(target_os = "linux")]
fn send_os_notification(title: &str, body: &str) -> Result<(), String> {
    let status = std::process::Command::new("notify-send")
        .arg("--app-name=rem")
        .arg("--")
        .arg(title)
        .arg(body)
        .status()
        .map_err(|err| format!("failed to launch notify-send: {err}"))?;
    if !status.success() {
        return Err(format!("notify-send exited with status {status}"));
    }
    Ok(())
}

#[cfg(target_os = "windows")]
fn send_os_notification(title: &str, body: &str) -> Result<(), String> {
    let script = r#"
[Windows.UI.Notifications.ToastNotificationManager, Windows.UI.Notifications, ContentType = WindowsRuntime] | Out-Null
[Windows.Data.Xml.Dom.XmlDocument, Windows.Data.Xml.Dom.XmlDocument, ContentType = WindowsRuntime] | Out-Null
$t = [System.Security.SecurityElement]::Escape($env:REM_NOTIFY_TITLE)
$b = [System.Security.SecurityElement]::Escape($env:REM_NOTIFY_BODY)
$xml = New-Object Windows.Data.Xml.Dom.XmlDocument
$xml.LoadXml("<toast><visual><binding template='ToastText02'><text id='1'>$t</text><text id='2'>$b</text></binding></visual></toast>")
$toast = New-Object Windows.UI.Notifications.ToastNotification $xml
[Windows.UI.Notifications.ToastNotificationManager]::CreateToastNotifier('com.shettyh.rem').Show($toast)
"#;
    let status = std::process::Command::new("powershell.exe")
        .args([
            "-NoProfile",
            "-NonInteractive",
            "-WindowStyle",
            "Hidden",
            "-Command",
            script,
        ])
        .env("REM_NOTIFY_TITLE", title)
        .env("REM_NOTIFY_BODY", body)
        .status()
        .map_err(|err| format!("failed to launch powershell notification: {err}"))?;
    if !status.success() {
        return Err(format!(
            "powershell notification exited with status {status}"
        ));
    }
    Ok(())
}

#[cfg(not(any(target_os = "macos", target_os = "linux", target_os = "windows")))]
fn send_os_notification(_title: &str, _body: &str) -> Result<(), String> {
    Err("Desktop notifications are not supported on this platform.".to_owned())
}

#[tauri::command]
pub fn reminder_notify_due(
    collection: State<'_, Collection>,
    now: i64,
) -> Result<ReminderDispatchResult, String> {
    handle_notify_due_with(&collection, now, send_os_notification)
}

#[cfg(test)]
mod tests {
    use super::*;
    use rem_core::{CardPatch, FsrsState};
    use std::path::PathBuf;
    use std::sync::atomic::{AtomicU64, Ordering};

    const NOW: i64 = 1_760_000_000_000;
    const MS_PER_DAY: i64 = 86_400_000;

    struct TempCollection {
        dir: PathBuf,
        collection: Collection,
    }

    impl TempCollection {
        fn new(label: &str) -> Self {
            static COUNTER: AtomicU64 = AtomicU64::new(0);
            let n = COUNTER.fetch_add(1, Ordering::Relaxed);
            let dir = std::env::temp_dir().join(format!(
                "rem-reminder-test-{}-{}-{n}",
                label,
                std::process::id()
            ));
            std::fs::create_dir_all(&dir).unwrap();
            let collection = Collection::open(dir.join("rem.sqlite")).unwrap();
            Self { dir, collection }
        }
    }

    impl Drop for TempCollection {
        fn drop(&mut self) {
            let _ = std::fs::remove_dir_all(&self.dir);
        }
    }

    #[test]
    fn formats_singular_and_plural_due_messages() {
        assert_eq!(format_due_notification(0), None);
        assert_eq!(
            format_due_notification(1),
            Some(("rem", "1 card due for review.".to_owned()))
        );
        assert_eq!(
            format_due_notification(14),
            Some(("rem", "14 cards due for review.".to_owned()))
        );
    }

    #[test]
    fn notifies_only_when_cards_are_due() {
        let tmp = TempCollection::new("due-check");
        let mut delivered: Vec<(String, String)> = Vec::new();

        // Empty collection: no notification sent.
        let res = handle_notify_due_with(&tmp.collection, NOW, |t, b| {
            delivered.push((t.to_owned(), b.to_owned()));
            Ok(())
        })
        .unwrap();
        assert_eq!(
            res,
            ReminderDispatchResult {
                sent: false,
                due_count: 0,
            }
        );
        assert!(delivered.is_empty());

        // Add two due cards -> notifies with count 2.
        let deck = tmp.collection.create_deck("Japanese", NOW).unwrap();
        let c1 = tmp
            .collection
            .create_card(&deck.id, "猫", "cat", vec![], NOW)
            .unwrap();
        let c2 = tmp
            .collection
            .create_card(&deck.id, "犬", "dog", vec![], NOW)
            .unwrap();

        let res = handle_notify_due_with(&tmp.collection, NOW, |t, b| {
            delivered.push((t.to_owned(), b.to_owned()));
            Ok(())
        })
        .unwrap();
        assert_eq!(
            res,
            ReminderDispatchResult {
                sent: true,
                due_count: 2,
            }
        );
        assert_eq!(
            delivered,
            vec![("rem".to_owned(), "2 cards due for review.".to_owned())]
        );

        // Suspend one and move the other to the future -> no notification sent.
        delivered.clear();
        tmp.collection
            .update_card(
                &c1.id,
                CardPatch {
                    suspended: Some(true),
                    ..Default::default()
                },
                NOW + 1,
            )
            .unwrap();
        tmp.collection
            .update_card(
                &c2.id,
                CardPatch {
                    scheduling: Some(FsrsState {
                        stability: 5.0,
                        stability_fast: Some(4.0),
                        difficulty: 5.0,
                        due: NOW + 5 * MS_PER_DAY,
                        last_review: Some(NOW),
                        state: 2,
                        reps: 1,
                        ..FsrsState::initial(NOW)
                    }),
                    ..Default::default()
                },
                NOW + 1,
            )
            .unwrap();

        let res = handle_notify_due_with(&tmp.collection, NOW + 2, |t, b| {
            delivered.push((t.to_owned(), b.to_owned()));
            Ok(())
        })
        .unwrap();
        assert_eq!(
            res,
            ReminderDispatchResult {
                sent: false,
                due_count: 0,
            }
        );
        assert!(delivered.is_empty());
    }

    #[test]
    fn dispatch_result_serializes_with_camel_case_wire_keys() {
        let res = ReminderDispatchResult {
            sent: true,
            due_count: 3,
        };
        assert_eq!(
            serde_json::to_value(&res).unwrap(),
            serde_json::json!({
                "sent": true,
                "dueCount": 3,
            })
        );
    }
}
