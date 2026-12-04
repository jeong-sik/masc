APPROVE — head 03e7696226908c279d18c2317e06fdaed5423cbe (full diff read: dune-project/masc.opam version bump to 0.83.29, CHANGELOG.md new ## [0.83.29] section with 39 folded fragments, deletion of folded changelog.d fragments, retained exempt fragments 56862/56884/57034/57036/57038/57045, new exempt changelog.d/57113.md; version+changelog files only, no code touched).

Local verification on the exact head:
- bash scripts/check-version-truth.sh -> Version truth OK: package=0.83.29 changelog_entry=0.83.29
- python3 scripts/changelog-fragments.py check -> 7 changelog fragment(s) OK
- python3 scripts/changelog-fragments.py missing --base 171567ee122e --head origin/main -> every pull request merged since 171567ee122e has a changelog fragment
- python3 scripts/changelog-fragments.py release-coverage --version 0.83.29 --head 03e7696226908c279d18c2317e06fdaed5423cbe -> OK

freeze-exempt rationale: version-bump + changelog-only cut, zero runtime behavior change. Read range: entire diff. Unread range: none.
