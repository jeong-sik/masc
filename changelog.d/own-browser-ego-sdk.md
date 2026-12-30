### Changed

- MASC's own browser (`masc-browser`) works a page with the public SDK of ego
  lite in place of Playwright. Playwright listened to the console of every page,
  which a site can notice; the SDK does not. Clicks, waits, locators and events
  are now those of ego lite. On a macOS window a paste borrows the clipboard for
  a moment and puts back what was in it, as ego lite does.
