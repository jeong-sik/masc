### Upgrade notes

- Slack schedules created before 0.89 lack their original registration.
  Their tools cannot run, including the tool that would notify you in
  Slack. Find them in **Work → Schedules**, cancel them and recreate them
  in the original Slack conversation. Editing preserves the old route.

### Fixed

- Revoking a Slack invitation now stops the request at its next host tool
  call, even if no Patchbay rule asks for approval. A new invitation cannot
  revive the old request. After waiting for Slack app verification the
  Keeper checks the latest rules and target. A batch of the owner's schedules
  keeps running unselected calls if its Slack delivery address lapses and
  the original owner registration can be verified. Follow-up calls from
  delegated or background work still require the current Slack registration.
