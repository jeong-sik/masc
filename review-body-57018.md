APPROVE — head d48e06134b18e60ad6eefdc623a74bd23ca4a233 (full diff read: CHANGELOG.md re-fold of ## [0.83.28] (+25 lines covering #56957/#56961/#56973/#56982/#56983/#56991/#56992/#56993/#56996/#57014), deletion of 40 folded/exempt changelog.d fragments, new exempt fragments changelog.d/56862.md, changelog.d/56884.md, changelog.d/57018.md; changelog files only, no code touched).

Local verification run on the exact head:
- bash scripts/check-version-truth.sh -> "Version truth OK: package=0.83.28 changelog_entry=0.83.28"
- python3 scripts/changelog-fragments.py check -> 3 changelog fragment(s) OK
- python3 scripts/changelog-fragments.py release-coverage --version 0.83.28 --head d48e06134b18e60ad6eefdc623a74bd23ca4a233 -> OK: all 289 post-cut pull request(s) in bc5752153591..head are recorded in ## [0.83.28] (or exempt), and its changelog.d keeps no unfolded fragment

freeze-exempt rationale: changelog-only re-fold, zero runtime behavior change. Read range: entire diff (changelog files only). Unread range: none.
