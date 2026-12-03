APPROVE — head 17819dcecf997db005cbed5611bf7a3c2edb0afc (full diff read: CHANGELOG.md re-fold of ## [0.83.28] (3 fragments folded incl. #57023/#57029/#57033), deletion of folded/exempt changelog.d fragments, new exempt fragments changelog.d/56862.md, changelog.d/56884.md, changelog.d/57034.md, changelog.d/57036.md; changelog files only, no code touched).

Local verification run on the exact head:
- bash scripts/check-version-truth.sh -> Version truth OK: package=0.83.28 changelog_entry=0.83.28
- python3 scripts/changelog-fragments.py check -> 4 changelog fragment(s) OK
- python3 scripts/changelog-fragments.py release-coverage --version 0.83.28 --head 17819dcecf997db005cbed5611bf7a3c2edb0afc -> OK: all 308 post-cut pull request(s) in bc5752153591..head are recorded in ## [0.83.28] (or exempt), and its changelog.d keeps no unfolded fragment

freeze-exempt rationale: changelog-only re-fold, zero runtime behavior change. Read range: entire diff (changelog files only). Unread range: none.
