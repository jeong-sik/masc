### Fixed

- Classify a multi-step Agent Core turn whose earlier provider attempt failed and later attempt succeeded as `Runtime_completed` (`pass` / `healthy`) by checking the terminal attempt instead of failing if any earlier attempt errored.
- Evaluate `Keeper_execution_receipt.operator_disposition` once per receipt commit so unmapped receipts no longer double-log warnings or double-increment `ReceiptUnmappedDisposition` and `ExecutionReceiptFailures`.
