### Fixed

- A Task or Goal review can no longer decide whether a request was sent from
  the error category alone. Missing dispatch evidence stays unconfirmed.
  A retained Task review checks the original call for a possible verdict
  before it tries another reviewer.
- Recovery keeps the reviewers that actually replied without a verdict.
  Ending a session or omitting it from a failure list does not establish
  that it answered.

### Upgrade notes

- New retained review walks use `verifier_review_unknown/v3` with an explicit
  list of replies without reports. Existing v2 walks still supply their typed
  failures. They cannot supply the missing reply list. Existing rows stay
  unchanged.
- Older readers reject v3 and the new `dispatch_unobserved` and
  `reply_without_report` observations. Use a matching pre-upgrade backup
  for rollback after writing new evidence.
