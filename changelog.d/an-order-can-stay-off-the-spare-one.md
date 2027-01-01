### Added

- An order can say `spare = false` in `[runtime.orders.<order>]`. When no account of it answers, its Keepers do not go on to the spare order: they wait, or the turn fails. The menu of an order on the Models screen and in the terminal turns it on and off, and `masc models connect` takes `{"change":"set_takes_spare","order":"<order>","takes_spare":false}`.
