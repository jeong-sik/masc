### Upgrade notes

- On macOS, if the workspace was registered under `/System/Volumes/Data/`, stop the server and run `masc auth recover --base-path PATH` once to register the shorter path. This keeps the accounts. Keepers get new official client folders and microVM work volumes for the new path. The old ones remain on disk.
- When an Admin takes the Admin role away again from somebody whom a restored log knows as a Member, an earlier build cannot read that record and does not start.

### Added

- `masc auth status` says why the accounts of a workspace keep its server from starting, as after a move, a copy or a restore, and prints the next command. It changes nothing and also answers while the server runs.
- `masc auth recover` makes the account store of a workspace agree with its log again. When the log lost changes that the store knows of, it asks for `--accept-head HASH`, and whoever was stopped in the lost part stays blocked until you stop them again.
- `masc auth forget` lets a new workspace begin at a path whose `.masc` was deleted.
