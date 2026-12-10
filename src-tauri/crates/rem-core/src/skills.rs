//! Bundled AI agent skills, local agent detection, and idempotent skill installation.

use std::collections::HashSet;
use std::ffi::OsStr;
use std::fs;
use std::io::Write;
use std::path::{Component, Path, PathBuf};

use serde::Serialize;

/// A skill bundled directly into rem at compile time.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct BundledSkill {
    pub name: &'static str,
    pub description: &'static str,
    pub content: &'static str,
}

/// All skills shipped inside the rem binary and desktop bundle.
pub const BUNDLED_SKILLS: &[BundledSkill] = &[
    BundledSkill {
        name: "rem-card-capture",
        description: "Distills source material, study notes, or completed agent work into concise, source-grounded rem drafts.",
        content: include_str!("../../../../skills/rem-card-capture/SKILL.md"),
    },
    BundledSkill {
        name: "rem-socratic-study",
        description: "Guides active Socratic study sessions to surface misconceptions and blind spots, then proposes rem drafts for uncovered gaps.",
        content: include_str!("../../../../skills/rem-socratic-study/SKILL.md"),
    },
];

/// Environment overrides used during agent directory discovery.
#[derive(Debug, Default, Clone)]
pub struct AgentEnv {
    pub claude_config_dir: Option<PathBuf>,
    pub codex_home: Option<PathBuf>,
}

impl AgentEnv {
    pub fn from_process_env() -> Self {
        Self {
            claude_config_dir: env_path("CLAUDE_CONFIG_DIR"),
            codex_home: env_path("CODEX_HOME"),
        }
    }
}

fn env_path(key: &str) -> Option<PathBuf> {
    std::env::var_os(key)
        .filter(|v| !v.is_empty())
        .map(PathBuf::from)
}

/// Known AI agent target definition resolved against a user's home directory.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ResolvedAgentTarget {
    pub id: &'static str,
    pub name: &'static str,
    pub root_dir: PathBuf,
    pub skills_dir: PathBuf,
}

/// All recognized agent target identifiers accepted by CLI `--target`.
pub const KNOWN_AGENT_IDS: &[&str] = &[
    "agents",
    "claude",
    "codex",
    "cursor",
    "pi",
    "antigravity",
    "opencode",
];

/// Resolve all recognized local agent directories for `home`.
pub fn all_agent_targets(home: &Path, env: &AgentEnv) -> Vec<ResolvedAgentTarget> {
    let claude_root = env
        .claude_config_dir
        .clone()
        .unwrap_or_else(|| home.join(".claude"));
    let codex_root = env
        .codex_home
        .clone()
        .unwrap_or_else(|| home.join(".codex"));

    let specs: [(&'static str, &'static str, PathBuf); 7] = [
        ("agents", "Shared (~/.agents)", home.join(".agents")),
        ("claude", "Claude Code", claude_root),
        ("codex", "Codex", codex_root),
        ("cursor", "Cursor", home.join(".cursor")),
        ("pi", "pi", home.join(".pi").join("agent")),
        (
            "antigravity",
            "Antigravity",
            home.join(".gemini").join("antigravity"),
        ),
        (
            "opencode",
            "OpenCode",
            home.join(".config").join("opencode"),
        ),
    ];

    specs
        .into_iter()
        .map(|(id, name, root_dir)| {
            let skills_dir = root_dir.join("skills");
            ResolvedAgentTarget {
                id,
                name,
                root_dir,
                skills_dir,
            }
        })
        .collect()
}

/// Resolve a single recognized agent target by ID (case-insensitive).
pub fn resolve_known_agent(id: &str, home: &Path, env: &AgentEnv) -> Option<ResolvedAgentTarget> {
    let normalized = id.trim().to_ascii_lowercase();
    all_agent_targets(home, env)
        .into_iter()
        .find(|target| target.id == normalized)
}

fn normalize_lexical(path: &Path) -> PathBuf {
    let mut out = PathBuf::new();
    for component in path.components() {
        match component {
            Component::Prefix(_) | Component::RootDir => out.push(component.as_os_str()),
            Component::CurDir => {}
            Component::ParentDir => match out.components().next_back() {
                Some(Component::Normal(_)) => {
                    out.pop();
                }
                Some(Component::RootDir | Component::Prefix(_)) => {}
                _ => out.push(component.as_os_str()),
            },
            Component::Normal(part) => out.push(part),
        }
    }
    out
}

fn canonical_target_key(path: &Path) -> PathBuf {
    let abs = if path.is_absolute() {
        path.to_path_buf()
    } else if let Ok(cwd) = std::env::current_dir() {
        cwd.join(path)
    } else {
        path.to_path_buf()
    };

    if let Ok(canonical) = fs::canonicalize(&abs) {
        return canonical;
    }

    let mut current = abs.as_path();
    let mut tail = Vec::new();
    while let Some(parent) = current.parent() {
        if let Some(name) = current.file_name() {
            tail.push(name.to_os_string());
        } else if matches!(current.components().next_back(), Some(Component::ParentDir)) {
            tail.push(OsStr::new("..").to_os_string());
        }
        if let Ok(canonical_parent) = fs::canonicalize(parent) {
            let mut combined = canonical_parent;
            for part in tail.into_iter().rev() {
                combined.push(part);
            }
            return normalize_lexical(&combined);
        }
        current = parent;
    }

    normalize_lexical(&abs)
}

fn deduplicate_targets_by_skills_dir<T>(
    targets: impl IntoIterator<Item = T>,
    skills_dir_of: impl Fn(&T) -> &Path,
) -> Vec<T> {
    let mut seen = HashSet::new();
    let mut unique = Vec::new();
    for target in targets {
        let key = canonical_target_key(skills_dir_of(&target));
        if seen.insert(key) {
            unique.push(target);
        }
    }
    unique
}

/// Return only agents whose root configuration directory already exists on disk.
/// Overlapping targets that resolve to the same `skills_dir` are deduplicated,
/// keeping the first matching target in deterministic order.
pub fn detect_installed_agents(home: &Path, env: &AgentEnv) -> Vec<ResolvedAgentTarget> {
    deduplicate_targets_by_skills_dir(
        all_agent_targets(home, env)
            .into_iter()
            .filter(|target| target.root_dir.is_dir()),
        |target| &target.skills_dir,
    )
}

/// Canonical fallback skills directory (`~/.agents/skills`) for explicit CLI installs
/// when no agent config directory exists yet.
pub fn canonical_agents_skills_dir(home: &Path) -> PathBuf {
    home.join(".agents").join("skills")
}

/// Look up a bundled skill by exact name.
pub fn find_bundled_skill(name: &str) -> Option<&'static BundledSkill> {
    let trimmed = name.trim();
    BUNDLED_SKILLS.iter().find(|s| s.name == trimmed)
}

#[derive(Debug, Clone, Copy, Serialize, PartialEq, Eq)]
#[serde(rename_all = "kebab-case")]
pub enum SkillInstallState {
    UpToDate,
    Outdated,
    NotInstalled,
}

#[derive(Debug, Clone, Serialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct DetectedAgentSkills {
    pub id: String,
    pub name: String,
    pub skills_dir: String,
    pub installed_skills: Vec<String>,
    pub outdated_skills: Vec<String>,
    pub missing_skills: Vec<String>,
}

#[derive(Debug, Clone, Serialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct BundledSkillSummary {
    pub name: String,
    pub description: String,
    pub state: SkillInstallState,
}

#[derive(Debug, Clone, Serialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct SkillsStatus {
    pub supported: bool,
    pub detected_agents: Vec<DetectedAgentSkills>,
    pub skills: Vec<BundledSkillSummary>,
    pub all_installed: bool,
    pub needs_update: bool,
}

#[derive(Debug, Clone, Copy, Serialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub enum SkillWriteAction {
    Created,
    Updated,
    Unchanged,
    Removed,
    NotInstalled,
    WouldCreate,
    WouldUpdate,
    WouldRemove,
}

#[derive(Debug, Clone, Serialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct SkillWriteOutcome {
    pub skill: String,
    pub target_id: String,
    pub target_name: String,
    pub path: String,
    pub status: SkillWriteAction,
}

fn current_home_dir() -> Option<PathBuf> {
    if let Some(home) = std::env::var_os("HOME").filter(|v| !v.is_empty()) {
        return Some(PathBuf::from(home));
    }
    #[cfg(windows)]
    if let Some(profile) = std::env::var_os("USERPROFILE").filter(|v| !v.is_empty()) {
        return Some(PathBuf::from(profile));
    }
    directories::BaseDirs::new().map(|d| d.home_dir().to_path_buf())
}

fn read_skill_state_in_dir(skills_dir: &Path, skill: &BundledSkill) -> SkillInstallState {
    let file = skills_dir.join(skill.name).join("SKILL.md");
    match fs::read(&file) {
        Ok(bytes) => {
            if bytes == skill.content.as_bytes() {
                SkillInstallState::UpToDate
            } else {
                SkillInstallState::Outdated
            }
        }
        Err(_) => SkillInstallState::NotInstalled,
    }
}

/// Inspect bundled skill installation status across detected local agents.
pub fn inspect_skills_status(home: Option<&Path>, env: &AgentEnv) -> SkillsStatus {
    let supported = cfg!(not(any(target_os = "ios", target_os = "android"))) && home.is_some();
    let Some(home_dir) = home.filter(|_| supported) else {
        return SkillsStatus {
            supported: false,
            detected_agents: vec![],
            skills: BUNDLED_SKILLS
                .iter()
                .map(|s| BundledSkillSummary {
                    name: s.name.to_string(),
                    description: s.description.to_string(),
                    state: SkillInstallState::NotInstalled,
                })
                .collect(),
            all_installed: false,
            needs_update: false,
        };
    };

    let detected = detect_installed_agents(home_dir, env);
    let mut detected_agents = Vec::with_capacity(detected.len());

    for target in &detected {
        let mut installed_skills = Vec::new();
        let mut outdated_skills = Vec::new();
        let mut missing_skills = Vec::new();

        for skill in BUNDLED_SKILLS {
            match read_skill_state_in_dir(&target.skills_dir, skill) {
                SkillInstallState::UpToDate => installed_skills.push(skill.name.to_string()),
                SkillInstallState::Outdated => outdated_skills.push(skill.name.to_string()),
                SkillInstallState::NotInstalled => missing_skills.push(skill.name.to_string()),
            }
        }

        detected_agents.push(DetectedAgentSkills {
            id: target.id.to_string(),
            name: target.name.to_string(),
            skills_dir: target.skills_dir.to_string_lossy().into_owned(),
            installed_skills,
            outdated_skills,
            missing_skills,
        });
    }

    let skills = BUNDLED_SKILLS
        .iter()
        .map(|skill| {
            let state = if detected_agents.is_empty() {
                SkillInstallState::NotInstalled
            } else {
                let mut any_installed = false;
                let mut all_up_to_date = true;
                for agent in &detected_agents {
                    let is_up_to_date = agent.installed_skills.iter().any(|s| s == skill.name);
                    let is_outdated = agent.outdated_skills.iter().any(|s| s == skill.name);
                    if is_up_to_date || is_outdated {
                        any_installed = true;
                    }
                    if !is_up_to_date {
                        all_up_to_date = false;
                    }
                }
                if all_up_to_date {
                    SkillInstallState::UpToDate
                } else if any_installed {
                    SkillInstallState::Outdated
                } else {
                    SkillInstallState::NotInstalled
                }
            };
            BundledSkillSummary {
                name: skill.name.to_string(),
                description: skill.description.to_string(),
                state,
            }
        })
        .collect();

    let all_installed =
        !detected_agents.is_empty() && detected_agents.iter().all(|a| a.missing_skills.is_empty());
    let needs_update = !detected_agents.is_empty()
        && detected_agents
            .iter()
            .any(|a| !a.outdated_skills.is_empty());

    SkillsStatus {
        supported,
        detected_agents,
        skills,
        all_installed,
        needs_update,
    }
}

/// Inspect bundled skill installation status using the current process environment.
pub fn current_skills_status() -> SkillsStatus {
    let home = current_home_dir();
    let env = AgentEnv::from_process_env();
    inspect_skills_status(home.as_deref(), &env)
}

/// Target descriptor used by `install_skills_to_targets` and `uninstall_skills_from_targets`.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct SkillInstallTarget {
    pub id: String,
    pub name: String,
    pub skills_dir: PathBuf,
}

impl From<ResolvedAgentTarget> for SkillInstallTarget {
    fn from(value: ResolvedAgentTarget) -> Self {
        Self {
            id: value.id.to_string(),
            name: value.name.to_string(),
            skills_dir: value.skills_dir,
        }
    }
}

fn select_skills(skill_names: Option<&[String]>) -> Result<Vec<&'static BundledSkill>, String> {
    let Some(names) = skill_names.filter(|n| !n.is_empty()) else {
        return Ok(BUNDLED_SKILLS.iter().collect());
    };
    let mut selected = Vec::with_capacity(names.len());
    for raw in names {
        let Some(skill) = find_bundled_skill(raw) else {
            let valid = BUNDLED_SKILLS
                .iter()
                .map(|s| s.name)
                .collect::<Vec<_>>()
                .join(", ");
            return Err(format!(
                "unknown bundled skill '{}'. Available skills: {valid}",
                raw.trim()
            ));
        };
        if !selected
            .iter()
            .any(|existing: &&BundledSkill| existing.name == skill.name)
        {
            selected.push(skill);
        }
    }
    Ok(selected)
}

fn is_broken_symlink(path: &Path) -> bool {
    match fs::symlink_metadata(path) {
        Ok(meta) => meta.file_type().is_symlink() && !path.exists(),
        Err(_) => false,
    }
}

fn write_skill_atomic(skill_dir: &Path, skill_file: &Path, content: &[u8]) -> Result<(), String> {
    if is_broken_symlink(skill_dir) {
        fs::remove_file(skill_dir).map_err(|err| {
            format!(
                "Could not replace broken symlink at {}: {err}",
                skill_dir.display()
            )
        })?;
    }
    fs::create_dir_all(skill_dir).map_err(|err| {
        format!(
            "Could not create skill directory {}: {err}",
            skill_dir.display()
        )
    })?;

    // Resolve symlink target directory if `skill_dir` itself is a symlink (e.g. from `npx skills`)
    // so the temporary file is created on the same filesystem for atomic rename.
    let write_dir = fs::canonicalize(skill_dir).unwrap_or_else(|_| skill_dir.to_path_buf());
    let dest_file = write_dir.join(
        skill_file
            .file_name()
            .unwrap_or_else(|| OsStr::new("SKILL.md")),
    );

    let mut tmp = tempfile::NamedTempFile::new_in(&write_dir).map_err(|err| {
        format!(
            "Could not stage skill file in {}: {err}",
            write_dir.display()
        )
    })?;
    tmp.write_all(content).map_err(|err| {
        format!(
            "Could not write bundled skill to {}: {err}",
            dest_file.display()
        )
    })?;
    tmp.persist(&dest_file).map_err(|err| {
        format!(
            "Could not finalize skill file at {}: {}",
            dest_file.display(),
            err.error
        )
    })?;
    Ok(())
}

/// Install bundled skills into the specified target directories.
pub fn install_skills_to_targets(
    targets: &[SkillInstallTarget],
    skill_names: Option<&[String]>,
    dry_run: bool,
) -> Result<Vec<SkillWriteOutcome>, String> {
    let skills = select_skills(skill_names)?;
    let unique_targets = deduplicate_targets_by_skills_dir(targets.iter(), |t| &t.skills_dir);
    let mut outcomes = Vec::with_capacity(unique_targets.len() * skills.len());

    for target in unique_targets {
        for skill in &skills {
            let skill_dir = target.skills_dir.join(skill.name);
            let skill_file = skill_dir.join("SKILL.md");
            let current_state = read_skill_state_in_dir(&target.skills_dir, skill);

            let status = match current_state {
                SkillInstallState::UpToDate => SkillWriteAction::Unchanged,
                SkillInstallState::Outdated => {
                    if dry_run {
                        SkillWriteAction::WouldUpdate
                    } else {
                        write_skill_atomic(&skill_dir, &skill_file, skill.content.as_bytes())?;
                        SkillWriteAction::Updated
                    }
                }
                SkillInstallState::NotInstalled => {
                    if dry_run {
                        SkillWriteAction::WouldCreate
                    } else {
                        write_skill_atomic(&skill_dir, &skill_file, skill.content.as_bytes())?;
                        SkillWriteAction::Created
                    }
                }
            };

            outcomes.push(SkillWriteOutcome {
                skill: skill.name.to_string(),
                target_id: target.id.clone(),
                target_name: target.name.clone(),
                path: skill_file.to_string_lossy().into_owned(),
                status,
            });
        }
    }

    Ok(outcomes)
}

/// Remove rem-bundled skills from the specified target directories without touching unrelated files.
pub fn uninstall_skills_from_targets(
    targets: &[SkillInstallTarget],
    skill_names: Option<&[String]>,
    dry_run: bool,
) -> Result<Vec<SkillWriteOutcome>, String> {
    let skills = select_skills(skill_names)?;
    let unique_targets = deduplicate_targets_by_skills_dir(targets.iter(), |t| &t.skills_dir);
    let mut outcomes = Vec::with_capacity(unique_targets.len() * skills.len());

    for target in unique_targets {
        for skill in &skills {
            let skill_dir = target.skills_dir.join(skill.name);
            let skill_file = skill_dir.join("SKILL.md");

            let dir_meta = fs::symlink_metadata(&skill_dir).ok();
            let is_symlink = dir_meta
                .as_ref()
                .map(|m| m.file_type().is_symlink())
                .unwrap_or(false);
            let has_file = !is_symlink
                && fs::symlink_metadata(&skill_file)
                    .map(|m| m.file_type().is_file() || m.file_type().is_symlink())
                    .unwrap_or(false);

            let status = if is_symlink || has_file {
                if dry_run {
                    SkillWriteAction::WouldRemove
                } else if is_symlink {
                    fs::remove_file(&skill_dir).map_err(|err| {
                        format!(
                            "Could not remove skill symlink {}: {err}",
                            skill_dir.display()
                        )
                    })?;
                    SkillWriteAction::Removed
                } else {
                    fs::remove_file(&skill_file).map_err(|err| {
                        format!(
                            "Could not remove skill file {}: {err}",
                            skill_file.display()
                        )
                    })?;
                    // Remove the directory only if it is now empty.
                    let _ = fs::remove_dir(&skill_dir);
                    SkillWriteAction::Removed
                }
            } else {
                SkillWriteAction::NotInstalled
            };

            outcomes.push(SkillWriteOutcome {
                skill: skill.name.to_string(),
                target_id: target.id.clone(),
                target_name: target.name.clone(),
                path: skill_file.to_string_lossy().into_owned(),
                status,
            });
        }
    }

    Ok(outcomes)
}

/// Install all bundled skills into every currently detected local agent directory
/// and return the refreshed status.
pub fn install_skills_for_detected_agents(
    home: Option<&Path>,
    env: &AgentEnv,
) -> Result<SkillsStatus, String> {
    let Some(home_dir) = home else {
        return Err("Could not determine your home directory.".into());
    };
    let detected = detect_installed_agents(home_dir, env);
    if detected.is_empty() {
        return Err("No supported local AI agent directories were detected.".into());
    }
    let targets: Vec<SkillInstallTarget> = detected.into_iter().map(Into::into).collect();
    install_skills_to_targets(&targets, None, false)?;
    Ok(inspect_skills_status(Some(home_dir), env))
}

/// Install all bundled skills into detected local agents using the current process environment.
pub fn install_current_skills() -> Result<SkillsStatus, String> {
    let home = current_home_dir();
    let env = AgentEnv::from_process_env();
    install_skills_for_detected_agents(home.as_deref(), &env)
}

#[cfg(test)]
mod tests {
    use super::*;
    use tempfile::tempdir;

    #[test]
    fn bundled_skills_embed_non_empty_frontmatter() {
        assert_eq!(BUNDLED_SKILLS.len(), 2);
        for skill in BUNDLED_SKILLS {
            assert!(
                skill.content.starts_with("---\n"),
                "{} must start with YAML frontmatter",
                skill.name
            );
            assert!(
                skill.content.contains(&format!("name: {}", skill.name)),
                "{} frontmatter must declare its own name",
                skill.name
            );
        }
    }

    #[test]
    fn detects_only_existing_agent_directories() {
        let dir = tempdir().unwrap();
        let env = AgentEnv::default();

        let empty_status = inspect_skills_status(Some(dir.path()), &env);
        assert!(empty_status.supported);
        assert!(empty_status.detected_agents.is_empty());
        assert!(!empty_status.all_installed);
        assert!(!empty_status.needs_update);

        fs::create_dir_all(dir.path().join(".claude")).unwrap();
        fs::create_dir_all(dir.path().join(".cursor")).unwrap();

        let status = inspect_skills_status(Some(dir.path()), &env);
        let ids: Vec<&str> = status
            .detected_agents
            .iter()
            .map(|a| a.id.as_str())
            .collect();
        assert_eq!(ids, vec!["claude", "cursor"]);
        assert!(!status.all_installed);
        assert!(!status.needs_update);
        assert_eq!(status.detected_agents[0].missing_skills.len(), 2);
    }

    #[test]
    fn install_is_idempotent_and_detects_outdated_skills() {
        let dir = tempdir().unwrap();
        let env = AgentEnv::default();
        fs::create_dir_all(dir.path().join(".claude")).unwrap();
        fs::create_dir_all(dir.path().join(".agents")).unwrap();

        // Install into detected agents
        let after_install = install_skills_for_detected_agents(Some(dir.path()), &env).unwrap();
        assert!(after_install.all_installed);
        assert!(!after_install.needs_update);
        assert_eq!(after_install.detected_agents.len(), 2);
        for skill in &after_install.skills {
            assert_eq!(skill.state, SkillInstallState::UpToDate);
        }

        // Re-running install reports unchanged
        let targets: Vec<SkillInstallTarget> = detect_installed_agents(dir.path(), &env)
            .into_iter()
            .map(Into::into)
            .collect();
        let second = install_skills_to_targets(&targets, None, false).unwrap();
        assert!(second
            .iter()
            .all(|o| o.status == SkillWriteAction::Unchanged));

        // Simulate older installed copy -> triggers needs_update
        let stale_file = dir
            .path()
            .join(".claude")
            .join("skills")
            .join("rem-card-capture")
            .join("SKILL.md");
        fs::write(&stale_file, "old skill content").unwrap();

        let stale_status = inspect_skills_status(Some(dir.path()), &env);
        assert!(stale_status.all_installed);
        assert!(stale_status.needs_update);
        let capture = stale_status
            .skills
            .iter()
            .find(|s| s.name == "rem-card-capture")
            .unwrap();
        assert_eq!(capture.state, SkillInstallState::Outdated);

        // Dry run reports wouldUpdate without mutating
        let dry = install_skills_to_targets(&targets, None, true).unwrap();
        assert!(dry.iter().any(|o| {
            o.target_id == "claude"
                && o.skill == "rem-card-capture"
                && o.status == SkillWriteAction::WouldUpdate
        }));
        assert_eq!(
            fs::read_to_string(&stale_file).unwrap(),
            "old skill content"
        );

        // Real update restores bundled bytes
        let updated = install_skills_for_detected_agents(Some(dir.path()), &env).unwrap();
        assert!(updated.all_installed);
        assert!(!updated.needs_update);
    }

    #[test]
    fn uninstall_preserves_extra_files_and_handles_symlinks() {
        let dir = tempdir().unwrap();
        let env = AgentEnv::default();
        fs::create_dir_all(dir.path().join(".agents")).unwrap();

        let targets: Vec<SkillInstallTarget> = detect_installed_agents(dir.path(), &env)
            .into_iter()
            .map(Into::into)
            .collect();
        install_skills_to_targets(&targets, None, false).unwrap();

        // Add an extra unrelated file inside one skill folder to verify uninstall won't delete it.
        let extra = dir
            .path()
            .join(".agents")
            .join("skills")
            .join("rem-card-capture")
            .join("NOTES.md");
        fs::write(&extra, "keep me").unwrap();

        let removed = uninstall_skills_from_targets(&targets, None, false).unwrap();
        assert!(removed
            .iter()
            .all(|o| o.status == SkillWriteAction::Removed));
        assert!(extra.exists());
        assert!(!dir
            .path()
            .join(".agents")
            .join("skills")
            .join("rem-socratic-study")
            .exists());
    }

    #[cfg(unix)]
    #[test]
    fn install_and_uninstall_work_cleanly_with_npx_style_symlinks() {
        use std::os::unix::fs::symlink;

        let dir = tempdir().unwrap();
        let env = AgentEnv::default();
        let canonical = dir
            .path()
            .join(".agents")
            .join("skills")
            .join("rem-card-capture");
        fs::create_dir_all(&canonical).unwrap();
        fs::write(canonical.join("SKILL.md"), "older copy").unwrap();

        let claude_skills = dir.path().join(".claude").join("skills");
        fs::create_dir_all(&claude_skills).unwrap();
        symlink(&canonical, claude_skills.join("rem-card-capture")).unwrap();

        let updated = install_skills_for_detected_agents(Some(dir.path()), &env).unwrap();
        assert!(updated.all_installed);
        assert!(!updated.needs_update);
        // Symlink in ~/.claude/skills should still be a symlink, and canonical target updated.
        assert!(fs::symlink_metadata(claude_skills.join("rem-card-capture"))
            .unwrap()
            .file_type()
            .is_symlink());
        assert_eq!(
            fs::read_to_string(canonical.join("SKILL.md")).unwrap(),
            find_bundled_skill("rem-card-capture").unwrap().content
        );

        // Uninstalling from claude removes only the symlink, preserving canonical directory.
        let claude_target = vec![SkillInstallTarget::from(
            resolve_known_agent("claude", dir.path(), &env).unwrap(),
        )];
        uninstall_skills_from_targets(&claude_target, Some(&["rem-card-capture".into()]), false)
            .unwrap();
        assert!(fs::symlink_metadata(claude_skills.join("rem-card-capture")).is_err());
        assert!(canonical.join("SKILL.md").exists());
    }

    #[cfg(unix)]
    #[test]
    fn uninstall_removes_dangling_skill_md_symlink() {
        use std::os::unix::fs::symlink;

        let dir = tempdir().unwrap();
        let skills_dir = dir.path().join(".agents").join("skills");
        let skill_dir = skills_dir.join("rem-card-capture");
        fs::create_dir_all(&skill_dir).unwrap();
        let skill_file = skill_dir.join("SKILL.md");
        symlink(dir.path().join("nonexistent-target.md"), &skill_file).unwrap();

        let targets = vec![SkillInstallTarget {
            id: "agents".into(),
            name: "Shared".into(),
            skills_dir,
        }];

        let dry = uninstall_skills_from_targets(&targets, Some(&["rem-card-capture".into()]), true)
            .unwrap();
        assert_eq!(dry[0].status, SkillWriteAction::WouldRemove);
        assert!(fs::symlink_metadata(&skill_file).is_ok());

        let real =
            uninstall_skills_from_targets(&targets, Some(&["rem-card-capture".into()]), false)
                .unwrap();
        assert_eq!(real[0].status, SkillWriteAction::Removed);
        assert!(fs::symlink_metadata(&skill_file).is_err());
        assert!(!skill_dir.exists());
    }

    #[test]
    fn uninstall_handles_directory_at_skill_md_consistently() {
        let dir = tempdir().unwrap();
        let skills_dir = dir.path().join(".agents").join("skills");
        let skill_file_as_dir = skills_dir.join("rem-card-capture").join("SKILL.md");
        fs::create_dir_all(&skill_file_as_dir).unwrap();

        let targets = vec![SkillInstallTarget {
            id: "agents".into(),
            name: "Shared".into(),
            skills_dir,
        }];

        let dry = uninstall_skills_from_targets(&targets, Some(&["rem-card-capture".into()]), true)
            .unwrap();
        let real =
            uninstall_skills_from_targets(&targets, Some(&["rem-card-capture".into()]), false)
                .unwrap();

        assert_eq!(dry[0].status, SkillWriteAction::NotInstalled);
        assert_eq!(real[0].status, SkillWriteAction::NotInstalled);
        assert!(skill_file_as_dir.is_dir());
    }

    #[test]
    fn deduplicates_aliased_agent_env_targets_for_detection_install_and_uninstall() {
        let dir = tempdir().unwrap();
        let shared_root = dir.path().join(".agents");
        fs::create_dir_all(&shared_root).unwrap();

        let env = AgentEnv {
            claude_config_dir: Some(shared_root.clone()),
            codex_home: Some(shared_root.join(".")),
        };
        let detected = detect_installed_agents(dir.path(), &env);
        assert_eq!(detected.len(), 1);
        assert_eq!(detected[0].id, "agents");

        // Direct duplicate targets (including lexical dot/parent variants) also deduplicate
        // so dry_run and real run agree on both install and uninstall.
        let duplicate_targets = vec![
            SkillInstallTarget {
                id: "agents".into(),
                name: "Shared (~/.agents)".into(),
                skills_dir: shared_root.join("skills"),
            },
            SkillInstallTarget {
                id: "claude".into(),
                name: "Claude Code".into(),
                skills_dir: shared_root.join(".").join("skills"),
            },
            SkillInstallTarget {
                id: "codex".into(),
                name: "Codex".into(),
                skills_dir: shared_root.join("..").join(".agents").join("skills"),
            },
        ];

        let dry_install =
            install_skills_to_targets(&duplicate_targets, Some(&["rem-card-capture".into()]), true)
                .unwrap();
        let real_install = install_skills_to_targets(
            &duplicate_targets,
            Some(&["rem-card-capture".into()]),
            false,
        )
        .unwrap();
        assert_eq!(dry_install.len(), 1);
        assert_eq!(dry_install[0].target_id, "agents");
        assert_eq!(dry_install[0].status, SkillWriteAction::WouldCreate);
        assert_eq!(real_install.len(), 1);
        assert_eq!(real_install[0].target_id, "agents");
        assert_eq!(real_install[0].status, SkillWriteAction::Created);

        let dry_uninstall = uninstall_skills_from_targets(
            &duplicate_targets,
            Some(&["rem-card-capture".into()]),
            true,
        )
        .unwrap();
        let real_uninstall = uninstall_skills_from_targets(
            &duplicate_targets,
            Some(&["rem-card-capture".into()]),
            false,
        )
        .unwrap();
        assert_eq!(dry_uninstall.len(), 1);
        assert_eq!(dry_uninstall[0].target_id, "agents");
        assert_eq!(dry_uninstall[0].status, SkillWriteAction::WouldRemove);
        assert_eq!(real_uninstall.len(), 1);
        assert_eq!(real_uninstall[0].target_id, "agents");
        assert_eq!(real_uninstall[0].status, SkillWriteAction::Removed);
    }

    #[cfg(unix)]
    #[test]
    fn deduplicates_symlinked_agent_root_before_skills_dir_exists() {
        use std::os::unix::fs::symlink;

        let dir = tempdir().unwrap();
        let shared_root = dir.path().join(".agents");
        fs::create_dir_all(&shared_root).unwrap();
        let claude_link = dir.path().join(".claude");
        symlink(&shared_root, &claude_link).unwrap();

        let detected = detect_installed_agents(dir.path(), &AgentEnv::default());
        assert_eq!(detected.len(), 1);
        assert_eq!(detected[0].id, "agents");
    }
}
