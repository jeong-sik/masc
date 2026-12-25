### Upgrade notes

- GraphQL clients: `KeeperRosterReady.runtimeId` and
  `KeeperPathRest.runtimeId` can now be `null`, and `runtimePathRest.status`
  has two new values, `UNASSIGNED` and `NOT_LOADED`.
- Update the terminal together with the server and reload open dashboard tabs.
  An older terminal, or a tab opened before the update, cannot show the Keeper
  list once one Keeper reads `UNASSIGNED` or `NOT_LOADED`.

### Fixed

- The Keeper list, masc_keeper_status and a Keeper's settings answer while the
  server has no model settings it can use: the rows stay, runtimeId is null
  and runtimePathRest.status is NOT_LOADED, and the dashboard and the terminal
  say so. A Keeper with no runtime of its own reads UNASSIGNED instead of
  SERVING.
