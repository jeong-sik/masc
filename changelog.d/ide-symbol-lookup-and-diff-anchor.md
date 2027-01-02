### Added

- Add `GET /api/v1/lsp/symbol-lookup` (`CanAdmin`) backed by structured `Keeper_code_lookup.by_name_structured` over `Keeper_sandbox_code_lookup.run_in_sandbox ~turn_sandbox_factory:None`, returning typed definitions and occurrence lines without booting stopped microVM guests (HTTP 503 `workspace_sandbox_not_running`) and always setting private, non-cacheable headers.
- Add additive `anchor` metadata (`kind`: `"uncommitted"` | `"since_fork"` | `"commit"`, with optional `base_ref`, `commit`, and `file_revision` when readable) to `GET /api/v1/git/diff` responses while preserving all existing fields.
