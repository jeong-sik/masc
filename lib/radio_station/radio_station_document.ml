module Config = Radio_station_config
module Default = Radio_station_config.Default
module Json = Addon_records.Json
module Laws = Radio_schedule_laws

let text value = `String value
let optional = function Some value -> `String value | None -> `Null
let texts values = `List (List.map text values)
let texts_by_name pairs = `Assoc (List.map (fun (name, value) -> name, `String value) pairs)
let whole value = `Int value
let flag value = `Bool value

(* A setting the document leaves out while it has this value. *)
let unless default write key value = if value = default then [] else [ key, write value ]

let programme (show : Config.programme Laws.show) =
  let about = show.sh_about in
  `Assoc
    ([ "index", whole about.index; "start_hour", whole show.sh_start; "end_hour", whole show.sh_end;
       "title", text about.title; "host", optional show.sh_host; "credit", optional about.credit;
       "concept", text about.concept; "topic", text about.topic; "audience", text about.audience;
       "aim", text about.aim; "direction", text about.direction; "sound", text about.sound; "lens", text about.lens;
       "panelists", texts show.sh_panel; "review_music_breaks", flag about.review_music_breaks;
       "format", text (if show.sh_reads then "reading" else "hosted");
       "review_panel_sources", flag about.review_panel_sources ]
     @ unless None optional "music_editor" about.music_editor)

let for_a_presenter (station : Config.t) (show : Config.programme Laws.show) ~first ~past =
  let about = show.sh_about in
  let credit name = Option.value (List.assoc_opt name station.credits) ~default:name in
  let credited = match about.credit with
    | Some credit -> Some credit
    | None -> Option.map credit show.sh_host in
  let when_so said key = if said then [ key, flag true ] else [] in
  [ "index", whole about.index; "start", whole first; "end", whole past; "start_hour", whole show.sh_start;
    "end_hour", whole show.sh_end; "title", text about.title; "credit", optional credited;
    "concept", text about.concept; "topic", text about.topic; "aim", text about.aim; "sound", text about.sound;
    "panelist_credits", texts (List.map credit show.sh_panel) ]
  @ (if show.sh_reads then [ "format", text "reading" ] else [])
  @ [ "host", optional show.sh_host; "audience", text about.audience; "direction", text about.direction;
      "lens", text about.lens; "panelists", texts show.sh_panel ]
  @ when_so about.review_music_breaks "review_music_breaks"
  @ when_so about.review_panel_sources "review_panel_sources"

let channel (channel : Config.channel) =
  `Assoc
    ([ "id", text channel.id; "name", text channel.name; "frequency", text channel.frequency;
       "description", text channel.description; "default_host", optional channel.air.ch_default;
       "enabled", flag channel.air.ch_enabled; "dynamic", flag channel.pop_up;
       "shows", `List (List.map programme channel.air.ch_shows) ]
     @ unless None optional "brief_editor" channel.brief_editor)

let route (route : Config.route) =
  let written ?voice ?version ?timeout_seconds model =
    `Assoc [ "model", text model; "voice", optional voice; "version", optional version;
             "timeout_seconds", Option.fold ~none:`Null ~some:whole timeout_seconds ] in
  match route with
  | Runtime -> written "runtime"
  | Eleven_flash voice -> written ?voice "eleven_flash_v2_5"
  | Eleven_turbo voice -> written ?voice "eleven_v4_turbo"
  | Supertonic voice -> written ?voice "supertonic"
  | Local { model; voice; version; timeout_seconds } -> written ~voice ~version ~timeout_seconds model

let speech (speech : Config.speech) =
  `Assoc [ "dialect", optional speech.dialect; "direction", optional speech.direction;
           "models", `List (List.map route speech.models);
           "backchannel_models", `List (List.map route speech.backchannel_models) ]

let voice_engine (engine : Config.voice_engine) =
  `Assoc [ "label", text engine.label; "voices", texts_by_name engine.voices; "version", text engine.version;
           "timeout_seconds", whole engine.timeout_seconds ]

let studio_port (port : Config.studio_port) =
  `Assoc [ "binding", text port.binding; "label", text port.label; "direction", optional port.direction ]

let recording (recording : Config.recording) =
  let id = Radio_station_track.to_string in
  let pins = List.map (fun (track, sha256) -> id track, sha256) recording.local_sha256 in
  `Assoc [ "tracks", texts (List.map id recording.tracks); "local_sha256", texts_by_name pins ]

let named write pairs = `Assoc (List.map (fun (name, value) -> name, write value) pairs)

let to_json (station : Config.t) =
  `Assoc
    ([ "name", text station.name; "motto", text station.motto; "timezone", text station.timezone;
       "outlet", text station.outlet; "language", text station.language; "country", text station.country;
       "device_name", text station.device_name;
       "script_delivery", text (match station.script_delivery with Scripted -> "scripted" | Ad_lib -> "ad_lib");
       "review_repeated_questions", flag station.review_repeated_questions;
       "recover_unread_reviews", flag station.recover_unread_reviews;
       "explicit_panel_turns", flag station.explicit_panel_turns;
       "review_prepared_replies", flag station.review_prepared_replies;
       "station_music", (match station.station_music with
         | Always -> `Bool true | Never -> `Bool false | On_failure -> `String "on_failure");
       "prefer_auto_sources", flag station.prefer_auto_sources;
       "listener_counts", (match station.listener_counts with
         | None -> `Null
         | Some { period; tabs } -> `Assoc [ "period", whole period; "tabs", whole tabs ]);
       "one_play_per_day", flag station.one_play_per_day; "repeat_break_music", flag station.repeat_break_music;
       "recordings", `List (List.map recording station.recordings);
       "pre_break_seconds", whole station.pre_break_seconds;
       "max_pre_break_seconds", whole station.max_pre_break_seconds;
       "break_reminder_seconds", whole station.break_reminder_seconds;
       "standby_failover_seconds", whole station.standby_failover_seconds;
       "standby_offer_timeout_seconds", whole station.standby_offer_timeout_seconds;
       "idle_spot_delay_seconds", whole station.idle_spot_delay_seconds;
       "notice_repeat_seconds", whole station.notice_repeat_seconds;
       "request_hold_seconds", whole station.request_hold_seconds;
       "reading_after_silence_seconds", whole station.reading_after_silence_seconds;
       "panel_ask_timeout_seconds", whole station.panel_ask_timeout_seconds;
       "panel_buffer_seconds", whole station.panel_buffer_seconds;
       "panel_idle_seconds", whole station.panel_idle_seconds;
       "panel_followup_seconds", whole station.panel_followup_seconds;
       "panel_review_seconds", whole station.panel_review_seconds;
       "max_consecutive_spots", whole station.max_consecutive_spots; "auto_dj_enabled", flag station.auto_dj_enabled;
       "one_song_ahead", flag station.one_song_ahead; "trust_cf_headers", flag station.trust_cf_headers;
       "allow_open_hosting", flag station.allow_open_hosting; "default_host", optional station.default_host;
       "credits", texts_by_name station.credits; "hosts", texts station.hosts; "panelists", texts station.panelists;
       "standby_hosts", texts station.standby_hosts; "newsroom", texts station.newsroom;
       "channels", `List (List.map channel station.channels); "revision", text "";
       "calendar_editor", optional station.calendar_editor; "news_editor", optional station.news_editor ]
     @ unless false flag "buffer_panel_after_song" station.buffer_panel_after_song
     @ unless 0 whole "panel_start_seconds" station.panel_start_seconds
     @ unless [] texts "listener_promos" station.listener_promos
     @ unless false flag "listener_promos_for_originals" station.listener_promos_for_originals
     @ unless false flag "require_station_music_choice" station.require_station_music_choice
     @ unless 0 whole "song_cooldown_hours" station.song_cooldown_hours
     @ unless Default.same_recording_seconds whole "same_recording_seconds" station.same_recording_seconds
     @ unless Default.panel_pickup_hold_seconds whole "panel_pickup_hold_seconds" station.panel_pickup_hold_seconds
     @ unless [] (fun minutes -> `List (List.map whole minutes)) "timed_minutes" station.timed_minutes
     @ unless Default.timed_window_seconds whole "timed_window_seconds" station.timed_window_seconds
     @ unless Default.timed_rest_seconds whole "timed_rest_seconds" station.timed_rest_seconds
     @ unless Default.decide_timeout_seconds (fun value -> `Float value) "decide_timeout_seconds"
         station.decide_timeout_seconds
     @ (match station.fallback_excerpt_cooldown_hours with
        | None -> []
        | Some hours -> [ "fallback_excerpt_cooldown_hours", whole hours ])
     @ unless [] (named studio_port) "studio" station.studio
     @ unless [] texts "unavailable_youtube_embeds" station.unavailable_youtube_embeds
     @ unless [] (named voice_engine) "local_voices" station.local_voices
     @ unless [] (named speech) "speech" station.speech
     @ unless Default.handover_seconds whole "handover_seconds" station.handover_seconds
     @ unless Default.voice_lookahead_seconds whole "voice_lookahead_seconds" station.voice_lookahead_seconds
     @ unless Default.tts_http_timeout_seconds whole "tts_http_timeout_seconds" station.tts_http_timeout_seconds
     @ unless Default.dialogue_first_audio_timeout_seconds whole "dialogue_first_audio_timeout_seconds"
         station.dialogue_first_audio_timeout_seconds
     @ unless Default.ffmpeg_encode_timeout_seconds whole "ffmpeg_encode_timeout_seconds"
         station.ffmpeg_encode_timeout_seconds
     @ unless Default.local_tts_timeout_seconds whole "local_tts_timeout_seconds" station.local_tts_timeout_seconds
     @ unless Default.speech_retry_seconds whole "speech_retry_seconds" station.speech_retry_seconds)

let revision station =
  Result.map_error Json.describe (Json.digest (`List [ `String "station-config-v2"; to_json station ]))
