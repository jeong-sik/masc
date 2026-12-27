### Fixed

- Background Codex forgotten-thread deletion now uses a dedicated 30s timeout ceiling instead of
  inheriting the 300s turn `admission_timeout_s`, aborts immediately on transport or timeout errors
  rather than waiting out remaining thread IDs, and serializes/coalesces concurrent turn-end
  deletes per Codex account into batched `thread/delete` passes instead of spawning contending
  `codex app-server` processes.
