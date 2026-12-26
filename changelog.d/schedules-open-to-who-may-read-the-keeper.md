### Upgrade notes

- An access token of an Admin does not list the schedules and the waiting messages of Operator Keepers, or the schedules of a Lane Add-on that only the operator uses, unless its scope names `manage_operator_keeper`.
- A Keeper no longer sees or cancels a schedule that it made for a Lane Add-on that only the operator uses. Such a schedule no longer runs, so have an administrator cancel it.

### Fixed

- `masc_schedule_list`, `Query.scheduledAutomation` and `masc_keeper_waiting_inventory` leave out the Keepers that the caller may not read. The words of a schedule are said to a Keeper, so they are as private as its chats. Pages and counts say nothing of the rows that are left out, and only an administrator sees what waits for an operator to confirm.
- The schedule of a Lane Add-on action is listed to who may read the Add-on: everyone, the readers of the Keeper that uses it, or an administrator when only the operator uses it. Cancelling it and adding a note to it take the right to act on the Add-on. Any member could read a schedule of an Add-on that only the operator uses, and add a note to it.
- What waits on one Keeper (`Query.keeperTurns`, `Keeper.activeTurn`, `Query.keeperWaitingInventory`, `GET /api/v1/keepers/{keeper}/waiting-inventory`) leaves out a schedule that the Keeper made for another Keeper when the reader may not read the other one. An operator action that waits to be confirmed goes to an administrator alone. The counts, the state and the times of the Keeper say nothing of what is left out.
- A list of schedules no longer waits while a lane is attached or detached.
