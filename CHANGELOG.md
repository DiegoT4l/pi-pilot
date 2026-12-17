# Changelog

## [0.11.0](https://github.com/t4l-corps/pi-pilot/compare/v0.10.0...v0.11.0) (2026-12-17)


### Features

* **models:** use the accounts connected in Pi instead of expecting OpenCode Go ([08df1cf](https://github.com/t4l-corps/pi-pilot/commit/08df1cf2d80eb192f561e29ec6bafa8e84bcf915))
* **models:** use the accounts connected in Pi instead of expecting OpenCode Go ([74fba6a](https://github.com/t4l-corps/pi-pilot/commit/74fba6a6aec47235a7a225dc83ad626d9f276cd4))


### Bug Fixes

* **install:** move install URLs to t4l-corps and attach get.sh to releases ([f190487](https://github.com/t4l-corps/pi-pilot/commit/f19048762e1136f1da7a373456addcd6bccda9f7))
* **install:** point install and update URLs at the t4l-corps organization ([1af157f](https://github.com/t4l-corps/pi-pilot/commit/1af157fb3a36253fbbc36d4db1524c97b21dc4a3))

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
