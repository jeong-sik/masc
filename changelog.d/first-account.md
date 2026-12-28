### Changed

- A new workspace comes with no model account and no order. It used to come with
  Claude Code and Codex, installed or not, so the first screen named what was missing
  of two programs nobody had chosen. The server runs without a model, and the Models
  screen begins with the list of what there is to connect, in the dashboard on the page
  itself and in the terminal as an open window. The first account that is connected
  makes the first order, and every Keeper uses it. An account can also be connected
  before there is an order, as a server of your own has to be. Existing settings files
  stay as they are.
- `masc setup` no longer leaves out accounts that came with the workspace, as none do.
  An install without a terminal that finds several logins in a new workspace connects
  none and prints them; `--provider <service>` chooses.
- An account server declares the clients people may connect in its own `runtime.toml`:
  the shipped file has no provider any more.

### Fixed

- Setup does not mark an official client and an API key that are the same key, so a new
  workspace is not given the same account twice.
