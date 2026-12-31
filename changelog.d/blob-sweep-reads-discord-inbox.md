### Fixed

- Old tool results are cleaned up again on a server whose Keepers receive
  Discord messages without a mention. The cleanup read the inbox of those
  messages, a SQLite file, as JSON text, failed, and deleted nothing. The inbox
  now reads its own rows for the cleanup, so a result that a waiting message
  names is kept.
- A chat line or a piece of evidence that starts like the address of a stored
  result and is none, such as a shortened address or an example of the form, no
  longer stops that cleanup. A stored result whose digest the text holds is
  kept.
