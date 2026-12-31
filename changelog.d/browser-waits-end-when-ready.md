### Removed

- The step `waitForTimeout` of a browser workflow (`masc_browser_interact`,
  `BrowserInteract`). It slept all of its time, however soon the page was ready.
  `waitForQuiet` goes on as soon as the page is still. For what a page does on a
  timer, `waitForSelector` and `waitForFunction` wait for its result. The steps
  of `mac-apps` keep theirs.

### Upgrade notes

- Settle the tool approvals that wait for Codex and ACP Keepers that are given
  `masc_browser_interact` before the upgrade. Its description changed, and a
  conversation that waits for an approval cannot be resumed after that.
- A workflow that names `waitForTimeout` is refused as a whole, before its first
  step runs. Take the name out of the instructions of your Keepers.
