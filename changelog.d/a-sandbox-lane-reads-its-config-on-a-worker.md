### Performance

- A sandbox call reads and parses `runtime.toml` and the Keeper's own declaration on a worker. Every SSH command and every connection through the egress proxy used to parse the whole file on the server's main domain. An edit still reaches the next call.
