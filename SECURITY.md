# Security policy

## Supported versions

Only the latest release gets security fixes. Run `pi-pilot update` to install it. An install that stays on a release with `pi-pilot pin` does not get fixes until you run `pi-pilot unpin`.

## Report a vulnerability

Do not open a public issue, pull request or discussion.

[Report it privately on GitHub](https://github.com/t4l-corps/pi-pilot/security/advisories/new). Include:

- the output of `pi-pilot version` and your OS;
- the steps to reproduce it, as small as possible;
- what an attacker gains, and what they need first;
- a suggested fix, if you have one.

Remove API keys, private code and personal data from logs before you attach them. If a key was exposed, revoke it first.

This project is maintained in spare time, so there is no guaranteed response time and no bug bounty. The report stays private while a fix is prepared. The advisory is published with the fix, and credits you if you want.

## What counts as a vulnerability

Examples:

- A repository, task file, worker name or model response makes the launcher or installer itself run commands.
- A repository marked as a ZDR repository is sent to a provider that the policy does not allow.
- A blocked model, or a free hosted model that was not approved, is used.
- An API key is written to logs, process arguments or files where it does not belong.
- `clean`, `prune` or the installer deletes or overwrites files it should not touch.
- Project `.pi/` resources or extensions that you did not configure are loaded in a worker.
- `update` or `pin` installs something other than a release of this repository.

## What does not

These are known limits of the design:

- **Workers are not sandboxed.** A worker's shell runs as your user and can reach your files and the network. Worktrees, tool allowlists and the worker contract prevent accidents; they do not stop hostile code or a successful prompt injection.
- **Read roles have a shell.** pi-pilot detects changes in the worktree after the turn; it does not prevent them.
- **Extensions are trusted code.** Any extension you configure runs with the worker's permissions.
- **ZDR depends on the provider.** pi-pilot restricts which models are used. It cannot verify what a provider does with the data.

Vulnerabilities in [Pi](https://pi.dev), Claude Code or a model provider belong to those projects.

## Use it safely

- Use workers only in repositories you trust. For untrusted code, run everything in a container or virtual machine without your credentials.
- Review every diff before you run, commit or merge it.
- Mark repositories that need zero data retention: `pi-pilot models set zdr-repo <name> on`.
- Treat `~/.pi-pilot` as private. Its logs, tasks and worktrees can contain source code and command output. `pi-pilot prune` removes old logs, tasks and drafts.
- Updates are applied automatically from the release tags of this repository. To review releases first, set `PI_PILOT_AUTO_UPDATE=0` or use `pi-pilot pin`.
