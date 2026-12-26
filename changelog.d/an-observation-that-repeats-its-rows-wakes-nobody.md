### Fixed

- A Keeper subscribed to an add-on output with `wake = true` is woken again only when the rows it subscribed to differ from the ones it last acknowledged. Every new observation used to wake it, so a woken Keeper that called a read tool of the same add-on was woken once more by its own call, as often as it called. An observation that repeats the rows stays unread and can still be read. Rows are compared the way a patch cable compares them, so a change in coverage alone wakes nobody.
