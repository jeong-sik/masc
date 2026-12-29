### Added

- Keepers can discover the Slack MCP search, thread and file reads their profile
  permits. Connection checks report disabled, filtered and damaged catalogs.
  Missing Slack app credentials stop sign-in before browser consent.
  An incomplete app cannot replace a working Slack registration.
  Slack writes remain subject to the existing approval rules.

### Changed

- Slack MCP reads, including private search when authorized, now count as
  `sends_to_network`. An `[[outside_text]]` rule asking only for
  `writes_outside` no longer asks before these reads. Include
  `sends_to_network` in `ask` to retain that approval step.
