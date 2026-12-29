### Fixed

- A Keeper sees Slack images identified by file ID in blocks and the same
  visible Discord uploads in a live read as in a new message. Discord
  history omits signed download URLs, controls, covered attachments,
  forwarded snapshots and automatic link previews. Rich embed text is
  still visible.
  Text, log, patch and transcript uploads use the same format checks on
  both services.
- Live Discord reads follow the channel's current Keeper. An exact channel
  assignment takes precedence over a thread parent or server. A newly
  learned thread parent can supply the binding. Reassignment during a read
  withholds the response.
