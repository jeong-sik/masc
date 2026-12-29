### Performance

- The Board no longer keeps a copy of its posts and comments files in memory, and a new comment no
  longer reads both files from start to end. It tells a file changed by another program by its
  identity, size and modification time.
