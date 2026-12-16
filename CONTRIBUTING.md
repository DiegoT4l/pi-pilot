# Contributing

Thanks for contributing. This keeps pi-pilot small and its behaviour testable.

## Report bugs

For security problems, follow [SECURITY.md](SECURITY.md) instead of opening an issue.

Open an issue with:
- the output of `pi-pilot version`;
- your OS;
- the exact command that failed.

Never paste API keys or private code. Check `~/.pi-pilot/logs` excerpts before sharing them, and redact anything sensitive.

## Branch and commits

Branch from `dev` and open the pull request against `dev`. `main` only receives releases. Use conventional commits, because release-please builds releases from them.

## Tests

Run all of these after a change:

```bash
tests/run.sh
node tests/watchdog-test.mjs
tests/models-test.sh
tests/ratings-test.sh
tests/install-test.sh
```

## Style

- Keep bash 3.2 compatibility.
- Add a test with each behaviour change.
