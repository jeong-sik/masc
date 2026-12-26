### Performance

- Reading the list of registered repositories no longer opens its file on the server's main domain. Every file tool call of a Keeper reads the list once to name the repository the file belongs to; looking for the file and reading it is now one job on a system thread.
