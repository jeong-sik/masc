### Upgrade notes

- An installation older than 0.89.0 that receives Slack messages goes to 0.89.0
  or a later release before this one first, and runs it until its Slack messages
  are answered. Releases before 0.89.0 named a Slack message by its time alone
  and kept no admission with it, and this release does not look a message up by
  that name.
- One case stays after that step. A message first received by a release before
  0.89.0 keeps its old name, answered or not. If Slack did not get the
  acknowledgement and sends that message again to this release, it is taken as a
  new message and may be answered a second time, or it is refused when only its
  observation was kept. masc has no record that tells whether such a message is
  left. Messages first received by 0.89.0 or later are not affected.
