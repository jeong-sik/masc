### Changed

- An Add-on installation whose declaration holds `[[binding.records]]` is read by the operator alone: its rows, its state, its questions and its declaration. Records saved before this change follow the same rule. A Keeper can no longer read the operator quiz or send it an action, and a schedule that a Keeper made for it is refused at each occurrence. Make that schedule again as the operator.

### Fixed

- The lists of Add-on questions (`GET /api/v1/lane-addons/asks`, `Query.laneAddonAsks`) hold only the questions of installations the caller may read. They used to show every question to every member.
- A package preview shows a member the installed packages and the workspace files that the file route serves. It used to open any file of the workspace, also under `.masc`.
