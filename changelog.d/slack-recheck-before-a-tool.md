### Fixed

- Revoking a Slack invitation now stops the request at its next host tool
  call, even if no Patchbay rule asks for approval. A new invitation cannot
  revive the old request. After waiting for Slack app verification the
  Keeper checks the latest rules and target. A batch of the owner's schedules
  keeps running unselected calls if its Slack delivery address lapses.
