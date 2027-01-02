"""Independent Python interpretation of the station fixtures.

The tests supply the document. The reference shares value types and field
validators with the station and computes its own file revision.
"""

from __future__ import annotations

from dataclasses import replace
from pathlib import Path
import re
import tomllib
from zoneinfo import ZoneInfo, ZoneInfoNotFoundError

from models import (
    APPLE_SONG_RE, DECIDE_TIMEOUT_SECONDS, DIALOGUE_FIRST_AUDIO_TIMEOUT_SECONDS,
    FFMPEG_ENCODE_TIMEOUT_SECONDS, HANDOVER_SECONDS, LISTENER_REPORT_SECONDS_MIN,
    LOCAL_TTS_TIMEOUT_SECONDS, MAX_CONFIG_BYTES, PANEL_PICKUP_HOLD_SECONDS,
    READING_AFTER_SILENCE_SECONDS, REQUEST_HOLD_SECONDS, SAME_RECORDING_SECONDS,
    SPEECH_RETRY_SECONDS, SPOTIFY_URI_RE,
    TIMED_REST_SECONDS, TIMED_WINDOW_SECONDS, TTS_HTTP_TIMEOUT_SECONDS, VIDEO_RE,
    VOICE_LOOKAHEAD_SECONDS, ChannelConfig, Delivery, ListenerLimits,
    LocalVoiceEngine, Recording, SpeechProfile, StationConfig, _strict_int,
    _strict_keys, handle, https_url, identity, plain, read_private_file, slug, token,
)


SAME_RECORDING_SECONDS_MAX = 10


def read(path: Path) -> StationConfig:
    """Read only the file supplied by the test."""
    try:
        raw_bytes = read_private_file(path, max_bytes=MAX_CONFIG_BYTES, secret=False)
        doc = tomllib.loads(raw_bytes.decode("utf-8"))
    except UnicodeDecodeError as exc:
        raise ValueError(f"station.toml is not valid UTF-8: {exc}") from exc
    try:
        return reference(doc)
    except (KeyError, ZoneInfoNotFoundError) as exc:
        raise ValueError(f"Invalid station.toml: {exc}") from exc


def _timed_minutes(value, window: int) -> tuple[int, ...]:
    if not isinstance(value, list):
        raise ValueError("timed_minutes must list minutes of the hour")
    minutes = sorted(_strict_int(minute, "timed_minutes", minimum=0, maximum=59) for minute in value)
    gaps = [(after - before) * 60 for before, after in zip(minutes, minutes[1:] + [minutes[0] + 60])] if minutes else []
    if any(gap <= window for gap in gaps):
        raise ValueError("timed_minutes must leave more than timed_window_seconds between windows")
    return tuple(minutes)


def _recordings(groups: list) -> tuple[Recording, ...]:
    """Only an explicit station declaration can equate catalog recordings."""
    if not isinstance(groups, list):
        raise ValueError("Expected [[recordings]] with a tracks list")
    used = set()
    result = []
    for entry in groups:
        if not isinstance(entry, dict) or "tracks" not in entry or set(entry) - {"tracks", "local_sha256"}:
            raise ValueError("Each recording requires a tracks list")
        ids = entry["tracks"]
        if not isinstance(ids, list) or len(ids) < 2:
            raise ValueError("Provide at least two catalog IDs for the same recording")
        for value in ids:
            if not isinstance(value, str) or not (
                VIDEO_RE.fullmatch(value) or SPOTIFY_URI_RE.fullmatch(value)
                or (value.startswith("apple:") and APPLE_SONG_RE.fullmatch(value[6:]))
                or re.fullmatch(r"(?:local|vault):[0-9a-f]{64}|sc:[0-9a-f]{32}", value)
            ):
                raise ValueError("Use a canonical track ID from the station catalog")
            if value in used:
                raise ValueError("A track ID can appear only once in [[recordings]]")
            used.add(value)
        pins = entry.get("local_sha256", {})
        local = {value for value in ids if value.startswith("local:")}
        if not isinstance(pins, dict) or set(pins) != local:
            raise ValueError("Provide a local_sha256 table pinning each local recording to its file contents")
        result.append(Recording(tuple(ids), {k: token(v) for k, v in pins.items()}))
    return tuple(result)


def reference(doc: dict) -> StationConfig:
    _strict_keys(doc, {"station", "participants", "channels", "shows", "recordings", "local_voices"}, "station.toml")

    st = doc.get("station", {})
    if not isinstance(st, dict):
        raise ValueError("[station] must be a table")
    _strict_keys(st, {
        "name", "motto", "timezone", "outlet", "language", "country", "device_name",
        "pre_break_seconds", "max_pre_break_seconds", "break_reminder_seconds",
        "standby_failover_seconds", "standby_offer_timeout_seconds",
        "idle_spot_delay_seconds", "notice_repeat_seconds", "timed_minutes", "timed_window_seconds",
        "timed_rest_seconds", "decide_timeout_seconds", "request_hold_seconds",
        "reading_after_silence_seconds",
        "handover_seconds", "voice_lookahead_seconds",
        "tts_http_timeout_seconds", "dialogue_first_audio_timeout_seconds",
        "ffmpeg_encode_timeout_seconds", "local_tts_timeout_seconds", "speech_retry_seconds",
        "panel_ask_timeout_seconds", "panel_buffer_seconds", "panel_idle_seconds", "panel_start_seconds",
        "panel_followup_seconds", "panel_review_seconds", "buffer_panel_after_song",
        "panel_pickup_hold_seconds", "review_repeated_questions", "recover_unread_reviews",
        "explicit_panel_turns", "review_prepared_replies", "require_station_music_choice",
        "max_consecutive_spots", "auto_dj_enabled", "one_song_ahead", "trust_cf_headers",
        "allow_open_hosting", "default_host", "script_delivery", "station_music", "one_play_per_day",
        "repeat_break_music", "prefer_auto_sources", "unavailable_youtube_embeds", "song_cooldown_hours",
        "fallback_excerpt_cooldown_hours", "listener_promos", "listener_promos_for_originals",
        "listener_report_seconds", "listener_tab_limit", "same_recording_seconds",
    }, "[station]")

    name = plain(st.get("name", "MASC Radio"), 80)
    motto = plain(st["motto"], 180) if st.get("motto") else ""
    tz_name = plain(st.get("timezone", "UTC"), 64)
    ZoneInfo(tz_name)
    outlet = https_url(st["outlet"], allow_empty=True) if "outlet" in st else ""
    language = plain(st.get("language", "ko"), 12)
    country = plain(st.get("country", "US"), 8).upper()
    if not (len(country) == 2 and country.isascii() and country.isalpha()):
        raise ValueError("station.country must be a 2-letter ISO country code (e.g. US, KR, JP)")
    device_name = plain(st.get("device_name", name), 64)
    pre_break = _strict_int(st.get("pre_break_seconds", 180), "pre_break_seconds", minimum=15, maximum=600)
    default_max_pre = max(pre_break, 240)
    max_pre_break = _strict_int(
        st.get("max_pre_break_seconds", default_max_pre),
        "max_pre_break_seconds",
        minimum=pre_break,
        maximum=600,
    )
    break_reminder = _strict_int(
        st.get("break_reminder_seconds", 75),
        "break_reminder_seconds",
        minimum=0,
        maximum=300,
    )
    standby_failover = _strict_int(
        st.get("standby_failover_seconds", 90),
        "standby_failover_seconds",
        minimum=0,
        maximum=600,
    )
    standby_timeout = _strict_int(
        st.get("standby_offer_timeout_seconds", 120),
        "standby_offer_timeout_seconds",
        minimum=30,
        maximum=600,
    )
    idle_delay = _strict_int(st.get("idle_spot_delay_seconds", 12), "idle_spot_delay_seconds", minimum=2, maximum=120)
    panel_buffer = _strict_int(
        st.get("panel_buffer_seconds", 0), "panel_buffer_seconds", minimum=0, maximum=900,
    )
    panel_idle = _strict_int(
        st.get("panel_idle_seconds", 0), "panel_idle_seconds", minimum=0, maximum=900,
    )
    panel_start = _strict_int(
        st.get("panel_start_seconds", 0), "panel_start_seconds", minimum=0, maximum=900,
    )
    if panel_start and not panel_buffer:
        raise ValueError("panel_start_seconds requires panel_buffer_seconds")
    panel_followup = _strict_int(
        st.get("panel_followup_seconds", 0), "panel_followup_seconds", minimum=0, maximum=900,
    )
    panel_review = _strict_int(
        st.get("panel_review_seconds", 0), "panel_review_seconds", minimum=0, maximum=900,
    )
    notice_repeat = _strict_int(st.get("notice_repeat_seconds", 0), "notice_repeat_seconds",
                                minimum=0, maximum=3600)
    timed_window = _strict_int(st.get("timed_window_seconds", TIMED_WINDOW_SECONDS), "timed_window_seconds",
                               minimum=60, maximum=1800)
    timed_rest = _strict_int(st.get("timed_rest_seconds", TIMED_REST_SECONDS), "timed_rest_seconds",
                             minimum=0, maximum=86400)
    timed_minutes = _timed_minutes(st.get("timed_minutes", []), timed_window)
    decide_timeout = st.get("decide_timeout_seconds", DECIDE_TIMEOUT_SECONDS)
    if type(decide_timeout) not in (int, float) or not 0 < decide_timeout <= DECIDE_TIMEOUT_SECONDS:
        raise ValueError(f"decide_timeout_seconds must be a number above 0 and at most {DECIDE_TIMEOUT_SECONDS}")
    request_hold = _strict_int(
        st.get("request_hold_seconds", REQUEST_HOLD_SECONDS), "request_hold_seconds", minimum=1, maximum=3600,
    )
    reading_after_silence = _strict_int(st.get("reading_after_silence_seconds", READING_AFTER_SILENCE_SECONDS),
                                        "reading_after_silence_seconds", minimum=60, maximum=3600)
    handover = _strict_int(
        st.get("handover_seconds", HANDOVER_SECONDS), "handover_seconds", minimum=30, maximum=900,
    )
    voice_lookahead = _strict_int(
        st.get("voice_lookahead_seconds", VOICE_LOOKAHEAD_SECONDS), "voice_lookahead_seconds",
        minimum=5, maximum=120,
    )
    tts_http_timeout = _strict_int(
        st.get("tts_http_timeout_seconds", TTS_HTTP_TIMEOUT_SECONDS), "tts_http_timeout_seconds",
        minimum=5, maximum=120,
    )
    dialogue_first_audio_timeout = _strict_int(
        st.get("dialogue_first_audio_timeout_seconds", DIALOGUE_FIRST_AUDIO_TIMEOUT_SECONDS),
        "dialogue_first_audio_timeout_seconds", minimum=1, maximum=60,
    )
    ffmpeg_encode_timeout = _strict_int(
        st.get("ffmpeg_encode_timeout_seconds", FFMPEG_ENCODE_TIMEOUT_SECONDS),
        "ffmpeg_encode_timeout_seconds", minimum=5, maximum=120,
    )
    local_tts_timeout = _strict_int(
        st.get("local_tts_timeout_seconds", LOCAL_TTS_TIMEOUT_SECONDS),
        "local_tts_timeout_seconds", minimum=5, maximum=900,
    )
    speech_retry = _strict_int(
        st.get("speech_retry_seconds", SPEECH_RETRY_SECONDS), "speech_retry_seconds", minimum=5, maximum=600,
    )
    panel_timeout = _strict_int(
        st.get("panel_ask_timeout_seconds", 120), "panel_ask_timeout_seconds", minimum=30, maximum=900,
    )
    pickup_hold = _strict_int(
        st.get("panel_pickup_hold_seconds", PANEL_PICKUP_HOLD_SECONDS), "panel_pickup_hold_seconds",
        minimum=1, maximum=3600,
    )
    max_spots = _strict_int(st.get("max_consecutive_spots", 3), "max_consecutive_spots", minimum=0, maximum=20)
    auto_dj = st.get("auto_dj_enabled", True)
    if type(auto_dj) is not bool:
        raise ValueError("auto_dj_enabled must be a boolean")
    one_song_ahead = st.get("one_song_ahead", False)
    if type(one_song_ahead) is not bool:
        raise ValueError("one_song_ahead must be a boolean")
    trust_cf = st.get("trust_cf_headers", False)
    if type(trust_cf) is not bool:
        raise ValueError("trust_cf_headers must be a boolean")
    allow_open = st.get("allow_open_hosting", False)
    if type(allow_open) is not bool:
        raise ValueError("allow_open_hosting must be a boolean")
    script_delivery = Delivery(st.get("script_delivery", Delivery.AD_LIB.value))
    review_repeats = st.get("review_repeated_questions", False)
    recover_reviews = st.get("recover_unread_reviews", False)
    if type(recover_reviews) is not bool:
        raise ValueError("recover_unread_reviews must be a boolean")
    if type(review_repeats) is not bool:
        raise ValueError("review_repeated_questions must be a boolean")
    explicit_panel_turns = st.get("explicit_panel_turns", False)
    if type(explicit_panel_turns) is not bool:
        raise ValueError("explicit_panel_turns must be a boolean")
    review_replies = st.get("review_prepared_replies", False)
    if type(review_replies) is not bool:
        raise ValueError("review_prepared_replies must be a boolean")
    buffer_returns = st.get("buffer_panel_after_song", False)
    if type(buffer_returns) is not bool:
        raise ValueError("buffer_panel_after_song must be a boolean")
    station_music = st.get("station_music", True)
    if type(station_music) is not bool and station_music != "on_failure":
        raise ValueError('station_music must be a boolean or "on_failure"')
    promos = st.get("listener_promos", [])
    if not isinstance(promos, list) or not all(
        isinstance(digest, str) and re.fullmatch(r"[0-9a-f]{64}", digest) for digest in promos
    ):
        raise ValueError("listener_promos must list station promo SHA-256 digests")
    promos_for_originals = st.get("listener_promos_for_originals", False)
    if type(promos_for_originals) is not bool:
        raise ValueError("listener_promos_for_originals must be a boolean")
    require_choice = st.get("require_station_music_choice", False)
    if type(require_choice) is not bool:
        raise ValueError("require_station_music_choice must be a boolean")
    prefer_auto_sources = st.get("prefer_auto_sources", False)
    if type(prefer_auto_sources) is not bool:
        raise ValueError("prefer_auto_sources must be a boolean")
    one_play_per_day = st.get("one_play_per_day", False)
    if type(one_play_per_day) is not bool:
        raise ValueError("one_play_per_day must be a boolean")
    cooldown = _strict_int(st.get("song_cooldown_hours", 0), "song_cooldown_hours",
                           minimum=0, maximum=2**63 - 1)
    same_recording_seconds = _strict_int(st.get("same_recording_seconds", SAME_RECORDING_SECONDS),
                                         "same_recording_seconds", minimum=0, maximum=SAME_RECORDING_SECONDS_MAX)
    excerpt_hours = None
    if "fallback_excerpt_cooldown_hours" in st:
        excerpt_hours = _strict_int(st["fallback_excerpt_cooldown_hours"], "fallback_excerpt_cooldown_hours",
                                    minimum=0, maximum=2**63 - 1)
    listener_counts = None
    if "listener_report_seconds" in st or "listener_tab_limit" in st:
        if not ("listener_report_seconds" in st and "listener_tab_limit" in st):
            raise ValueError("listener_report_seconds and listener_tab_limit go together")
        # Ten minutes still takes a closed tab out of the live count within half an hour.
        listener_counts = ListenerLimits(
            period=_strict_int(st["listener_report_seconds"], "listener_report_seconds",
                               minimum=LISTENER_REPORT_SECONDS_MIN, maximum=600),
            tabs=_strict_int(st["listener_tab_limit"], "listener_tab_limit", minimum=1, maximum=10000),
        )
    repeat_break_music = st.get("repeat_break_music", True)
    if type(repeat_break_music) is not bool:
        raise ValueError("repeat_break_music must be a boolean")
    unavailable = st.get("unavailable_youtube_embeds", [])
    if not isinstance(unavailable, list) or not all(
        isinstance(video, str) and VIDEO_RE.fullmatch(video) for video in unavailable
    ):
        raise ValueError("unavailable_youtube_embeds must be a list of YouTube video IDs")
    recordings = _recordings(doc.get("recordings", []))
    default_host = handle(st["default_host"]) if st.get("default_host") else None

    part = doc.get("participants", {})
    if not isinstance(part, dict):
        raise ValueError("[participants] must be a table")
    _strict_keys(part, {"hosts", "panelists", "standby_hosts", "newsroom", "credits", "speech",
                        "calendar_editor", "news_editor"}, "[participants]")
    raw_hosts = part.get("hosts", [])
    raw_panels = part.get("panelists", [])
    raw_standby = part.get("standby_hosts", [])
    raw_newsroom = part.get("newsroom", [])
    if (not isinstance(raw_hosts, list) or not isinstance(raw_panels, list)
            or not isinstance(raw_standby, list) or not isinstance(raw_newsroom, list)):
        raise ValueError("participants.hosts, panelists, standby_hosts, and newsroom must be lists")
    hosts = tuple(handle(h) for h in raw_hosts)
    panelists = tuple(handle(p) for p in raw_panels)
    standby_hosts = tuple(handle(s) for s in raw_standby)
    newsroom = tuple(handle(n) for n in raw_newsroom)

    def editor(role: str) -> str | None:
        if role not in part:
            return None
        name = handle(part[role])
        if name not in newsroom:
            raise ValueError(f"participants.{role} must be a member of participants.newsroom")
        return name

    credits_raw = part.get("credits", {})
    if not isinstance(credits_raw, dict):
        raise ValueError("[participants.credits] must be a table")
    credits = {handle(k): plain(v, 40) for k, v in credits_raw.items()}
    speech_raw = part.get("speech", {})
    if not isinstance(speech_raw, dict):
        raise ValueError("[participants.speech] must be a table")
    engines = doc.get("local_voices", {})
    if not isinstance(engines, dict):
        raise ValueError("[local_voices] must contain local model tables")
    local_voices = {k: LocalVoiceEngine.parse(k, v) for k, v in engines.items()}
    speech = {handle(k): SpeechProfile.parse(v, local_voices) for k, v in speech_raw.items()}

    if "channels" in doc and "shows" in doc:
        raise ValueError("Use either [[channels]] or top-level [[shows]], not both")

    channels: list[ChannelConfig] = []
    if "channels" in doc:
        ch_list = doc["channels"]
        if not isinstance(ch_list, list) or not ch_list:
            raise ValueError("[[channels]] must be a non-empty array")
        seen_ids: set[str] = set()
        allowed_ch_keys = {"id", "name", "frequency", "description", "default_host", "enabled", "shows",
                           "brief_editor"}
        for i, entry in enumerate(ch_list):
            if not isinstance(entry, dict):
                raise ValueError(f"channels[{i}] must be a table")
            _strict_keys(entry, allowed_ch_keys, f"channels[{i}]")
            cid = slug(entry["id"], f"channels[{i}].id")
            if cid in seen_ids:
                raise ValueError(f"Duplicate channel id: {cid}")
            seen_ids.add(cid)
            ch_default_host = handle(entry["default_host"]) if entry.get("default_host") else None
            enabled = entry.get("enabled", True)
            if type(enabled) is not bool:
                raise ValueError(f"channels[{i}].enabled must be a boolean")
            shows = StationConfig.parse_show_slots(entry.get("shows", []), ch_default_host)
            brief_editor = handle(entry["brief_editor"]) if "brief_editor" in entry else None
            if brief_editor and brief_editor not in newsroom:
                raise ValueError(f"channels[{i}].brief_editor must be a member of participants.newsroom")
            channels.append(ChannelConfig(
                id=cid,
                name=plain(entry["name"], 80),
                frequency=plain(entry["frequency"], 24) if entry.get("frequency") else f"CH {i + 1}",
                description=plain(entry["description"], 180) if entry.get("description") else "",
                default_host=ch_default_host,
                enabled=enabled,
                shows=shows,
                brief_editor=brief_editor,
            ))
    else:
        shows = StationConfig.parse_show_slots(doc.get("shows", []), default_host)
        channels.append(ChannelConfig(
            id="main", name=name, frequency="CH 1", default_host=default_host, shows=shows,
        ))

    ch_tuple = tuple(channels)
    StationConfig._validate_cross_channel_hosts(ch_tuple)
    if any(s.music_editor and s.music_editor not in newsroom for ch in ch_tuple for s in ch.shows):
        raise ValueError("Each music_editor must be a member of participants.newsroom")
    cfg = StationConfig(
        name=name, motto=motto, timezone=tz_name, outlet=outlet,
        language=language, country=country, device_name=device_name, script_delivery=script_delivery,
        review_repeated_questions=review_repeats,
        recover_unread_reviews=recover_reviews,
        explicit_panel_turns=explicit_panel_turns, review_prepared_replies=review_replies,
        require_station_music_choice=require_choice,
        station_music=station_music, prefer_auto_sources=prefer_auto_sources, one_play_per_day=one_play_per_day,
        listener_counts=listener_counts,
        song_cooldown_hours=cooldown, fallback_excerpt_cooldown_hours=excerpt_hours,
        repeat_break_music=repeat_break_music, recordings=recordings,
        same_recording_seconds=same_recording_seconds,
        unavailable_youtube_embeds=tuple(sorted(set(unavailable))),
        listener_promos=tuple(sorted(set(promos))),
        listener_promos_for_originals=promos_for_originals,
        pre_break_seconds=pre_break, max_pre_break_seconds=max_pre_break,
        break_reminder_seconds=break_reminder, standby_failover_seconds=standby_failover,
        standby_offer_timeout_seconds=standby_timeout, idle_spot_delay_seconds=idle_delay,
        panel_ask_timeout_seconds=panel_timeout, panel_buffer_seconds=panel_buffer,
        buffer_panel_after_song=buffer_returns,
        panel_start_seconds=panel_start,
        panel_idle_seconds=panel_idle, panel_followup_seconds=panel_followup, panel_review_seconds=panel_review,
        panel_pickup_hold_seconds=pickup_hold,
        notice_repeat_seconds=notice_repeat, timed_minutes=timed_minutes,
        timed_window_seconds=timed_window, timed_rest_seconds=timed_rest,
        decide_timeout_seconds=float(decide_timeout), request_hold_seconds=request_hold,
        reading_after_silence_seconds=reading_after_silence,
        handover_seconds=handover,
        voice_lookahead_seconds=voice_lookahead,
        tts_http_timeout_seconds=tts_http_timeout,
        dialogue_first_audio_timeout_seconds=dialogue_first_audio_timeout,
        ffmpeg_encode_timeout_seconds=ffmpeg_encode_timeout,
        local_tts_timeout_seconds=local_tts_timeout,
        speech_retry_seconds=speech_retry,
        max_consecutive_spots=max_spots, auto_dj_enabled=auto_dj, one_song_ahead=one_song_ahead,
        trust_cf_headers=trust_cf,
        allow_open_hosting=allow_open, default_host=default_host,
        credits=credits, speech=speech, local_voices=local_voices, hosts=hosts, panelists=panelists,
        standby_hosts=standby_hosts, newsroom=newsroom, channels=ch_tuple,
        calendar_editor=editor("calendar_editor"), news_editor=editor("news_editor"),
    )
    snapshot = cfg._revision_fields()
    for channel in snapshot["channels"]:
        for slot in channel["shows"]:
            if slot["music_editor"] is None:
                slot.pop("music_editor")
    if not buffer_returns:
        snapshot.pop("buffer_panel_after_song")
    if not panel_start:
        snapshot.pop("panel_start_seconds")
    if not promos:
        snapshot.pop("listener_promos")
    if not promos_for_originals:
        snapshot.pop("listener_promos_for_originals")
    if not require_choice:
        snapshot.pop("require_station_music_choice")
    if not cooldown:
        snapshot.pop("song_cooldown_hours")
    if same_recording_seconds == SAME_RECORDING_SECONDS:
        snapshot.pop("same_recording_seconds")
    if pickup_hold == PANEL_PICKUP_HOLD_SECONDS:
        snapshot.pop("panel_pickup_hold_seconds")
    if not timed_minutes:
        snapshot.pop("timed_minutes")
    if timed_window == TIMED_WINDOW_SECONDS:
        snapshot.pop("timed_window_seconds")
    if timed_rest == TIMED_REST_SECONDS:
        snapshot.pop("timed_rest_seconds")
    if decide_timeout == DECIDE_TIMEOUT_SECONDS:
        snapshot.pop("decide_timeout_seconds")
    if excerpt_hours is None:
        snapshot.pop("fallback_excerpt_cooldown_hours")
    if not unavailable:
        snapshot.pop("unavailable_youtube_embeds")
    if not local_voices:
        snapshot.pop("local_voices")
    if not speech:
        snapshot.pop("speech")
    return replace(cfg, revision=identity("station-config-v2", snapshot))
