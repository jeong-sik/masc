### Performance

- A Keeper's raw traces, Item account, received Child snapshots, native tasks, working context, memory facts, memory journal and memory internals are read and written out on a worker, so opening one of them no longer holds the server's main domain while files are parsed.
- The tool call log and the prompt captures write out and read back each row on a worker, before the append that puts it in the file.
