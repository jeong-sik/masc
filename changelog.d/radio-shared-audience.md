### Changed

- The OCaml radio receiver shares its current listeners with the hourly sampler and the operator report. A listening update is published after its hours commit. Turning off counting while a request is in flight prevents that request from adding a listener.
