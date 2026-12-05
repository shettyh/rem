use std::fs;
use std::path::Path;
use std::process::{Command, Output, Stdio};

use serde_json::Value;
use tempfile::TempDir;

fn rem_with_home(home: &Path) -> Command {
    let mut command = Command::new(env!("CARGO_BIN_EXE_rem"));
    command
        .env("HOME", home)
        .env_remove("CLAUDE_CONFIG_DIR")
        .env_remove("CODEX_HOME")
        .env_remove("REM_DATABASE_PATH");
    command
}

fn run(command: &mut Command) -> Output {
    command
        .stdin(Stdio::null())
        .output()
        .expect("rem process should run")
}

fn stdout_json(output: &Output) -> Value {
    serde_json::from_slice(&output.stdout).expect("stdout should be one JSON object")
}

#[test]
fn skill_list_install_and_uninstall_round_trip() {
    let home = TempDir::new().unwrap();

    // No agents detected initially
    let empty_list = run(rem_with_home(home.path()).args(["skill", "list", "--output", "json"]));
    assert!(
        empty_list.status.success(),
        "{}",
        String::from_utf8_lossy(&empty_list.stderr)
    );
    let body = stdout_json(&empty_list);
    assert_eq!(body["version"], 1);
    assert_eq!(body["command"], "skill.list");
    assert_eq!(body["data"]["detectedAgents"].as_array().unwrap().len(), 0);
    assert_eq!(body["data"]["skills"].as_array().unwrap().len(), 2);

    // Create two local agent homes
    fs::create_dir_all(home.path().join(".claude")).unwrap();
    fs::create_dir_all(home.path().join(".cursor")).unwrap();

    // Dry-run install previews without writing
    let dry =
        run(rem_with_home(home.path()).args(["skill", "install", "--dry-run", "--output", "json"]));
    assert!(dry.status.success());
    let dry_body = stdout_json(&dry);
    assert_eq!(dry_body["command"], "skill.install");
    assert_eq!(dry_body["data"]["dryRun"], true);
    let outcomes = dry_body["data"]["outcomes"].as_array().unwrap();
    assert_eq!(outcomes.len(), 4);
    assert!(outcomes.iter().all(|o| o["status"] == "wouldCreate"));
    assert!(!home
        .path()
        .join(".claude/skills/rem-card-capture/SKILL.md")
        .exists());

    // Real install writes both skills into both detected agents
    let installed = run(rem_with_home(home.path()).args(["skill", "install", "--output", "json"]));
    assert!(installed.status.success());
    let inst_body = stdout_json(&installed);
    assert_eq!(inst_body["data"]["dryRun"], false);
    assert!(inst_body["data"]["outcomes"]
        .as_array()
        .unwrap()
        .iter()
        .all(|o| o["status"] == "created"));

    // Status is now allInstalled && !needsUpdate
    let after_list = run(rem_with_home(home.path()).args(["skill", "list", "--output", "json"]));
    assert!(after_list.status.success());
    let after_body = stdout_json(&after_list);
    assert_eq!(after_body["data"]["allInstalled"], true);
    assert_eq!(after_body["data"]["needsUpdate"], false);

    // Re-running install is an idempotent unchanged no-op
    let repeat = run(rem_with_home(home.path()).args(["skill", "install", "--output", "json"]));
    assert!(repeat.status.success());
    let repeat_body = stdout_json(&repeat);
    assert!(repeat_body["data"]["outcomes"]
        .as_array()
        .unwrap()
        .iter()
        .all(|o| o["status"] == "unchanged"));

    // Uninstall only from claude leaves cursor intact
    let removed = run(rem_with_home(home.path()).args([
        "skill",
        "uninstall",
        "--target",
        "claude",
        "--output",
        "json",
    ]));
    assert!(removed.status.success());
    let removed_body = stdout_json(&removed);
    assert_eq!(removed_body["command"], "skill.uninstall");
    assert!(removed_body["data"]["outcomes"]
        .as_array()
        .unwrap()
        .iter()
        .all(|o| o["status"] == "removed"));
    assert!(!home
        .path()
        .join(".claude/skills/rem-card-capture/SKILL.md")
        .exists());
    assert!(home
        .path()
        .join(".cursor/skills/rem-card-capture/SKILL.md")
        .exists());
}

#[test]
fn skill_show_and_project_install() {
    let home = TempDir::new().unwrap();
    let project = TempDir::new().unwrap();

    let raw = run(rem_with_home(home.path()).args(["skill", "show", "rem-socratic-study"]));
    assert!(raw.status.success());
    let text = String::from_utf8(raw.stdout).unwrap();
    assert!(text.starts_with("---\nname: rem-socratic-study\n"));

    let missing = run(rem_with_home(home.path()).args([
        "skill",
        "show",
        "nonexistent-skill",
        "--output",
        "json",
    ]));
    assert_eq!(missing.status.code(), Some(3));
    let err = stdout_json(&missing);
    assert_eq!(err["command"], "skill.show");
    assert_eq!(err["error"]["code"], "invalid_input");

    let proj = run(rem_with_home(home.path())
        .current_dir(project.path())
        .args([
            "skill",
            "install",
            "--project",
            "--skill",
            "rem-card-capture",
            "--output",
            "json",
        ]));
    assert!(proj.status.success());
    assert!(project
        .path()
        .join(".agents/skills/rem-card-capture/SKILL.md")
        .exists());
    assert!(!project
        .path()
        .join(".agents/skills/rem-socratic-study/SKILL.md")
        .exists());
}
