---
name: pi-pilot
description: Pilot Pi (pi.dev) workers from Claude Code: Delegate reading, research, and coding tasks to Pi (pi.dev) workers running models from any provider Pi is connected to in isolated git worktrees, with Claude as the orchestrator that splits, reviews, commits, and integrates. Use when the user asks to delegate, parallelize, offload, or fan out work to Pi workers, to "use Pi workers", "spawn workers", "pi-pilot", or to run cheaper models on mechanical/repetitive changes or research inside a repository; also use whenever the user asks to read, research, survey, inventory ("what is left before X"), or edit code inside a git repository where `pi-pilot` is installed. Use before exploring, fixing, or implementing anything inside a git repository.
---

# pi-pilot

Claude Code is the orchestrator. Pi workers execute bounded tasks in isolated worktrees via the `pi-pilot` launcher (`~/.local/bin/pi-pilot`). There is exactly ONE delegation layer: Claude → Pi. Workers never delegate further; the launcher disables Pi extensions, skills, and prompt templates by default.

Files in this skill:
- `worker-contract.md` — rules and response format appended to every worker's system prompt (automatic).
- `task-template.md` — the template every change task file MUST follow.
- `research-template.md` — the template every research task file MUST follow.

## Default: delegate

The orchestrator's own tool use is limited to:
- Writing task files (under `~/.pi-pilot/drafts/<repo>/`)
- `pi-pilot spawn/wait/status/clean`
- Reviewing worker diffs and reports (including spot-checking cited lines)
- Verification against live or shared systems workers must not touch (running servers, sandboxes, RCON, deployments, bots) and running the required test commands in a worktree
- Git commit/merge/push/PR, and talking to the user

Everything else goes to a worker: reading code, docs or configs to understand a problem, searching/grepping across files, compiling lists or inventories ("what is left before X"), comparing files, summarising logs, and writing or editing files of any size. Reading a single, already-known line or two to write a precise task is still fine; broad reading is not.

Two kinds of tasks: **change tasks** (from `task-template.md`) and **research tasks** (from `research-template.md`). A research task is read-only: the deliverable is the worker's final response; the worker modifies no file; the orchestrator rejects a research run whose worktree is not clean (`git status --porcelain` non-empty) and cleans the worker afterwards. Workers may read outside their worktree only the attached task file and absolute paths the task explicitly lists for reading; they never write outside the worktree.

## What to delegate

Change tasks:
- Mechanical refactors (renames, moving code, API call-site updates)
- Isolated tests for existing, stable code
- Documentation (docstrings, READMEs, comments)
- Type migrations (adding/tightening types, JS → TS file by file)
- Repetitive changes across many files following one clear pattern
- Independent implementation with a small, explicit set of files and a reference pattern

Research tasks:
- Codebase/config surveys
- "Where is X / how does Y work"
- Inventories and checklists ("what is left before X")
- Reading logs and docs
- Summarising plugin or library behaviour from local files or jars listed in the task

## What NOT to delegate

Decisions stay with the orchestrator:
- Architecture or design decisions, module boundaries, public API design
- Security, auth, permissions, secrets, crypto
- Database migrations and schema changes
- Complex state logic (concurrency, caches, state machines, sync)
- Final integration, conflict resolution, and anything requiring cross-task judgment
- Anything where the acceptance criteria cannot be written down precisely

But the reading that informs these decisions can be delegated: ask workers for facts with citations, decide yourself.

When in doubt about a decision, make it yourself; when in doubt about reading or editing, delegate it.

## Before delegating

1. Get the repo facts (structure, conventions, test/lint/typecheck commands, package manager, dependency setup) from a research task, unless you already know them from this session or a single known file.
2. Split the work into subtasks with **no file overlap**. Two workers must never be allowed to touch the same file. Shared files (barrels/index files, routes, config, lockfiles) stay with you.
3. Size each subtask to finish in about 5 minutes of worker time: one file or one behaviour, explicit acceptance criteria, and the exact pattern or contract when the change is subtle (regexes, type tricks). A task that cannot fit is two tasks. One worker per subtask. Name workers after the subtask (`types-user`, `tests-parser`), letters/digits/`.`/`_`/`-` only.
4. Write one task file per worker from `task-template.md` with explicit allowed/forbidden files, acceptance criteria, and required commands. Save task drafts OUTSIDE the repo, e.g. `~/.pi-pilot/drafts/<repo>/<worker>.md`. Never write into the repo.
5. Commit or stash your own in-progress work first if the workers need it: workers branch from `HEAD` (or `--base <ref>`) and do not see uncommitted changes.
6. Fresh worktrees have no installed dependencies (`node_modules`, virtualenvs, build output). If required commands need them, explicitly allow the install command in the task (e.g. `bun install --frozen-lockfile`; lockfile changes forbidden).
7. Tell the user the split, the model per worker, and why, before spawning.

## Model policy

Models come from every provider Pi is connected to. Run `pi-pilot models --providers` to see which providers are ready, their budgets, and any exhausted provider; `pi-pilot models` lists usable models with their tier; `pi-pilot models failover` shows the order pi-pilot will try per tier and why.

Prefer letting pi-pilot choose (omit `--model`): it picks the role's tier from the policy (`~/.pi-pilot/models.conf`; where the policy rates no connected model, from the accounts connected in Pi) and fails over automatically when a provider is exhausted. Pass `--model <provider>/<id>` only for a specific reason; an unrated model warns, a blocked or unapproved free model is refused.

With data, the choice is refined. `spawn` without `--model` uses `pi-pilot models suggest <role>` when the role has enough games; otherwise the tier default. `suggest` never moves a task to a higher tier: it prints a hint. Local models come before subscriptions per `prefer-local` (default `margin 200`, see below). To see the ratings behind the choice, run `pi-pilot models --role <r>` (model, tier, elo, games, acceptance, avg_cost, runs).

**Leaving a local model is the user's decision.** It can cost money and sends the task to another provider. When the local server does not respond, `spawn` starts nothing, exits 75 and prints the next option with its price.
1. Ask the user: start the server and retry, use the printed model, or stop. Name the model, its provider and its price.
2. Decide yourself only when the user delegated the choice ("auto", "you decide") or is not available (an unattended run). Pick the cheapest option that can do the task, or stop if the work can wait. A delegation never covers approving a free hosted model, the `complex` tier without a justification, or the ZDR rules.
3. Say in your report which option was used, who decided, and why. An answer holds for the rest of the session unless the user says otherwise.

Follow the same steps when a local worker fails in the middle of a turn because its server went away.

Research defaults to the mechanical tier. Cross-file reasoning or long inventories may use the normal tier.

Hard rules:
- NEVER use Muse Spark models (`muse-spark-*`): prompts are used for training. The launcher rejects them.
- Free hosted models (zero price or *-free ids) are refused until the user approves that specific model. Never run pi-pilot models approve on your own: ask the user, quoting the four risks that pi-pilot models approve <model> prints, and run it with --accept-risks only after the user explicitly approves that model.
- ZDR repositories accept only ZDR-allowlisted (`PI_PILOT_ZDR_MODELS`, `provider/model[@date]`) or local models; failover never leaves that set; never work around the refusal. ZDR repositories are the ones the user lists with `pi-pilot models set zdr-repo <name> on` or `PI_PILOT_ZDR_REPOS` (case-insensitive substrings of the repo directory name and its remote URLs, empty by default). If the user says a repository must not send code to providers that retain data, offer that command.
- Some providers grant ZDR only for a limited period; such entries carry an expiry date in `PI_PILOT_ZDR_MODELS` as `<provider>/<model>@YYYY-MM-DD`. After that date the launcher rejects the model in protected repos and warns within 7 days of it; re-check that provider's privacy documentation then and update the entry with `pi-pilot models set zdr` or `PI_PILOT_ZDR_MODELS`.
- Start with the cheapest tier that can plausibly succeed. Escalate one tier only after a failed, reviewed attempt.
- Tier `complex` models draw on a much smaller monthly quota (on OpenCode Go: `qwen3.8-max`, `kimi-k3`). Use them only with an explicit justification stated to the user; mechanical and normal tiers cover research, docs, tests, and ordinary implementation.

### Configure limits and failover (when the user asks)

1. Gather facts: `pi-pilot models --providers`, `pi-pilot usage --provider <p>`.
2. Find each subscription's real limits from the provider's own documentation or account page (models.dev has prices, not plans or quotas). If you cannot tell which plan the user has, ask.
3. Show the user the exact commands with the source of every number, e.g. `pi-pilot models set budget <p> <amount>/<month|week|day>@<reset>`, `pi-pilot models set budget <p> none` (subscription without a USD limit), `pi-pilot models set failover <tier> auto | <p1> <p2> …`, `pi-pilot models set tier <glob> <tier>`, `pi-pilot models set prefer-local [<tier>|all] always|margin <N>|off` (local models before subscriptions; default `margin 200`), `pi-pilot models set elo (k-new|k|provisional-games|min-games|cost-margin) <N>` (Elo settings), `pi-pilot models set zdr-repo <name> on|off`.
4. Run them after the user agrees. Never invent a limit or set one without confirmation.

When a session shows a budget, exhausted, or "has no budget" notice, tell the user; offer this recipe for the last one.

## Running workers

Run from the repository root:

```bash
pi-pilot spawn <worker> --task ~/.pi-pilot/drafts/<repo>/<worker>.md --role implementer --model opencode-go/glm-5.3-flash
```

- Foreground `spawn` blocks until Pi finishes, prints the summary, and exits with Pi's exit code (3 = Pi exited 0 but the run failed: provider error, abort, no reply).
- **Parallel workers**: launch each foreground `spawn` as a separate background Bash command (`run_in_background: true`); you are notified as each finishes. Do not use `&` inside one command.
- `--tmux` runs the same inside a detached tmux session (`pi-<repo>-<worker>`) so the user can `tmux attach`; then use `pi-pilot wait <worker>` to block and get the exit code.
- Optional: `--thinking <level>`, `--base <ref>`, repeatable `--extension <source>` for tool extensions (for example `--extension npm:pi-web-access`).
- For a provider supplied by an extension, use `pi-pilot models set extension <provider> <source> [<auth-provider>]`; this loads it for workers using that provider. Use only trusted sources.
- `pi-pilot models set worker-extension <source> on|off` loads a trusted extension into every worker. With `npm:pi-lens` on, workers see lint, type, and format findings after each edit; on a local provider the launcher also passes `--lens-retain-injections` so the llama.cpp prompt cache survives.
- **Turn limits (watchdog)**: every turn runs with `--limits <warn>,<cut>,<kill>` (default `5,10,13` minutes, or `$PI_PILOT_LIMITS`; values take an `s`/`m` suffix; `off` disables). At `<warn>`, after 3 failures of the same call, or after 60 tool calls, the worker is told to stop and report with questions. At `<cut>`, after 5 failures of the same call, or after 80 tool calls, its tools are disabled so it can only answer (they come back on the next turn). At `<kill>` the launcher kills the turn (exit 3). `send` reuses the spawn's limits unless it gets `--limits`. Raise them only for a task you know is long (a slow test suite) and say so to the user.
- `pi-pilot status` lists workers per repo with state, model, and changed-file count.
- `pi-pilot prune [--repo <name>] [--older-than <days>] [--dry-run]` removes logs, task copies and drafts older than N days (default 30); it never touches workers whose worktree still exists.
- `pi-pilot usage [--repo <name>] [--since <YYYY-MM-DD>]` shows runs, tokens and cost per repo, model and month, plus failures by exit code; use it to choose tiers against the monthly quota.
- `pi-pilot version` prints the installed version (and any update that could not be applied). Updates are applied automatically by the SessionStart hook at most once a day; `pi-pilot update [--check]` runs it by hand. `pi-pilot pin [X.Y.Z]` stays on a release; `pi-pilot unpin` returns to the latest. Run `pin`, `unpin` or `update` only when the user asks. If a session shows a `pi-pilot: update ... not applied` line, tell the user and quote the fix it gives.

Artifacts under `~/.pi-pilot/`:
- `worktrees/<repo>/<worker>` — worktree on branch `agent/<worker>`
- `tasks/<repo>/<worker>-<ts>.md` — task copy
- `logs/<repo>/<worker>-<ts>.jsonl` — Pi event stream; `.summary.md` — stats, bash commands, final response, changed files; `.stderr.log`

The launcher runs Pi with `--no-approve` (project `.pi/` resources are never loaded), `--no-extensions --no-skills --no-prompt-templates`, and tools `read,bash,edit,write,grep,find,ls`. Repo `AGENTS.md`/`CLAUDE.md` still load. Read roles (researcher, critic, judge) run with read,bash,grep,find,ls only; any file change or commit during their turn is a contract violation and exits 3. The pi-pilot watchdog extension (unless `--limits off`) and `worker-extension` policy sources are loaded on top of that. Otherwise explicit extensions are the only ones loaded: a source can be an existing absolute file or directory, `npm:<spec>`, `git:<spec>`, or `builtin:<name>` (paths cannot contain whitespace). Extension code runs inside the worker with its permissions; list only trusted extensions.

## Teammates: roles and turns

Every worker is a teammate with a role and a persistent Pi session.

| Role | Access | Default tier | Use for |
|---|---|---|---|
| `implementer` | write | normal | Change tasks (default for task files) |
| `researcher` | read | mechanical | Research with follow-up questions (default for `# Research:` tasks) |
| `critic` | read | normal | Adversarial review of a design, plan, or diff; debate over turns |
| `judge` | read | normal | Ranking anonymized results (used by `compare`) |

- `pi-pilot spawn <name> --role <role> (--task <file> | --message <text>) [--model <m>] [--prompt-file <f>] [--base <ref>]`. Without `--model`, the role's tier default is used. `--prompt-file` adds task-specific instructions to the role prompt.
- `pi-pilot send <name> (--message <text> | --file <f>)` runs the next turn in the same session; the teammate keeps everything it already read and did. Use it to answer a teammate's questions, to send review fixes to the same implementer (instead of a new worker), and for follow-up research. One turn at a time: `send` during a running turn exits 65.
- `send` re-sends the teammate's whole conversation as context, so each turn of a long session is expensive. Use `send` when the session is short or its context is exactly what the next step needs (answers, small follow-ups). For a fix after a long session (dozens of turns), spawn a fresh teammate with a self-contained task on `--base agent/<name>` instead; it is usually several times cheaper.
- `pi-pilot show <name> [--turn N | --all]` prints turn summaries.
- Custom roles: write `~/.pi-pilot/roles/<role>.md` (frontmatter `name`, `description`, `access: read|write`, `tools`, `tier`, optional `prompt_mode: append|replace`, `thinking`; the body is the system prompt). A user role overrides a built-in role with the same name. A read role cannot have `edit` or `write`.
- A teammate that ends a turn with questions under "Questions / failures" is waiting for you: answer with `send`. Its exit code is 0.
- Commit reviewed work on `agent/<name>` between turns as usual; only commits made by the teammate during a turn are violations.

### Debate with a critic

1. Commit the work under review (the critic only sees committed code).
2. `pi-pilot spawn <work>-critic --role critic --base agent/<work> --message "<what to review and why>"`.
3. For each objection, reply with `send`: concede it (and plan the fix) or argue against it with evidence. Repeat until the critic has nothing new.
4. Send the accepted objections to the implementer with `send`, review, and commit.
5. Rate the critique: `pi-pilot verdict <critic> --outcome accepted|partial|rejected` records how useful it was.

## Compare models

`pi-pilot compare` runs the same task on 2-4 different models and lets you pick the best result:

```bash
pi-pilot compare <group> --role <r> (--task <file> | --message <text>) --models <m1>,<m2>[,<m3>,<m4>] [--judge <m>] [--base <ref>] [--tmux]
```

- Contestants are teammates `<group>-a` to `<group>-d`, all on the same base commit. Subscription models run in parallel; models on a local provider run one after another, because a local router may hold one model at a time.
- State lives in `~/.pi-pilot/groups/<repo>/<group>/`: `group.json` (models, exit codes, costs, judge opinion) and `bundle.md`, which is blind (letters only).
- `--judge <m>` runs the read-only `judge` role as `<group>-judge`. Its ranking is advisory. pi-pilot warns when the judge is in the same model family as a contestant.
- Exit code: 0 if at least one contestant exited 0; otherwise the first non-zero code in `--models` order.

Steps:
1. Review every contestant's worktree in full, as untrusted code (see "After each worker finishes").
2. Integrate the winner only; do not merge the others.
3. Record the ranking: `pi-pilot verdict <group> --ranking "B, A"` (letters best first; ties as `A=B`).
4. Clean all contestants and the judge.

`suggest` may print `try: pi-pilot compare ...`. Run it only with the user's agreement, because it spends N times the quota.

## After each worker finishes

1. Read the summary (`logs/<repo>/<worker>-<ts>.summary.md`). If the exit code is non-zero or it reports failures, re-spawn with a sharper task (clean first), or a follow-up task on `--base agent/<worker>`; fix by hand only with the user's explicit permission (see "Review fixes go back to workers"). Exit 3 with an upstream `4xx/5xx` and zero tool calls is usually a transient provider failure: `pi-pilot clean <worker>` and re-spawn once with the same task before changing anything else. `stopReason=length` means the output was truncated: do not re-spawn the same task unchanged — split it, narrow the scope, or ask for a shorter deliverable (fewer questions, capped list length), optionally with a lower `--thinking` level. `401 Invalid API key` or `401 ... api_key_expired` means the provider's credentials are invalid or expired — tell the user to run `pi auth login <provider>`; for OpenCode Go, rotate the key (macOS: Keychain item `opencode-go`; Linux/WSL: the key in `~/.pi/agent/auth.json`); never read or print it. The launcher's summary prints a "Credentials" hint for these. A summary line "Provider exhausted: <p>" means that provider hit a quota; pi-pilot already fails over for new teammates. To continue the same work, follow the spawn command the summary gives. A `## Watchdog` section means the worker went in circles and was stopped: read its failing command and questions, then answer with `pi-pilot send` giving the exact fix, pattern, or decision it lacked (not "try again"), or split the task. A turn killed by the watchdog (exit 3, `watchdog: turn killed`) left no final response: inspect the diff, then `send` a narrower instruction or clean and re-spawn a smaller task. Do not just raise the limits.
2. Review the diff yourself, in full, as untrusted code:
   ```bash
   git -C ~/.pi-pilot/worktrees/<repo>/<worker> status --porcelain
   git -C ~/.pi-pilot/worktrees/<repo>/<worker> diff
   git -C ~/.pi-pilot/worktrees/<repo>/<worker> diff --cached
   ```
   Staged changes are reviewed like unstaged ones. Read new untracked files too. Reject changes outside "Allowed files", scope creep, weakened tests, disabled lint rules, or any commit the worker made (contract violation).
3. Run typecheck/lint/tests inside the worktree yourself. Do not trust the worker's reported results.
4. Only after review: commit on `agent/<worker>` inside the worktree (conventional commit message, no AI attribution):
   ```bash
   git -C <worktree> add <reviewed files> && git -C <worktree> commit -m "refactor(scope): ..."
   ```
5. Integrate into the user's current branch from the main repo (`git merge --no-ff agent/<worker>` or `git cherry-pick`), one worker at a time. Re-run checks after all workers are integrated.
6. Report to the user per worker: task, model, outcome, files changed, cost (from summary), what you fixed or rejected. For every reviewed worker, record `pi-pilot verdict <worker> --outcome accepted|partial|rejected` before cleaning up.
7. Clean up: `pi-pilot clean <worker>`. It refuses if there are uncommitted changes or commits not reachable from any non-`agent/*` branch; use `--force` only to discard work deliberately.

## Workflow

1. **Research** (parallel, one worker per independent question; read-only workers may read the same files) — ask workers for facts with citations.
2. **Decide** — orchestrator reviews research findings, spot-checks citations, and decides what to change.
3. **Change tasks** (parallel where possible, no file overlap between workers).
4. **Review** — orchestrator reads every diff in full.
5. **Verify** — orchestrator runs test commands in each worktree.
6. **Integrate** — orchestrator merges/cherry-picks into the user's branch, one at a time, re-running checks after all are integrated.
7. **Report** — per worker: task, model, outcome, files changed, cost, what was fixed or rejected.

## Review fixes go back to workers

When a review finds something to fix, do not patch the worker's output by hand: batch the fixes into a follow-up change task (clean and re-spawn, or a new worker on top of the reviewed branch with `--base agent/<worker>`). Exception only if the user explicitly allows it.

## Reviewing research

Every claim in a research report must cite `path:line` (or the command whose output shows it). Before relaying a research report to the user, spot-check two or three cited lines yourself. Never relay an uncited claim as fact. Label anything the worker marked as inferred.

## Live systems

Workers must not run commands that change shared live state (servers, RCON, deploys, network services) unless a task explicitly allows a specific command. Read-only probes of local files are fine when listed in the task. The orchestrator retains verification against live systems.

## Uncommitted state

Workers branch from `HEAD`: for research about uncommitted work, commit first or give the main checkout's absolute path as a read-only path in the task.

## Never

- Let two workers own the same file.
- Commit a worker's changes without reading the full diff.
- Delegate the final integration or conflict resolution.
- Modify the main repo's files or `.gitignore` for worker bookkeeping; all state lives in `~/.pi-pilot`.
