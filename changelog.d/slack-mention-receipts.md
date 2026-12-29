### Fixed

- Slack can retry direct mentions when the Keeper cannot read its Patchbay
  policy. Reordering members, channels or writers keeps pending replies valid.
  Restoring a revoked list through Patchbay no longer revives old requests.

### Performance

- The Slack guest card reads both cables and approval rules from one directory
  scan. Turn admission and reply delivery still check current permissions.

### Upgrade notes

- Patchbay stores a generation with each Slack mention list. A list with no
  identity starts a new grant on save or first matching ingress. Rechecks
  cannot issue a grant. Older releases with Slack mention support ignore the
  metadata comment and retain the list and other cables. They drop the comment
  on save. Finish pending replies before both downgrade and re-upgrade.
