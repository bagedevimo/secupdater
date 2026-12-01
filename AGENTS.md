# secupdater

## Commit messages

Start every commit message (jj description, and PR title when squash-merging) with a [Conventional Commits](https://www.conventionalcommits.org) type. release-please reads these on main to pick the next version and write `CHANGELOG.md`; a commit without a releasable type is silently left out of both.

| Type | Use for | Release (pre-1.0) |
|---|---|---|
| `feat:` | anything a gem user can see or use | minor |
| `fix:` | a bug fix | patch |
| `feat!:` / `fix!:` | a breaking change | minor |
| `chore:` `ci:` `docs:` `test:` `refactor:` | everything else | none, kept out of the changelog |

The subject after the prefix becomes the changelog line, so write it for someone upgrading the gem.

`lib/secupdater/version.rb`, the `secupdater (x.y.z)` lines in `Gemfile.lock`, and `CHANGELOG.md` belong to the release PR; leave them unchanged in feature work.
