CREATE TABLE IF NOT EXISTS stage_cues (
    cue_id TEXT PRIMARY KEY,
    channel_id TEXT NOT NULL,
    mode TEXT NOT NULL,
    title TEXT NOT NULL,
    subtitle TEXT,
    actor TEXT NOT NULL,
    audio_asset TEXT,
    visual_asset TEXT,
    video_url TEXT,
    apple_music TEXT,
    spotify_uri TEXT,
    show_video INTEGER NOT NULL DEFAULT 0,
    interrupt INTEGER NOT NULL DEFAULT 0,
    script TEXT,
    speakers TEXT NOT NULL,
    chyron TEXT NOT NULL,
    started REAL NOT NULL,
    until REAL NOT NULL,
    created_at REAL NOT NULL
);
CREATE INDEX IF NOT EXISTS stage_cues_channel_time
    ON stage_cues(channel_id, started DESC, created_at DESC);
