### Upgrade notes

- A Keeper that was logged in to GitHub as more than one account now uses the
  last login for its GitHub tools and for registering webhooks. Until now they
  used the first one. `masc keeper-github status --keeper <name>` shows the
  account under `stored`. Check that this account may do the Keeper's work. The
  GitHub tools of a `remote_ssh` Keeper used the last login already.

### Changed

- A Keeper whose GitHub login file (`hosts.yml`) holds tokens only for accounts
  that are not in use counts as not logged in. Its GitHub tools refuse and say
  how to log in. Until now they acted as one of those accounts.

### Fixed

- A Keeper that was logged in to GitHub again as another account acts as the new
  one everywhere. Its GitHub tools and the automatic webhook registration went on
  as the first account, while `gh` and git in its sandbox used the new one.
- git in a Keeper's sandbox gets the GitHub login when `hosts.yml` was edited by
  hand and the line with the host ends in a space, or the file has Windows line
  ends. `gh` worked with such a file and git did not. Quotes and comments are
  read as `gh` reads them, also when a token is masked in the output of a
  command.
- Connecting GitHub to a Keeper that is not logged in names the command that logs
  in the Keeper. The notice also offered `gh auth login`, which logs in the
  person who runs it.
