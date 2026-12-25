### Upgrade notes

- `POST /api/v1/gate/message` is gone. A program of yours that sends messages there gets a 404. Give it an access token of the person who speaks and send with `masc_keeper_msg` over MCP, or with `POST /api/v1/keepers/chat/stream`.

### Removed

- `POST /api/v1/gate/message`. It took the speaker from the body and asked only for the permission to broadcast, so whoever held that permission could give any Keeper a turn under any name. Nothing in MASC calls it: the connectors run inside the server.
