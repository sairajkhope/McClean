//! Extended terminal commands never run through the GUI scanner protocol.
use crate::{clam, clean, cli, doctor, preferences, smart, timeline, tui, update_cli};
use serde_json::{Value, json};
use std::{
    ffi::OsString,
    io::{self, Error, ErrorKind, Write},
};

pub(crate) const HELP: &str = "\
Terminal workflows
  clean [--developer FOLDER]   Preview cleanup without changing files
    --dry-run                  Return eligible IDs and protected rows
    --interactive              Choose and confirm in a terminal
    --apply ID [--apply ID …] --yes
                               Recheck exact preview IDs and move to Trash
  smart --all                  Cleanup, duplicates, protection and sleep blockers
    --folder FOLDER            Change only duplicate and protection scope
    --paths [--limit N]        Include file paths in the report
    --updates                  Also check online update sources
  doctor                       Check local capabilities without network requests
  updates [--source SOURCE]    Check online (all, brew, npm, standalone)
  diff FOLDER                  Compare with a local Storage Time Machine record
  diff BEFORE.json AFTER       Compare snapshots or a snapshot and a folder
  watch FOLDER                 Foreground growth reports, JSON Lines when piped
    --interval SECONDS --threshold BYTES [--once | --count N]
  tui [FOLDER]                 Interactive terminal dashboard
  config [list]                Show settings and cleanup exclusions
  config exclude|include PATH  Protect a path or remove a CLI rule
  config set KEY VALUE         Set limit, watch-interval or growth-bytes
  config reset KEY             Restore one default
  malware PATH --engine clamav Use an installed local ClamAV engine
  completions bash|zsh|fish    Print a shell completion script
";

pub(crate) fn extend_schema(entries: &mut Vec<Value>) {
    for entry in &mut *entries {
        if entry["name"] == "smart" {
            entry["flags"]
                .as_array_mut()
                .unwrap()
                .extend(["--all", "--folder", "--updates", "--paths"].map(Value::from));
            entry["all"] = json!({"output":"stages","default_scope":"user cleanup, Downloads, sleep blockers","optional_network":"--updates","paths":"opt in with --paths","folder_scope":"duplicates and protection only","flags":["--json","--text","--folder","--updates","--paths","--limit"]});
        }
        if entry["name"] == "malware" {
            entry["flags"]
                .as_array_mut()
                .unwrap()
                .push(json!("--engine"));
            entry["alternate"] =
                json!({"engine":"clamav","flags":["--json","--text"],"output":"findings"});
        }
    }
    for (name, description, args, flags, read_only, output) in [
        (
            "clean",
            "Preview eligible rows, or explicitly recheck and move selected items to Trash",
            "",
            "--developer --dry-run --limit --offset --apply --yes --interactive",
            false,
            "cleanup",
        ),
        (
            "doctor",
            "Local capability checks without network or setup",
            "",
            "",
            true,
            "diagnostics",
        ),
        (
            "updates",
            "Check update providers without installing packages",
            "",
            "--source --limit",
            true,
            "updates",
        ),
        (
            "diff",
            "Compare snapshots or current storage against history",
            "FOLDER | BEFORE.json AFTER",
            "--limit",
            true,
            "delta",
        ),
        (
            "watch",
            "Observe growth until stopped",
            "FOLDER",
            "--limit --interval --threshold --once --count",
            true,
            "jsonl",
        ),
        (
            "config",
            "View preferences, edit a setting or manage CLI exclusions",
            "[list | exclude PATH | include PATH | set KEY VALUE | reset KEY]",
            "",
            false,
            "preferences",
        ),
        (
            "tui",
            "Terminal-only dashboard with a confirmed cleanup flow",
            "[FOLDER]",
            "",
            false,
            "terminal",
        ),
    ] {
        let mut accepted: Vec<_> = flags.split_ascii_whitespace().collect();
        if name != "tui" {
            accepted.extend(["--json", "--text"]);
        }
        let mut entry = json!({"name":name,"description":description,"read_only":read_only,
            "arguments":if args.is_empty(){vec![]}else{vec![args]},"flags":accepted,"required_flags":[],
            "stdin":if name=="tui" {"tty"} else {"none"},"output":output});
        match name {
            "clean" => {
                entry["default"] = json!("dry-run");
                entry["mutations"] = json!([
                    "--interactive with TTY confirmation",
                    "--apply ID (repeatable) with --yes"
                ]);
                entry["limits"] = json!({"max_rows":1000,"max_apply":100});
            }
            "watch" => entry["termination"] = json!("Use --once or --count N for finite output."),
            "config" => entry["default"] = json!("list"),
            "updates" => entry["sources"] = json!(["all", "brew", "npm", "standalone"]),
            _ => {}
        }
        entries.push(entry);
    }
}

fn invalid(message: &str) -> Error {
    Error::new(ErrorKind::InvalidInput, message)
}

pub(crate) fn route(input: &[OsString], out: &mut dyn Write) -> Option<io::Result<()>> {
    let (first, rest) = input.split_first()?;
    let (flag, verb, tail) = if first == "--json" || first == "--text" {
        let (cmd, tail) = rest.split_first()?;
        (Some(first), cmd.to_str()?, tail)
    } else {
        (None, first.to_str()?, rest)
    };
    let has = |s: &str| tail.iter().take_while(|v| *v != "--").any(|v| v == s);
    match verb {
        "smart" if has("--all") => {}
        "malware" if has("--engine") => {}
        "doctor" | "clean" | "watch" | "diff" | "tui" | "config" | "updates" | "completions" => {}
        _ => return None,
    }
    Some((|| {
        if has("--help") || has("-h") {
            return if flag.is_some_and(|v| v == "--json") || has("--json") {
                writeln!(out, "{}", cli::schema())
            } else {
                write!(out, "{HELP}")
            };
        }
        let args: Vec<_> = flag
            .into_iter()
            .chain(tail)
            .map(|s| {
                s.to_str()
                    .map(String::from)
                    .ok_or_else(|| invalid("Arguments must be UTF-8"))
            })
            .collect::<io::Result<_>>()?;
        if matches!(verb, "smart" | "clean" | "tui") {
            cli::thread_pool()?;
        }
        match verb {
            "smart" => smart::run(&args, out),
            "malware" => clam::run(&args, out),
            "clean" => clean::run(&args, out),
            "doctor" => doctor::run(&args, out),
            "updates" => update_cli::run(&args, out),
            "diff" | "watch" => timeline::run(verb, &args, out),
            "config" => preferences::run(&args, out),
            "tui" => tui::run(&args, out),
            "completions" => completions(&args, out),
            _ => unreachable!(),
        }
    })())
}

fn completions(args: &[String], out: &mut dyn Write) -> io::Result<()> {
    let invalid_shell = || invalid("Use mcclean completions bash, zsh or fish");
    let [shell] = args else {
        return Err(invalid_shell());
    };
    let schema = cli::schema();
    let entries = schema["commands"].as_array().unwrap();
    let mut names: Vec<_> = entries.iter().filter_map(|e| e["name"].as_str()).collect();
    names.extend(["schema", "open", "completions", "--help", "--version"]);
    let menu = names.join(" ");
    let mut rules = String::new();
    for entry in entries {
        let name = entry["name"].as_str().unwrap();
        let flags = entry["flags"]
            .as_array()
            .unwrap()
            .iter()
            .filter_map(Value::as_str)
            .collect::<Vec<_>>()
            .join(" ");
        rules.push_str(&format!("      {name}) words='{flags} --help' ;;\n"));
    }
    match shell.as_str() {
        "bash" => writeln!(
            out,
            r#"_mcclean() {{
  local words='{menu}' cur="${{COMP_WORDS[COMP_CWORD]}}"
  if (( COMP_CWORD > 1 )); then
    case "${{COMP_WORDS[1]}}" in
{rules}      completions) words='bash zsh fish' ;;
      *) words='' ;;
    esac
  fi
  COMPREPLY=( $(compgen -W "$words" -- "$cur") )
}}
complete -o default -F _mcclean mcclean"#
        ),
        "zsh" => writeln!(
            out,
            r#"#compdef mcclean
if (( CURRENT == 2 )); then
  compadd -- {menu}
elif [[ $words[2] == completions ]]; then
  compadd -- bash zsh fish
elif [[ $PREFIX == -* ]]; then
  local suggestions
  case "$words[2]" in
{rules}    *) suggestions='--help' ;;
  esac
  compadd -- ${{=suggestions}}
else
  _files
fi"#,
            rules = rules.replace("words=", "suggestions=")
        ),
        "fish" => {
            writeln!(
                out,
                "complete -c mcclean -n '__fish_use_subcommand' -f -a '{menu}'"
            )?;
            writeln!(
                out,
                "complete -c mcclean -n '__fish_seen_subcommand_from completions' -f -a 'bash zsh fish'"
            )?;
            for entry in entries {
                let name = entry["name"].as_str().unwrap();
                for flag in entry["flags"]
                    .as_array()
                    .unwrap()
                    .iter()
                    .filter_map(Value::as_str)
                {
                    writeln!(
                        out,
                        "complete -c mcclean -n '__fish_seen_subcommand_from {name}' -l {}",
                        flag.trim_start_matches('-')
                    )?;
                }
            }
            Ok(())
        }
        _ => Err(invalid_shell()),
    }
}
