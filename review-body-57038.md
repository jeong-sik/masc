APPROVE — head 6c0af7add40ea42aad10efbb81d2ca46ddb54d50 (full diff read: CHANGELOG.md re-fold of ## [0.83.28] (1 fragment folded incl. #57035), deletion of folded/exempt changelog.d fragments, new exempt fragments changelog.d/56862.md, changelog.d/56884.md, changelog.d/57034.md, changelog.d/57036.md, changelog.d/57038.md; changelog files only, no code touched).

Local verification run on the exact head:
- bash scripts/check-version-truth.sh -> Version truth OK: package=0.83.28 changelog_entry=0.83.28
- python3 scripts/changelog-fragments.py check -> 5 changelog fragment(s) OK
- python3 scripts/changelog-fragments.py release-coverage --version 0.83.28 --head 6c0af7add40ea42aad10efbb81d2ca46ddb54d50 -> OK: all 310 post-cut pull request(s) in bc5752153591..head are recorded in ## [0.83.28] (or exempt), and its changelog.d keeps no unfolded fragment

freeze-exempt rationale: changelog-only re-fold, zero runtime behavior change. Read range: entire diff (changelog files only). Unread range: none.
