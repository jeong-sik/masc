### Fixed

- A Keeper keeps the last complete usage pair and its timestamp when a
  request has no final output count. A whole turn's output no longer gets
  added to that request or to the context already held by an agent.
- Turn records preserve independently reported counts. Session and turn
  totals no longer claim to be measured requests. The final stop reason
  survives even if the intermediate callback was absent.
