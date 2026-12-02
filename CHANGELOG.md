# Changelog

## [0.9.0](https://github.com/bagedevimo/secupdater/compare/v0.8.0...v0.9.0) (2026-12-02)


### ⚠ BREAKING CHANGES

* only set MRs to auto-merge when they need approval, so they never merge unreviewed

### Features

* only set MRs to auto-merge when they need approval, so they never merge unreviewed ([a2392da](https://github.com/bagedevimo/secupdater/commit/a2392da318213f4d21e7c98d20f23e70c5a153e4))


### Bug Fixes

* warn instead of failing the run when the token isn't allowed to merge an MR ([a2392da](https://github.com/bagedevimo/secupdater/commit/a2392da318213f4d21e7c98d20f23e70c5a153e4))

## [0.8.0](https://github.com/bagedevimo/secupdater/compare/v0.7.0...v0.8.0) (2026-12-02)


### Features

* add --executor=docker, so bundle commands run in a sidecar container that never sees the GitLab token ([#14](https://github.com/bagedevimo/secupdater/issues/14)) ([2b995a2](https://github.com/bagedevimo/secupdater/commit/2b995a274e8e356d0e339e2f03300b5a36aa8c8b))
* cap open secupdater MRs per project, opening the most severe first ([a6f5b6c](https://github.com/bagedevimo/secupdater/commit/a6f5b6cc5322a159febcb2d180eaeb9280f55746))
* show advisories queued by the MR cap on the dashboard ([face611](https://github.com/bagedevimo/secupdater/commit/face61197846a551fc85a297f2d408d76af556d7))

## 0.7.0 (2026-12-01)

### Features

* MR descriptions now include advisory details, the other gems the update moves, and a how-to footer

## 0.6.0 (2026-12-01)

### Features

* `secupdater dashboard` keeps a GitLab issue up to date with every opted-in project

## 0.5.0 (2026-12-01)

### Features

* secupdater MRs are set to auto-merge once their pipeline is running
* `secupdater discover` runs secupdater from a central GitLab project
* The central example passes an optional read-only clone token, for private git gems

## 0.4.0 (2026-11-04)

### Features

* Updates are folded into one MR when one update also fixes another gem's advisories
* MR branches are refreshed when the target branch's lockfile has moved on
* secupdater comments on an MR when it stops updating it because someone else has committed

### Bug Fixes

* Duplicate advisories for gems locked on several platforms are ignored

## 0.3.0 (2026-11-02)

Includes the 0.2.0 alphas.

### Features

* Updates are resolved with `bundle lock`, so gems needn't be installed
* MRs are labelled, closed ones are treated as declined, and only branches secupdater alone has committed to are refreshed
* secupdater closes its MRs that are superseded or no longer needed

### Bug Fixes

* `bundle update` runs unfrozen
* Publishing failures fail only the affected dependency
* Logs go to stderr, so log lines and errors stay in order
* Update branches are based on the commit they were computed from
* `bundle lock` runs against the working directory's Gemfile under `bundle exec`
* Other update levels aren't tried when `bundle lock` fails in a way they won't fix
* `bundle lock` runs with the Bundler version the lockfile was bundled with

## 0.1.0 (2026-10-27)

* Initial release
