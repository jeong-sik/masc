### Fixed

- When the dashboard chat or AG-UI refuses a person Keeper's owner before
  queueing a message, the `RUN_ERROR` now says why. It used to be
  `operation_forbidden` ("The operation belongs to another actor."), which
  does not fit the owner, who is the only person the route lets through.
  Three new codes replace it there, and each says the message was not
  accepted:
  - `keeper_no_runtime`: the Keeper has no Runtime yet.
  - `turn_not_allowed`: the owner's access does not allow the turn now.
  - `access_unreadable`: the access record could not be read.
- Sending a chat/stream request id again reads back the operation the store
  already holds, with the person it was admitted with, even if the owner's
  access changed since. It used to be refused when the caller could no
  longer be admitted. (#PENDING)
