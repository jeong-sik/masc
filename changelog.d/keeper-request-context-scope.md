### Fixed

- A Keeper keeps the last complete usage pair and its timestamp when a
  request has no final output count. A whole turn's output no longer gets
  added to that request or to the context already held by an agent.
- Turn records preserve independently reported counts. Session and turn
  totals no longer claim to be measured requests. The final stop reason
  survives even if the intermediate callback was absent.
- The terminal, Keeper chat and Patchbay recognize both generations of
  client turn totals. Debug charts show a separate weighted average for
  requests and client turns when both occur in one history.
- A negative token count in older records leaves that measurement unavailable.
  A negative cache component invalidates its split. Turn and trace references
  remain readable, with no changes to saved records.
