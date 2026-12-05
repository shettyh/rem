use rem_core::SkillsStatus;

#[tauri::command]
pub fn skills_status() -> SkillsStatus {
    rem_core::current_skills_status()
}

#[tauri::command]
pub fn skills_install() -> Result<SkillsStatus, String> {
    rem_core::install_current_skills()
}
