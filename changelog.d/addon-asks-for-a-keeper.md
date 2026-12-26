### Added

- An Add-on can ask a person something on behalf of a Keeper: the `ask` host
  request takes an optional `keeper`. The answer goes to the Add-on as before,
  and the Keeper gets it as a chat message from the person who answered, if the
  server had seen that Keeper call a tool of the Add-on. The question's card says
  before the answer whether the Keeper gets it, and the reply of
  `POST /api/v1/lane-addons/ask-answer` says in `told` whether it did.
