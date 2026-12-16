# Task: <short title>

## Objective

<What must be true when the task is done. One focused outcome. Include the relevant context the worker cannot infer: domain terms, the pattern to follow (point to an existing file as reference), and why the change is needed.>

## Allowed files

<Exhaustive list. The worker may create/modify ONLY these paths. Globs are allowed but keep them tight.>

- `src/example/foo.ts`
- `src/example/foo.test.ts` (create)

## Forbidden files

<Anything nearby the worker might be tempted to touch. Always include lockfiles and config unless explicitly needed.>

- `package.json`, lockfiles
- `src/example/bar.ts` (owned by another worker)

## Reference files (read-only)

- `src/example/existing-pattern.ts` — follow this structure

## Acceptance criteria

- [ ] <Observable, verifiable criterion>
- [ ] <Behavior covered by a test that fails without the change>
- [ ] Required commands below pass
- [ ] No changes outside "Allowed files"

## Required commands

<Run from the worktree root. Scope them to the touched files when the tooling allows it.>

```bash
<typecheck command>
<lint command, scoped>
<test command, scoped>
```

## Available tooling

<Interpreters, modules and CLIs that exist on the host (e.g. `python3` (no PyYAML), `jq`, `shellcheck`), and anything missing. Anything not listed here must be checked for existence before use; the worker must never install it.>

## Constraints

- Time budget: about 5 minutes. If a required check still fails after 3 different attempts, stop and ask under "Questions / failures".
- Dependencies: <not allowed | allowed: exact package@version>
- <Other constraints: public API must not change, no new files, etc.>

## Response format

Follow the "Final response format" in the worker contract: Summary, Files modified, Commands run, Test results, Questions / failures.
