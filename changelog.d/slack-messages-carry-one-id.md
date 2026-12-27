### Upgrade notes

- An installation older than 0.89.0 that receives Slack messages goes to 0.89.0
  or a later release before this one first, and runs it until its Slack messages
  are answered. Releases before 0.89.0 named a Slack message by its time alone
  and kept no admission with it. This release does not look a message up by that
  name, so one that Slack sends again across a direct upgrade is taken as new, or
  refused when only its observation was kept.
