### Fixed

- A shared-memory briefing that is being written no longer starts over when a
  claim it has not read yet disappears; when that was the last one to read, the
  text is published as it is. A pass that has to start over goes on from the
  last published briefing when that still holds.
- The shared-memory briefing now reads its parts one after another, so claims
  that change meanwhile no longer make it start over before it is published.
- A long backlog of memory classification no longer holds the shared-memory
  briefing back; the two take turns until the briefing is published.
