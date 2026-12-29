### Added

- The connector timeline identifies the bot request that used a Slack
  thread's allowance. It shows delivery outcomes for that exact operation
  on the visible page. An absent receipt leaves delivery unknown.
- Subsequent bot requests in that thread get a private timeline receipt,
  identified by Slack timestamp, and a `bot_thread_reserved` metric. No
  new task, author, content or files are saved. Redeliveries of the
  original event can still resume its operation.
