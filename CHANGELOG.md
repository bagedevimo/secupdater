# Changelog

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
