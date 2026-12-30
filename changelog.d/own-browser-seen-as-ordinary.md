### Changed

- The browser that MASC runs itself no longer tells sites that a program drives
  it (`navigator.webdriver` is `false`), as ego lite does not. On a machine
  without a screen its user agent still says `HeadlessChrome`.
