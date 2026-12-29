### Fixed

- The TUI Add-on action form now fills the worker's required selector, such as
  Camera's `action_id`. It distinguishes TRPG commands that use `kind` from
  cable actions that use `action_id`. Entering a selector in JSON takes
  precedence over the suggested command.
