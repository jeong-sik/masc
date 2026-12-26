### Upgrade notes

- An access token of an Admin does not list the schedules and the waiting messages of Operator Keepers unless its scope names `manage_operator_keeper`.

### Fixed

- `masc_schedule_list`, `Query.scheduledAutomation` and `masc_keeper_waiting_inventory` leave out the Keepers that the caller may not read. The words of a schedule are said to a Keeper, so they are as private as its chats. Pages and counts say nothing of the rows that are left out, and only an administrator sees what waits for an operator to confirm.
- What waits on one Keeper (`Query.keeperTurns`, `Keeper.activeTurn`, `Query.keeperWaitingInventory`, `GET /api/v1/keepers/{keeper}/waiting-inventory`) leaves out a schedule that the Keeper made for another Keeper when the reader may not read the other one. An operator action that waits to be confirmed goes to an administrator alone. The counts, the state and the times of the Keeper say nothing of what is left out.
- A list of schedules no longer waits while a lane is attached or detached.
