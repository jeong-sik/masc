### Upgrade notes

- `POST /api/v1/auth/pats` needs a name. The body is `{"name": "…", "scope": {…}, "expires_at_ms": …}` with the members in this order, and a body without a name is a 400. Tokens that were issued before go on working and have no name.
- Install the server before you run `masc mcp-config` of this build. An older server refuses the request for a token with a name.

### Added

- `GET /api/v1/auth/sessions` lists where you are signed in, with the last use and the program of each sign-in. `DELETE /api/v1/auth/sessions/<session_id>` ends one, and `POST /api/v1/auth/sessions/end-others` ends all but the one you ask from.
- An Admin reads every sign-in, access token, Service credential and Player credential that still works at `GET /api/v1/auth/credentials` and ends any sign-in or token there. `POST /api/v1/auth/members/<user_id>/end-credentials` ends all of one person's at once, and the person stays a member.
- The server records when each of them last worked and from which program, in `<base-path>/.masc/auth/credential-use.json`. The record holds no secret and decides nothing.

### Changed

- The dashboard asks for a name when you make an access token, and `masc mcp-config` names its token `mcp-config <client>`.
