### Fixed

- Rack now asks which Slack channels can wake a Keeper when someone
  mentions its owner. A new cable takes no posts until an operator
  chooses channels. The same selection is used when saving the patch.
  Rack identifies selections missing from the app's channel list and
  keeps those IDs until the operator removes them.
- A Keeper card can also connect its tool calls to its own run. The
  call reaches the judge immediately. An enabled tool cable still needs
  a judge, and a required human approval still applies.
