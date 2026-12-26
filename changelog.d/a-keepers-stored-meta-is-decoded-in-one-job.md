### Performance

- Reading a Keeper's stored state no longer checks its fields on the server's main domain. Parsing the file and building the record from it are one job on a worker, and so is the check that a state just written reads back.
