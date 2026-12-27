### Upgrade notes

- Four GraphQL fields can be null now: `inputJson` and `outputExcerpt` of a verification run's tool call, and `sentence` and `artifacts` of a Patchbay check run. The `reason` of a Candle gift is null for a reader of neither the giver nor the receiver.

### Fixed

- `Query.verificationRuns`, `Query.candleLedger` and the check runs of `Query.patchbay` quote what a Keeper did only to who may read that Keeper. Names, results, amounts and times stay for everybody.
