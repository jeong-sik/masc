### Fixed

- When you close MASC's own browser, or end it with `masc-browser quit`, MASC starts it again at the next command and goes on. A connection that was open at that moment used to answer "the browser has ended" to every command until MASC was restarted.
