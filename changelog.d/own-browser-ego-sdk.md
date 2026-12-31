### Upgrade notes

- If you use `masc-browser` from v0.96.0, stop the MASC server, run
  `masc-browser quit`, and then install. While the server runs, a Keeper's next
  browser command starts the old browser again. The new program cannot end a
  browser that v0.96.0 started, and it does not read the task spaces that one
  saved. Sign-ins stay.

### Changed

- MASC's own browser (`masc-browser`) works a page with the public SDK of ego
  lite in place of Playwright. Playwright listened to the console of every page,
  which a site can notice; the SDK does not. Clicks, waits, locators and events
  are now those of ego lite. In a window a paste goes through the clipboard. On
  macOS what was in yours is put back afterwards, as ego lite does. On Linux the
  pasted content stays in the clipboard of that screen.
