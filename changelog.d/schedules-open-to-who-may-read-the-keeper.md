### Upgrade notes

- An access token of an Admin does not list the schedules and the waiting messages of Operator Keepers unless its scope names `manage_operator_keeper`.

### Fixed

- `masc_schedule_list`, `Query.scheduledAutomation`, `masc_keeper_waiting_inventory`, and per-Keeper waiting/turn reads (`/api/v1/keepers/{keeper}/waiting-inventory`, `Query.keeperWaitingInventory`, `Query.keeperTurns`, `Keeper.activeTurn`) leave out schedules and Keepers that the caller may not read. The words of a schedule are said to a Keeper, so they are as private as its chats. Pages, counts, wait states, and timestamps say nothing of the rows that are left out, and only an administrator sees what waits for an operator to confirm.
