### Fixed

- A request that went on after a restart could show the same tool call twice in
  the conversation when its event journal became unreadable during the run. The
  run now reads the journal once, when it starts, so each finished call keeps
  one row.
