### Fixed

- Revoking a Slack invitation now stops the request at its next host tool
  call, even if no Patchbay rule asks for approval. A new invitation cannot
  revive the old request. After waiting for Slack app verification the
  Keeper checks the latest rules and target. A batch of the owner's schedules
  keeps running unselected calls if its Slack delivery address lapses and
  the original owner registration can be verified. Slack schedules made
  before 0.89 lack that record. Cancel and recreate them in the original
  Slack conversation after upgrading. Follow-up calls from delegated or
  background work still require the current Slack registration.
