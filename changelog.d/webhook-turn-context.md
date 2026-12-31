### Added

- Inbound webhooks can pass selected fields to a Keeper through `turn_context`. Installation owners can also compare a public GitHub.com PR's received commit with its status at turn intake. Upgrade the server and Dashboard together. Remove `turn_context` before rolling back to a server that cannot read it.

### Changed

- After a connection, package, or signing key changes, queued `masc_v1` deliveries can arrive with just the event ID, even when `turn_context` was not set. An authorized Keeper can use that ID to read retained evidence.
