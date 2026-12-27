### Upgrade notes

- An access token that `masc mcp-config` makes ends after 90 days. Pass `--no-expiry` for one that does not end, or `--expiring` or `--expiry-hours N` for another time. Tokens that you made before keep their end.
- `masc login` no longer makes a new session while the saved one works. If you ran it once a day to renew the session, run it before each use instead.

### Added

- `masc auth pat list` shows the access tokens of the local operator with their end and last use, and `masc auth pat revoke PAT_ID` ends one. Both work with the server running and without it.
- `masc mcp-config --name NAME` names the token. The command says when earlier tokens of the same name are still open, and `--replace` ends them once the new one is saved.

### Changed

- `masc login`, setup and the terminal screen keep the saved session of the local operator while it works. Each run used to leave one more session behind, and two terminals on one workspace kept replacing each other's.
