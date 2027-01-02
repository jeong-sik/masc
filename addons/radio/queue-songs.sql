-- Common table expressions for the script desk, request admission and
-- playout. Callers supply their own SELECT and bind the channel there.
WITH script_songs AS (
    SELECT d.script_id, d.voice_segment_id, d.track_segment_id,
           (json_extract(v.copy_json, '$.track_id') IS NOT NULL
            AND json_extract(v.copy_json, '$.request_id') IS NOT NULL) AS requested,
           (json_extract(v.copy_json, '$.track_id') IS NOT NULL
            AND json_extract(v.copy_json, '$.request_id') IS NULL
            AND json_extract(v.copy_json, '$.thread_id') IS NULL
            AND json_extract(v.copy_json, '$.previous_segment_id') IS NULL) AS yields
      FROM radio_scripts d JOIN radio_script_versions v USING (script_id, revision)
), yielding_picks AS (
    -- A queued pair can give way until the next conversation. A live
    -- introduction or a reference to the previous song keeps its place.
    SELECT i.channel, i.rowid AS place, i.id,
           (SELECT MIN(c.rowid) FROM segments c
             WHERE c.channel = i.channel AND c.status = 'queued'
               AND c.thread_id IS NOT NULL AND c.rowid > i.rowid) AS next_thread
      FROM segments i
      JOIN script_songs d ON d.voice_segment_id = i.id
      JOIN segments t ON t.id = d.track_segment_id AND t.channel = i.channel
     WHERE i.status = 'queued' AND t.status = 'queued'
       AND i.thread_id IS NULL AND t.thread_id IS NULL AND d.yields
), requested_tracks AS (
    -- Closing a request does not break its link to the promised recording.
    SELECT s.channel, s.rowid AS place, s.id, s.thread_id, s.status
      FROM segments s
     WHERE s.kind = 'track' AND EXISTS (
         SELECT 1 FROM listener_requests r
          WHERE r.reply_segment_id = s.id AND r.channel = s.channel)
)
