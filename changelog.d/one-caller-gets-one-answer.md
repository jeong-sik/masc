### Upgrade notes

- A scheduled Add-on action now runs with what its scheduler may do at that time. On an Add-on that only the operator or only one Keeper uses, the next run is refused with `scheduler_not_allowed` when the scheduler's account is off, when they are no longer an administrator, when the Add-on belongs to somebody else's Keeper, or when the schedule stands under a name that has no account. Have somebody who may use the Add-on make the schedule again with `masc_schedule_lane_act_create`, and cancel the old one: a change keeps the scheduler. `masc_schedule_list` shows them as `scheduled_by`. Schedules on an Add-on that everyone uses run as before.
- Cables of a patch with `operator_authority = true` into an Add-on that only the operator uses now run. Before, such a cable was saved and every event through it was refused. Delete the ones that must not run before you install this version.
- The records of an Add-on that a Keeper in the shared pool uses open to every member, also those kept before this version. Take the Keeper out of the pool before you install this version if they are not for everyone.
- Over MCP, an administrator can no longer read the private World Memory of a Keeper they may not read, such as another person's Keeper that is not shared. Its owner reads it.
- A service credential can no longer read `masc://attachments/{id}`; over HTTP it never could. Use a person's access token.
- A chat request whose attachment `id` is the id of a stored file (`att_…`) uses that file, whatever data comes beside it, and is answered 400 when the store does not hold it. The dashboard and the TUI already send stored files.

### Changed

- Members see the Add-ons that only their own Keepers use, with their records, in the dashboard, GraphQL, Patchbay and the MCP tools. They also see those of every Keeper in the shared pool, and those of the operator's Keepers with `[keeper_readers] operator_keepers = "everyone"`. To keep them to yourself, take the Keeper out of the pool.
- `masc://world-memory/log` leaves out the changes of private facts that its reader may not read, and counts them in `withheld_change_count`.
- When settings are imported, an operator's schedule becomes a schedule of the administrator who imports the file.
- A service that plays the shared DOS machine keeps its turn until it passes it or its credential is revoked. Before, the next caller could take the turn in the middle of a game.

### Fixed

- Only somebody who may read a temporary file can attach it to a post, a comment or a chat message. Before, nobody asked, and attaching it opened the file to every member.
- Over MCP, the private World Memory of a Keeper opens to those who may read that Keeper. Before, every administrator could read it and the Keeper's owner was refused.
- Over MCP, a temporary file opens to the owner of the Keeper that holds it, and to a signed-in administrator when that is an operator's Keeper.
- Over MCP, a person finds the `Direct` posts that address their Keepers, as on the dashboard.
- A schedule for an Add-on action is refused at once when its maker may not ask for that action. Before, it was saved and every run failed.
- While the server cannot read its authorization records, a due Add-on action waits. Before, a schedule with one due time could end without having run.
- A cable of a person's patch can have the Add-on of their own Keeper read again (`in.refresh`).
- An administrator gets no more questions for the operator on their phone from the moment a change ends their access, also while the authorization log does not hold that change yet.
