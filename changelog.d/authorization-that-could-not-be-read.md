### Fixed

- When the authorization records cannot be trusted, a tool call that names a
  Keeper is still refused, and the refusal now gives that reason instead of
  saying the caller is not authorized.
- When the authorization records cannot be trusted, a Keeper that answers a
  webhook is told that reason instead of that it has no such delivery, and a
  sender to a personal webhook gets 503 instead of 404.
- When a scheduled wake that came back to a Keeper is held because the receipt
  of its transfer cannot be read, the log, a refused cancel and the store
  check now name that file instead of reporting conflicting queue records.
