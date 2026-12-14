# Changesets

Short-lived files that say "what changed and how much to bump the
version". They accumulate on `main` between releases; the release CI
consumes all pending ones at once: it computes the next version from
the newest `v*` tag and the changesets' semver types, adds their lines
to `CHANGELOG.md` and opens a Release PR. Merging that PR tags
`v<version>`, cuts the GitHub release and imports the role to Ansible
Galaxy (roles version from their git tags).

## Adding a changeset

Create one file per user-visible change in a PR, named after it:

```md
---
type: patch
---
Fix the sudo preflight probe running as root under play-level become.
```

`type` is one of `major`, `minor`, `patch` (semver, highest wins when a
release consumes several files). Docs-only changes need no changeset.

## Consuming

Automatic: the `release` workflow opens the Release PR; you merge it.
The version lives in the `v*` git tags; never tag by hand.
