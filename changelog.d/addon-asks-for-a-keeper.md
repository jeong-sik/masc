### Upgrade notes

- An earlier build cannot read the question log of an Add-on that has asked for a
  Keeper. The list of Add-on questions then does not open, or that question is
  missing from it. Before you go back to one, stop the server and move the files
  under `<base-path>/.masc/lane-addons/asks/` that contain `"keeper"` away. Their
  questions and answers go with them.

### Added

- An Add-on can ask a person something on behalf of a Keeper: the `ask` host
  request takes an optional `keeper`. The answer goes to the Add-on as before,
  and the Keeper gets it as a chat message from the person who answered, if the
  server had seen that Keeper call a tool of the Add-on. The question's card says
  before the answer whether the Keeper gets it, and the reply of
  `POST /api/v1/lane-addons/ask-answer` says in `told` whether it did. When it
  did not, the dashboard says why, and the TUI warns you and keeps the reason
  among its incidents.
