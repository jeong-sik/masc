### Fixed

- Registering a Linear webhook now says when a Keeper's saved Linear login
  could not be read, and why, instead of asking to connect Linear. The same
  place names the server's GitHub token when it is declared and cannot be read.
- When an attached service lists a tool masc cannot use, such as one whose
  schema repeats a key or a name listed twice, the Keeper's log now names the
  tool and the reason instead of leaving it out silently.
- When publishing or reading an artifact fails in storage, the server log now
  names the cause that the answer leaves out.
- The admin route that lists a Keeper's native task problems now reports a
  refused task event as invalid_observation instead of invalid_scope.
