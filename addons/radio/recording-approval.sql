-- One answer for the station clock and the native recorder. Parameters
-- identify the current script and revision. A submitted round owns the
-- decision even before its question has been sent.
WITH current AS (
  SELECT s.script_id, s.revision, s.author, s.state, s.channel, s.programme,
         v.copy_json, v.submitted_at, v.review_ask_id, v.feedback, v.suggestion,
         v.review_event_id, v.reviewer, v.reviewed_at, v.decision,
         p.round, p.requested_at, p.request_id, p.asked_at, p.outcome, p.settled_at
    FROM radio_scripts s
    JOIN radio_script_versions v USING (script_id, revision)
    LEFT JOIN radio_script_patch_rounds p USING (script_id, revision)
   WHERE s.script_id = ?1 AND s.revision = ?2
   ORDER BY p.round DESC LIMIT 1
)
SELECT CASE
  WHEN state <> 'in_review' OR decision IS NOT 'approve' THEN 'not_approved'
  WHEN review_event_id IS NOT NULL THEN
    CASE WHEN round IS NULL AND reviewed_at IS NOT NULL AND length(trim(review_event_id)) > 0
              AND length(trim(reviewer)) > 0 AND reviewer <> author
              AND reviewer IS NOT json_extract(copy_json, '$.newsroom.author')
         THEN 'invitation' ELSE 'invalid' END
  WHEN round IS NULL OR round <= 0 OR json_type(copy_json, '$.newsroom') IS NOT NULL
       OR json_type(copy_json, '$.panel_reply') IS NOT NULL THEN 'invalid'
  WHEN requested_at IS NOT NULL AND request_id IS NULL AND asked_at IS NULL THEN 'pending'
  WHEN request_id IS NOT (script_id || '-' || revision || '-' || round) THEN 'invalid'
  WHEN asked_at IS NOT NULL AND outcome IS NULL AND settled_at IS NULL THEN 'pending'
  -- The same write records the answer and its application to the copy.
  WHEN outcome = 'approve' AND settled_at = reviewed_at THEN 'patch'
  ELSE 'invalid'
END AS status, review_event_id, request_id, round, asked_at, reviewer,
       script_id, revision, author, channel, programme, copy_json, submitted_at,
       review_ask_id, feedback, suggestion, reviewed_at
FROM current
