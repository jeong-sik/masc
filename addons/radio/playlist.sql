-- ?1 channel, ?2 catalogue segment kind, ?3 exclusive music-time cursor,
-- ?4 page size, ?5 current time. Bound each indexed stream before merging.
-- Look up the full segments and credits only for the resulting page.
WITH catalogue AS (
    SELECT s.rowid AS insertion, s.track_id, NULL AS music_at, s.started_at AS song_start
      FROM segments s
     WHERE s.channel = ?1 AND s.kind = ?2 AND s.started_at < ?3
     ORDER BY s.started_at DESC, s.track_id, s.rowid LIMIT ?4
), originals AS (
    SELECT s.rowid AS insertion, s.track_id, i.music_at, i.music_at AS song_start
      FROM interludes i CROSS JOIN segments s ON s.id = i.segment_id
     WHERE i.music_at <= ?5 AND i.music_at < ?3 AND i.music_at < s.ends_at
       AND s.channel = ?1 AND s.started_at IS NOT NULL
     ORDER BY i.music_at DESC, s.track_id, s.rowid LIMIT ?4
), songs AS (
    SELECT * FROM catalogue UNION ALL SELECT * FROM originals
), ranked AS (
    SELECT insertion, music_at,
           row_number() OVER (ORDER BY song_start DESC, track_id, insertion) AS position
      FROM songs
), played AS (
    SELECT insertion, music_at, position FROM ranked WHERE position <= ?4
)
