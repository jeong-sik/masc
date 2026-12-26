### Fixed

- The Board post you have open stays open when the list is read again without
  it, and so does the reply you are typing.
- A failed re-read of your personal Keepers keeps the last list, the open chat
  and the message being typed, and says above the list that the refresh failed.
- A Task you opened stays open when it leaves the list, and is looked up in
  the backlog and the archive. After a deletion the detail shows the deletion
  record instead of the next Task.
- The raw data viewer keeps your search text, the view you picked and what you
  folded when the data is read again. Opening another item starts afresh, with
  secret values hidden again.
- The record of an internal job shows its model calls and tokens again when
  the job passed a Claude or Codex slot held until a stated time.
- When a schedule waits because its Keeper is shutting down, the dashboard and
  the terminal UI say so in words instead of showing target_intake_fenced.
- When the folder of Keeper Slack apps cannot be read, the Keeper list and the
  messenger card say so and why, instead of looking as if no messenger were
  connected.
