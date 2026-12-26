### Performance

- Reading a long message from an add-on worker, a model client or the browser worker holds the server's main domain for less time. The end of the line was looked for one byte at a time in OCaml; masc now looks with `memchr`. A message of an add-on worker is also copied out of the read buffer on the thread that parses it.
