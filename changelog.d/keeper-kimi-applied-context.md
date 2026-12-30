### Fixed

- Keeper counts a Kimi context replacement once, when the main agent records
  its application. A start or an unattributed compaction still prompts a
  full context refresh on the next turn. It leaves the result unconfirmed.
- A child agent's turn cannot settle the main prompt or consume its pending
  submission. A journal entry with duplicate keys cannot confirm a result
  or an exhausted quota.
