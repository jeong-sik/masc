APPROVE — head 4709ffd283f3dce71f0dbb196d63114bf148f25f (full diff read: CHANGELOG.md re-fold of ## [0.83.28] (2 fragments folded incl. #56985/#57030), deletion of folded/exempt changelog.d fragments, new exempt fragments changelog.d/56862.md, changelog.d/56884.md, changelog.d/57034.md; changelog files only, no code touched).

Local verification run on the exact head:
- bash scripts/check-version-truth.sh -> "Version truth OK: package=0.83.28 changelog_entry=0.83.28"
- python3 scripts/changelog-fragments.py check -> 3 changelog fragment(s) OK
- python3 scripts/changelog-fragments.py release-coverage --version 0.83.28 --head 4709ffd283f3dce71f0dbb196d63114bf148f25f -> OK: all post-cut pull request(s) in bc5752153591..head are recorded in ## [0.83.28] (or exempt), and its changelog.d keeps no unfolded fragment

freeze-exempt rationale: changelog-only re-fold, zero runtime behavior change. Read range: entire diff (changelog files only). Unread range: none.
