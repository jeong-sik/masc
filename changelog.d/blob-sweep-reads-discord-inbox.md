### Fixed

- Old tool results are cleaned up again on a server whose Keepers receive
  Discord messages without a mention. The cleanup read the inbox of those
  messages, a SQLite file, as JSON text, failed, and deleted nothing. The inbox
  now reads its own rows for the cleanup, so a result that a waiting message
  names is kept.
- A record that writes the address of a stored result in a wrong form no longer
  stops that cleanup. Keepers write such text as a shortened address, an example
  of the form or an argument of a tool call. A stored result whose digest the
  text holds is kept, and the server log counts the ones that name no stored
  result.
