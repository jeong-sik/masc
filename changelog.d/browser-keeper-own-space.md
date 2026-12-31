### Changed

- A Keeper's browser call that names no connection (`BrowserTabs {}`, `open_tab`, or reading the active tab) now goes to the task space named after the Keeper, and opens it first when it is not open. It used to be refused as `ambiguous_browsers` when several spaces were connected. Naming a `clientId` works as before. Each open space keeps a worker process and a browser script process, about 70 to 120 MB together.
- A browser call no longer fails because another Keeper's space is opening or closing. A call refused for that is sent again once those spaces have settled, after a wait of up to 20 seconds. Going to the Keeper's own space first waits for the spaces of the same browser only, and fails after 60 seconds.

### Removed

- `masc_browser_session` (`BrowserSession`), which bound a space to a Goal. A `.masc/browser_goal_spaces.json` left from it is not read and can be deleted.

### Upgrade notes

- Remove `BrowserSession` from any Keeper's `tools.deny` and `tools.allow` before upgrading; a profile that names a tool that does not exist does not load.
- Resolve pending approvals of Codex and ACP Keepers that use browser tools before upgrading: the browser tool definitions changed, so their waiting conversations start over.
- The space opens in the Profile that your `[browser.live.<source>.space]` or browser Add-on declaration names. Where no single Profile is declared (a space declared by its number, or spaces in several Profiles), a Keeper must open its space once with `open_space` and a `profile`.
