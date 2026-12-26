### Performance

- The Discord bot's presence check reads the binding file once for all Keepers. It used to read and decode the same file again for each Keeper, every 30 seconds.
