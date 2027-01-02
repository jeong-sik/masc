module Command = Radio_store.Command
module Config = Radio_station.Config
module Document = Radio_station.Document
module Laws = Radio_worker_laws
module Library = Radio_sounds.Library
module Mode = Radio_store.Mode
module Presenters = Radio_store.Presenters

open Result.Syntax

type t = {
  active : unit -> Config.t option;
  spots : reload:bool -> (int option, string) result;
  spotify_toml : string option;
  library : Library.inputs;
  services : Radio_search.Services.t;
}

let check_edit db base =
  let module Desk = Radio_station.Desk in
  let* assembled = Desk.internal (Radio_store.Database.snapshot db (fun reading ->
    Ok (Radio_store.Channels.assemble reading base))) in
  Result.map_error (function
    | Radio_store.Channels.Incompatible why -> Desk.Invalid why
    | Radio_store.Channels.Records why -> Desk.Private why) assembled

let spotify config ~reload =
  let setting = match config.spotify_toml with
    | None -> Some false
    | Some file -> Result.to_option (Result.map Option.is_some (Radio_search.Logins.spotify ~file)) in
  match Laws.service_setting reload setting with
  | Report_available present -> Ok present
  | Warn_unavailable ->
    Log.LaneAddon.warn ~category:Tool "radio could not read its Spotify settings";
    Ok false
  | Refuse_reload -> Command.refused "invalid_input" "Check the station's Spotify settings"

let spots config ~reload =
  let+ count = config.spots ~reload in
  match count with
  | None -> []
  | Some n -> [ "spots", `Int n ]

(* A bad replacement must not advertise an empty station or grant a new
   roster. The running station owns the last settings it accepted. Never
   use this fallback to authorize an edit. *)
let selected config db load =
  let retain issue why =
    match Laws.for_status issue (config.active ()) with
    | None -> Error why
    | Some station ->
      Ok (station, `String "The station is retaining its last valid settings") in
  match load () with
  | Error why -> retain File_problem why
  | Ok base ->
    match Radio_store.Channels.assemble db base with
    | Ok station -> Ok (station, `Null)
    | Error (Incompatible why) -> retain Lineup_problem why
    | Error (Records why) -> retain Records_problem why

let channel db station ~now (ch : Config.channel) =
  let+ place = Presenters.now db station ch ~at:now in
  let host = Option.fold ~none:`Null ~some:(fun name -> `String name) place.presenter in
  `Assoc [ "id", `String ch.id; "name", `String ch.name; "frequency", `String ch.frequency;
           "enabled", `Bool ch.air.ch_enabled; "dynamic", `Bool ch.pop_up;
           "active_host", host; "shows", `Int (List.length ch.air.ch_shows) ]

let page config db ~load ~now ~spotify =
  let* station, warning = selected config db load in
  let at = now () in
  let* revision = Document.revision station in
  let* mode = Mode.read db in
  let* channels = Masc_result_list.map (channel db station ~now:at) station.channels in
  let* tracks = Radio_store.Tracks.count db in
  let+ spots = spots config ~reload:false in
  `Assoc
    ([ "station_name", `String station.name; "revision", `String revision;
       "mode", `String (Mode.to_string mode); "config_error", warning;
       "script_delivery", `String (Document.delivery station.script_delivery);
       "review_repeated_questions", `Bool station.review_repeated_questions;
       "explicit_panel_turns", `Bool station.explicit_panel_turns;
       "review_prepared_replies", `Bool station.review_prepared_replies;
       "require_station_music_choice", `Bool (Config.music_choice_required station);
       "prefer_auto_sources", `Bool station.prefer_auto_sources; "channels", `List channels ]
     @ spots @ [ "tracks", `Int tracks; "spotify_web_api", `Bool spotify ])

let status config db ~load ~now ~fits =
  let* spotify = spotify config ~reload:false in
  let* reply = Command.read db (fun db -> Command.failed (page config db ~load ~now ~spotify)) in
  if fits reply then Ok reply
  else Command.refused "response_too_large" "The station status would not fit in one reply"

(* Keep paths, service errors and rejected catalogue lines private. *)
let require reason = function
  | Ok value -> Ok value
  | Error _ -> Command.refused "invalid_input" reason

let reloaded (station : Config.t) library ~spots ~spotify =
  let+ revision = Command.failed (Document.revision station) in
  let channels = List.map (fun (ch : Config.channel) -> `String ch.id) station.channels in
  let shows = List.fold_left (fun n (ch : Config.channel) -> n + List.length ch.air.ch_shows) 0 station.channels in
  `Assoc
    ([ "station_name", `String station.name; "revision", `String revision;
       "channels", `List channels; "shows", `Int shows ]
     @ spots @ [ "seeded_tracks", `Int (Library.seeded library); "local_tracks", `Int (Library.local library);
                 "skipped", `Int (Library.skipped library); "spotify_web_api", `Bool spotify ])

let reload config db ~load ~now ~fits ~mark_effect =
  let* spotify = spotify config ~reload:true in
  let* spots = require "Check the station notice list" (spots config ~reload:true) in
  let* library = require "Check the station catalogue and music folder" (Library.prepare config.library) in
  let* page = Command.in_one_piece db ~now (fun writer ~now ->
    let* base = require "The station settings could not be loaded" (load ()) in
    let* station = require "Check the active channels and their timetables"
        (Radio_store.Channels.on_air (Radio_store.Database.reading writer) base) in
    let* page = reloaded station library ~spots ~spotify in
    if not (fits page) then Command.refused "response_too_large" "The reloaded station would not fit in one reply"
    else (
      mark_effect ();
      let+ () = Command.failed (Library.install writer library ~at:now) in
      page)) in
  let skipped = Library.skipped library in
  if skipped > 0 then
    Log.LaneAddon.warn ~category:Tool "radio catalogue reload skipped %d invalid entries or unreadable files" skipped;
  Ok page
