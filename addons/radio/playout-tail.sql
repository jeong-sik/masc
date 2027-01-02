-- For channel ?1 prefer the last actual start, even when the wall clock
-- moved back. Only an absent tail uses the legacy time and admission order.
-- Keep the recorded id separate. Only that row has trusted carry-over time.
playout_tail AS (
    SELECT recorded, COALESCE(recorded, (
        SELECT id FROM segments WHERE channel = ?1 AND started_at IS NOT NULL
        ORDER BY started_at DESC, rowid DESC LIMIT 1
    )) AS id
    FROM (SELECT (
        SELECT json_extract(value, '$[0]') FROM meta WHERE key = 'playout_tail:' || ?1
    ) AS recorded)
)
