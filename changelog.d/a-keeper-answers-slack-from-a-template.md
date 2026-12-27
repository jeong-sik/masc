### Added

- A Keeper can answer on Slack from one of three message templates: a
  notification, a research result and a sortable table.
  `keeper_surface_read` with `surface = "slack"` and `mode = "templates"` lists
  them, and `keeper_surface_post` takes `template` and `values` in place of
  `blocks`. A missing, unknown or overlong value is refused before anything is
  sent. The files shipped since 0.84 and no Keeper was offered them.
