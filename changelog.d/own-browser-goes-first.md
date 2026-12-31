### Changed

- Where both MASC's own browser (`[browser.live.masc]`) and ego lite are connected, a
  Keeper that names no browser now gets MASC's own, and ego lite while that has no
  connection. It was the other way round. A page that a Keeper has in ego lite stays
  there and is reached by its `clientId` as before. Tabs and sign-ins do not move, so
  sign in with `masc-browser login <url>` to the sites that the Keepers need before
  you install this. Without `[browser.live.masc]` nothing changes.
