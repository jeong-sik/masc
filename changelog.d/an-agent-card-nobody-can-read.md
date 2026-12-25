### Removed

- `/.well-known/agent.json` and `/.well-known/agent-card.json`. The document was not an A2A agent card and needed a login, so no client could discover anything with it. `/health` has the version, the build, the MCP address and the number of sessions.

### Fixed

- The OpenAPI document no longer lists `/api/v1/messages`, which the server has not served since 0.19.
