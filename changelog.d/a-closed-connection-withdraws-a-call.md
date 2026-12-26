### Fixed

- The result of a tool call no longer gets lost when the client stops waiting for it. Vibe closes
  its connection after 60 seconds and says nothing. The answer then went to a client that was gone,
  and the server took it for received. Now the Keeper reads that result in its next turn.
- A turn can end while a tool call still runs: the server restarts, or a person stops the turn. A
  Keeper on an official client now reads in its next turn which call that was. If the tool had
  started, its effect is unknown; if not, the call did not run. Before, that turn got the results
  of the other calls and nothing about this one.
