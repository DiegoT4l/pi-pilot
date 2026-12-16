# Changelog

## [0.10.0](https://github.com/DiegoT4l/pi-pilot/compare/v0.9.0...v0.10.0) (2026-12-16)


### Features

* **install:** add a one-line installer ([7014855](https://github.com/DiegoT4l/pi-pilot/commit/7014855667b0e279abe40046bf8033ecb22f06ee))
* **install:** add a one-line installer ([cc4ac0b](https://github.com/DiegoT4l/pi-pilot/commit/cc4ac0b1ee22a37c5cbf2a08ca68ecc90960c7bc))
* one-line installer and security policy ([a6b4ed2](https://github.com/DiegoT4l/pi-pilot/commit/a6b4ed21f3afca398a6380d719b7c1c847ef6bbb))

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
