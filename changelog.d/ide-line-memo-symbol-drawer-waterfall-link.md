### Added

- Extend the `(C-1)` IDE line steer draft flow (`dashboard/src/lib/ide-memo.ts`, `HighlightedCodeBlock`, `UnifiedDiffView`, `KeeperCodeSidePanel`, and `KeeperFilesTab`) to support arbitrary source and unified-diff single-line and multi-line batch additions carrying `file:line`, clipped line snippets, file `revision`, and `GET /api/v1/git/diff` `anchor` metadata (`uncommitted` | `since_fork` | `commit`, `base_ref`, `commit`, `file_revision`, `oldLine`/`newLine`), while never triggering `/` or `@` menus and showing an explicit read-only notice when `!canSteer`.
- Add a lazy-loaded Symbol/Grep drawer (`keeper-symbol-grep-drawer.ts`) wired into `KeeperCodeSidePanel` and `KeeperFilesTab` consuming `GET /api/v1/lsp/symbol-lookup` (Admin-only, with honest non-admin and `workspace_sandbox_not_running` handling) and `GET /api/v1/workspace/search` with `path:line` jump-to-file and strict stale-response / `sessionEpoch` / Keeper / account cancellation and reset.
- Decode additive nullable `turn_ref` from `GET /api/v1/ide/repository-activity` in Infra > Repos, render `"인과 흐름 ↗"` deep-links to Track 3P2 Causal Waterfall (`keeperCausalWaterfallPath`) for accessible Keepers, and surface explicit HTTP 503 `tool_call_store_unavailable` messaging in both the summary cell and activity failure banner.

### Changed

- Keep operators on the Keepers Files tab (`keeper-files-tab.ts`) when adding `Ide_memo` or arbitrary code/diff line drafts, showing an inline confirmation banner with an explicit `"채팅으로 이동"` jump action.
