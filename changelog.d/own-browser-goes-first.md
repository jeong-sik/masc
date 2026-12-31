### Changed

- Where both MASC's own browser (`[browser.live.masc]`) and ego lite are connected, a
  Keeper that names no browser now gets MASC's own, and ego lite while that has no
  connection. It was the other way round. Tabs and sign-ins do not move. Before you
  install this, sign in with `masc-browser login <url>` to the sites that the Keepers
  need. Pages that Keepers left open in ego lite stay there: after the restart the
  Keepers begin in MASC's browser and do not find them, so close them yourself.
  Without `[browser.live.masc]` nothing changes.
