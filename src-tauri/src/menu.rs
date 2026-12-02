#[cfg(desktop)]
use tauri::{
    menu::{Menu, MenuBuilder, MenuEvent, MenuItemBuilder, PredefinedMenuItem, SubmenuBuilder},
    AppHandle, Emitter, Manager, Runtime,
};

#[cfg(desktop)]
pub const MENU_ACTION_EVENT: &str = "rem:menu-action";

#[cfg(desktop)]
pub const MENU_SETTINGS_ID: &str = "rem.settings";
#[cfg(desktop)]
pub const MENU_SEARCH_ID: &str = "rem.search";
#[cfg(desktop)]
pub const MENU_NEW_CARD_ID: &str = "rem.new-card";
#[cfg(desktop)]
pub const MENU_NEW_DECK_ID: &str = "rem.new-deck";
#[cfg(desktop)]
pub const MENU_TOGGLE_SIDEBAR_ID: &str = "rem.toggle-sidebar";

#[cfg(desktop)]
pub fn build_app_menu<R: Runtime>(app: &AppHandle<R>) -> tauri::Result<Menu<R>> {
    let settings = MenuItemBuilder::with_id(MENU_SETTINGS_ID, "Settings…")
        .accelerator("CmdOrCtrl+,")
        .build(app)?;
    let new_card = MenuItemBuilder::with_id(MENU_NEW_CARD_ID, "New Card")
        .accelerator("CmdOrCtrl+N")
        .build(app)?;
    let new_deck = MenuItemBuilder::with_id(MENU_NEW_DECK_ID, "New Deck")
        .accelerator("CmdOrCtrl+Shift+N")
        .build(app)?;
    let search = MenuItemBuilder::with_id(MENU_SEARCH_ID, "Search…")
        .accelerator("CmdOrCtrl+K")
        .build(app)?;
    let toggle_sidebar = MenuItemBuilder::with_id(MENU_TOGGLE_SIDEBAR_ID, "Toggle Sidebar")
        .accelerator("CmdOrCtrl+\\")
        .build(app)?;

    #[cfg(target_os = "macos")]
    let app_submenu = SubmenuBuilder::new(app, "rem")
        .item(&PredefinedMenuItem::about(app, None, None)?)
        .separator()
        .item(&settings)
        .separator()
        .item(&PredefinedMenuItem::services(app, None)?)
        .separator()
        .item(&PredefinedMenuItem::hide(app, None)?)
        .item(&PredefinedMenuItem::hide_others(app, None)?)
        .item(&PredefinedMenuItem::show_all(app, None)?)
        .separator()
        .item(&PredefinedMenuItem::quit(app, None)?)
        .build()?;

    #[allow(unused_mut)]
    let mut file_builder = SubmenuBuilder::new(app, "File")
        .item(&new_card)
        .item(&new_deck)
        .separator();
    #[cfg(not(target_os = "macos"))]
    {
        file_builder = file_builder.item(&settings).separator();
    }
    let file_submenu = file_builder
        .item(&PredefinedMenuItem::close_window(app, None)?)
        .build()?;

    let edit_submenu = SubmenuBuilder::new(app, "Edit")
        .item(&PredefinedMenuItem::undo(app, None)?)
        .item(&PredefinedMenuItem::redo(app, None)?)
        .separator()
        .item(&PredefinedMenuItem::cut(app, None)?)
        .item(&PredefinedMenuItem::copy(app, None)?)
        .item(&PredefinedMenuItem::paste(app, None)?)
        .item(&PredefinedMenuItem::select_all(app, None)?)
        .build()?;

    let view_submenu = SubmenuBuilder::new(app, "View")
        .item(&search)
        .item(&toggle_sidebar)
        .separator()
        .item(&PredefinedMenuItem::fullscreen(app, None)?)
        .build()?;

    let window_submenu = SubmenuBuilder::new(app, "Window")
        .item(&PredefinedMenuItem::minimize(app, None)?)
        .item(&PredefinedMenuItem::maximize(app, None)?)
        .separator()
        .item(&PredefinedMenuItem::close_window(app, None)?)
        .build()?;

    let mut menu_builder = MenuBuilder::new(app);
    #[cfg(target_os = "macos")]
    {
        menu_builder = menu_builder.item(&app_submenu);
    }
    menu_builder
        .item(&file_submenu)
        .item(&edit_submenu)
        .item(&view_submenu)
        .item(&window_submenu)
        .build()
}

#[cfg(desktop)]
pub fn handle_menu_event<R: Runtime>(app: &AppHandle<R>, event: MenuEvent) {
    let action = match event.id().as_ref() {
        MENU_SETTINGS_ID => "settings",
        MENU_SEARCH_ID => "search",
        MENU_NEW_CARD_ID => "new-card",
        MENU_NEW_DECK_ID => "new-deck",
        MENU_TOGGLE_SIDEBAR_ID => "toggle-sidebar",
        _ => return,
    };

    if let Some(window) = app.get_webview_window("main") {
        let _ = window.emit(MENU_ACTION_EVENT, action);
    } else {
        let _ = app.emit(MENU_ACTION_EVENT, action);
    }
}
