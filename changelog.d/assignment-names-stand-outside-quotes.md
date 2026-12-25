### Fixed

- A word in front of a command is read as an assignment only when its name and its `=` stand outside quotes, as the shell reads it. `A="two words" cmd` still sets `A`; `"A=1" cmd` names a program called `A=1`.
