### Fixed

- A Keeper volume that does not exist yet is logged once at INFO as absent and
  shown as `absent` in the sandbox status, instead of being warned about as a
  refused inspection at every start.
- Stopping the server no longer logs a warning per Keeper about Gate
  reconciliation. The Gate reconciliation warnings that remain now name the
  Keeper.
- A librarian pass cancelled by a server stop is logged at INFO instead of as
  a warning or an error.
- Goal reviews whose rows had left the bounded run registry are no longer
  published as deferred again, with a warning per Goal, at every server start.
- The Slack gateway closes its end of a connection as soon as Slack ends it,
  so an ordinary reconnect no longer warns about force-closing a stale
  connection.
- A failed Keeper tool call now leaves one log line, at WARN for a refusal and
  ERROR for a fault, instead of two lines of which one was always ERROR.
- A turn that takes longer than ten minutes no longer logs a warning about a
  timeout, because turns have no length limit.
- A failed Keeper turn is now told by the line that ends its cycle; the
  warnings that repeated its error are gone, and a turn that rests on a stated
  quota no longer warns.
- The two runtime outcome records of a failed model call are now logged at
  INFO, because the client that failed has already warned with the cause.
- The server no longer warns at start about models without a structured-output
  catalog row that no internal job uses.
- Submitting a Task that has no completion contract is now logged at INFO
  instead of as a warning.
- A Telegram or Discord connector that has no bot token is now logged at INFO
  at start instead of as a warning.
- A failed Discord gateway connection is now logged once, with its reason and
  the wait before the next try.
