### Upgrade notes

- `whoami` and `masc_whoami` have a new member, `permission_set`. A client that refuses a member it does not know has to take it.

### Added

- An Admin reads in `GET /api/v1/auth/members/<id>/access` also what a person lends and borrows, their model accounts, their Slack accounts and guests, their open invitations and allowlist entries, and their patches. The effects of a runtime are the ones that the person's permission set leaves.
- Everybody who is signed in reads the same about themselves at `GET /api/v1/auth/access`. With `?tool=<name>` the answer also says on whose Keepers the tool works.
- `GET /api/v1/auth/members` says when and through what each person joined, who let them in, and when a sign-in or a token of theirs last worked. `GET /api/v1/auth/whoami` and `masc_whoami` name the permission set that narrows the caller.
