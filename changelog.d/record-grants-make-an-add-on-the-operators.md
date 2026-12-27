### Upgrade notes

- An Admin's access token needs `manage_operator_keeper` to list the schedules of a Lane Add-on that only the operator uses.
- A Keeper no longer sees or cancels a schedule that it made for a Lane Add-on that only the operator uses. Such a schedule no longer runs, so have an administrator cancel it.

### Changed

- An Add-on installation whose declaration holds `[[binding.records]]` is read by the operator alone: its rows, its state, its questions and its declaration. Records saved before this change follow the same rule. A Keeper can no longer read the operator quiz or send it an action, and a schedule that a Keeper made for it is refused at each occurrence. Make that schedule again as the operator.

### Fixed

- Only readers of a Lane Add-on can see its schedules. Depending on the installation, that means everyone, the readers of its Keeper, or an administrator. Cancelling a schedule or adding a note requires permission to act on the Add-on. Previously any member could read and annotate an operator-only schedule.
- The lists of Add-on questions (`GET /api/v1/lane-addons/asks`, `Query.laneAddonAsks`) hold only the questions of installations the caller may read. They used to show every question to every member.
- A package preview shows a member the installed packages and the workspace files that the file route serves. It used to open any file of the workspace, also under `.masc`.
