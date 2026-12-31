### Fixed

- Creating a Keeper no longer overwrites a stored record that this version
  cannot read. The old file is first moved aside as
  `<name>.json.rejected-<time>-*`, also when the Keeper is created with
  `masc_keeper_up`. If it cannot be moved, nothing is written and the create
  can be tried again.
