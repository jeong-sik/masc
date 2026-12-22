### Added

- A Slack group mention reads as `@handle`. It needs the `usergroups:read` bot
  scope; reinstall the app with the updated manifest (#PR).

### Fixed

- A Slack mention that `users.info` cannot name reads by the name seen before,
  instead of being written into the transcript as an id (#PR).
