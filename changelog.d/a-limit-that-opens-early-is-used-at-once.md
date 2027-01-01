### Fixed

- An account that waits for its usage limit is called again as soon as the limit opens, also when that is before the time the service gave. MASC used to wait for that time, or for a restart. A usage read sent after the refusal ends the wait when it finds room, and so does an answer to a call sent after the refusal, such as a test of the account on the Models screen. A wait for a payment ends only with an answer.

### Added

- MASC reads the usage of the Codex, Antigravity and Muse Code accounts that wait for a limit, one after another, and again `heartbeat.resting_usage_read_interval_sec` seconds later, 900 as shipped. The read calls no model. Claude Code gives its usage only during a turn, so test such an account to end its wait early.
