### Fixed

- A tool call that its client took back no longer starts. Kimi and Vibe stop waiting after 60
  seconds and Antigravity after 180, and could send the same call again while the first one was
  still to run. A write that waits for its file and a host command that waits for its folder
  count too. A command or write that waits for its turn on an SSH host or a guest still runs.
