### Changed

- In the terminal, a step of an order that can call several accounts names the account that answers now, beside the dots of the others.
- The menu of an order opens on its context limit instead of on moving every Keeper to it.

### Fixed

- The terminal waits up to 30 seconds for the server to save a change on the Models screen, as it does for other settings. It gave up after 12 seconds, and a change saved after that could not be undone with `u`. While it looks up whether a change was saved it says so without the address of the request.
- While a change is being saved, `u` is labelled with what it does then: it takes that change back.
