### Fresh state required

- A Keeper chat operation now records the person who wrote a dashboard
  message, so its source schema is `masc.keeper_chat_operation.source.v5`
  (`v6` with connector attachments) and requires a `dashboard_sender` field
  (string or null). An operation an older server queued carries `v3` or `v4`
  and is refused on read. Let each Keeper take the operations its queue holds
  before upgrading. (#PENDING)

### Changed

- A dashboard or AG-UI message an Operator Keeper receives from a signed-in
  person now works for that person: the turn's principal is the person the
  route's gate verified, where it was nobody before. Text that person wrote
  elsewhere then reads as theirs, not as a linked person's. A message sent
  with a service credential still works for nobody. (#PENDING)
