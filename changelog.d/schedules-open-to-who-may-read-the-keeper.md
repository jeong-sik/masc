### Upgrade notes

- An access token of an Admin does not list the schedules and the waiting messages of Operator Keepers unless its scope names `manage_operator_keeper`.

### Fixed

- `masc_schedule_list`, `Query.scheduledAutomation` and `masc_keeper_waiting_inventory` leave out the Keepers that the caller may not read. The words of a schedule are said to a Keeper, so they are as private as its chats. Pages and counts say nothing of the rows that are left out, and only an administrator sees what waits for an operator to confirm.
