### Changed

- The metric `masc_keeper_sse_broadcast_failures_total` now puts the type of the event in its `site` label (`keeper_chat_appended`, where it said `chat_appended`). It also counts the events whose failure used to be only logged, or counted on another metric.

### Fixed

- A change of the approval mode is answered as saved even when the notice of it could not be sent.
