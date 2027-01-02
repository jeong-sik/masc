-- Apply after the station has restored start order and upgraded older columns.
-- Keep each statement on its own lines. A trigger can contain several updates.
CREATE INDEX IF NOT EXISTS idx_tracks_isrc ON tracks(isrc) WHERE isrc IS NOT NULL;

-- A withdrawn answer must disappear from unpublished revisions even on
-- clock recovery or channel shutdown.
CREATE TRIGGER IF NOT EXISTS close_reply_review AFTER UPDATE OF state ON panel_asks
                WHEN NEW.reply_review_id IS NOT NULL AND NEW.state IN ('withdrawn','declined','expired')
                BEGIN
                    UPDATE radio_scripts SET state='cancelled', cancellation_reason=NEW.state
                     WHERE script_id=NEW.reply_review_id;
                    UPDATE radio_script_versions SET feedback=NULL, suggestion=NULL,
                        copy_json=json_remove(copy_json,'$.text','$.panel_reply.backchannel')
                     WHERE script_id=NEW.reply_review_id;
                    UPDATE signals SET delivered_at=NEW.updated_at, receipt_id='superseded'
                     WHERE coalesce_key='script:'||NEW.reply_review_id
                       AND delivered_at IS NULL AND terminal_error IS NULL;
                END;

-- The question to the patch and its answer may hold the same words.
CREATE TRIGGER IF NOT EXISTS forget_reply_question AFTER UPDATE OF state ON panel_asks
                WHEN NEW.reply_review_id IS NOT NULL AND NEW.state IN ('withdrawn','declined','expired')
                BEGIN
                    UPDATE radio_script_verdicts SET request_json=NULL, result_json=NULL,
                        outcome=COALESCE(outcome,'dropped'), settled_at=COALESCE(settled_at,NEW.updated_at)
                     WHERE script_id=NEW.reply_review_id;
                END;

CREATE UNIQUE INDEX IF NOT EXISTS idx_segments_start_seq ON segments(start_seq) WHERE start_seq>0;

CREATE INDEX IF NOT EXISTS idx_segments_notice ON segments(channel, audio_file, start_seq, started_at)
    WHERE kind='spot' AND started_at IS NOT NULL;

CREATE INDEX IF NOT EXISTS idx_segments_decision ON segments(channel)
    WHERE station_fill = 0 OR status NOT IN ('playing', 'finished');
