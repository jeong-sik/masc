### Upgrade notes

- `Query.keepers`, a Keeper through `node(id:)` and every edge to a Keeper ask for `CanReadState` and no longer for `CanBroadcast`. An access token with `use_tool` and without `read_state` does not list the Keepers any more.
- An access token reads the words of an Operator Keeper's fault only when its scope names `manage_operator_keeper`. Staged operator actions are listed for an administrator's session alone.

### Changed

- A person whose permission set leaves only reading can read the Keeper list of the dashboard.
- The row of a decided approval says that it was approved or rejected. The reason that a person wrote stays in the approval's own record.

### Fixed

- The Keeper list, `masc_keeper_status` and the operator's snapshot and digest quote a failed turn, a tool or a provider only to who may read that Keeper. Everybody else gets the kind of fault, how often it came back and who has to act. The words used to go to everyone who may read the workspace. The reason why the server did not start a Keeper follows the same rule.
- `masc_operator_snapshot` gives a staged operator action, with the token that runs it, to an administrator only, and `masc_operator_digest` counts it for an administrator only.
- `masc_keeper_audit` gives the paths of the computer and the settings of a Keeper only to who may use its sandbox, and names in `withheld` what it left out.
