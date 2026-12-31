### Fixed

- `waitForQuiet` in a browser workflow comes to its end on a page that uses web
  workers. It took the script of a worker for one that was still loading, and
  waited until its time ran out.
- In MASC's own browser (`masc-browser`) `:has-text("…")` and `:text-is("…")`
  can stand anywhere in a CSS selector, as in `tr:has-text("Kim") button`, more
  than once and in a list. They were taken at the end only.

### Changed

- Keepers are told to use `waitForQuiet` before they read a page too, and not
  only before a screenshot.

### Upgrade notes

- Settle the tool approvals that wait for Codex and ACP Keepers that are given
  `masc_browser_interact` before the upgrade. Its description changed, and a
  conversation that waits for an approval cannot be resumed after that.
