### Fixed

- An account that waits for its usage limit is called again as soon as the limit opens, also when that is before the time the service gave. MASC used to wait for that time, or for a restart. Newer usage that shows room in every limit ends the wait, and so does an answer to a call sent after the refusal, such as a test of the account on the Models screen. A wait for a payment ends only with an answer.

### Added

- MASC reads the usage of a Codex, Antigravity or Muse Code account that waits for its limit every `heartbeat.resting_usage_read_interval_sec` seconds, 900 as shipped. The read calls no model. Claude Code gives its usage only during a turn, so test such an account to end its wait early.
