### Fixed

- `GET /api/v1/dashboard/keeper-memory-health` and `GET /api/v1/keepers/oauth/attached-tools` answer for a Keeper only to who may read it. The answer for everybody else is that of a name nobody has.
- `GET /api/v1/dashboard/keeper-memory-health` leaves out a Keeper that the authorization records do not know, for an administrator too. `Query.keeperMemoryHealth` already did.
- A turn that a schedule started shows the title of the schedule only while the schedule still wakes the Keeper of that turn.
