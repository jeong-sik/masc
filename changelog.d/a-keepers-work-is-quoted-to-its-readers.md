### Upgrade notes

- Two GraphQL fields can be null now: `sentence` and `artifacts` of a Patchbay check run. The `reason` of a Candle gift is null for a reader of neither the giver nor the receiver.

### Fixed

- `Query.candleLedger` and the check runs of `Query.patchbay` quote what a Keeper did only to who may read that Keeper. Names, results, amounts and times stay for everybody.
