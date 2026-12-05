mod cli;
mod file_open;
mod fsrs_sched;
mod menu;
mod relaunch;
mod reminders;
mod skills;
mod storage;
mod study;
mod sync;

use tauri::Manager;

#[tauri::command]
fn window_set_theme(window: tauri::WebviewWindow, theme: Option<String>) -> Result<(), String> {
    let target = match theme.as_deref() {
        Some("light") => Some(tauri::Theme::Light),
        Some("dark") => Some(tauri::Theme::Dark),
        _ => None,
    };
    window.set_theme(target).map_err(|err| err.to_string())
}

#[cfg_attr(mobile, tauri::mobile_entry_point)]
pub fn run() {
    let builder = tauri::Builder::default();
    #[cfg(desktop)]
    let builder = builder.plugin(tauri_plugin_single_instance::init(|app, args, cwd| {
        file_open::handle_second_instance_args(app, &args, &cwd);
    }));

    builder
        .plugin(tauri_plugin_notification::init())
        .plugin(tauri_plugin_process::init())
        .plugin(tauri_plugin_updater::Builder::new().build())
        .invoke_handler(tauri::generate_handler![
            cli::cli_status,
            cli::cli_install,
            skills::skills_status,
            skills::skills_install,
            file_open::file_open_ready,
            file_open::file_open_preview_apkg,
            file_open::file_open_import_apkg,
            file_open::file_open_dismiss,
            reminders::reminder_notify_due,
            relaunch::app_relaunch,
            window_set_theme,
            fsrs_sched::fsrs_optimize,
            study::study_start,
            study::study_reveal,
            study::study_grade,
            study::study_advance_preview,
            study::study_undo_last_grade,
            study::study_suspend_current,
            study::study_end,
            storage::storage_create_deck,
            storage::storage_list_decks,
            storage::storage_get_deck,
            storage::storage_delete_deck,
            storage::storage_delete_deck_tree,
            storage::storage_update_deck,
            storage::storage_create_card,
            storage::storage_create_card_or_cloze,
            storage::storage_update_cloze_note,
            storage::storage_propose_drafts,
            storage::storage_list_drafts,
            storage::storage_resolve_draft,
            storage::storage_get_card,
            storage::storage_list_cards,
            storage::storage_search_cards,
            storage::storage_update_card,
            storage::storage_delete_card,
            storage::storage_commit_review,
            storage::storage_list_review_logs,
            storage::storage_get_today_summary,
            storage::storage_get_stats,
            storage::storage_due_cards,
            storage::storage_count_due,
            storage::storage_get_daily_stat,
            storage::storage_import_decks,
            storage::storage_preview_apkg,
            storage::storage_import_apkg,
            storage::storage_put_asset,
            storage::storage_get_asset,
            storage::storage_sweep_orphan_assets,
            sync::sync_get_status,
            sync::sync_fetch_providers,
            sync::sync_sign_in_oauth,
            sync::sync_sign_in_token,
            sync::sync_confirm_account_switch,
            sync::sync_cancel_account_switch,
            sync::sync_now,
            sync::sync_refresh_account,
            sync::sync_start_trial,
            sync::sync_sign_out,
            sync::sync_delete_account,
            sync::sync_open_external_url,
            sync::sync_open_polar_checkout,
            sync::sync_open_polar_portal,
        ])
        .setup(|app| {
            let database_path = rem_core::default_database_path()
                .map_err(|error| std::io::Error::other(error.to_string()))?;
            let collection = rem_core::Collection::open(database_path)
                .map_err(|error| std::io::Error::other(error.to_string()))?;
            app.manage(collection);
            app.manage(study::StudySessions::default());
            app.manage(sync::SyncManager::default());
            let open_files = file_open::OpenFileState::default();
            open_files.ingest_cli_args(std::env::args_os().skip(1));
            app.manage(open_files);
            app.state::<sync::SyncManager>()
                .reconcile_poke_listener(app.handle(), &app.state::<rem_core::Collection>());

            #[cfg(desktop)]
            {
                if let Ok(app_menu) = menu::build_app_menu(app.handle()) {
                    let _ = app.set_menu(app_menu);
                }
            }

            #[cfg(target_os = "macos")]
            if let Some(window) = app.get_webview_window("main") {
                use tauri::window::{Effect, EffectState, EffectsBuilder};
                let effects = EffectsBuilder::new()
                    .effects([Effect::LiquidGlassRegular, Effect::Sidebar])
                    .state(EffectState::FollowsWindowActiveState)
                    .build();
                let _ = window.set_effects(effects);
            }

            #[cfg(target_os = "windows")]
            if let Some(window) = app.get_webview_window("main") {
                use tauri::window::{Effect, EffectsBuilder};
                let effects = EffectsBuilder::new().effect(Effect::Mica).build();
                let _ = window.set_effects(effects);
            }

            if cfg!(debug_assertions) {
                app.handle().plugin(
                    tauri_plugin_log::Builder::default()
                        .level(log::LevelFilter::Info)
                        .build(),
                )?;
            }
            Ok(())
        })
        .on_menu_event(|app, event| {
            #[cfg(desktop)]
            menu::handle_menu_event(app, event);
            #[cfg(not(desktop))]
            let _ = (app, event);
        })
        .build(tauri::generate_context!())
        .expect("error while building tauri application")
        .run(|app_handle, event| {
            #[cfg(any(target_os = "macos", target_os = "ios", target_os = "android"))]
            if let tauri::RunEvent::Opened { urls } = event {
                file_open::handle_opened_urls(app_handle, urls);
            }
            #[cfg(not(any(target_os = "macos", target_os = "ios", target_os = "android")))]
            let _ = (app_handle, event);
        });
}

#[cfg(test)]
mod tests {
    #[test]
    fn packaged_webview_has_a_restrictive_csp() {
        let config: serde_json::Value =
            serde_json::from_str(include_str!("../tauri.conf.json")).unwrap();
        let csp = config["app"]["security"]["csp"].as_object().unwrap();

        assert_eq!(csp["default-src"], "'self'");
        assert_eq!(csp["connect-src"], "'self' ipc: http://ipc.localhost");
        assert_eq!(csp["font-src"], "'self' data:");
        assert_eq!(csp["img-src"], "'self' blob: data:");
        assert_eq!(csp["media-src"], "'self' blob:");
        assert_eq!(csp["object-src"], "'none'");
        assert_eq!(csp["base-uri"], "'none'");
        assert_eq!(csp["frame-src"], "'none'");
        assert_eq!(csp["form-action"], "'none'");
        assert!(!csp["script-src"].as_str().unwrap().contains("unsafe"));
    }

    #[test]
    fn updater_and_release_bundle_configuration_are_valid() {
        let base: serde_json::Value =
            serde_json::from_str(include_str!("../tauri.conf.json")).unwrap();
        let updater = &base["plugins"]["updater"];
        assert!(
            !updater["pubkey"].as_str().unwrap_or("").is_empty(),
            "updater pubkey must be configured"
        );
        let endpoints = updater["endpoints"].as_array().unwrap();
        assert!(!endpoints.is_empty());
        for ep in endpoints {
            assert!(
                ep.as_str().unwrap().starts_with("https://"),
                "updater endpoint must use HTTPS"
            );
        }

        let release: serde_json::Value =
            serde_json::from_str(include_str!("../tauri.release.conf.json")).unwrap();
        assert_eq!(release["bundle"]["createUpdaterArtifacts"], true);
        let external_bin = release["bundle"]["externalBin"].as_array().unwrap();
        assert!(external_bin.iter().any(|v| v == "binaries/rem"));
    }

    #[test]
    fn bundle_registers_apkg_and_colpkg_file_associations() {
        let base: serde_json::Value =
            serde_json::from_str(include_str!("../tauri.conf.json")).unwrap();
        let assocs = base["bundle"]["fileAssociations"]
            .as_array()
            .expect("bundle.fileAssociations must be configured");
        let exts: Vec<&str> = assocs
            .iter()
            .flat_map(|assoc| assoc["ext"].as_array().into_iter().flatten())
            .filter_map(|v| v.as_str())
            .collect();
        assert!(exts.contains(&"apkg"), "must associate .apkg");
        assert!(exts.contains(&"colpkg"), "must associate .colpkg");
        for assoc in assocs {
            assert_eq!(assoc["role"], "Viewer");
            assert_eq!(assoc["rank"], "Alternate");
        }
    }

    #[test]
    fn default_capability_enables_notification_permission() {
        let cap: serde_json::Value =
            serde_json::from_str(include_str!("../capabilities/default.json")).unwrap();
        let perms = cap["permissions"].as_array().unwrap();
        assert!(
            perms.iter().any(|p| p == "notification:default"),
            "capabilities/default.json must grant notification:default"
        );
    }

    #[test]
    fn main_window_configures_native_overlay_titlebar_and_transparency() {
        let base: serde_json::Value =
            serde_json::from_str(include_str!("../tauri.conf.json")).unwrap();
        let win = &base["app"]["windows"][0];
        assert_eq!(win["titleBarStyle"], "Overlay");
        assert_eq!(win["hiddenTitle"], true);
        assert_eq!(win["transparent"], true);
        assert_eq!(win["trafficLightPosition"]["x"], 16);
        assert_eq!(win["trafficLightPosition"]["y"], 20);
    }
}
