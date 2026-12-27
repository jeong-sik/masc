### Fixed

- GraphQL Hive usage reporting backs off on HTTP 429 instead of re-serializing and posting every 60 seconds: it honors response `Retry-After` headers (delta-seconds or IMF-fixdate), applies capped exponential backoff (60s up to 3600s) across consecutive 429s, skips serialization and HTTP POSTs during cooldown ticks, and resets on recovery or token change.
