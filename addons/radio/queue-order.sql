-- After queue-songs.sql and SELECT of the required columns of s.
-- ?1 is the channel. ?2 is either a JSON array of IDs or NULL for all.
FROM segments s
LEFT JOIN (
    -- When the introduction starts, the requested song keeps its turn
    -- even if the preceding pick is cancelled.
    WITH requests(song, head, announced) AS (
        SELECT t.place, COALESCE(i.rowid, t.place), i.started_at IS NOT NULL
          FROM requested_tracks t
          LEFT JOIN track_intros l ON l.track_segment_id = t.id
          LEFT JOIN segments i ON i.id = l.intro_segment_id
         WHERE t.channel = ?1 AND t.status = 'queued'
           AND t.thread_id IS NULL AND i.thread_id IS NULL
    )
    SELECT r.song, r.head, r.announced, MIN(p.place) AS place
      FROM requests r LEFT JOIN yielding_picks p
        ON p.channel = ?1 AND p.place < r.head
       AND (p.next_thread IS NULL OR r.head < p.next_thread)
     GROUP BY r.song, r.head, r.announced
) m ON s.rowid IN (m.head, m.song)
-- Only an accepted answer ready by the exact question's end can
-- inherit its place. A late answer cannot split the next pair.
LEFT JOIN panel_asks a ON s.is_panel = 1 AND a.reply_segment_id = s.id
    AND a.channel = s.channel AND a.state = 'answered'
LEFT JOIN segments q ON q.id = a.ask_segment_id AND q.channel = s.channel
    AND (q.status IN ('queued', 'playing') OR (q.status = 'finished' AND q.id = COALESCE(
        (SELECT json_extract(value, '$[0]') FROM meta WHERE key = 'playout_tail:' || s.channel),
        (SELECT id FROM segments WHERE channel = ?1 AND started_at IS NOT NULL
         ORDER BY started_at DESC, rowid DESC LIMIT 1)
    )))
    AND (q.ends_at IS NULL OR s.created_at <= q.ends_at)
WHERE s.channel = ?1 AND s.status = 'queued'
  AND (?2 IS NULL OR s.id IN (SELECT value FROM json_each(?2)))
-- Admission order breaks ties, including identical timestamps.
ORDER BY (s.id = (SELECT value FROM meta WHERE key = 'panel_reserve_song:' || ?1)) DESC,
         COALESCE(m.announced, 0) DESC,
         COALESCE(m.place, q.rowid, s.rowid), m.place IS NULL, s.rowid
