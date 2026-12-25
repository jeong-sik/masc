### Upgrade notes

- An access token of an Admin whose scope covers every Keeper gets a 404 for the files of an Operator Keeper unless it also names `manage_operator_keeper`. A Keeper that the account records do not know is a name nobody has on these reads. `masc auth register-operator-keepers` records the Keepers that were there before the accounts.

### Fixed

- A Keeper's working files, history and diffs open only to its owner and to an Admin session. The `/api/v1/workspace/*` and `/api/v1/git/*` reads took `?keeper=` from any signed-in caller. Anyone else now gets the 404 of a name no Keeper has. An access token needs `manage_own_keeper` for them.
