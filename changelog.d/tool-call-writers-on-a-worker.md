### Performance

- When a tool call puts writers on the Keeper's session record, one worker job takes the record's lock, reads the lines and appends. The main domain no longer opens the lock file or decodes the lines for it.
