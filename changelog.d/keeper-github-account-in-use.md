### Upgrade notes

- A Keeper that was logged in to GitHub as more than one account now uses the
  last login for its GitHub tools and for registering webhooks. They kept using
  the first account. `masc keeper-github status --keeper <name>` shows the
  account. Check that it may do that work.

### Changed

- A Keeper whose GitHub login file (`hosts.yml`) holds tokens only for accounts
  that are not in use counts as not logged in, as it does for `gh` in its
  sandbox. Its GitHub tools refuse and say how to log in.

### Fixed

- A Keeper that is logged in to GitHub as another account acts as that account
  everywhere. Its GitHub tools and the automatic webhook registration no longer
  go on as the account it was logged in as first.
- git in a Keeper's sandbox gets the GitHub login when `hosts.yml` was edited by
  hand and has a space after the host name or Windows line ends. `gh` worked with
  such a file and git did not. Quotes and comments in it are read as `gh` reads
  them.
