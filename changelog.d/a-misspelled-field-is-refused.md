### Upgrade notes

- Nine HTTP routes now hold a request to the check that a call over MCP passes:
  `masc_board_post`, `masc_board_comment`, `masc_board_vote`,
  `masc_board_comment_vote`, `masc_goal_transition` and `masc_schedule_cancel`
  under `/api/v1/tools/`, `/api/v1/keepers/<name>/clear`,
  `/api/v1/operator/action` and `/api/v1/operator/confirm`. They answer 400 for
  a field the tool does not have, for a value of another type, and for a word
  that is not spelled as the tool lists it, capital letters and spaces included.
  Take such fields out of your scripts. `actor` is one, and so is an optional
  field sent as `null`. The dashboard and `masc-tui` send none.
- An operator action has to fit before it is staged. `broadcast` and
  `keeper_message` take `message`; `task_inject` takes `title` and may take
  `priority` (1 to 5) and `description`; `keeper_probe` and `keeper_recover`
  take nothing. `payload` has to be there, so send `{}` for the last two. A
  `target_id` on `broadcast` or `task_inject` is refused.
- Confirm or deny the operator actions that wait before you update. One whose
  payload does not fit can only be denied afterwards.
- A number in a query string that does not read, such as `limit=1O0` or an empty
  `limit=`, is answered with 400, and in the address of an MCP resource with
  `invalid params`. It was taken for one that was not sent. A number is decimal
  digits, with a minus in front if you want one: `0x10`, `1_000`, `+5` and a
  number too large for the server are refused too.
- Unbinding a Telegram chat answers 404 when the chat is not bound (200 or 500
  before) and 409 when it belongs to another Keeper by now (500 before). For
  every connector, a bind or unbind that is refused for what the request says
  answers 400 (500 before).
- In `recommended_actions` of `/api/v1/keepers/<name>/composite`, the
  `suggested_payload` and the payload of `preview` are empty, which is what the
  two recommended actions take. What was observed stands in the same answer as
  `phase`, `turn_phase`, `execution` and `runtime_attention`.

### Fixed

- An operator confirmation sent over HTTP with a misspelled `decision` no longer
  runs the action. It was read as no decision, and no decision confirms.
- Clearing a Keeper's conversation over HTTP with a misspelled
  `preserve_system_prompt` no longer removes the system messages too.
- A Board post sent over HTTP with a misspelled `visibility` is no longer stored
  for every member to read.
- A schedule cancel or a Goal transition sent over HTTP with a misspelled
  precondition no longer runs without it.
- An operator Task with a priority such as `high` is refused at once. The preview
  showed `high`, and the Task was made with priority 2. An operator broadcast
  with a misspelled `message` is refused at once too. It failed only when it was
  confirmed, and the confirmation was gone.
- MASC's own tools read a whole number written as `5.0` as 5. Most took it for a
  field that was left out: a daily schedule at second `30.0` was stored for
  second 0, and a wiki update was told that it had sent no revision.
- When an official client offers an unsupported `params.protocolVersion` in the
  `initialize` body, MASC replies with a supported revision. An unsupported
  `MCP-Protocol-Version` HTTP header still receives 400. After initialization,
  send the agreed revision in that header.
- The log page refuses a cursor that does not read. It gave the newest page, over
  and over, to a script that reads backwards.
- Unbinding a Telegram chat that is not bound no longer adds an audit row without
  a Keeper.

### Changed

- The preview of an operator action shows what will run, with the priority and
  the description that were left out filled in.
- A whole number too large for the server is refused in every integer field of
  MASC's own tools. In a field without a limit of its own it was taken for one
  that was left out.
- `/api/v1/git/log` gives one commit for a `limit` of 0 or less. It gave 50.
