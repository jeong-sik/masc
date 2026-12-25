### Changed

- Fourteen settings are read from `runtime.toml` only. An environment variable no longer wins over the value a settings screen saved.

### Upgrade notes

- These environment variables are no longer read. Move the value to the `runtime.toml` key; a server started with one of them exported names it in its log. `MASC_KEEPER_HEARTBEAT_INTERVAL_SEC` → `heartbeat.interval_sec`, `MASC_KEEPER_BODY_TIMEOUT_SEC` → `heartbeat.body_timeout_sec`, `MASC_TLS_CERT_FILE` → `transport.tls_cert_file`, `MASC_TLS_KEY_FILE` → `transport.tls_key_file`, `MASC_RATE_LIMIT` → `transport.rate_limit_per_sec`, `MASC_RATE_BURST` → `transport.rate_burst`, `MASC_AGENT_RATE_LIMIT` → `transport.agent_rate_limit_per_sec`, `MASC_AGENT_RATE_BURST` → `transport.agent_rate_burst`, `MASC_SSE_CONNECT_MAX_IN_WINDOW` → `transport.sse_connect_max_in_window`, `MASC_SSE_RECONNECT_MIN_INTERVAL_S` → `transport.sse_reconnect_min_interval_s`, `MASC_SSE_CONNECT_WINDOW_S` → `transport.sse_connect_window_s`, `MASC_TCP_LISTEN_BACKLOG` → `transport.tcp_listen_backlog`, `MASC_CHANNEL_GATE_MAX_CONTENT_LENGTH` → `transport.channel_gate_max_content_bytes`, `MASC_BOARD_FLUSHER_INBOX_CAPACITY` → `board.flusher_inbox_capacity`. Move `MASC_TLS_CERT_FILE` and `MASC_TLS_KEY_FILE` before the first start: without the two keys the HTTPS port serves the certificate masc made itself.
