### Fixed

- The dashboard activity log shows denied, timed-out and failed tool approvals
  as WARN. They used to look the same as approved ones.
- Board posts by people and Keepers are no longer hidden from the default list
  and the notification feed because of their title or metadata. Only posts
  that MASC writes itself are left out.
- MCP clients that subscribe to the task list are told when several tasks are
  added in one call. They used to hear only about tasks added one at a time.
- When MASC cannot read the record that says which Keeper holds a temporary
  attachment, it now answers that the attachment cannot be read. It used to
  say that the file belonged to another Keeper.
- Dropping a schedule card on a patch now says that the schedules could not be
  read when that is the reason. The dashboard used to say that there was no
  schedule to choose.
- When a Discord mention is refused because the Keeper cannot be verified, the
  server log now names the channel, the Keeper and the reason, and the message
  is counted as an error. It used to disappear without a trace.
- The memory journal page now shows a read error when a Keeper's memory
  snapshot cannot be read. It used to count the remaining facts up from zero.
- When the quiz log cannot be read, a refused quiz action no longer empties
  the quiz lane. The quizzes shown before stay in place.
