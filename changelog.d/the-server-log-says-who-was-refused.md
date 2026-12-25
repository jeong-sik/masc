### Added

- The server log has a line for each request that was refused because of the session or token it came with, or because that person may not do it. The line has the path, the reason and the id of the session or token, never the secret. A sign-in that did not finish at GitHub or Google leaves one with the reason.
