# Changelog fragments

Changelog fragments in `changelog.d/` are **optional**.

Add a fragment only when a pull request introduces a user-facing change worth
recording in `CHANGELOG.md`. Pull requests that touch only documentation,
tests, comments, or internal refactors do not need a fragment or any exemption
file.

## Format

Use any descriptive `.md` filename (for example `changelog.d/fix-timeout.md`)
with one or more `### <Section>` headings and `- ` bullets:

```markdown
### Fixed

- Retry rate-limited provider calls using the server's `Retry-After` header.
```

- Valid sections: `Upgrade notes`, `Fresh state required`, `Known issues`,
  `Added`, `Changed`, `Deprecated`, `Removed`, `Fixed`, `Performance`,
  `Documentation`, `Internal`.
- Each bullet starts with `- ` and may wrap onto following non-blank lines.
- Pull request numbers are optional in filenames and bullets (legacy
  `<PR number>.md` files are still supported). A filename made only of digits is
  read as a pull request number, so `2026.md` folds with `(#2026)` appended.

## Validation and release assembly

- When a pull request adds or edits a file under `changelog.d/`, the `changes`
  check in `.github/workflows/pr-type-check.yml` validates its syntax. Pull
  requests without fragments pass immediately.
- `python3 scripts/changelog-fragments.py check` validates all fragments in
  `changelog.d/`.
- At release time, `scripts/bump-version.sh <version>` adds the
  `## [<version>]` section to `CHANGELOG.md` and runs
  `python3 scripts/changelog-fragments.py assemble --into <version>` to fold
  every fragment (plus anything in `## [Unreleased]`) into the release section
  and delete the folded files.
- `python3 scripts/changelog-fragments.py folded` lists fragments whose entries
  already appear in `CHANGELOG.md`; `folded --delete` removes them. A new entry
  that repeats an old sentence is listed too: reword it instead of deleting it.
- The release candidate runs `python3 scripts/changelog-fragments.py unfolded`,
  which fails while a release fragment is left. A fragment merged after the
  version bump has to be folded before the release is tagged.
