use rem_core::Collection;
use serde::Serialize;
use tauri::{AppHandle, Manager};
use tauri_plugin_notification::NotificationExt;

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

fn send_os_notification(app: &AppHandle, title: &str, body: &str) -> Result<(), String> {
    app.notification()
        .builder()
        .title(title)
        .body(body)
        .show()
        .map_err(|err| format!("failed to send desktop notification: {err}"))
}

#[tauri::command]
pub async fn reminder_notify_due(
    app: AppHandle,
    now: i64,
) -> Result<ReminderDispatchResult, String> {
    tauri::async_runtime::spawn_blocking(move || {
        let collection = app.state::<Collection>();
        handle_notify_due_with(&collection, now, |title, body| {
            send_os_notification(&app, title, body)
        })
    })
    .await
    .map_err(|err| format!("reminder task failed: {err}"))?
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
    fn delivery_error_propagates_to_caller_instead_of_reporting_sent() {
        let tmp = TempCollection::new("delivery-error");
        let deck = tmp.collection.create_deck("Japanese", NOW).unwrap();
        tmp.collection
            .create_card(&deck.id, "猫", "cat", vec![], NOW)
            .unwrap();

        let err = handle_notify_due_with(&tmp.collection, NOW, |_t, _b| {
            Err("notification permission denied".to_owned())
        })
        .unwrap_err();
        assert_eq!(err, "notification permission denied");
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
