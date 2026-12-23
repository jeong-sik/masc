### Changed

- Codex can judge a task completion. A `verifier_exact` step or slot that names
  Codex is called and no longer dropped, and first-run setup with a Codex
  runtime writes it there too. The review runs like a patch walk on Codex, on a
  thread that holds MASC's tools only, so it needs codex-cli 0.179.0 or later.
  A file that already lists Codex there starts to use it after the upgrade
  (#PENDING2).
