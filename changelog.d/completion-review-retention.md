### Changed

- Server startup now removes the record of a completion review 14 days after its
  verdict reached the Task: the record, what the reviewer was given and its
  folder under `.masc/verifier-executions`. Nothing removed them before. The
  reason of an approval is kept nowhere else, so set
  `[maintenance] completion_review_retention_days` in runtime.toml before the
  first start of this version if you want to keep them longer. A review that has
  not ended, was refused, or found its Task elsewhere stays.
