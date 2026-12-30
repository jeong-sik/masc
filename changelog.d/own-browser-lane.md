### Added

- Keepers can use a Chromium that MASC runs itself. `masc browser-lane-setup
  --mode masc` writes `[browser.live.masc]` and declares its Add-on. It answers
  the same browser tools as ego lite, and is chosen when ego lite has no ready
  connection. Its program, `masc-browser`, is installed beside masc and needs
  Node.js 22.18 or newer and Google Chrome or Chromium. It has sign-ins of its
  own (`masc-browser login <url>`).

### Changed

- A browser answer names its `browser` beside `clientId`, and so does the answer
  of `open_space`.
- A browser installation that cannot be read holds back the commands of its own
  browser only.
- `masc browser-lane-setup` without a mode prints the table of every browser
  source.

### Upgrade notes

- Settle the tool approvals that wait for Codex and ACP Keepers that are given
  `masc_browser_act` or `masc_browser_tabs` before the upgrade. Their
  descriptions changed, and a conversation that waits for an approval cannot be
  resumed after that.
