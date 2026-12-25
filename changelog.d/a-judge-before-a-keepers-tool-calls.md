### Upgrade notes

- Before going back to an older version, turn off each patch that has a tool cable. An older server
  does not know its jacks and closes the connector cables of every Keeper while such a patch is on.
- Once a tool cable has left a call to a person, an older server cannot read the approval store.
  Before going back, answer those approvals, restart this version after the turns that took the
  answers have ended, and wait until `cable_handover` is in neither `.masc/gate/pending.json` nor
  `.masc/gate/pending.log.jsonl`. An answered approval leaves the store when a server starts. Its
  old lines leave the two files as new approvals come, or at once when no approval is left.

### Added

- An operator can put a judge before a Keeper's tool calls with a patch: a cable from
  `keeper:<name>.out.tool_input` to `keeper:<name>.in.tool_run` whose `judge` names one of the
  patch's `[[judges]]`. The judge is a model call with instructions of its own and is no Keeper. It
  lets the call run, stops it with a reason, or leaves it to a person, whatever the Gate mode is. A
  call that a person already approved, or that an Always rule or the Keeper's always-allow covers,
  runs without it, and a call without a verdict does not run.
- A judge has an `id`, the `instructions` that the model reads and the model `order` it asks, which
  is the default order when the line is missing. A save that leaves out stored judges is refused;
  `judges = []` before `[patch]` removes them all.
- While a tool cable is on, the Keeper's turns start without the MCP servers that its client reaches
  directly, and full built-in tools are lowered to read. An enabled patch cannot name a Keeper that
  does not exist there.
