# secupdater

## Commit messages

PRs are squash-merged, and the PR title becomes the commit on main. release-please reads those commits to pick the next version and write `CHANGELOG.md`, so start every PR title with a [Conventional Commits](https://www.conventionalcommits.org) type; a title without a releasable type is silently left out of both. Describe jj changes the same way, since a single-commit PR takes its title from the commit.

| Type | Use for | Release (pre-1.0) |
|---|---|---|
| `feat:` | anything a gem user can see or use | minor |
| `fix:` | a bug fix | patch |
| `feat!:` / `fix!:` | a breaking change | minor |
| `chore:` `ci:` `docs:` `test:` `refactor:` | everything else | none, kept out of the changelog |

The subject after the prefix becomes the changelog line, so write it for someone upgrading the gem. For a PR that ships several changes, add each extra one as its own `feat:`/`fix:` line at the bottom of the squash commit body. To correct notes after merging, add a `BEGIN_COMMIT_OVERRIDE` … `END_COMMIT_OVERRIDE` block to the merged PR's description.

`lib/secupdater/version.rb`, the `secupdater (x.y.z)` lines in `Gemfile.lock`, and `CHANGELOG.md` belong to the release PR; leave them unchanged in feature work.
