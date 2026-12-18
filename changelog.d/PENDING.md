### Fixed

- A person Keeper's owner can talk to it from the dashboard chat and over
  AG-UI. The routes queued such a message without the caller a person
  Keeper's turn needs, so the turn was refused (`invocation_not_allowed`)
  when it opened. The routes now admit the signed-in person as that Keeper's
  caller before anything is queued, with the scope of the PAT they came
  with, and the turn works for its owner. A person who is not the owner, or
  an owner who may not run the Keeper now, is refused at submit with
  `operation_forbidden`. The message's chat row names the owner as its
  writer. (#PENDING)
