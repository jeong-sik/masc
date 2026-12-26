### Fixed

- A subscription to an add-on that seldom changes no longer makes the server read more files at every check. The server remembers which observations it has compared, so a check reads the ones that came since and the acknowledged one. Who is woken, and when, does not change.
