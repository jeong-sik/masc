### Upgrade notes

- An administrator can no longer save a file into the folder of another person's Keeper with `POST /api/v1/workspace/file`. The answer is 403 with the code `workspace_file_save_refused`. Reading it is as before.
- Nobody saves into the folder of a Keeper that is not registered. `masc auth register-operator-keepers` registers the operator's.
- A repository registered inside `.masc`, the server's own folder, takes no save either. The checkouts in `.masc/repos` do, as before.
- The records of deleted Keepers open only to a signed-in administrator. A member and an access token get 403.
- An access token sees a Keeper in `GET /api/v1/gate/keeper-shims` only with `manage_own_keeper` in its scope. The operator's Keepers also need an administrator's token whose scope names `manage_operator_keeper`, and a scope of `all` effects does not name it. A Keeper the token may not see is missing from the list, and no error says so.
- GraphQL answers null for `PresetInstruction.text` when the caller may not read the Keeper, and for everybody when the Keeper is not registered. If a client of yours reads this field, let it take null.

### Changed

- A saved preset shows the instructions of a Keeper only to those who may read the Keeper. The others see its name and the size of the text. With `[keeper_readers] operator_keepers = "everyone"`, every member still reads those of the operator's Keepers.
- `GET /api/v1/gate/keeper-shims` lists only the Keepers whose sandbox the caller may reach: the operator's for an administrator, and a person's for its owner and a signed-in administrator.
