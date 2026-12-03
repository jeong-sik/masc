APPROVE — head a40595d50bbd4b2f0e8f866e657c4398ea2253a8 (full diff read: CHANGELOG.md re-fold of ## [0.83.28] (2 fragments folded incl. #57000/#57017), deletion of folded/exempt changelog.d fragments, new exempt fragments changelog.d/56862.md, changelog.d/56884.md, changelog.d/57027.md; changelog files only, no code touched).

Local verification run on the exact head:
- bash scripts/check-version-truth.sh -> "Version truth OK: package=0.83.28 changelog_entry=0.83.28"
- python3 scripts/changelog-fragments.py check -> 3 changelog fragment(s) OK
- python3 scripts/changelog-fragments.py release-coverage --version 0.83.28 --head a40595d50bbd4b2f0e8f866e657c4398ea2253a8 -> OK: all post-cut pull request(s) in bc5752153591..head are recorded in ## [0.83.28] (or exempt), and its changelog.d keeps no unfolded fragment

freeze-exempt rationale: changelog-only re-fold, zero runtime behavior change. Read range: entire diff (changelog files only). Unread range: none.
