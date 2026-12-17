# Changelog

## [0.10.0](https://github.com/DiegoT4l/pi-pilot/compare/v0.9.0...v0.10.0) (2026-12-16)


### Features

* **install:** add a one-line installer, `get.sh` ([#2](https://github.com/DiegoT4l/pi-pilot/pull/2))

### Documentation

* add a security policy and make `dev` the development branch ([#1](https://github.com/DiegoT4l/pi-pilot/pull/1))

## 0.9.0 (2026-12-16)

First public release.

### Features

* Delegate change and research tasks from Claude Code to Pi workers in isolated git worktrees.
* Teammates with roles (implementer, researcher, critic, judge) and follow-up turns in the same session.
* Model policy with tiers, budgets, provider failover and local models first.
* `compare` and `verdict`: run one task on several models and choose models from recorded results.
* Turn limits that stop workers that run long or go in circles.
* `update`, `pin` and `unpin`: update by hand, stay on a release, or return to the latest one.
* `models set zdr-repo`: list repositories that accept only zero-data-retention or local models.
