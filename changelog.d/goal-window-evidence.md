### Added

- Record a quantity Goal over a time window with its source, scope and evidence from the dashboard or `masc_goal_measure`. A missing reading has a reason. Comparable windows retain the previous reading.
- Goal and workspace `out.measured` outputs let a Keeper follow changes to readings or evidence without a Goal phase change. Existing Goal `out.all` cables also receive these events.

### Upgrade notes

- Update all readers before using time windows or saving `out.measured` cables. Earlier builds cannot decode the new window records, measurement events in Patchbay or the new port. Existing text measurements keep their format.
