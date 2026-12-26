### Changed

- `masc_agent_timeline` reads the activity events from the newest row back and stops when it has its answer, instead of loading every stored day. It says how many stored rows it could not read, and answers with an error when the activity store does not open. The `include_board` argument, which did nothing, is gone: a call that sends it is refused.
- `GET /api/v1/activity/events` answers with the newest `limit` events and nothing else to choose by. `kinds`, `kind` and `after_seq` are no longer read, and the answer has no `next_after_seq` or `latest_seq`.
