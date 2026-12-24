module Laws = Radio_schedule_laws
module Text = Radio_station_text

type delivery = Scripted | Ad_lib

type station_music = Always | Never | On_failure

type voice_engine = {
  label : string;
  voices : (string * string) list;
  version : string;
  timeout_seconds : int;
}

type route =
  | Runtime
  | Eleven_flash of string option
  | Eleven_turbo of string option
  | Supertonic of string option
  | Local of { model : string; voice : string; version : string; timeout_seconds : int }

type speech = {
  dialect : string option;
  direction : string option;
  models : route list;
  backchannel_models : route list;
}

type studio_port = { binding : string; label : string; direction : string option }

type recording = {
  tracks : string list;
  local_sha256 : (string * string) list;
}

type listener_limits = { period : int; tabs : int }

type programme = {
  index : int;
  title : string;
  credit : string option;
  concept : string;
  topic : string;
  audience : string;
  aim : string;
  direction : string;
  sound : string;
  lens : string;
  review_music_breaks : bool;
  review_panel_sources : bool;
  music_editor : string option;
}

type channel = {
  id : string;
  name : string;
  frequency : string;
  description : string;
  brief_editor : string option;
  air : programme Radio_schedule_laws.channel;
}

type t = {
  name : string;
  motto : string;
  timezone : string;
  zone : Iana_zone.t;
  outlet : string;
  language : string;
  country : string;
  device_name : string;
  script_delivery : delivery;
  review_repeated_questions : bool;
  recover_unread_reviews : bool;
  explicit_panel_turns : bool;
  review_prepared_replies : bool;
  station_music : station_music;
  require_station_music_choice : bool;
  listener_promos : string list;
  listener_promos_for_originals : bool;
  prefer_auto_sources : bool;
  listener_counts : listener_limits option;
  unavailable_youtube_embeds : string list;
  one_play_per_day : bool;
  song_cooldown_hours : int;
  fallback_excerpt_cooldown_hours : int option;
  repeat_break_music : bool;
  recordings : recording list;
  same_recording_seconds : int;
  pre_break_seconds : int;
  max_pre_break_seconds : int;
  break_reminder_seconds : int;
  standby_failover_seconds : int;
  standby_offer_timeout_seconds : int;
  idle_spot_delay_seconds : int;
  notice_repeat_seconds : int;
  timed_minutes : int list;
  timed_window_seconds : int;
  timed_rest_seconds : int;
  decide_timeout_seconds : float;
  request_hold_seconds : int;
  panel_pickup_hold_seconds : int;
  reading_after_silence_seconds : int;
  handover_seconds : int;
  voice_lookahead_seconds : int;
  tts_http_timeout_seconds : int;
  dialogue_first_audio_timeout_seconds : int;
  ffmpeg_encode_timeout_seconds : int;
  local_tts_timeout_seconds : int;
  speech_retry_seconds : int;
  panel_ask_timeout_seconds : int;
  panel_buffer_seconds : int;
  buffer_panel_after_song : bool;
  panel_idle_seconds : int;
  panel_start_seconds : int;
  panel_followup_seconds : int;
  panel_review_seconds : int;
  max_consecutive_spots : int;
  auto_dj_enabled : bool;
  one_song_ahead : bool;
  trust_cf_headers : bool;
  allow_open_hosting : bool;
  default_host : string option;
  credits : (string * string) list;
  studio : (string * studio_port) list;
  speech : (string * speech) list;
  local_voices : (string * voice_engine) list;
  hosts : string list;
  panelists : string list;
  standby_hosts : string list;
  newsroom : string list;
  calendar_editor : string option;
  news_editor : string option;
  channels : channel list;
}

module Default = struct
  let same_recording_seconds = 1
  let timed_window_seconds = 8 * 60
  let timed_rest_seconds = 4 * 3600
  let decide_timeout_seconds = 0.2
  let panel_pickup_hold_seconds = 30
  let handover_seconds = 4 * 60
  let voice_lookahead_seconds = 20
  let tts_http_timeout_seconds = 25
  let dialogue_first_audio_timeout_seconds = 5
  let ffmpeg_encode_timeout_seconds = 20
  let local_tts_timeout_seconds = 45
  let speech_retry_seconds = 30
end

let ( let* ) = Result.bind
let error form = Printf.ksprintf Result.error form

(* What a TOML value is. *)

let text_of = function
  | Otoml.TomlString value -> Some value
  | Otoml.(TomlInteger _ | TomlFloat _ | TomlBoolean _ | TomlOffsetDateTime _ | TomlLocalDateTime _ | TomlLocalDate _
          | TomlLocalTime _ | TomlArray _ | TomlTable _ | TomlInlineTable _ | TomlTableArray _) -> None

let whole_of = function
  | Otoml.TomlInteger value -> Some value
  | Otoml.(TomlString _ | TomlFloat _ | TomlBoolean _ | TomlOffsetDateTime _ | TomlLocalDateTime _ | TomlLocalDate _
          | TomlLocalTime _ | TomlArray _ | TomlTable _ | TomlInlineTable _ | TomlTableArray _) -> None

let number_of = function
  | Otoml.TomlInteger value -> Some (Float.of_int value)
  | Otoml.TomlFloat value -> Some value
  | Otoml.(TomlString _ | TomlBoolean _ | TomlOffsetDateTime _ | TomlLocalDateTime _ | TomlLocalDate _
          | TomlLocalTime _ | TomlArray _ | TomlTable _ | TomlInlineTable _ | TomlTableArray _) -> None

let flag_of = function
  | Otoml.TomlBoolean value -> Some value
  | Otoml.(TomlString _ | TomlInteger _ | TomlFloat _ | TomlOffsetDateTime _ | TomlLocalDateTime _ | TomlLocalDate _
          | TomlLocalTime _ | TomlArray _ | TomlTable _ | TomlInlineTable _ | TomlTableArray _) -> None

let items_of = function
  | Otoml.(TomlArray values | TomlTableArray values) -> Some values
  | Otoml.(TomlString _ | TomlInteger _ | TomlFloat _ | TomlBoolean _ | TomlOffsetDateTime _ | TomlLocalDateTime _
          | TomlLocalDate _ | TomlLocalTime _ | TomlTable _ | TomlInlineTable _) -> None

let fields_of = function
  | Otoml.(TomlTable fields | TomlInlineTable fields) -> Some fields
  | Otoml.(TomlString _ | TomlInteger _ | TomlFloat _ | TomlBoolean _ | TomlOffsetDateTime _ | TomlLocalDateTime _
          | TomlLocalDate _ | TomlLocalTime _ | TomlArray _ | TomlTableArray _) -> None

(* Tables. [place] names one in an error. *)

type table = { place : string; fields : (string * Otoml.t) list }

let whole_file = "station.toml"

let table place value = match fields_of value with
  | Some fields -> Ok { place; fields }
  | None -> error "%s must be a table" place

let find table key = List.assoc_opt key table.fields

(* A table inside another; one that is left out has nothing in it. *)
let inside outer key =
  let place = if String.equal outer.place whole_file then key else outer.place ^ "." ^ key in
  match find outer key with
  | None -> Ok { place; fields = [] }
  | Some value -> table place value

let only allowed table =
  match List.filter (fun (key, _) -> not (List.mem key allowed)) table.fields with
  | [] -> Ok ()
  | unknown ->
    error "%s does not know %s" table.place (String.concat ", " (List.sort String.compare (List.map fst unknown)))

let whole ?(least = 0) ~most ~default table key = match Option.map whole_of (find table key) with
  | None -> Ok default
  | Some (Some value) when least <= value && value <= most -> Ok value
  | Some (Some _ | None) -> error "%s.%s must be an integer between %d and %d" table.place key least most

let flag ?(default = false) table key = match Option.map flag_of (find table key) with
  | None -> Ok default
  | Some (Some value) -> Ok value
  | Some None -> error "%s.%s must be true or false" table.place key

let read_text place read value = match text_of value with
  | Some value -> Result.map_error (fun reason -> place ^ " " ^ reason) (read value)
  | None -> error "%s must be text" place

let required read table key = match find table key with
  | Some value -> read_text (table.place ^ "." ^ key) read value
  | None -> error "%s has no %s" table.place key

let given read table key = match find table key with
  | Some value -> Result.map Option.some (read_text (table.place ^ "." ^ key) read value)
  | None -> Ok None

(* An empty text counts as left out. *)
let filled read table key = match Option.map text_of (find table key) with
  | None | Some (Some "") -> Ok None
  | Some (Some _ | None) -> given read table key

let filled_or default read table key = Result.map (Option.value ~default) (filled read table key)
let given_or default read table key = Result.map (Option.value ~default) (given read table key)

let items table key = match Option.map items_of (find table key) with
  | None -> Ok []
  | Some (Some values) -> Ok values
  | Some None -> error "%s.%s must be a list" table.place key

let texts read table key =
  let* values = items table key in
  Masc_result_list.map (read_text (table.place ^ "." ^ key) read) values

(* The entries of a table whose keys are names. *)
let entries read_key read_value table =
  Masc_result_list.map (fun (key, value) ->
    let place = table.place ^ "." ^ key in
    let* name = Result.map_error (fun reason -> place ^ " " ^ reason) (read_key key) in
    let* value = read_value place value in
    Ok (name, value)) table.fields

let plain most = Text.plain ~most
let spoken most = Text.spoken ~most

(* Programmes *)

let programme_keys =
  [ "index"; "start_hour"; "end_hour"; "title"; "host"; "credit"; "concept"; "topic"; "audience"; "aim"; "direction";
    "sound"; "lens"; "panelists"; "review_music_breaks"; "format"; "music_editor"; "review_panel_sources" ]

let hour ~least ~most table key = match find table key with
  | None -> error "%s has no %s" table.place key
  | Some _ -> whole ~least ~most ~default:least table key

let reads entry =
  let read = function
    | "hosted" -> Ok false
    | "reading" -> Ok true
    | _ -> Error "must be \"hosted\" or \"reading\"" in
  given_or false read entry "format"

let programme ~default_host place position entry =
  let* entry = table (Printf.sprintf "%s.shows[%d]" place position) entry in
  let* () = only programme_keys entry in
  let* sh_start = hour ~least:0 ~most:23 entry "start_hour" in
  let* sh_end = hour ~least:1 ~most:24 entry "end_hour" in
  let* index = whole ~most:999 ~default:position entry "index" in
  let* sh_reads = reads entry in
  let* host = filled Text.handle entry "host" in
  let* sh_panel = texts Text.handle entry "panelists" in
  let* title = required (plain 120) entry "title" in
  let* credit = filled (plain 40) entry "credit" in
  let* concept = filled_or "" (plain 160) entry "concept" in
  let* topic = filled_or "" (plain 240) entry "topic" in
  let* audience = filled_or "" (plain 160) entry "audience" in
  let* aim = filled_or "" (plain 240) entry "aim" in
  let* direction = filled_or "" (plain 400) entry "direction" in
  let* sound = filled_or "" (plain 120) entry "sound" in
  let* lens = filled_or "" (plain 160) entry "lens" in
  let* review_music_breaks = flag entry "review_music_breaks" in
  let* review_panel_sources = flag entry "review_panel_sources" in
  let* music_editor = given Text.handle entry "music_editor" in
  let presented =
    Option.is_some host || sh_panel <> [] || Option.is_some music_editor || review_music_breaks
    || review_panel_sources in
  if sh_reads && presented then
    error "%s is a reading: it takes no host, panelists, music editor or review" entry.place
  else
    let sh_host = if sh_reads then None else if Option.is_some host then host else default_host in
    let sh_about : programme =
      { index; title; credit; concept; topic; audience; aim; direction; sound; lens; review_music_breaks;
        review_panel_sources; music_editor } in
    Ok { Laws.sh_start; sh_end; sh_reads; sh_host; sh_panel; sh_about }

let programmes ~default_host place entries =
  let* shows = Masc_result_list.mapi (programme ~default_host place) entries in
  (* Each is asked together with the ones before it, so the error can name it. *)
  let add earlier (show : programme Laws.show) =
    let* earlier = earlier in
    if not (Laws.schedule_ok (show :: earlier)) then
      error "%s: \"%s\" ends before it starts or shares an hour with another programme" place show.sh_about.title
    else if List.exists (fun (other : programme Laws.show) -> other.sh_about.index = show.sh_about.index) earlier then
      error "%s: two programmes have the index %d" place show.sh_about.index
    else Ok (show :: earlier) in
  let* shows = List.fold_left add (Ok []) shows in
  let by_hour (a : programme Laws.show) (b : programme Laws.show) = Int.compare a.sh_start b.sh_start in
  Ok (List.sort by_hour shows)

(* Channels *)

let channel_keys = [ "id"; "name"; "frequency"; "description"; "default_host"; "enabled"; "shows"; "brief_editor" ]

let channel position entry =
  let* entry = table (Printf.sprintf "channels[%d]" position) entry in
  let* () = only channel_keys entry in
  let* id = required Text.slug entry "id" in
  let* name = required (plain 80) entry "name" in
  let* frequency = filled_or (Printf.sprintf "CH %d" (position + 1)) (plain 24) entry "frequency" in
  let* description = filled_or "" (plain 180) entry "description" in
  let* ch_default = filled Text.handle entry "default_host" in
  let* ch_enabled = flag ~default:true entry "enabled" in
  let* brief_editor = given Text.handle entry "brief_editor" in
  let* shows = items entry "shows" in
  let* ch_shows = programmes ~default_host:ch_default entry.place shows in
  Ok { id; name; frequency; description; brief_editor; air = { Laws.ch_enabled; ch_default; ch_shows } }

let channels document ~name ~default_host =
  match find document "channels", find document "shows" with
  | Some _, Some _ -> error "station.toml takes either channels or shows, not both"
  | None, (Some _ | None) ->
    let* shows = items document "shows" in
    let* ch_shows = programmes ~default_host whole_file shows in
    let air = { Laws.ch_enabled = true; ch_default = default_host; ch_shows } in
    Ok [ { id = "main"; name; frequency = "CH 1"; description = ""; brief_editor = None; air } ]
  | Some _, None ->
    let* entries = items document "channels" in
    let* channels = Masc_result_list.mapi channel entries in
    let ids = List.map (fun (channel : channel) -> channel.id) channels in
    if channels = [] then error "station.toml.channels is empty"
    else match Addon_records.Json.repeated ids with
      | Some id -> error "two channels have the id %s" id
      | None -> Ok channels

let nobody_twice channels =
  match Laws.double_booked (List.map (fun channel -> channel.air) channels) with
  | None -> Ok ()
  | Some (hour, host) -> error "%s presents two channels at %02d:00" host hour

(* Speech *)

let runtime = "runtime"
let eleven_flash = "eleven_flash_v2_5"
let eleven_turbo = "eleven_v4_turbo"
let supertonic = "supertonic"

let route_name = function
  | Runtime -> runtime
  | Eleven_flash _ -> eleven_flash
  | Eleven_turbo _ -> eleven_turbo
  | Supertonic _ -> supertonic
  | Local { model; _ } -> model

let voice_engine place value =
  let* entry = table place value in
  let* () = only [ "label"; "voices"; "version"; "timeout_seconds" ] entry in
  let* voices = inside entry "voices" in
  let* voices = entries Text.handle (fun place value -> read_text place (spoken 80) value) voices in
  let* label = given (spoken 80) entry "label" in
  let* version = given_or "v1" Text.handle entry "version" in
  let* timeout_seconds = whole ~least:1 ~most:900 ~default:30 entry "timeout_seconds" in
  if voices = [] then error "%s names no voices" place else Ok (label, voices, version, timeout_seconds)

let voice_engines table =
  let named name =
    let* name = Text.slug name in
    if List.mem name [ runtime; eleven_flash; eleven_turbo; supertonic ] then Error "is the name of another model"
    else Ok name in
  let* engines = entries named voice_engine table in
  Masc_result_list.map (fun (name, (label, voices, version, timeout_seconds)) ->
    let* label = match label with Some label -> Ok label | None -> spoken 80 name in
    Ok (name, { label; voices; version; timeout_seconds })) engines

let route engines place choice =
  let* model, voice = match text_of choice with
    | Some model -> Ok (model, None)
    | None ->
      let* choice = table place choice in
      let* () = only [ "model"; "voice" ] choice in
      let* model = required Result.ok choice "model" in
      let* voice = given Result.ok choice "voice" in
      Ok (model, voice) in
  let named read = match voice with
    | None -> Ok None
    | Some voice -> Result.map Option.some (Result.map_error (fun reason -> place ^ " voice " ^ reason) (read voice)) in
  match List.assoc_opt model engines with
  | Some engine ->
    (match voice with
     | Some voice when List.mem_assoc voice engine.voices ->
       Ok (Local { model; voice; version = engine.version; timeout_seconds = engine.timeout_seconds })
     | Some _ | None -> error "%s: %s has no such voice" place model)
  | None ->
    if String.equal model runtime then
      (if Option.is_none voice then Ok Runtime else error "%s: runtime uses the speaker's own voice" place)
    else if String.equal model eleven_flash then Result.map (fun voice -> Eleven_flash voice) (named Text.handle)
    else if String.equal model eleven_turbo then Result.map (fun voice -> Eleven_turbo voice) (named Text.handle)
    else if String.equal model supertonic then
      Result.map (fun voice -> Supertonic voice) (named Text.supertonic_voice)
    else error "%s: %s is not a speech model of this station" place model

let routes engines entry key = match find entry key with
  | None -> Ok []
  | Some _ ->
    let place = entry.place ^ "." ^ key in
    let* choices = items entry key in
    let* routes = Masc_result_list.map (route engines place) choices in
    if routes = [] then error "%s is empty" place
    else match Addon_records.Json.repeated (List.map route_name routes) with
      | Some model -> error "%s names %s twice" place model
      | None -> Ok routes

let speech engines place value =
  let* entry = table place value in
  let* () = only [ "dialect"; "direction"; "models"; "backchannel_models"; "supertonic_voice" ] entry in
  let* dialect = given (spoken 80) entry "dialect" in
  let* direction = given (spoken 480) entry "direction" in
  let* models = routes engines entry "models" in
  let* backchannel_models = routes engines entry "backchannel_models" in
  let* preset = given Text.supertonic_voice entry "supertonic_voice" in
  let* models = match preset with
    | None -> Ok models
    | Some _ when List.mem (Supertonic None) models ->
      Ok (List.map (fun route -> if route = Supertonic None then Supertonic preset else route) models)
    | Some _ -> error "%s.supertonic_voice needs supertonic in models, without a voice there" place in
  if backchannel_models <> [] && models = [] then error "%s.backchannel_models needs models" place
  else Ok { dialect; direction; models; backchannel_models }

(* The other tables *)

let studio_port place value =
  let* entry = table place value in
  let* () = only [ "label"; "direction" ] entry in
  let* label = required (plain 80) entry "label" in
  let* direction = given (spoken 480) entry "direction" in
  Ok (label, direction)

let studio table =
  let* roles = entries Text.slug studio_port table in
  let* ports = Masc_result_list.map (fun (role, (label, direction)) ->
    let* binding = Text.port "studio" role in
    Ok (role, { binding; label; direction })) roles in
  match Addon_records.Json.repeated (List.map (fun (_, port) -> port.binding) ports) with
  | Some binding -> error "two studio roles share the output %s" binding
  | None -> Ok ports

let recording position entry =
  let* entry = table (Printf.sprintf "recordings[%d]" position) entry in
  let* () = only [ "tracks"; "local_sha256" ] entry in
  let* tracks = texts Text.catalog_id entry "tracks" in
  let* pins = inside entry "local_sha256" in
  let* local_sha256 = entries Result.ok (fun place value -> read_text place Text.sha256 value) pins in
  let sorted names = List.sort_uniq String.compare names in
  if List.compare_length_with tracks 2 < 0 then error "%s needs at least two tracks" entry.place
  else if sorted (List.map fst local_sha256) <> sorted (List.filter Text.is_local_file tracks) then
    error "%s.local_sha256 must name each local file among its tracks, and nothing else" entry.place
  else Ok { tracks; local_sha256 }

let recordings document =
  let* entries = items document "recordings" in
  let* recordings = Masc_result_list.mapi recording entries in
  match Addon_records.Json.repeated (List.concat_map (fun recording -> recording.tracks) recordings) with
  | Some track -> error "%s is in recordings twice" track
  | None -> Ok recordings

let country value =
  let* value = Text.plain ~most:8 value in
  let letter = function 'A' .. 'Z' -> true | _ -> false in
  let value = String.uppercase_ascii value in
  if String.length value = 2 && String.for_all letter value then Ok value
  else Error "must be a two-letter ISO country code"

let timed_minutes station ~window =
  let place = "station.timed_minutes" in
  let* values = items station "timed_minutes" in
  let* minutes = Masc_result_list.map (fun value -> match whole_of value with
    | Some minute when 0 <= minute && minute < 60 -> Ok minute
    | Some _ | None -> error "%s must list minutes from 0 to 59" place) values in
  let minutes = List.sort Int.compare minutes in
  if Laws.minutes_ok window minutes then Ok minutes
  else error "%s must leave more than timed_window_seconds between two" place

let listener_counts station = match find station "listener_report_seconds", find station "listener_tab_limit" with
  | None, None -> Ok None
  | Some _, Some _ ->
    let* period = whole ~least:60 ~most:600 ~default:60 station "listener_report_seconds" in
    let* tabs = whole ~least:1 ~most:10_000 ~default:1 station "listener_tab_limit" in
    Ok (Some { period; tabs })
  | Some _, None | None, Some _ -> error "station.listener_report_seconds and listener_tab_limit go together"

let decide_timeout station = match Option.map number_of (find station "decide_timeout_seconds") with
  | None -> Ok Default.decide_timeout_seconds
  | Some (Some value) when 0. < value && value <= Default.decide_timeout_seconds -> Ok value
  | Some (Some _ | None) ->
    error "station.decide_timeout_seconds must be above 0 and at most %g" Default.decide_timeout_seconds

let station_music station = match find station "station_music" with
  | None -> Ok Always
  | Some value ->
    (match flag_of value, text_of value with
     | Some true, _ -> Ok Always
     | Some false, _ -> Ok Never
     | None, Some "on_failure" -> Ok On_failure
     | None, (Some _ | None) -> error "station.station_music must be true, false or \"on_failure\"")

let script_delivery station =
  let read = function
    | "ad_lib" -> Ok Ad_lib
    | "scripted" -> Ok Scripted
    | _ -> Error "must be \"ad_lib\" or \"scripted\"" in
  given_or Ad_lib read station "script_delivery"

let editors ~newsroom participants channels =
  let member place name =
    if List.mem name newsroom then Ok () else error "%s: %s is not in participants.newsroom" place name in
  let role key =
    let* name = given Text.handle participants key in
    let* () = Masc_result_list.iter (member ("participants." ^ key)) (Option.to_list name) in
    Ok name in
  let* calendar_editor = role "calendar_editor" in
  let* news_editor = role "news_editor" in
  let* () = Masc_result_list.iter (fun (channel : channel) ->
    let music_editor (show : programme Laws.show) = Option.to_list show.sh_about.music_editor in
    Masc_result_list.iter (member channel.id)
      (Option.to_list channel.brief_editor @ List.concat_map music_editor channel.air.ch_shows)) channels in
  Ok (calendar_editor, news_editor)

let document_keys = [ "station"; "participants"; "channels"; "shows"; "recordings"; "local_voices"; "studio" ]

let participant_keys =
  [ "hosts"; "panelists"; "standby_hosts"; "newsroom"; "credits"; "speech"; "calendar_editor"; "news_editor" ]

let station_keys =
  [ "name"; "motto"; "timezone"; "outlet"; "language"; "country"; "device_name"; "pre_break_seconds";
    "max_pre_break_seconds"; "break_reminder_seconds"; "standby_failover_seconds"; "standby_offer_timeout_seconds";
    "idle_spot_delay_seconds"; "notice_repeat_seconds"; "timed_minutes"; "timed_window_seconds"; "timed_rest_seconds";
    "decide_timeout_seconds"; "request_hold_seconds"; "reading_after_silence_seconds"; "handover_seconds";
    "voice_lookahead_seconds"; "tts_http_timeout_seconds"; "dialogue_first_audio_timeout_seconds";
    "ffmpeg_encode_timeout_seconds"; "local_tts_timeout_seconds"; "speech_retry_seconds"; "panel_ask_timeout_seconds";
    "panel_buffer_seconds"; "panel_idle_seconds"; "panel_start_seconds"; "panel_followup_seconds";
    "panel_review_seconds"; "buffer_panel_after_song"; "panel_pickup_hold_seconds"; "review_repeated_questions";
    "recover_unread_reviews"; "explicit_panel_turns"; "review_prepared_replies"; "require_station_music_choice";
    "max_consecutive_spots"; "auto_dj_enabled"; "one_song_ahead"; "trust_cf_headers"; "allow_open_hosting";
    "default_host"; "script_delivery"; "station_music"; "one_play_per_day"; "repeat_break_music"; "prefer_auto_sources";
    "unavailable_youtube_embeds"; "song_cooldown_hours"; "fallback_excerpt_cooldown_hours"; "listener_promos";
    "listener_promos_for_originals"; "listener_report_seconds"; "listener_tab_limit"; "same_recording_seconds" ]

let station_name = "MASC Radio"

let of_document document =
  let* () = only document_keys document in
  let* station = inside document "station" in
  let* () = only station_keys station in
  let* name = given_or station_name (plain 80) station "name" in
  let* motto = filled_or "" (plain 180) station "motto" in
  let* timezone = given_or "UTC" (plain 64) station "timezone" in
  let* zone = Result.map_error (fun reason -> "station.timezone: " ^ reason) (Iana_zone.load timezone) in
  let* outlet = filled_or "" Text.https_url station "outlet" in
  let* language = given_or "ko" (plain 12) station "language" in
  let* country = given_or "US" country station "country" in
  let* device_name = given (plain 64) station "device_name" in
  let* device_name = match device_name with
    | Some device_name -> Ok device_name
    | None -> Result.map_error (fun reason -> "station.name, shown as the device's name, " ^ reason) (plain 64 name) in
  let* script_delivery = script_delivery station in
  let* review_repeated_questions = flag station "review_repeated_questions" in
  let* recover_unread_reviews = flag station "recover_unread_reviews" in
  let* explicit_panel_turns = flag station "explicit_panel_turns" in
  let* review_prepared_replies = flag station "review_prepared_replies" in
  let* station_music = station_music station in
  let* require_station_music_choice = flag station "require_station_music_choice" in
  let* listener_promos = texts Text.sha256 station "listener_promos" in
  let* listener_promos_for_originals = flag station "listener_promos_for_originals" in
  let* prefer_auto_sources = flag station "prefer_auto_sources" in
  let* listener_counts = listener_counts station in
  let* unavailable = texts Text.video_id station "unavailable_youtube_embeds" in
  let* one_play_per_day = flag station "one_play_per_day" in
  let* song_cooldown_hours = whole ~most:max_int ~default:0 station "song_cooldown_hours" in
  let* fallback_excerpt_cooldown_hours =
    if Option.is_none (find station "fallback_excerpt_cooldown_hours") then Ok None
    else Result.map Option.some (whole ~most:max_int ~default:0 station "fallback_excerpt_cooldown_hours") in
  let* repeat_break_music = flag ~default:true station "repeat_break_music" in
  let* same_recording_seconds =
    whole ~most:10 ~default:Default.same_recording_seconds station "same_recording_seconds" in
  let* pre_break_seconds = whole ~least:15 ~most:600 ~default:180 station "pre_break_seconds" in
  let* max_pre_break_seconds =
    whole ~least:pre_break_seconds ~most:600 ~default:(max pre_break_seconds 240) station "max_pre_break_seconds" in
  let* break_reminder_seconds = whole ~most:300 ~default:75 station "break_reminder_seconds" in
  let* standby_failover_seconds = whole ~most:600 ~default:90 station "standby_failover_seconds" in
  let* standby_offer_timeout_seconds =
    whole ~least:30 ~most:600 ~default:120 station "standby_offer_timeout_seconds" in
  let* idle_spot_delay_seconds = whole ~least:2 ~most:120 ~default:12 station "idle_spot_delay_seconds" in
  let* notice_repeat_seconds = whole ~most:3600 ~default:0 station "notice_repeat_seconds" in
  let* timed_window_seconds =
    whole ~least:60 ~most:1800 ~default:Default.timed_window_seconds station "timed_window_seconds" in
  let* timed_rest_seconds = whole ~most:86_400 ~default:Default.timed_rest_seconds station "timed_rest_seconds" in
  let* timed_minutes = timed_minutes station ~window:timed_window_seconds in
  let* decide_timeout_seconds = decide_timeout station in
  let* request_hold_seconds = whole ~least:1 ~most:3600 ~default:180 station "request_hold_seconds" in
  let* panel_pickup_hold_seconds =
    whole ~least:1 ~most:3600 ~default:Default.panel_pickup_hold_seconds station "panel_pickup_hold_seconds" in
  let* reading_after_silence_seconds =
    whole ~least:60 ~most:3600 ~default:300 station "reading_after_silence_seconds" in
  let* handover_seconds = whole ~least:30 ~most:900 ~default:Default.handover_seconds station "handover_seconds" in
  let* voice_lookahead_seconds =
    whole ~least:5 ~most:120 ~default:Default.voice_lookahead_seconds station "voice_lookahead_seconds" in
  let* tts_http_timeout_seconds =
    whole ~least:5 ~most:120 ~default:Default.tts_http_timeout_seconds station "tts_http_timeout_seconds" in
  let* dialogue_first_audio_timeout_seconds =
    whole ~least:1 ~most:60 ~default:Default.dialogue_first_audio_timeout_seconds station
      "dialogue_first_audio_timeout_seconds" in
  let* ffmpeg_encode_timeout_seconds =
    whole ~least:5 ~most:120 ~default:Default.ffmpeg_encode_timeout_seconds station "ffmpeg_encode_timeout_seconds" in
  let* local_tts_timeout_seconds =
    whole ~least:5 ~most:900 ~default:Default.local_tts_timeout_seconds station "local_tts_timeout_seconds" in
  let* speech_retry_seconds =
    whole ~least:5 ~most:600 ~default:Default.speech_retry_seconds station "speech_retry_seconds" in
  let* panel_ask_timeout_seconds = whole ~least:30 ~most:900 ~default:120 station "panel_ask_timeout_seconds" in
  let* panel_buffer_seconds = whole ~most:900 ~default:0 station "panel_buffer_seconds" in
  let* buffer_panel_after_song = flag station "buffer_panel_after_song" in
  let* panel_idle_seconds = whole ~most:900 ~default:0 station "panel_idle_seconds" in
  let* panel_start_seconds = whole ~most:900 ~default:0 station "panel_start_seconds" in
  let* () = if panel_start_seconds > 0 && panel_buffer_seconds = 0
    then error "station.panel_start_seconds needs panel_buffer_seconds" else Ok () in
  let* panel_followup_seconds = whole ~most:900 ~default:0 station "panel_followup_seconds" in
  let* panel_review_seconds = whole ~most:900 ~default:0 station "panel_review_seconds" in
  let* max_consecutive_spots = whole ~most:20 ~default:3 station "max_consecutive_spots" in
  let* auto_dj_enabled = flag ~default:true station "auto_dj_enabled" in
  let* one_song_ahead = flag station "one_song_ahead" in
  let* trust_cf_headers = flag station "trust_cf_headers" in
  let* allow_open_hosting = flag station "allow_open_hosting" in
  let* default_host = filled Text.handle station "default_host" in
  let* recordings = recordings document in
  let* participants = inside document "participants" in
  let* () = only participant_keys participants in
  let* hosts = texts Text.handle participants "hosts" in
  let* panelists = texts Text.handle participants "panelists" in
  let* standby_hosts = texts Text.handle participants "standby_hosts" in
  let* newsroom = texts Text.handle participants "newsroom" in
  let* credits = inside participants "credits" in
  let* credits = entries Text.handle (fun place value -> read_text place (plain 40) value) credits in
  let* engines = inside document "local_voices" in
  let* local_voices = voice_engines engines in
  let* speeches = inside participants "speech" in
  let* speech = entries Text.handle (speech local_voices) speeches in
  let* roles = inside document "studio" in
  let* studio = studio roles in
  let* channels = channels document ~name ~default_host in
  let* () = nobody_twice channels in
  let* calendar_editor, news_editor = editors ~newsroom participants channels in
  let sorted values = List.sort_uniq String.compare values in
  Ok { name; motto; timezone; zone; outlet; language; country; device_name; script_delivery; review_repeated_questions;
       recover_unread_reviews; explicit_panel_turns; review_prepared_replies; station_music;
       require_station_music_choice; listener_promos = sorted listener_promos; listener_promos_for_originals;
       prefer_auto_sources; listener_counts; unavailable_youtube_embeds = sorted unavailable; one_play_per_day;
       song_cooldown_hours; fallback_excerpt_cooldown_hours; repeat_break_music; recordings; same_recording_seconds;
       pre_break_seconds; max_pre_break_seconds; break_reminder_seconds; standby_failover_seconds;
       standby_offer_timeout_seconds; idle_spot_delay_seconds; notice_repeat_seconds; timed_minutes;
       timed_window_seconds; timed_rest_seconds; decide_timeout_seconds; request_hold_seconds;
       panel_pickup_hold_seconds; reading_after_silence_seconds; handover_seconds; voice_lookahead_seconds;
       tts_http_timeout_seconds; dialogue_first_audio_timeout_seconds; ffmpeg_encode_timeout_seconds;
       local_tts_timeout_seconds; speech_retry_seconds; panel_ask_timeout_seconds; panel_buffer_seconds;
       buffer_panel_after_song; panel_idle_seconds; panel_start_seconds; panel_followup_seconds; panel_review_seconds;
       max_consecutive_spots; auto_dj_enabled; one_song_ahead; trust_cf_headers; allow_open_hosting; default_host;
       credits; studio; speech; local_voices; hosts; panelists; standby_hosts; newsroom; calendar_editor; news_editor;
       channels }

let most_bytes = 512 * 1024

let of_toml text =
  if String.length text > most_bytes then error "station.toml is larger than %d bytes" most_bytes
  else if not (String.is_valid_utf_8 text) then Error "station.toml is not UTF-8 text"
  else
    let* document = Otoml_strings.parse text in
    let* document = table whole_file document in
    of_document document

let others_may_write = 0o022

let load path =
  let path = if Filename.is_relative path then Filename.concat (Sys.getcwd ()) path else path in
  match
    Fs_compat.load_owned_regular_file_with_snapshot ~owner_uid:(Unix.geteuid ())
      ~ownership_root:(Filename.dirname path) path
  with
  | Error reason -> Error (Fs_compat.owned_regular_file_read_error_to_string reason)
  | Ok None -> error "%s is not there" path
  | Ok (Some (file : Fs_compat.owned_regular_file_contents)) ->
    if file.snapshot.permissions land others_may_write <> 0 then error "%s can be written by others" path
    else of_toml file.content
