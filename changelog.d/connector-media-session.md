### Fixed

- The connector timeline now releases audio, video and their previews
  when the session or file changes. Reading the same message again in
  the same session preserves playback.
- Switching accounts while a file is being read cancels the transfer.
  A previous session's download cannot start from bytes that arrive late,
  and its upload receipt cannot attach a file to the new session.
