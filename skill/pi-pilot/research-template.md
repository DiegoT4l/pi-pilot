# Research: <question>

## Questions

1. <Specific, answerable question>
2. <Specific, answerable question>
3. <Specific, answerable question>

## Where to look

<Repo paths and absolute paths allowed to read. Be explicit.>

- `src/example/` — module structure
- `/etc/example/config.yaml` — configuration (absolute path)
- `docs/api-spec.json` — API documentation

## Out of scope

<What this research must NOT answer or explore.>

- Implementation details of X (covered by another research task)
- Performance characteristics (out of scope for this question)

## Deliverable

<Format of the answer. For each question:>

**Q1: <question>**
- Short answer (1–2 sentences)
- Evidence: `path:line` citations showing where the answer comes from
- Command output (if applicable)

**Q2: <question>**
- Short answer (1–2 sentences)
- Evidence: `path:line` citations
- ...

**Verified vs inferred:**
- Verified: claims directly shown by cited lines or command output
- Inferred: claims deduced from patterns, naming, or indirect evidence (mark these explicitly)

**Open questions:**
- <Anything unclear or requiring further investigation>

## Acceptance criteria

- [ ] Every claim cites `path:line` or shows the command whose output proves it
- [ ] No file modified — `git status --porcelain` prints nothing
- [ ] All questions answered, or explicitly marked unknown with reason
- [ ] Verified facts separated from inferences

## Allowed commands

<Read-only commands only. Be explicit about what is allowed.>

- `ls`, `find` — list and locate files
- `grep`, `rg` — search file contents
- `cat`, `sed -n` — read file contents
- `head`, `tail` — read file boundaries
- `git log`, `git show`, `git diff` — history and changes
- `unzip -l`, `unzip -p` — inspect listed jars/archives
- `javap` — if explicitly listed in "Where to look"

## Available tooling

<Interpreters, modules and CLIs that exist on the host (e.g. `python3` (no PyYAML), `jq`, `shellcheck`), and anything missing. Anything not listed here must be checked for existence before use; the worker must never install it.>

## Constraints

- No edits: do not create, modify, or delete any file
- No network: no curl, wget, or any outbound request
- No state-changing commands: no install, build, run, or anything that modifies the environment
- Stay within listed paths: you may read only the attached task file and the paths listed under "Where to look" (absolute paths are read-only); never write outside the worktree
