### Performance

- A Keeper's raw traces, Item account, received Child snapshots, native tasks, working context, memory facts, memory journal and memory internals are read and written out on a worker, so opening one of them no longer holds the server's main domain while files are parsed.
