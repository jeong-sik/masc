### Fixed

- A scheduled Add-on action waits when its schedule cannot be read. After a successful
  schedule tick the worker checks the original ledger again before starting it. A
  cancellation or change that took effect while the worker was busy still applies.
