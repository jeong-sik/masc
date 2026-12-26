### Fixed

- A Keeper whose files are on another machine (SSH or a microVM) can leave a memo in a file. `keeper_ide_annotate` was always refused there with a request for `old_string`, a word the tool does not take.
