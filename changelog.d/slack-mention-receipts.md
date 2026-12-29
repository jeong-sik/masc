### Fixed

- Slack can retry direct mentions when the Keeper cannot read its Patchbay
  policy. Reordering members, channels or writers keeps pending replies valid.
  Restoring a revoked list through Patchbay no longer revives old requests.

### Performance

- The Slack guest card reads both cables and approval rules from one directory
  scan. Turn admission and reply delivery still check current permissions.

### Upgrade notes

- Patchbay stores a generation with each Slack mention list. The first save
  of an unversioned list starts a new grant. Finish pending replies before
  that save. Remove the list in Patchbay before reverting to a release that
  cannot read this field.
