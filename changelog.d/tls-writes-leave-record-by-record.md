### Performance

- A long HTTPS answer is encrypted one TLS record (16 KiB) at a time. The server used to encrypt all that a connection had ready in one run, and nothing else on the main domain ran until it was done. The request body to a model provider is encrypted in the same steps instead of 64 KiB ones. The bound on a stalled HTTPS peer now counts records: a peer that stops reading is still cut after the same time, and one that keeps taking a record within that time is not.
