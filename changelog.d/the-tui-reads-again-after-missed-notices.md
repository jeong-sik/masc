### Fixed

- **The terminal UI reads its screen again after it missed updates.** While an
  editor or the music player had the terminal, the screen took no updates, and
  past 512 of them the oldest were dropped. The screen then said that some were
  skipped and went on showing what it had, so an approval that came in meanwhile
  could stay out of sight until the next one. It now reads again, and what you
  had open stays open where you were.
- **Pulse no longer calls the attention queue out of date after a refresh.**
  Pressing `r` marked the state of the whole fleet as old, and nothing asked for
  it again, so the note stayed until that state next changed.
- **Connecting again no longer moves you on the Board.** It applied the saved
  order again, which dropped an order you had picked with `S` and put you back
  on the first post. The saved order now applies only when it has changed.
- **The media view of an artifact names the revision it shows.** After a step back
  with `<`, it kept the title, number and SHA-256 of the newest revision, and `H`
  copied that hash.
- **The pane of an artifact no longer goes blank past the end of its text.**
  Zooming in near the end, closing the media view there, or a newer and shorter
  revision could leave it empty until you scrolled. It now shows the last rows.
- **A level filter of the log reaches further back.** It picked from the newest
  lines of every level, which on a busy server go back a few minutes, so `ERR` was
  often empty. It now reads the newest lines of its own level. Turning it off
  brings every level back, which a refresh with the filter on had dropped.
