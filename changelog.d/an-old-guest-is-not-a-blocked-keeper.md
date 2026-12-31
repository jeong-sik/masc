### Fixed

- After an upgrade, an idle Keeper on an Apple VM is no longer shown as blocked
  only because its VM still runs the previous build. The Keeper's next command
  replaces that VM. A Keeper whose VM could not be started is now shown as
  blocked, with the reason.
