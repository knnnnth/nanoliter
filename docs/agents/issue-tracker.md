# Issue tracker: br

Issues, specs, and triage state for this repo live in its repo-local `br` workspace under `.beads/`. GitHub issues and pull requests are not a request surface for these skills.

## Safety and storage

- Run `br` from the repo root and use `--json` for machine-readable output.
- `br where --json` must resolve to this repo’s `.beads/`; stop rather than write to a parent or global workspace.
- SQLite is the operational store. `.beads/issues.jsonl` is the git-friendly handoff format.
- Let mutating commands auto-flush JSONL. Before handoff, run `br sync --flush-only`.

## When a skill says “publish to the issue tracker”

Create one `br` issue per ticket with `br create`. Pass the complete Markdown body through `--description-file -` and return the created issue ID. For a multi-ticket effort, create the spec as an `epic` and create implementation tickets with `--parent <epic-id>`.

## When a skill says “fetch the relevant ticket”

Read the complete issue with `br show <id> --json`. Read comments with `br comments list <id> --json` when they are not present in the issue response.

## Triage operations

- Discover all open issues with `br list --json`; issues whose label list contains none of the configured state labels are untriaged.
- Filter a state with `br list --label <label> --json`.
- Add or remove labels with `br label add <id> --label <label> --json` and `br label remove <id> --label <label> --json`.
- Append discussion with `br comments add <id> --message <text> --json`.
- Close with `br close <id> --reason <reason> --json`.

Use `docs/agents/triage-labels.md` for state-role labels. Triage also applies exactly one category label: `bug` or `enhancement`.

## Work and wayfinding operations

- Ready work: `br ready --json`.
- Claim: `br update <id> --claim --actor <agent> --json`.
- Map: an `epic` issue.
- Child ticket: an issue created with `--parent <epic-id>`.
- Blocking: `br dep add <issue> <depends-on> --json`.
- Frontier for a map: `br ready --epic <epic-id> --json`.
- Resolve: append the answer or proof as a comment, close the child, then add a concise context pointer to the epic.
