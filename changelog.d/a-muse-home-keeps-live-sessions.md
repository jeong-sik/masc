### Fixed

- Muse saved every session in a Keeper's private home and removed none. Before a new Muse host of a Keeper starts, the sessions that no stored binding names are removed for good, with the index and views Muse makes from them.

### Upgrade notes

- Each new Muse host removes sessions no stored binding names. This includes an interrupted turn's session after a fresh start replaces its binding. These sessions cannot be restored. If the folder for the session to resume is missing, all sessions and their index stay in place.
