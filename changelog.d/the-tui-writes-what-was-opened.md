### Fixed

- Saving a Keeper TOML from `$EDITOR` in the terminal no longer overwrites a
  change made to the file while the editor was open. Nothing is written then,
  and `Ctrl+E` opens the current file with your draft beside it.
- `/play` in the terminal opens a local MP4 that has a picture as a video even
  when the file says so only near its end; it used to play just the sound.
  Attachments use the same check, so a long recording is no longer taken for
  sound.
- When the server cannot confirm that a saved add-on declaration reached the
  disk, the terminal now says so with the reason, as the dashboard does.
- The terminal calls every account by the display name its operator gave it,
  where seven services had fixed names of their own, and shows one Codex login
  as one account.
- The settings preview on a Keeper's config tab lists every changed line, also
  a removed line that starts with `-- `, with the right line numbers.
- Enter in the context drawer opens the Keeper the drawer is for and does
  nothing when there is none; it used to jump to a Keeper named `_default`.
