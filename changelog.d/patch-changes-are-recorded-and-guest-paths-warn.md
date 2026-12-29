### Fixed

- Deleting the patch that answers a Keeper's Slack guests now says so before the
  second press. The guests stayed registered, and each of their messages failed
  with nothing on the screen that had warned of it.
- Patch saves and deletions leave an audit row with the account, the patch id
  and the outcome. So does a change that the patch store refuses. A deleted patch
  left no trace before.
