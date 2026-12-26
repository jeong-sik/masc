### Performance

- Most dashboard reads no longer have their answers put together on the server's main domain. A worker does it for the waiting approvals, the verification lists, the Board, the activity feeds, the Wiki, the logs, the lane runs, the Candle ledger, the tool and runtime metrics, the accounts, and the records and the memory of a Keeper. The list of runtime alerts is read on a worker too.
