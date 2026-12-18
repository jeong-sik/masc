### Fresh state required

- A Keeper chat operation now records the person who wrote a dashboard
  message, so its source schema is `masc.keeper_chat_operation.source.v5`
  (`v6` with connector attachments) and requires a `dashboard_sender` field
  (string or null). A source an older server wrote carries `v3` or `v4` and
  is refused on read: a queued operation, and the copy a Slack or Discord
  fork keeps to deliver its reply. Before upgrading, let each Keeper take the
  operations its queue holds and let every open fork deliver its reply.
  (#PENDING)

### Changed

- A dashboard or AG-UI message an Operator Keeper receives from a signed-in
  person now works for that person: the turn's principal is the person the
  route's gate verified, where it was nobody before. Text that person wrote
  elsewhere then reads as theirs, not as a linked person's. The person is
  judged again when the turn opens, so one disabled while the message waited
  works for nobody, and so does a message sent with a service credential.
  (#PENDING)
