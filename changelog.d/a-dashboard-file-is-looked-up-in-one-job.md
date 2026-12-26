### Performance

- Serving a dashboard file, or a GraphQL request that names a stored document, no longer looks for the bundle's folder on the server's main domain. Finding the folder, checking its identity, reading the file and hashing a bound file's bytes are now one job on a system thread.
