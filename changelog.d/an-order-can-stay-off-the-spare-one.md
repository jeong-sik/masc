### Upgrade notes

- Before you go back to 0.96.0 or older, delete every `spare = …` line under `[runtime.orders.<order>]`. Those versions refuse the key, and the server starts without Keepers. Without the line the turns of that order go on to the spare order again. To prevent that, also delete `spare` under `[runtime]`.

### Added

- An order can say `spare = false` in `[runtime.orders.<order>]`. When no account of it answers, a turn of its Keepers does not go on to the spare order: the Keeper waits, or the turn fails. MASC's own jobs, such as the one that picks what a Keeper remembers, still follow their own steps or the default order. The menu of an order on the Models screen and in the terminal turns it on and off, and `masc models connect` takes `{"change":"set_takes_spare","order":"<order>","takes_spare":false}`.
