### Changed

- In Auto Judge mode, a command line with a backslash or a `[` outside quotes, a word that begins with `#`, or a redirect spelled like `>&1x`, `12>file` or `02>&1` is no longer answered at once. It runs in the observation box where there is one, and goes to the judge elsewhere, so it takes longer there. The same characters inside quotes, as in `grep '[a-z]' f`, are answered as before.
