### Fixed

- Saving Lane subscriptions now prevents a stale scan from scheduling a disabled wake. A reader with an inconsistent cursor leaves other outputs visible to the Keeper. The dashboard reports a published change whose directory sync failed and the server preserves the old cursors until a durable save.
