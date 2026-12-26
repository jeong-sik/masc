### Fixed

- A stream closes when the access it was opened with ends. The server log, the fleet, metrics and chat streams, the MCP streams, the account sign-in and the language-server socket ran on after a sign-out, a disable or a revoked token. Each now ends at its next event or message, or within 30 seconds when it is quiet.
