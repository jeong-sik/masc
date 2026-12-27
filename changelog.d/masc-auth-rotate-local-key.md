### Added

- `masc auth rotate-local-key` replaces `local-operator.key`, signs this computer in with the new key and ends every other sign-in of the local operator. It also writes a key that was deleted. It needs the running server.

### Fixed

- A link that `masc dashboard` made with the old key stops working when the key is replaced.
