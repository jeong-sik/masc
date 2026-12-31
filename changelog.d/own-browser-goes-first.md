### Changed

- Where both MASC's own browser (`[browser.live.masc]`) and ego lite are connected, a
  Keeper that names no browser now gets MASC's own, and ego lite while that has no
  connection. It was the other way round. Tabs and sign-ins do not move.
  A Space opened with a `profile` other than `Default` still opens in ego lite, which
  has those sign-ins. A Keeper that finds a sign-in missing in MASC's browser asks you
  to add it there. For work that needs the `Default` sign-ins of ego lite, declare a
  Space there in `[browser.live.ego.space]`: a new Space with `Default` opens in MASC's browser.
  Without `[browser.live.masc]` nothing changes.

### Upgrade notes

- If `[browser.live.masc]` and ego lite are both connected, sign MASC's own browser
  in to the sites that the Keepers need before you install this version. Stop the
  server, so that no Keeper starts the browser again, and run
  `masc-browser quit && masc-browser login <url>`. When you have signed in, quit
  that browser, and install after the `login` command has ended. On macOS it can
  keep running when only its window is closed. Pages that Keepers left open in
  ego lite stay there: after the restart the Keepers begin in MASC's browser and
  do not find them, so close them yourself.
