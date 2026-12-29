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
  that save. Older releases with Slack mention support ignore the metadata
  comment and retain the list and other cables. They do not check generations
  and drop the comment on save. Finish pending replies before downgrading.
