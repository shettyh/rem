use std::env;
use std::path::{Path, PathBuf};

use rem_core::{
    canonical_agents_skills_dir, current_skills_status, detect_installed_agents,
    find_bundled_skill, install_skills_to_targets, resolve_known_agent,
    uninstall_skills_from_targets, AgentEnv, SkillInstallState, SkillInstallTarget,
    SkillWriteAction, SkillWriteOutcome, BUNDLED_SKILLS, KNOWN_AGENT_IDS,
};
use serde::Serialize;

use crate::cli::{
    InstallSkillArgs, ListSkillArgs, OutputFormat, ShowSkillArgs, UninstallSkillArgs,
};
use crate::output::{input_error, write_json, CliError, Success, EXIT_STORAGE, OUTPUT_VERSION};

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct SkillMutationData {
    dry_run: bool,
    outcomes: Vec<SkillWriteOutcome>,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct SkillShowData {
    name: &'static str,
    description: &'static str,
    content: &'static str,
}

fn home_dir() -> Result<PathBuf, CliError> {
    if let Some(home) = env::var_os("HOME").filter(|v| !v.is_empty()) {
        return Ok(PathBuf::from(home));
    }
    #[cfg(windows)]
    if let Some(profile) = env::var_os("USERPROFILE").filter(|v| !v.is_empty()) {
        return Ok(PathBuf::from(profile));
    }
    Err(CliError {
        code: "storage_error",
        message: "could not determine home directory".into(),
        candidates: vec![],
        exit_code: EXIT_STORAGE,
    })
}

fn looks_like_path(raw: &str) -> bool {
    raw.contains('/')
        || raw.contains('\\')
        || raw.starts_with('.')
        || raw.starts_with('~')
        || Path::new(raw).is_absolute()
}

fn expand_tilde(raw: &str, home: &Path) -> Result<PathBuf, CliError> {
    if raw == "~" {
        return Ok(home.to_path_buf());
    }
    if let Some(rest) = raw.strip_prefix("~/").or_else(|| raw.strip_prefix("~\\")) {
        return Ok(home.join(rest));
    }
    if raw.starts_with('~') {
        return Err(input_error(
            "invalid_input",
            format!("unsupported tilde target '{raw}'; only '~' and '~/...' are supported"),
        ));
    }
    Ok(PathBuf::from(raw))
}

fn resolve_targets(
    explicit_targets: &[String],
    project: bool,
    fallback_to_canonical: bool,
) -> Result<Vec<SkillInstallTarget>, CliError> {
    let mut targets = Vec::new();
    let env = AgentEnv::from_process_env();

    if project {
        let cwd = env::current_dir().map_err(|err| CliError {
            code: "storage_error",
            message: format!("could not determine current working directory: {err}"),
            candidates: vec![],
            exit_code: EXIT_STORAGE,
        })?;
        targets.push(SkillInstallTarget {
            id: "project".into(),
            name: "Project (.agents/skills)".into(),
            skills_dir: cwd.join(".agents").join("skills"),
        });
    }

    if !explicit_targets.is_empty() {
        let home = home_dir()?;
        for raw in explicit_targets {
            let trimmed = raw.trim();
            if trimmed.is_empty() {
                return Err(input_error(
                    "invalid_input",
                    "target must not be empty".to_string(),
                ));
            }
            if let Some(known) = resolve_known_agent(trimmed, &home, &env) {
                let target = SkillInstallTarget::from(known);
                if !targets.iter().any(|t| t.skills_dir == target.skills_dir) {
                    targets.push(target);
                }
            } else if looks_like_path(trimmed) {
                let path = expand_tilde(trimmed, &home)?;
                if !targets.iter().any(|t| t.skills_dir == path) {
                    targets.push(SkillInstallTarget {
                        id: "custom".into(),
                        name: path.to_string_lossy().into_owned(),
                        skills_dir: path,
                    });
                }
            } else {
                return Err(input_error(
                    "invalid_input",
                    format!(
                        "unknown agent target '{trimmed}'. Expected a directory path or one of: {}",
                        KNOWN_AGENT_IDS.join(", ")
                    ),
                ));
            }
        }
        return Ok(targets);
    }

    if project {
        return Ok(targets);
    }

    let home = home_dir()?;
    let detected = detect_installed_agents(&home, &env);
    if !detected.is_empty() {
        return Ok(detected.into_iter().map(Into::into).collect());
    }

    if fallback_to_canonical {
        Ok(vec![SkillInstallTarget {
            id: "agents".into(),
            name: "Shared (~/.agents)".into(),
            skills_dir: canonical_agents_skills_dir(&home),
        }])
    } else {
        Ok(vec![])
    }
}

fn state_label(state: SkillInstallState) -> &'static str {
    match state {
        SkillInstallState::UpToDate => "up-to-date",
        SkillInstallState::Outdated => "outdated",
        SkillInstallState::NotInstalled => "not-installed",
    }
}

fn action_label(action: SkillWriteAction) -> &'static str {
    match action {
        SkillWriteAction::Created => "created",
        SkillWriteAction::Updated => "updated",
        SkillWriteAction::Unchanged => "unchanged",
        SkillWriteAction::Removed => "removed",
        SkillWriteAction::NotInstalled => "notInstalled",
        SkillWriteAction::WouldCreate => "wouldCreate",
        SkillWriteAction::WouldUpdate => "wouldUpdate",
        SkillWriteAction::WouldRemove => "wouldRemove",
    }
}

pub fn list_skills(args: ListSkillArgs) -> Result<(), CliError> {
    let status = current_skills_status();
    match args.output {
        OutputFormat::Json => write_json(&Success {
            version: OUTPUT_VERSION,
            command: "skill.list",
            data: status,
        }),
        OutputFormat::Text => {
            for skill in &status.skills {
                println!(
                    "{}\t{}\t{}",
                    skill.name,
                    state_label(skill.state),
                    skill.description
                );
            }
            if status.detected_agents.is_empty() {
                println!("No local AI agent directories detected.");
            } else {
                for agent in &status.detected_agents {
                    println!("target\t{}\t{}\t{}", agent.id, agent.name, agent.skills_dir);
                }
            }
        }
    }
    Ok(())
}

pub fn show_skill(args: ShowSkillArgs) -> Result<(), CliError> {
    let Some(skill) = find_bundled_skill(&args.name) else {
        let valid = BUNDLED_SKILLS
            .iter()
            .map(|s| s.name)
            .collect::<Vec<_>>()
            .join(", ");
        return Err(input_error(
            "invalid_input",
            format!(
                "unknown bundled skill '{}'. Available skills: {valid}",
                args.name.trim()
            ),
        ));
    };

    match args.output {
        OutputFormat::Json => write_json(&Success {
            version: OUTPUT_VERSION,
            command: "skill.show",
            data: SkillShowData {
                name: skill.name,
                description: skill.description,
                content: skill.content,
            },
        }),
        OutputFormat::Text => {
            print!("{}", skill.content);
        }
    }
    Ok(())
}

pub fn install_skills(args: InstallSkillArgs) -> Result<(), CliError> {
    let targets = resolve_targets(&args.target, args.project, true)?;
    let filter = (!args.skill.is_empty()).then_some(args.skill.as_slice());
    let outcomes = install_skills_to_targets(&targets, filter, args.dry_run).map_err(|msg| {
        if msg.starts_with("unknown bundled skill") {
            input_error("invalid_input", msg)
        } else {
            CliError {
                code: "storage_error",
                message: msg,
                candidates: vec![],
                exit_code: EXIT_STORAGE,
            }
        }
    })?;

    match args.output {
        OutputFormat::Json => write_json(&Success {
            version: OUTPUT_VERSION,
            command: "skill.install",
            data: SkillMutationData {
                dry_run: args.dry_run,
                outcomes,
            },
        }),
        OutputFormat::Text => {
            for item in &outcomes {
                println!(
                    "{}\t{}\t{}\t{}",
                    action_label(item.status),
                    item.skill,
                    item.target_id,
                    item.path
                );
            }
        }
    }
    Ok(())
}

pub fn uninstall_skills(args: UninstallSkillArgs) -> Result<(), CliError> {
    let targets = resolve_targets(&args.target, args.project, false)?;
    let filter = (!args.skill.is_empty()).then_some(args.skill.as_slice());
    let outcomes =
        uninstall_skills_from_targets(&targets, filter, args.dry_run).map_err(|msg| {
            if msg.starts_with("unknown bundled skill") {
                input_error("invalid_input", msg)
            } else {
                CliError {
                    code: "storage_error",
                    message: msg,
                    candidates: vec![],
                    exit_code: EXIT_STORAGE,
                }
            }
        })?;

    match args.output {
        OutputFormat::Json => write_json(&Success {
            version: OUTPUT_VERSION,
            command: "skill.uninstall",
            data: SkillMutationData {
                dry_run: args.dry_run,
                outcomes,
            },
        }),
        OutputFormat::Text => {
            if outcomes.is_empty() {
                println!("No detected agent skill targets.");
            } else {
                for item in &outcomes {
                    println!(
                        "{}\t{}\t{}\t{}",
                        action_label(item.status),
                        item.skill,
                        item.target_id,
                        item.path
                    );
                }
            }
        }
    }
    Ok(())
}
