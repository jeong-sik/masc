### Fixed

- The server no longer keeps a stack frame for every HTTP connection it has
  ever accepted.
- A repository whose sync was cut short, for example because the server was
  killed during a fetch, is synced again at the next automatic sync instead of
  staying "cloning" until someone presses Sync.
- The shared MSX game runs at one speed however many people have the Play page
  open. Before, each open page made it run faster.
- A deploy preflight scan that cannot write its result now says which file it
  could not write and why.
- When the server cannot publish a change notice, its log now names the notice
  and the kind of error.
