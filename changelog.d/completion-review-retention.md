### Changed

- Server startup now removes the record of a completion review 14 days after its
  verdict reached the Task: the record, what the reviewer was given and its
  folder under `.masc/verifier-executions`. Nothing removed them before. Verdicts
  and their reasons stay in `.masc/verdicts`. `masc_task_history` no longer finds
  a decision once both this record and the Task ledger row are gone: it answers
  `not_observed`, or `submission_only` when only the verdict row is missing. To
  keep reviews longer, set `[maintenance] completion_review_retention_days` in
  runtime.toml before the first start of this version. A review that has not
  ended, was refused, or found its Task elsewhere stays.
