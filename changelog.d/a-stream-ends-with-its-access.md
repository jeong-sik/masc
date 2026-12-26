### Fixed

- A stream closes when the access it was opened with ends. The server log, the fleet, metrics and chat streams, the MCP streams, the account sign-in and the language-server socket ran on after a sign-out, a disable or a revoked token. A stream now ends at its next event, or within 30 seconds when it is quiet, and the language-server socket at its next message.
