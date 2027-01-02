"""The radio tools: their names, descriptions and argument schemas."""
from __future__ import annotations

from pathlib import Path

from media_vault import ASSET_KINDS, ORIGINS
from models import PRIVATE_NOTE_MAX, SHOW_TEXT_LIMITS, Delivery, NewsroomStatus, SlotFormat
from music_research import MUSIC_CHECK, MUSIC_SOURCES
from programme_briefs import ACTIONS as BRIEF_ACTIONS
from radio_mcp import closed, read_guidance, tool_description
import report_excerpt
from script_desk import SHARED_GUIDANCE, Verdict
from shift_log import HOST_LINE_WINDOW
from show_songs import ACTION as SONG_LIST_ACTION, SONGS
from stage import CUE_MODES

NAME = "radio"
STR = {"type": "string", "minLength": 1}
BOOL = {"type": "boolean"}
OBJ = {"type": "object", "properties": {}, "additionalProperties": True}
CALL = closed({"tool": STR, "arguments": OBJ, "caller": OBJ, "webhook_event_id": STR}, ("tool", "arguments", "caller"))
OPERATOR = closed({"tool": STR, "arguments": OBJ}, ("tool", "arguments"))

# Tools that only read. What the caller gave is neither stored nor sent out. A read can bring forward
# a write that the station's clock makes anyway, such as ending an introduction whose song may not repeat.
# radio_search and radio_media are excluded because search/register mutate persistent catalogs.
READ_TOOLS = {"radio_scripts", "radio_status", "radio_song_notes", "radio_requests", "radio_inbox", "radio_listeners"}
LISTENER_HOURS_MAX = 168
QUEUE_REVISION = {
    "type": "string",
    "description": "After worker replacement, review radio_status and pass its queue_revision for this channel.",
}
OPERATOR_ONLY_TOOLS = {"radio_configure", "radio_voices", "radio_settings"}
SCHEDULE_EDITS = ("open_channel", "set_schedule", "clear_schedule")
CONFIGURE_ACTIONS = ("status", "reload", *SCHEDULE_EDITS, "close_channel", "redispatch_reserve")

VOICE_ROUTE = closed({"model": STR, "voice": STR}, ("model",))
VOICE_PLAN = {"type": "array", "items": VOICE_ROUTE, "minItems": 1}
SPEECH_PROFILE = closed({
    "dialect": {**STR, "maxLength": 80}, "direction": {**STR, "maxLength": 480},
    "models": VOICE_PLAN, "backchannel_models": VOICE_PLAN, "supertonic_voice": STR,
})
PRESS_READS = ("headlines", "leads", "lookup")
NEWSROOM_ACTIONS = (
    "submit", "list", "calendar", *PRESS_READS, "read_source", "resolve", "offer_music", SONG_LIST_ACTION,
    *BRIEF_ACTIONS,
)
DELIVERY = {"type": "string", "enum": list(Delivery)}
ALLOW_STATION_MUSIC = {
    **BOOL, "description": (
        "For an ordinary scripted song only, allow an announced station original for listeners who "
        "cannot play this recording. Omit for requests. Use false for comparisons. When "
        "channel.require_station_music_choice is set, choose true or false on new non-request "
        "scripted picks and replacements. A wording edit keeps "
        "the choice. For a replacement, opt in again if appropriate."
    ),
}
BREAK_NOTE = {
    **STR, "maxLength": PRIVATE_NOTE_MAX,
    "description": "Private note to whoever judges the script, with or without a song. Never aired. "
                   "Say what you changed after feedback, or why music belongs here now. Guests and the "
                   "newsroom add theirs in radio_script_revise, once a script comes back.",
}
SELF_REVIEW = closed({
    "voice_segment_id": {**STR, "description": "Use recent_host_lines.lines for a host, last_reply_review "
                         "for a guest or my_aircheck.lines for reflect."},
    "observation": {**STR, "maxLength": PRIVATE_NOTE_MAX,
                    "description": "What did the actual aired line or reply reveal? "
                    "A strength counts. Do not confuse a draft with what you said."},
    "change": {**STR, "maxLength": PRIVATE_NOTE_MAX, "description": "What will you keep or change next time and why?"},
}, ("voice_segment_id", "observation", "change"))
CITATION = {
    "publisher": {**STR, "maxLength": 80},
    "url": {**STR, "maxLength": 400, "description": "Public HTTPS link to the source you checked."},
    "fact": {**STR, "maxLength": 240, "description": "What it establishes in your words, including exceptions."},
}
PANEL_REPORT = closed({
    **CITATION, "published_on": {**STR, "maxLength": 10, "description": "Local publication date in YYYY-MM-DD."},
}, (*CITATION, "published_on"))
SCRIPT_SOURCE = closed({
    **CITATION, "checked_on": {**STR, "maxLength": 10, "description": "Date read, YYYY-MM-DD in station time."},
}, (*CITATION, "checked_on"))
SCRIPT_SOURCES = {
    "type": "array", "items": SCRIPT_SOURCE,
    "description": "Every article or document behind the facts in these words, one entry each. "
                   "Private to the reviewing desk.",
}
SHIFT_ACTIONS = ("list", "report", "reflect", "book", "accept", "decline", "release")
SCRIPT_REF = {"script_id": STR, "revision": {"type": "integer", "minimum": 1}}
RECIPIENT_TOOLS = {"radio_scripts", "radio_script_review"}
# A delivery narrows the participant's own panel tools to one question.
# It does not let a recipient outside the station roster participate.
PANEL_DELIVERY_TOOLS = {"radio_inbox", "radio_panel_reply"}


def export_tool(name: str, desc: str, schema: dict):
    # The host consumes the annotation before validating the unchanged value schema.
    if name in RECIPIENT_TOOLS or name in PANEL_DELIVERY_TOOLS:
        schema = {**schema, "x-io.github.jeong-sik/masc.webhook-recipient": True}
    return tool_description(name, desc, schema, name in READ_TOOLS)


TOOL_SCHEMAS = {
    "radio_scripts": closed({
        "webhook_event_id": STR, "channel": STR, "script_id": STR, "before_revision": SCRIPT_REF["revision"],
        "aired_phrase": {**STR, "minLength": 3, "maxLength": 64},
        "include_closed": BOOL, "before": STR
    }),
    "radio_script_review": closed({
        **SCRIPT_REF, "webhook_event_id": STR, "decision": {"type": "string", "enum": list(Verdict)},
        "verified_excerpt_id": {**STR, "maxLength": 64},
        "verified_source": BOOL,
        "feedback": {**STR, "maxLength": PRIVATE_NOTE_MAX}, "suggestion": {**STR, "maxLength": 600}
    }, ("script_id", "revision", "decision", "webhook_event_id")),
    "radio_script_redispatch": closed({**SCRIPT_REF, "delivery_id": STR}, ("script_id", "revision", "delivery_id")),
    "radio_script_revise": closed({
        **SCRIPT_REF, "text": {**STR, "maxLength": 600}, "consent": BOOL,
        "panel_report": PANEL_REPORT, "script_sources": SCRIPT_SOURCES,
        "listen_for": {**STR, "maxLength": 180}, "drop_listen_for": BOOL,
        "break_note": BREAK_NOTE, "drop_invitation": BOOL, "drop_track": BOOL, "replacement_track_id": STR,
        "allow_station_music": ALLOW_STATION_MUSIC, "self_review": SELF_REVIEW
    }, ("script_id", "revision", "text", "consent")),
    "radio_script_cancel": closed(SCRIPT_REF, ("script_id", "revision")),
    "radio_status": closed({
        "channel": STR, "discussion": BOOL, "music_reserve_only": BOOL, "desk_only": BOOL,
        "airplay_offset": {"type": "integer", "minimum": 0}, "airplay_at": {"type": "number"},
        "chart": {"type": "string", "enum": ["apple_music"]}, "queue_offset": {
            "type": "integer", "minimum": 0,
            "description": "Continue at channel.next_queue_offset while queue_revision is unchanged.",
        },
    }),
    "radio_search": closed({
        "query": {**STR, "maxLength": 1024},
        "compare_with": {**STR, "maxLength": 1024},
        "queue_revision": QUEUE_REVISION,
        "source": {
            "type": "string",
            "enum": ["all", "catalog", "youtube", "spotify", "apple_music", "soundcloud", "local", "vault"],
        },
        "limit": {"type": "integer", "minimum": 1, "maximum": 20},
        "channel": STR,
    }, ("query",)),
    "radio_song_notes": closed({"track_id": {**STR, "maxLength": 128}}, ("track_id",)),
    "radio_speak": closed({
        "text": {**STR, "maxLength": 600},
        "excerpt_id": {**STR, "maxLength": 64},
        "queue_revision": QUEUE_REVISION,
        "delivery": DELIVERY,
        "consent": BOOL,
        "channel": STR,
        "track_id": STR,
        "listen_for": {**STR, "maxLength": 180},
        "break_note": BREAK_NOTE,
        "self_review": SELF_REVIEW,
        "allow_station_music": ALLOW_STATION_MUSIC,
        "ask_guest": {**STR, "description": "Offer the guest a turn. A spoken observation can invite a response."},
        "panel_report": PANEL_REPORT, "script_sources": SCRIPT_SOURCES,
        "no_reply": {**BOOL, "description": "Speak for yourself in this thread without inviting a new turn."},
        "panel_reply_id": {
            **STR, "maxLength": 64,
            "description": "Keep the queue_revision and this reply ID with the suggested presenter turn.",
        },
        "question": {**STR, "maxLength": 240,
                     "description": "Optional private prompt. Usually omit it. Put the spoken invitation in text."},
        "thread_id": STR,
        "request_id": STR,
    }, ("text", "consent")),
    "radio_play": closed({
        "track_id": STR,
        "channel": STR,
        "queue_revision": QUEUE_REVISION,
        "intro": {**STR, "maxLength": 600},
        "break_note": BREAK_NOTE,
        "allow_station_music": ALLOW_STATION_MUSIC,
        "delivery": DELIVERY,
        "consent": BOOL,
        "request_id": STR,
    }, ("track_id",)),
    "radio_inbox": closed({
        "webhook_event_id": STR, "channel": STR, "include_history": BOOL, "question_offset": {
            "type": "integer", "minimum": 0,
            "description": "Continue with next_question_offset. Restart after a reply or a change of channel.",
        },
    }),
    "radio_panel_reply": closed({
        "webhook_event_id": STR,
        "question_revision": STR,
        "ask_id": STR,
        "decision": {"type": "string", "enum": ["accept", "decline"]},
        "consent": BOOL,
        "share_for_review": BOOL,
        "submit_for_review": BOOL,
        "self_review": SELF_REVIEW,
        "text": {**STR, "maxLength": 480},
        "reason": {**STR, "maxLength": 160},
        "callout_guest": {**STR, "maxLength": 63},
        "backchannel": closed({
            "text": STR,
            "at_ms": {"type": "integer", "minimum": 0},
        }, ("text", "at_ms")),
    }, ("ask_id", "decision")),
    "radio_panel_withdraw": closed({"ask_id": STR, "reason": {**STR, "maxLength": 160}}, ("ask_id",)),
    "radio_standby_reply": closed({
        "offer_id": STR,
        "decision": {"type": "string", "enum": ["accept", "decline"]},
        "consent": BOOL,
        "text": {**STR, "maxLength": 600},
        "track_id": STR,
        "listen_for": {**STR, "maxLength": 180},
        "reason": {**STR, "maxLength": 160},
    }, ("offer_id", "decision")),
    "radio_newsroom": closed({
        "action": {"type": "string", "enum": list(NEWSROOM_ACTIONS)},
        "track_id": STR,
        "slot_start": {"type": "integer", "minimum": 0, "description": (
            "Unix seconds. For day_plan this checks the expected day start. Omit for a fresh plan. "
            "For brief and prepare use the individual show's slot_start."
        )},
        "brief_revision": {**STR, "maxLength": 64},
        "years_ago": {"type": "integer", "minimum": 1},
        "music_sources": MUSIC_SOURCES,
        "music_check": MUSIC_CHECK,
        "songs": SONGS,
        "excerpt": report_excerpt.SCHEMA,
        "story_after_songs": {"type": "integer", "minimum": 0, "maximum": HOST_LINE_WINDOW},
        "month": {**STR, "maxLength": 7},
        "edition": {**STR, "maxLength": 64},
        "offset": {"type": "integer", "minimum": 0},
        "channel": {**STR, "description": (
            "Copy the channel ID from the assignment or radio_status().channel.id. "
            "The frequency is a display label."
        )},
        "kind": {"type": "string", "enum": ["bulletin", "spot", "pitch", "schedule_note"]},
        "status": {"type": "string", "enum": [s.value for s in NewsroomStatus] + ["all"]},
        "source_url": {**STR, "description": "For lookup only. Exact URL from the wire lead on this channel."},
        "verified_source": BOOL,
        "recommend_from": {"type": "integer"},
        "recommend_until": {"type": "integer"},
        "item_id": STR,
        "title": {**STR, "maxLength": 140},
        "body": {**STR, "maxLength": 1200},
        "spoken_text": {**STR, "maxLength": 480},
        "priority": {"type": "integer", "minimum": 1, "maximum": 5},
        "air_now": BOOL,
        "delivery": DELIVERY,
        "consent": BOOL,
        "limit": {
            "type": "integer",
            "minimum": 1,
            "maximum": 100,
            "description": "Maximum rows returned by list, calendar, leads, or headlines.",
        },
    }, ("action",)),
    "radio_requests": closed({
        "channel": STR,
        "status": {"type": "string", "enum": ["pending", "played", "replied", "dismissed", "all"]},
        "limit": {"type": "integer", "minimum": 1, "maximum": 50},
    }),
    "radio_request_reply": closed({
        "request_id": STR,
        "status": {"type": "string", "enum": ["played", "replied", "dismissed"]},
    }, ("request_id", "status")),
    "radio_control": closed({
        "command": {"type": "string", "enum": ["pause", "resume", "skip", "stop"]},
        "channel": STR,
    }, ("command",)),
    "radio_media": closed({
        "action": {"type": "string", "enum": ["register", "list", "get"]},
        "title": {**STR, "maxLength": 140},
        "file_path": {**STR, "maxLength": 1024},
        "url": {**STR, "maxLength": 1024},
        "artist": {**STR, "maxLength": 100},
        "channel": STR,
        "duration": {"type": "number", "exclusiveMinimum": 0, "maximum": 14400},
        "tags": {"type": "array", "items": {**STR, "maxLength": 32}, "maxItems": 12},
        "asset_id": {**STR, "maxLength": 64},
        "kind": {"type": "string", "enum": list(ASSET_KINDS)},
        "origin": {"type": "string", "enum": list(ORIGINS)},
        "query": {**STR, "maxLength": 160},
        "limit": {"type": "integer", "minimum": 1, "maximum": 100},
    }, ("action",)),
    "radio_generate": closed({
        "kind": {"type": "string", "enum": ["image", "video", "audio"]},
        "title": {**STR, "maxLength": 140},
        "prompt": {**STR, "maxLength": 1000},
        "subtitle": {**STR, "maxLength": 160},
        "channel": STR,
        "mood": {**STR, "maxLength": 24},
        "duration": {"type": "number", "minimum": 2, "maximum": 60},
        "source_image": {**STR, "maxLength": 64},
        "source_audio": {**STR, "maxLength": 64},
        "tags": {"type": "array", "items": {**STR, "maxLength": 32}, "maxItems": 12},
    }, ("kind", "title", "prompt")),
    "radio_cue": closed({
        "channel": STR,
        "mode": {"type": "string", "enum": list(CUE_MODES)},
        "title": {**STR, "maxLength": 140},
        "subtitle": {**STR, "maxLength": 200},
        "duration": {"type": "number", "minimum": 3, "maximum": 7200},
        "audio_asset": {**STR, "maxLength": 64},
        "visual_asset": {**STR, "maxLength": 64},
        "video_url": {**STR, "maxLength": 512},
        "apple_music": {**STR, "maxLength": 1024},
        "spotify_uri": {**STR, "maxLength": 128},
        "show_video": BOOL,
        "interrupt": BOOL,
        "script": {**STR, "maxLength": 4000},
        "speakers": {
            "type": "array",
            "items": closed({
                "name": {**STR, "maxLength": 64},
                "role": {**STR, "maxLength": 40},
                "speaking": BOOL,
            }, ("name",)),
            "maxItems": 8,
        },
        "chyron": closed({
            "headline": {**STR, "maxLength": 200},
            "ticker": {**STR, "maxLength": 200},
            "badge": {**STR, "maxLength": 200},
            "credit": {**STR, "maxLength": 200},
        }),
        "request_id": {**STR, "maxLength": 120},
    }, ("channel", "mode", "title")),
    "radio_shifts": closed({
        "action": {"type": "string", "enum": list(SHIFT_ACTIONS)},
        "offset": {"type": "integer", "minimum": 0},
        "limit": {"type": "integer", "minimum": 1, "maximum": 10},
        "channel": STR,
        "host": STR,
        "slot_index": {"type": "integer", "minimum": 0, "maximum": 99},
        "date": {**STR, "maxLength": 16},
        "shift_id": {**STR, "maxLength": 64},
        "self_review": SELF_REVIEW,
        "reflection_revision": {"type": "integer", "minimum": 0},
        "note": {**STR, "maxLength": 200},
    }, ("action",)),
    "radio_listeners": closed({
        "hours": {"type": "integer", "minimum": 1, "maximum": LISTENER_HOURS_MAX},
        "channel": STR,
    }, ()),
    "radio_voices": closed({
        "action": {"type": "string", "enum": ["status", "health", "save", "preview", "preview_result"]},
        "speaker": STR, "profile": SPEECH_PROFILE, "revision": STR, "route": VOICE_ROUTE,
        "text": {**STR, "maxLength": 80},
        "allow_paid": BOOL, "backchannel": BOOL, "preview_id": STR,
    }, ("action",)),
    "radio_settings": closed({
        "action": {"type": "string", "enum": ["status", "save", "programmes", "save_programmes", "add_person"]},
        "revision": STR, "name": STR, "credit": STR,
        "roles": {"type": "array", "minItems": 1, "items": {"type": "string", "enum": ["host", "panel", "newsroom"]}},
        "values": {"type": "array", "minItems": 1, "items": closed({
            "key": STR, "boolean": BOOL, "integer": {"type": "integer"}, "text": {"type": "string"},
        }, ("key",))},
        "programmes": {"type": "array", "minItems": 1, "items": closed({
            "channel": STR, "start_hour": {"type": "integer", "minimum": 0, "maximum": 23},
            "remove": {"type": "boolean", "enum": [True]},
            "values": {"type": "array", "minItems": 1, "items": closed({
                "key": STR, "text": {"type": "string"}, "hour": {"type": "integer", "minimum": 0, "maximum": 24},
                "names": {"type": "array", "items": STR},
            }, ("key",))},
        }, ("channel",))},
    }, ("action",)),
    "radio_configure": closed({
        "action": {
            "type": "string",
            "enum": list(CONFIGURE_ACTIONS),
        },
        "channel_id": STR,
        "delivery_id": {**STR, "maxLength": 64},
        "name": {**STR, "maxLength": 80},
        "frequency": {**STR, "maxLength": 24},
        "description": {**STR, "maxLength": 180},
        "host": STR,
        "title": {**STR, "maxLength": 120},
        "start_hour": {"type": "integer", "minimum": 0, "maximum": 23},
        "end_hour": {"type": "integer", "minimum": 1, "maximum": 24},
        "concept": {**STR, "maxLength": 160},
        "topic": {**STR, "maxLength": 240},
        "sound": {**STR, "maxLength": 120},
        "panelists": {"type": "array", "items": STR, "maxItems": 16},
        "slots": {
            "type": "array",
            "maxItems": 24,
            "items": closed({
                "index": {"type": "integer", "minimum": 0, "maximum": 999},
                "start_hour": {"type": "integer", "minimum": 0, "maximum": 23},
                "end_hour": {"type": "integer", "minimum": 1, "maximum": 24},
                "host": {**STR, "maxLength": 63},
                **{key: {**STR, "maxLength": SHOW_TEXT_LIMITS[key]}
                   for key in ("title", "credit", "concept", "topic", "sound")},
                "panelists": {"type": "array", "items": STR, "maxItems": 16},
                "review_music_breaks": BOOL,
                "music_editor": {**STR, "description": "Ask this newsroom member to research the upcoming show."},
                "review_panel_sources": BOOL,
                "format": {"type": "string", "enum": [f.value for f in SlotFormat]},
            }, ("start_hour", "end_hour", "title")),
        },
    }, ("action",)),
}


def tool_specs(descriptions: dict[str, str]) -> dict[str, tuple[str, dict]]:
    missing = TOOL_SCHEMAS.keys() - descriptions.keys()
    unknown = descriptions.keys() - TOOL_SCHEMAS.keys()
    if missing or unknown:
        raise ValueError(f"tool-guidance.toml [tools] missing {sorted(missing)}, unknown {sorted(unknown)}")
    return {name: (descriptions[name], schema) for name, schema in TOOL_SCHEMAS.items()}


TOOL_DESCRIPTIONS = read_guidance(Path(__file__).with_name("tool-guidance.toml"), "tools", SHARED_GUIDANCE)
TOOL_SPECS = tool_specs(TOOL_DESCRIPTIONS)
