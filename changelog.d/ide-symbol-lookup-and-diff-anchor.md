### Added

- Add `GET /api/v1/lsp/symbol-lookup` (`CanAdmin`) backed by structured `Keeper_code_lookup.by_name_structured` over `Keeper_sandbox_code_lookup.run_in_sandbox ~turn_sandbox_factory:None`, excluding confidential paths before search/Ctags/excerpt reads, verifying target place across stages, reporting `definitions_complete` and `truncated`, refusing stopped microVM guests without booting them (HTTP 503 `workspace_sandbox_not_running`), and always setting private, non-cacheable headers.
- Add additive `anchor` metadata (`kind`: `"uncommitted"` | `"since_fork"` | `"commit"`, with optional `base_ref`, `commit`, and target-bound `file_revision`) to `GET /api/v1/git/diff` responses while preserving all existing fields.
