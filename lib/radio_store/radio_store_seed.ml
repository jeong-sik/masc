module Json = Addon_records.Json
module Laws = Radio_catalog_laws
module Track = Radio_station.Track
module Tracks = Radio_store_tracks

open Option.Syntax

type entry = (string * Yojson.Safe.t) list

(* Exports with fixed columns use JSON null for a missing selector.
   An empty string or another supplied value still has to be valid. *)
let supplied entry name =
  match List.assoc_opt name entry with
  | None | Some `Null -> false
  | Some _ -> true

let text (entry : entry) name = match List.assoc_opt name entry with
  | Some (`String value) when not (Json.is_blank value) -> Some (Json.stripped value)
  | Some (`Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null | `String _) | None -> None

let by_id id = Option.bind (Result.to_option (Track.of_string id)) (fun id -> Result.to_option (Track.place id))

let apple value = match by_id ("apple:" ^ value) with
  | Some place -> Some place
  | None -> Track.of_link value

let of_source source place =
  let* place = place in
  if Laws.same_source source (Track.source place.Track.id) then Some place else None

(* The number of an Apple song can look like a video's id. *)
let named source value =
  let first = match source with
    | Some Laws.Apple_music -> apple value
    | Some (Laws.Spotify | Laws.Youtube | Laws.Soundcloud | Laws.Vault | Laws.Local) | None -> None in
  List.find_map Fun.id [ first; Track.of_link value; of_source Laws.Vault (by_id value) ]

(* The field of one service comes before [id] and [url]: an old export has the
   video of another recording there. *)
let place entry source =
  let written = text entry in
  (* [Some None] is a supplied provider field that cannot name a track.
     An unrecognised generic id may still be accompanied by a good URL. *)
  let specific service read key =
    if supplied entry key then
      Some (Option.bind (written key) (fun value -> of_source service (read value)))
    else None in
  let generic key = Option.map Option.some (Option.bind (written key) (named source)) in
  Option.join
    (Laws.seed_reference
       (specific Spotify Track.of_link "spotify_uri")
       (specific Apple_music apple "apple_song")
       (specific Soundcloud Track.of_link "soundcloud_url")
       (generic "id") (generic "url") (specific Youtube Track.of_link "video"))

let texts = function
  | Some (`List values) ->
    List.filter_map (function
      | `String value -> Some value
      | `Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null -> None) values
  | Some (`Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `Null | `String _) | None -> []

let song : Yojson.Safe.t -> Tracks.song option = function
  | `Assoc entry ->
    let* source =
      if supplied entry "source" then
        Option.map Option.some (Option.bind (text entry "source") Track.source_of_string)
      else Some None in
    let* place = place entry source in
    let* artist = text entry "artist" in
    let* title = text entry "title" in
    let* seconds = match List.assoc_opt "seconds" entry with
      | Some (`Int seconds) -> Some seconds
      | Some (`Assoc _ | `Bool _ | `Float _ | `Intlit _ | `List _ | `Null | `String _) | None -> None in
    let found = Track.source place.Track.id in
    if Laws.seed_source source found then
      Result.to_option
        (Tracks.song place
           { de_artist = artist; de_title = title; de_seconds = seconds; de_channel = text entry "channel";
             de_tags = texts (List.assoc_opt "tags" entry); de_isrc = None; de_album = None; de_year = None;
             de_file = None })
    else None
  | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null | `String _ -> None

let keeper = "seed"

type batch = { songs : Tracks.song list; skipped : int }

let count batch = List.length batch.songs
let skipped batch = batch.skipped

let prepare = function
  | `List entries ->
    let songs = List.filter_map song entries in
    Ok { songs; skipped = List.length entries - List.length songs }
  | `Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `Null | `String _ -> Error "a library is a list of songs"

let read file =
  let open Result.Syntax in
  let* contents = match file with
    | None -> Ok None
    | Some path -> Radio_station.File.read path ~most:(4 * 1024 * 1024) in
  match contents with
  | None -> Ok { songs = []; skipped = 0 }
  | Some bytes ->
    let bom = "\xEF\xBB\xBF" in
    let offset = String.length bom in
    let text = if String.starts_with ~prefix:bom bytes
      then String.sub bytes offset (String.length bytes - offset) else bytes in
    (* A parser's message can include the rejected content. *)
    let* json = Result.map_error (fun _ -> "invalid UTF-8 JSON") (Json.of_string text) in
    prepare json

let install db batch ~at =
  let save song = Result.map ignore (Tracks.add db song ~by:(Some keeper) ~at) in
  Masc_result_list.iter save batch.songs

let add db library ~at =
  let open Result.Syntax in
  let* batch = prepare library in
  let+ () = install db batch ~at in
  count batch
