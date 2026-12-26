### Performance

- Starting a command named without a folder, such as `ssh` or `git`, no longer searches `PATH` on the server's main domain. The search asks the file system about each folder in turn; it now runs on a system thread.
