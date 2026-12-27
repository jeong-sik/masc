### Upgrade notes

- Once an Admin who did not register the Keeper's Slack app has ended one of its guests, a server of 0.92.0 or older refuses `<base>/.masc/auth/authz.jsonl` and does not start.

### Added

- `GET /api/v1/auth/credentials` lists the Slack guests in `slack_guests`: for an Operator Keeper who let each guest in and when, for a person's Keeper how many there are. It holds no Slack id.

### Changed

- Every Admin can end a Slack guest of an Operator Keeper with `DELETE /api/v1/auth/keepers/slack-guests/<grant_id>?keeper=<name>`. Until now only the Admin who registered the Keeper's Slack app could.
