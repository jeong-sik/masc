module Cards = Radio_store.Cards
module Database = Radio_store.Database
module Fields = Radio_store.Fields
module Json = Addon_records.Json
module Lookups = Radio_search_lookups
module Track = Radio_station.Track
open Result.Syntax

let protocol = `Assoc [ "radio_research", `Int 1 ]

type request =
  | Search of Track.t list
  | Card of { id : Track.t; whole : bool }
  | Recent of string

let track name value =
  let* id = Fields.as_text name value in
  Track.of_string id

let parse line =
  let* frame = Json.of_string line in
  match frame with
  | `List [ `String "search"; values ] ->
    let+ ids = Fields.as_list track "track_id" values in
    Search ids
  | `List [ `String "card"; value; `Bool whole ] ->
    let+ id = track "track_id" value in
    Card { id; whole }
  | `List [ `String "recent"; `String name ] ->
    let+ channel = Radio_station.Text.slug name in
    Recent channel
  | _ -> Error "Invalid song research request"

let card ((track : Cards.track), fields) =
  `Assoc ([ "track_id", `String (Track.to_string track.id);
            "artist", `String track.artist; "title", `String track.title ] @ fields)

let read db queue ~now = function
  | Search ids ->
    (* Wake the researcher only after the entire selection has been read
       and the snapshot has committed, before releasing the connection. *)
    Database.serialized db (fun () ->
      let+ tracks = Database.snapshot db (fun db -> Cards.tracks db ids) in
      Lookups.request queue (List.map (fun (entry : Cards.track) -> entry.song) tracks);
      `Null)
  | Card { id; whole } ->
    let+ found = Database.snapshot db (fun db -> Lookups.lookup queue db ~now ~whole id) in
    Option.fold ~none:`Null ~some:card found
  | Recent channel ->
    let+ cards = Database.snapshot db (fun db -> Lookups.recent queue db ~channel ~now) in
    `List cards

let answer db queue ~now line =
  match parse line with
  | Error _ -> `Assoc [ "refused", `String "invalid_frame" ]
  | Ok request ->
    match read db queue ~now request with
    | Ok body when Result.is_ok (Json.writable body) -> `Assoc [ "ok", body ]
    | Ok _ | Error _ -> `Assoc [ "unavailable", `String "read" ]
