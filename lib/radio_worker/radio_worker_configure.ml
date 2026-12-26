module Command = Radio_store.Command
module Config = Radio_station.Config
module Document = Radio_station.Document
module Laws = Radio_worker_laws
module Mode = Radio_store.Mode
module Presenters = Radio_store.Presenters

open Result.Syntax

type t = {
  active : unit -> Config.t option;
  spots : unit -> int option;
  spotify_toml : string option;
}

let spotify_available config =
  match config.spotify_toml with
  | None -> false
  | Some file ->
    match Radio_search.Logins.spotify ~file with
    | Ok (Some _) -> true
    | Ok None | Error _ -> false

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
  let+ tracks = Radio_store.Tracks.count db in
  let spots = match config.spots () with
    | None -> []
    | Some count -> [ "spots", `Int count ] in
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
  let spotify = spotify_available config in
  let* reply = Command.read db (fun db -> Command.failed (page config db ~load ~now ~spotify)) in
  if fits reply then Ok reply
  else Command.refused "response_too_large" "The station status would not fit in one reply"
