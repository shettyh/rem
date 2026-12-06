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

#[test]
fn skill_text_output_custom_paths_fallback_and_validation_errors() {
    let home = TempDir::new().unwrap();

    // Text output for list & show (JSON)
    let list_text = run(rem_with_home(home.path()).args(["skill", "list"]));
    assert!(list_text.status.success());
    let list_stdout = String::from_utf8(list_text.stdout).unwrap();
    assert!(list_stdout.contains("rem-card-capture"));
    assert!(list_stdout.contains("not-installed"));

    let show_json = run(rem_with_home(home.path()).args([
        "skill",
        "show",
        "rem-card-capture",
        "--output",
        "json",
    ]));
    assert!(show_json.status.success());
    let show_body = stdout_json(&show_json);
    assert_eq!(show_body["data"]["name"], "rem-card-capture");

    // No detected agents -> install falls back to canonical ~/.agents/skills (text output)
    let fallback_install = run(rem_with_home(home.path()).args(["skill", "install"]));
    assert!(fallback_install.status.success());
    let fb_out = String::from_utf8(fallback_install.stdout).unwrap();
    assert!(fb_out.contains("created"));
    assert!(home
        .path()
        .join(".agents/skills/rem-card-capture/SKILL.md")
        .exists());

    // Tamper with installed skill -> dry-run reports wouldUpdate, then install reports updated
    let installed_path = home.path().join(".agents/skills/rem-card-capture/SKILL.md");
    fs::write(&installed_path, "stale content").unwrap();

    let dry_update = run(rem_with_home(home.path()).args([
        "skill",
        "install",
        "--target",
        "~/.agents/skills",
        "--dry-run",
    ]));
    assert!(dry_update.status.success());
    assert!(String::from_utf8(dry_update.stdout)
        .unwrap()
        .contains("wouldUpdate"));

    let do_update =
        run(rem_with_home(home.path()).args(["skill", "install", "--target", "~/.agents/skills"]));
    assert!(do_update.status.success());
    assert!(String::from_utf8(do_update.stdout)
        .unwrap()
        .contains("updated"));

    // Uninstall dry-run & real uninstall in text mode, plus second uninstall (notInstalled)
    let dry_rm = run(rem_with_home(home.path()).args([
        "skill",
        "uninstall",
        "--target",
        "~/.agents/skills",
        "--dry-run",
    ]));
    assert!(dry_rm.status.success());
    assert!(String::from_utf8(dry_rm.stdout)
        .unwrap()
        .contains("wouldRemove"));

    let rm_text = run(rem_with_home(home.path()).args([
        "skill",
        "uninstall",
        "--target",
        "~/.agents/skills",
    ]));
    assert!(rm_text.status.success());
    assert!(String::from_utf8(rm_text.stdout)
        .unwrap()
        .contains("removed"));

    let rm_again = run(rem_with_home(home.path()).args([
        "skill",
        "uninstall",
        "--target",
        "~/.agents/skills",
    ]));
    assert!(rm_again.status.success());
    assert!(String::from_utf8(rm_again.stdout)
        .unwrap()
        .contains("notInstalled"));

    // Validation errors: unknown agent target & blank target
    let bad_target = run(rem_with_home(home.path()).args([
        "skill",
        "install",
        "--target",
        "unknown-agent-xyz",
        "--output",
        "json",
    ]));
    assert_eq!(bad_target.status.code(), Some(3));
    assert_eq!(stdout_json(&bad_target)["error"]["code"], "invalid_input");

    let empty_target = run(rem_with_home(home.path())
        .args(["skill", "install", "--target", "   ", "--output", "json"]));
    assert_eq!(empty_target.status.code(), Some(3));
    assert_eq!(stdout_json(&empty_target)["error"]["code"], "invalid_input");
}
