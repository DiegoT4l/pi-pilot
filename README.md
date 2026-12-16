# pi-pilot

User-level tooling that lets **Claude Code orchestrate** and **[Pi](https://pi.dev) execute**: Claude analyzes a task, splits it, and delegates bounded subtasks to Pi teammates in isolated git worktrees, using models from whatever accounts you have connected in Pi: subscriptions, API keys or local servers. Then it reviews the diffs, commits, and integrates. There is exactly one delegation layer: Claude → Pi; workers never delegate further.

Nothing is installed into your repositories. Workers only create local `agent/<worker>` branches, and all their state lives in `~/.pi-pilot`.

## Requirements

- [Claude Code](https://claude.com/claude-code) and [Pi](https://pi.dev).
- `git` 2.31 or later, `jq`, and `perl`.
- Optionally `tmux`, to run turns in a detached session.
- macOS or Linux, including WSL.
- At least one model provider configured in Pi.

## Quick start

```bash
curl -fsSL https://github.com/t4l-corps/pi-pilot/raw/main/get.sh | bash
```

This clones the latest release into `~/.local/share/pi-pilot` and runs `install.sh`. Run it again to update and repair the install. Options go after `bash -s --`, for example `--skip-auth`.

Each release also ships the installer as an asset, so you can use the published script instead of the one on `main`:

```bash
curl -fsSL https://github.com/t4l-corps/pi-pilot/releases/latest/download/get.sh | bash
```

To read the code first, install from a clone:

```bash
git clone https://github.com/t4l-corps/pi-pilot.git ~/.local/share/pi-pilot
cd ~/.local/share/pi-pilot
./install.sh --dry-run   # preview
./install.sh
pi-pilot version
```

Keep the clone where it is: the installer links the launcher and skill to it, so moving it breaks the install.

Open Claude Code in a git repository and ask it to delegate a task to Pi workers. You can also start a worker yourself:

```bash
pi-pilot spawn scout --role researcher --message "Where is auth handled?"
```

## What gets installed

| Path | What |
|---|---|
| `~/.local/bin/pi-pilot` | Launcher (all subcommands; symlink or copy of `bin/pi-pilot`) |
| `~/.claude/skills/pi-pilot/` | Claude Code skill: when and how to delegate, model policy, review flow, worker contract, task and research templates |
| `~/.pi-pilot/{worktrees,tasks,logs,drafts,tmp}` | Worker state |
| `~/.claude/settings.json` | Adds `~/.pi-pilot` to `permissions.additionalDirectories` |
| `~/.claude/settings.json` | Adds a `SessionStart` hook: `pi-pilot hook session-start` (auto-update and delegation reminder) |
| `~/.pi-pilot/install.env` | Clone path and install mode, used by `pi-pilot update` |
| `~/.pi/agent/auth.json` | Only if your macOS Keychain has an `opencode-go` item: an entry that reads that key. Otherwise untouched |
| `~/.zshrc` / `~/.bash_profile` | Adds `~/.local/bin` to `PATH`, only if missing |

By default the launcher and skill are **symlinks into this repo**, so `git pull` updates every machine without reinstalling.

## Install details

pi-pilot uses the accounts already connected in Pi. Connect any of them with `pi auth login <provider>`; no particular provider is required. The installer lists the ones it finds.

If you use OpenCode Go on macOS, you can keep its key in the Keychain instead of in Pi's `auth.json`. Store it, then run the installer:

```bash
# Prompts for the key; nothing lands in shell history
security add-generic-password -U -a "$USER" -s opencode-go -w
```

The installer is idempotent. When it modifies or replaces something:
- A previously installed launcher or skill is moved to `~/.pi-pilot/backups/<parent>-<name>.<timestamp>` (for example `skills-pi-pilot.<timestamp>`), outside `~/.claude/skills`, so Claude Code never sees two copies of the skill.
- `settings.json` is backed up to `settings.json.bak.<timestamp>` before the edit.
- Files are written through symlinks, so a dotfiles-managed `settings.json` or `auth.json` keeps its link and mode.
- In `auth.json`, other providers are preserved. An existing plaintext OpenCode Go key is replaced by the Keychain command and **is not backed up**, so no copy of the secret stays on disk. If the Keychain item is missing, `auth.json` is left untouched.

Options: `--copy` (copy instead of symlink), `--skip-auth`, `--skip-path`, `--skip-hook` (do not register the SessionStart hook), `--dry-run`, `--uninstall`. With `--copy`, run `./install.sh --uninstall` *before* `git pull`, because an outdated copy no longer matches the repo and is left in place.

Installer overrides: `PI_PILOT_BIN_DIR` (default `~/.local/bin`), `CLAUDE_CONFIG_DIR` (`~/.claude`), `PI_CODING_AGENT_DIR` (`~/.pi/agent`), `PI_PILOT_HOME` (`~/.pi-pilot`), `PI_PILOT_KEYCHAIN_SERVICE` (`opencode-go`).

The launcher itself is portable: it runs on bash 3.2+, GNU or BSD userland, and uses `perl` for `setsid`. The installer's Keychain step is macOS-only.

`pi auth check` only confirms a credential is *configured*. The first worker run confirms the key is valid: a `401 Invalid API key` or `401 ... api_key_expired` in the summary means the key is wrong or expired: run `pi auth login <provider>` again, or replace the Keychain item if you keep an OpenCode Go key there.

## Updates and versions

Releases are tagged `vX.Y.Z` on `main` by release-please; see `CHANGELOG.md`. The installed version:

```bash
pi-pilot version
```

Updates apply automatically: the `SessionStart` hook runs `pi-pilot update --auto` at most once a day and fast-forwards the clone to the latest release tag, so the symlinked launcher and skill update in place. `PI_PILOT_AUTO_UPDATE=0` turns it off. It only does so when the clone is on `main`, has no uncommitted changes to tracked files, and has no local commits missing from the tag. Otherwise it prints one line per day in the Claude Code session with the reason and the fix. A failed `git fetch` is reported too, so an unreachable remote cannot leave an install stale unnoticed. Fix: `git -C <clone> remote set-url origin https://github.com/t4l-corps/pi-pilot.git`.

By hand: `pi-pilot update` (apply now) or `pi-pilot update --check` (report only). `pi-pilot self-update` is an alias for `pi-pilot update`.

`pi-pilot pin [X.Y.Z]` stays on a release. The default is the installed release. A pinned install never updates itself. If a newer release exists, `pi-pilot update` changes nothing, says so, and exits 65. `pi-pilot unpin` goes back to `main` and updates to the latest release.

A pin is the clone's HEAD detached at the release tag; there is no other state. An update is refused when the clone is not on `main`, has uncommitted changes to tracked files, or has commits that are not in the release.

Environment: `PI_PILOT_AUTO_UPDATE` (`0` disables auto-update), `PI_PILOT_UPDATE_INTERVAL` sets the minimum seconds between checks (default `86400`), `PI_PILOT_FETCH_TIMEOUT` caps the fetch (default `15`).

With `--copy` installs, `update` fast-forwards the clone recorded in `~/.pi-pilot/install.env` and re-runs `install.sh --copy`.

After a fast-forward, `update` runs `scripts/post-update` from the clone if a release ships one, so releases that move files or rename things migrate every install automatically.

## Teammates and roles

Claude Code picks up the `pi-pilot` skill when you ask it to delegate, parallelize, or use Pi workers. You can also run the launcher directly from a repository root:

```bash
pi-pilot spawn docs-api --role implementer --task ~/.pi-pilot/drafts/myrepo/docs-api.md --model opencode-go/kimi-k2.7-code
pi-pilot spawn scout --role researcher --message "Where is auth handled?"        # message becomes the task
pi-pilot spawn tests-parser --task ... --model opencode-go/glm-5.3-flash --tmux   # attach with tmux
pi-pilot wait tests-parser      # blocks, prints the summary, exits with the worker's code
pi-pilot send docs-api --message "Fix the import ordering you flagged"   # next turn in the same session
pi-pilot show docs-api [--turn N | --all]                                # turn summaries
pi-pilot status                 # workers per repo
pi-pilot clean docs-api         # refuses if work is uncommitted or not integrated; --force to discard
```

Every worker is a teammate with a role (`--role <name>`). Built-in roles live in `roles/` in this repository; user roles in `~/.pi-pilot/roles/<role>.md` override built-ins with the same name. A role file has frontmatter (`name`, `description`, `access: write|read`, `tools`, `tier`, optional `prompt_mode: append|replace` and `thinking`) and its body becomes the system prompt. A `read` role cannot have `edit` or `write` tools. Without `--role`, a task file starting with `# Research:` spawns a `researcher`, anything else an `implementer`. `--prompt-file` appends task-specific instructions to the role prompt.

| Role | Access | Tier | Use for |
|---|---|---|---|
| `implementer` | write | normal | Change tasks (default for task files) |
| `researcher` | read | mechanical | Research with `path:line` citations (default for `# Research:` tasks) |
| `critic` | read | normal | Adversarial review of a design, plan, or diff, argued over turns |
| `judge` | read | normal | Ranking anonymized results of the same task with a structured verdict |

`send` runs the next turn in the same Pi session, so the teammate keeps everything it already read and did; use it to answer questions, send review fixes, or continue work. One turn at a time: `send` while a turn is running exits 65. `show` prints turn summaries. `--tmux` runs the turn in a detached tmux session named `pi-<repo>-<worker>` (`tmux attach -t …`); `send --tmux` opens a window in the same session.

**Questions protocol**: a teammate that ends its turn with numbered questions under "Questions / failures" is waiting for the orchestrator — its exit code is 0, and the answer goes back with `send`. The turn continues from the same conversation and worktree.

Per run, `~/.pi-pilot/logs/<repo>/` holds the JSONL event stream, a Markdown summary (stats, cost, bash commands, final response, changed files), and Pi's stderr.

`prune` deletes regular files under `logs/<repo>/`, `tasks/<repo>/` and `drafts/<repo>/` whose modification time is older than the threshold (default 30 days). It never removes files belonging to a worker whose worktree still exists, hidden files such as `logs/<repo>/.repo-root`, or directories. Use `--dry-run` to preview what would be deleted.

`usage` aggregates the existing `*.summary.md` files under `logs/` and reports runs, input/output tokens, and cost grouped by repo, model, and month, plus a total line and non-zero failure counts by exit code.

## Models and providers

The model catalog comes from two sources: Pi itself (`pi --list-models`, plus `pi auth check` for each provider's credential state) and models.dev, which enriches every model with prices, context limits, and family. The joined catalog is cached in `~/.pi-pilot/state/` and rebuilt at most daily, on `--refresh`, or when the policy changed. `pi-pilot models --providers [--refresh]` shows each provider Pi can reach, whether it is ready, local, or exhausted, and its budget state; `pi-pilot models` lists the usable models with their tier; `pi-pilot models failover [<tier>]` prints the order providers are tried per tier and why.

The policy lives in `~/.pi-pilot/models.conf`, created from the shipped `models.default.conf` in this repository (today's OpenCode Go tiers, Muse Spark blocked, `failover <tier> auto`) on the first change. Configure it through commands, never by hand-editing: `pi-pilot models set tier|block|unblock|local|budget|failover|extension|zdr …`, `pi-pilot models show`, and `pi-pilot models approve|revoke <provider/model>`.

You do not need an account with the providers in the shipped policy. When no connected provider has a model rated for a tier, pi-pilot rates one model per connected provider by itself:
- A model the shipped policy rates keeps that tier on any provider (for example `kimi-k2.7-code` through OpenRouter).
- Otherwise the output price decides (USD per 1M tokens, from models.dev): up to 2.5 is mechanical, up to 10 is normal, above that is complex. The newest model wins.
- Subscriptions come before API keys, then the cheaper model. The providers that are not first still need a budget rule to be used for failover.
- A local model, or one without a known price, is used only when nothing else fits.
- If a tier is still empty, the mechanical or normal tier covers it. A complex model is never picked for a lower tier.

Blocked models, unapproved free models and ZDR repositories keep their rules, and any `tier` rule you set wins. `pi-pilot models show` lists the generated tiers. They follow the accounts in Pi: a login or logout is noticed on the next command. `pi-pilot models set auto-tiers off` turns this off.

Shipped tiers (from `models.default.conf`):
- Mechanical tasks: `glm-5.3-flash` or `deepseek-v4.1-flash`.
- Normal implementation: `kimi-k2.7-code` or `qwen3.7-plus`.
- Complex tasks: `qwen3.8-max` or `kimi-k3`, and only with justification (small monthly quota).
- `*/muse-spark-*` is blocked; `pi-pilot models set unblock` refuses to unblock it.

A `block` rule always wins: it overrides any `tier` rule and free-model approval that matches the same model, whatever the order in the file.

Free hosted models (zero input and output price, or ids ending in `-free`, on non-local providers that have no budget rule) are refused until that specific model is approved: `pi-pilot models approve <provider/model>` prints four risks and requires `--accept-risks`; `models revoke` takes the approval back.

Budgets (`pi-pilot models set budget <p> <amount>/<month|week|day>[@<reset>]`, month reset day 1–28, week reset mon–sun, `none` to remove) are estimated from Pi's reported cost, or from models.dev prices when a run reports cost `0` (marked `(estimated)` in `pi-pilot usage --provider <p>`).

For OpenCode Go, prefer `pi-pilot models set budget opencode-go go-usage`: instead of estimating spend, pi-pilot reads the plan's real usage from OpenCode Go's usage endpoint (5-hour, weekly, and monthly windows, each a percentage of the plan allowance), cached for 5 minutes and never fetched by the SessionStart hook. The busiest window counts: at 80 % the hook warns, and at 100 % (or `rate-limited`) the provider is exhausted until that window resets. The API key is read with `pi auth print-api-key` and passed to curl on stdin; it never appears in process arguments, logs, or files.

A provider is exhausted when its budget is fully spent, it has logged quota errors, or its credentials are not ready. A quota error is an HTTP 402, or a 429 whose error message mentions a quota or billing limit; plain rate-limit 429s do not count. One marks the provider exhausted for an hour; three within 24 hours mark it until the budget reset. `spawn` without `--model` picks the first available model in the tier's failover order and so fails over automatically; with `failover <tier> auto` (the default) only the tier's primary provider, providers with a budget, and local providers participate — `models failover` lists the ones left out as "not configured" with the command to enable them. Passing an exhausted provider's model explicitly warns but does not block.

The SessionStart hook also surfaces daily notices when a provider is at ≥ 80 % of its budget, exhausted, or has spend but no budget configured.

`PI_PILOT_MODELS_DEV_URL` overrides the models.dev source (the tests point it at a `file://` fixture; the default is `https://models.dev/api.json`).

### Local models first

Local models (a provider marked `local`, such as llama.cpp) are preferred over subscription models, per tier. Configure it with `pi-pilot models set prefer-local [<tier>|all] always|margin <N>|off`; a tier rule beats `all`, and the default is `margin 200`.

- `margin N`: use the local model unless it and a subscription model both have `min-games` games in the role and the subscription is more than N Elo points better.
- `always`: always use the local model.
- `off`: local models get no preference.

Before it starts a local model, `spawn` checks that the local server answers (any HTTP answer counts; the check takes at most 2 seconds). The address is the provider's `baseUrl` in Pi's `models.json`, or `LLAMA_BASE_URL` for `llama.cpp`; without an address there is no check. If the server is down, `spawn` uses another local provider that answers, with a warning. Otherwise it starts nothing, exits 75 and prints the next option: it never moves a task from a local model to a subscription on its own. Repeat the command with the printed `--model` to accept it.

```bash
pi-pilot models set prefer-local all margin 200
pi-pilot models set prefer-local normal always
pi-pilot models set prefer-local mechanical off
```

Unless `off`, a local model rated in a higher tier also serves lower tiers (a `complex` local model can serve `normal`, and `normal` serves `mechanical`), never the reverse. An explicit `models set failover <tier> <p1> <p2>` list keeps the order you wrote.

The Elo ratings behind these choices are tunable with `pi-pilot models set elo <setting> <N>`:

| Setting | Default | Meaning |
|---|---|---|
| `k-new` | 32 | K-factor while a model has fewer than `provisional-games` games |
| `k` | 16 | K-factor afterwards |
| `provisional-games` | 10 | Games before `k` applies |
| `min-games` | 5 | Games a model needs in a role to qualify for `suggest` and `prefer-local margin` |
| `cost-margin` | 50 | The cheapest model within this many Elo points of the best one is picked |

```bash
pi-pilot models set elo k 20
pi-pilot models set elo min-games 8
```

## Compare models and learn which one to use

`pi-pilot compare` runs one task on 2-4 models and keeps the results side by side. Contestants are teammates `<group>-a` to `<group>-d`, all on the same task and base commit. The judge is optional and advisory.

```bash
pi-pilot compare refactor-parser --role implementer --task ~/.pi-pilot/drafts/myrepo/refactor-parser.md \
  --models opencode-go/kimi-k2.7-code,opencode-go/qwen3.7-plus --judge opencode-go/glm-5.3-flash
```

`bundle.md` names contestants by letter only, so you can rank them blind; `group.json` and the command output show which model each letter is. Review each worktree in full, integrate the winner, then record the ranking and clean up:

```bash
pi-pilot verdict refactor-parser --ranking "B, A"       # A and B tied: "A=B"
```

Verdicts are appended to `~/.pi-pilot/ratings/verdicts.jsonl`. A ranking feeds Elo; an outcome feeds the acceptance rate. Record one per worker or teammate, and use `--replace` to supersede an earlier one:

```bash
pi-pilot verdict docs-api --outcome accepted --tag docs --note "no scope creep"
pi-pilot verdict docs-critic --outcome partial
```

Compare the results per role:

```bash
pi-pilot models --role implementer    # model, tier, elo, games, acceptance, avg_cost, runs
pi-pilot models suggest implementer   # hint from the ratings; never escalates a tier on its own
```

`spawn` without `--model` uses the suggestion when a role has enough data, and the tier default otherwise. Verdicts work after `clean`, because logs are kept.

## Safety

- **Worker isolation.** Workers run `pi --mode json` with `--no-approve` (project `.pi/` resources are never loaded), `--no-extensions --no-skills --no-prompt-templates` (global Pi packages do not load by default), and a per-role tool allowlist (`read,bash,edit,write,grep,find,ls` for write roles; `read,bash,grep,find,ls` for read roles). The contract in `skill/pi-pilot/worker-contract.md` is appended to the system prompt. Repository `AGENTS.md`/`CLAUDE.md` still load, so workers follow project conventions. Each worker gets its own empty `PI_PILOT_HOME` inside its temporary directory, and pi-pilot refuses to use the live state directory or the worker's own repository when a worker runs it. This prevents accidents; it is not an operating-system sandbox, because a worker's shell still runs as your user.
- **Extension providers.** Pi extension sources may be an existing absolute file or directory, `npm:<spec>`, `git:<spec>`, or `builtin:<name>`; paths must not contain whitespace. Use repeatable `spawn --extension <source>` for tool extensions, for example `--extension npm:pi-web-access`. For a provider added by an extension (for example `npm:pi-github-copilot-auto`, which adds `github-copilot-auto/auto`), configure `pi-pilot models set extension <provider> <source> [<auth-provider>]`; workers using that provider load the source on top of `--no-extensions`. `<auth-provider>` names the built-in provider whose login the extension borrows (`github-copilot` for Copilot Auto), because `pi auth check` does not know extension providers. `pi-pilot models set extension <provider> none` removes the rule. Pi built-in extensions use `builtin:<name>`: Pi's llama.cpp provider (configured with `LLAMA_BASE_URL`) is itself a built-in extension, so `pi-pilot models set extension llama.cpp builtin:llama.cpp` plus `pi-pilot models set local llama.cpp on` lets workers use a local llama.cpp server. Extension code runs inside the worker with its permissions, so list only trusted extensions.
- **ZDR repositories.** Some repositories must only be sent to providers with zero data retention (ZDR). The list is empty by default. Add one with `pi-pilot models set zdr-repo <name> on` (stored in `~/.pi-pilot/models.conf`) or with `PI_PILOT_ZDR_REPOS`. Names are case-insensitive substrings of the repo directory name and its remote URLs, so forks are covered too. A repository that matches accepts only local providers and the models in `PI_PILOT_ZDR_MODELS` (`provider/model[@YYYY-MM-DD]`, bare ids for `opencode-go`). The shipped list comes from <https://opencode.ai/docs/go/>; check it again from time to time, because some agreements are renewed for a limited period. Expired entries are rejected, with a warning from 7 days before. `pi-pilot models set zdr <provider/model[@YYYY-MM-DD]> on|off` adds or removes an entry on top of the environment list. Add one only after you check that provider's retention terms, and note that a router such as Copilot Auto can answer with any model in your plan.
- **Muse Spark.** Muse Spark models (`muse-spark-*`) are never used; the launcher rejects them by hard rule, and `set unblock` cannot remove it.
- **Read roles.** `researcher`, `critic`, and `judge` run read-only: any file change or commit during their turn is a contract violation and fails the run with exit 3.

## Command reference

| Command | What it does |
|---|---|
| `pi-pilot spawn <name> [--role <r>] [--model <m>] (--task <file> \| --message <text>) [--prompt-file <f>] [--base <ref>] [--thinking <level>] [--extension <source> ...] [--limits <warn,cut,kill>\|off] [--tmux]` | Create a worktree on `agent/<name>` and run the first turn; an extension source may be an existing absolute file/directory, `npm:<spec>`, `git:<spec>`, or `builtin:<name>` (only trusted code; example: `--extension npm:pi-web-access`); see [Turn limits](#turn-limits) |
| `pi-pilot send <name> (--message <text> \| --file <f>) [--repo <name>] [--limits <warn,cut,kill>\|off] [--tmux]` | Run the next turn in the same session (reuses the spawn's limits unless given) |
| `pi-pilot show <name> [--turn N \| --all] [--repo <name>]` | Print turn summaries (last turn by default) |
| `pi-pilot status [--repo <name>]` | List workers per repo with role, turns, state, model, changed files |
| `pi-pilot wait <name> [--repo <name>]` | Block until the worker finishes; print the summary and exit with its code |
| `pi-pilot clean <name> [--repo <name>] [--force]` | Remove the worktree, branch, tmux session, and Pi session; refuses unsafe cleanup |
| `pi-pilot prune [--repo <name>] [--older-than <days>] [--dry-run]` | Delete old logs, task copies, and drafts |
| `pi-pilot usage [--repo <name>] [--since <YYYY-MM-DD>] [--provider <p>]` | Runs, tokens, and cost per repo/model/month; budget status |
| `pi-pilot models [list] [--tier <t>]` | List usable models with tier, auth, and prices |
| `pi-pilot models --providers [--refresh]` | Per-provider auth, locality, budget, and exhaustion state |
| `pi-pilot models failover [<tier>]` | Failover order per tier, with reasons |
| `pi-pilot models set tier\|block\|unblock\|local\|failover …` | Edit the model policy in `~/.pi-pilot/models.conf` |
| `pi-pilot models set worker-extension <source> on\|off` | Load a trusted Pi extension source into every worker (for example `npm:pi-lens` for lint, type, and format findings; on a local provider pi-pilot adds `--lens-retain-injections`) |
| `pi-pilot models set extension <provider> <source> [<auth-provider>] \| <provider> none` | Load a trusted Pi extension source (absolute file/directory, `npm:<spec>`, `git:<spec>`, or `builtin:<name>`) for workers on that provider; check credentials on `<auth-provider>` |
| `pi-pilot models set zdr <provider/model[@YYYY-MM-DD]> on\|off` | Allow or remove a model in ZDR repositories, on top of `PI_PILOT_ZDR_MODELS` |
| `pi-pilot models set zdr-repo <name> on\|off` | Mark or unmark a repository as a ZDR repository, on top of `PI_PILOT_ZDR_REPOS` |
| `pi-pilot models set budget <provider> <amount>/<month\|week\|day>[@<reset>] \| none \| go-usage` | Set or remove a provider budget (`go-usage`: OpenCode Go's real plan usage) |
| `pi-pilot models show` | Print the active policy file |
| `pi-pilot models --role <r>` | Per-model table for a role: tier, elo, games, acceptance, avg_cost, runs |
| `pi-pilot models suggest <role> [--repo <name>]` | Suggest the model for a role from the ratings (hint only) |
| `pi-pilot models set prefer-local [<tier>\|all] always\|margin <N>\|off` | Prefer local models per tier (default `margin 200`) |
| `pi-pilot models set elo (k-new\|k\|provisional-games\|min-games\|cost-margin) <N>` | Change an Elo setting |
| `pi-pilot compare <group> --role <r> (--task <file> \| --message <text>) --models <m1>,<m2>[,<m3>,<m4>] [--judge <m>] [--base <ref>] [--tmux]` | Run 2-4 models on the same task and base commit as `<group>-a` to `<group>-d` |
| `pi-pilot verdict <group> --ranking <letters best first, ties as A=B> [--tag <t>]... [--note <text>] [--replace] [--repo <name>]` | Record a compare ranking (feeds Elo) |
| `pi-pilot verdict <teammate> --outcome accepted\|partial\|rejected [--tag <t>]... [--note <text>] [--replace] [--repo <name>]` | Record a worker or critique outcome (feeds acceptance rate) |
| `pi-pilot models approve <provider/model> [--accept-risks]` | Approve a free hosted model after showing its risks |
| `pi-pilot models revoke <provider/model>` | Remove a free-model approval |
| `pi-pilot version` | Print the installed version and any pending-update notice |
| `pi-pilot update [--check]` | Fast-forward the clone to the latest release tag |
| `pi-pilot pin [<version>]` | Stay on a release (default: the installed one); a pinned install never updates itself |
| `pi-pilot unpin` | Go back to `main` and update to the latest release |
| `pi-pilot hook session-start` | SessionStart hook entry point (installed by `install.sh`) |

Run `spawn`/`wait`/`clean` from inside the target git repository (or pass `--repo`).

## Environment variables

| Variable | Default |
|---|---|
| `PI_PILOT_HOME` | `~/.pi-pilot` |
| `PI_PILOT_INSTALL_DIR` | `~/.local/share/pi-pilot` (`get.sh`) |
| `PI_PILOT_LIMITS` | `5,10,13`: default turn limits (warn, cut, kill), minutes or `N[sm]`, or `off` |
| `PI_PILOT_CONTRACT` | `~/.claude/skills/pi-pilot/worker-contract.md` |
| `PI_PILOT_REPO_DIR` | Clone path from `~/.pi-pilot/install.env`, else derived from the launcher location |
| `PI_PILOT_ZDR_REPOS` | empty (space-separated names) |
| `PI_PILOT_ZDR_MODELS` | 0-day-retention OpenCode Go model IDs |
| `PI_PILOT_AUTO_UPDATE` | `1` (`0` disables auto-update) |
| `PI_PILOT_UPDATE_INTERVAL` | `86400` |
| `PI_PILOT_FETCH_TIMEOUT` | `15` |
| `PI_PILOT_MODELS_DEV_URL` | `https://models.dev/api.json` |
| `PI_PILOT_GO_USAGE_URL` | `https://opencode.ai/inference/go/v1/usage` |
| `PI_PILOT_GO_USAGE_MAX_AGE` | `300` (seconds) |
| `PI_PILOT_BIN_DIR` | `~/.local/bin` (installer) |
| `CLAUDE_CONFIG_DIR` | `~/.claude` (installer) |
| `PI_CODING_AGENT_DIR` | `~/.pi/agent` (installer; also used to locate local providers and Pi sessions) |
| `PI_PILOT_KEYCHAIN_SERVICE` | `opencode-go` (installer) |
| `PI_PILOT_TODAY` | Today's date, used for budget periods (test seam) |
| `PI_PILOT_CATALOG_NO_REBUILD` | When `1`, the model catalog and the OpenCode Go usage cache are only read, never rebuilt or fetched (used by the SessionStart hook; also a test seam) |

## Layout

```
bin/pi-pilot                       launcher
lib/pi-pilot-models.sh             model catalog, policy, budgets, and failover library
lib/pi-pilot-ratings.sh            verdict log, Elo, and model suggestions
lib/pi-pilot-compare.sh            compare runs, blind bundle, and judge
models.default.conf                shipped model policy (copied to ~/.pi-pilot/models.conf on the first `models set`)
roles/                             built-in teammate roles (implementer, researcher, critic, judge)
skill/pi-pilot/SKILL.md            Claude Code skill
skill/pi-pilot/worker-contract.md
skill/pi-pilot/task-template.md
skill/pi-pilot/research-template.md
scripts/post-update                migration step run after update
install.sh                         installer / uninstaller
get.sh                             one-line installer: clones the latest release and runs install.sh
tests/run.sh, tests/fake-pi        launcher regression tests
tests/models-test.sh               model library tests
tests/ratings-test.sh              ratings library tests
tests/install-test.sh              installer scenario tests
```

State under `~/.pi-pilot/`:

```text
groups/<repo>/<group>/             compare state: group.json (models, exit codes, costs, judge opinion), bundle.md (blind)
ratings/verdicts.jsonl             verdict log; Elo and acceptance are recalculated from it on every read
```

## Turn limits

A small model can go in circles: trying variant after variant of a regex for half an hour instead of asking. Every turn runs a watchdog (`extensions/pi-pilot-watchdog.ts`, loaded on top of `--no-extensions`) with limits from `--limits <warn>,<cut>,<kill>` (default `5,10,13` minutes; `PI_PILOT_LIMITS` changes the default; `off` disables):

| Signal | Warn (steering message: stop, report, ask) | Cut (tools disabled: the worker can only answer) |
|---|---|---|
| Turn time | `<warn>` | `<cut>` |
| The same call failing (same tool, same arguments) | 3 times | 5 times |
| Tool calls in the turn | 60 | 80 |

At a cut the watchdog deactivates the worker's tools and tells it to write its final response; a call that still arrives is blocked, and after 3 blocked calls the run is terminated. The role's tools come back at the start of the next turn. At `<kill>` the launcher kills the turn's process group and exits 3 (`watchdog: turn killed`). Watchdog events go to `logs/<repo>/<worker>-<ts>.watchdog.jsonl` and to a `## Watchdog` section in the summary. A stopped worker ends with its questions, so the orchestrator answers with `pi-pilot send`; `send` reuses the spawn's limits unless it gets `--limits`.

## Testing

```bash
tests/run.sh           # launcher (fake pi, no model calls)
node tests/watchdog-test.mjs  # watchdog state machine (Node 22.18+ with TypeScript type stripping)
tests/models-test.sh   # model library (no network, no real ~/.pi)
tests/ratings-test.sh  # ratings library (no network, no real ~/.pi)
tests/install-test.sh  # installer (throwaway HOME, fake Keychain)
```

The launcher tests use a fake `pi` (no model calls, no cost) and a throwaway `PI_PILOT_HOME`. They cover exit-code propagation, failure detection, argument validation, tmux mode, spawn/wait races, PID-reuse safety, signal handling, `clean` integration checks, the ZDR policy, and repo-name collisions. The model tests cover the catalog, tiers, budgets, and failover against a fixture models.dev file. The installer tests cover fresh install, idempotency, dry-run, copy/symlink switches, malformed or symlinked `settings.json`/`auth.json`, and uninstall. Run all three suites after any change.

## Exit codes

- Pi's own exit code, propagated by `spawn`/`wait`/`send`.
- `3` — Pi exited 0 but the run failed (provider error, abort, truncated or unsettled run), a read-role run changed files, or the watchdog killed the turn.
- `130`/`143` — interrupted.
- `64` — usage error.
- `65` — precondition failed (invalid state, missing files, refused cleanup).

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md). To report a vulnerability, see [SECURITY.md](SECURITY.md).

## License

MIT. See [LICENSE](LICENSE).
