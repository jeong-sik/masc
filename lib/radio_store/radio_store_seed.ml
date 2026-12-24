module Json = Addon_records.Json
module Laws = Radio_catalog_laws
module Track = Radio_station.Track
module Tracks = Radio_store_tracks

let ( let* ) = Option.bind

type entry = (string * Yojson.Safe.t) list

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
  match written "spotify_uri", written "apple_song", written "soundcloud_url" with
  | Some uri, _, _ -> of_source Laws.Spotify (Track.of_link uri)
  | None, Some song, _ -> of_source Laws.Apple_music (apple song)
  | None, None, Some address -> of_source Laws.Soundcloud (Track.of_link address)
  | None, None, None ->
    let video = of_source Laws.Youtube (Option.bind (written "video") Track.of_link) in
    (match List.find_map (fun name -> Option.bind (written name) (named source)) [ "id"; "url" ] with
     | Some place -> Some place
     | None -> video)

let texts = function
  | Some (`List values) ->
    List.filter_map (function
      | `String value -> Some value
      | `Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null -> None) values
  | Some (`Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `Null | `String _) | None -> []

let song : Yojson.Safe.t -> Tracks.song option = function
  | `Assoc entry ->
    let source = Option.bind (text entry "source") Track.source_of_string in
    let* place = place entry source in
    let* artist = text entry "artist" in
    let* title = text entry "title" in
    let* seconds = match List.assoc_opt "seconds" entry with
      | Some (`Int seconds) -> Some seconds
      | Some (`Assoc _ | `Bool _ | `Float _ | `Intlit _ | `List _ | `Null | `String _) | None -> None in
    let found = Track.source place.Track.id in
    if Laws.same_source (Option.value source ~default:found) found then
      Result.to_option
        (Tracks.song place
           { de_artist = artist; de_title = title; de_seconds = seconds; de_channel = text entry "channel";
             de_tags = texts (List.assoc_opt "tags" entry); de_isrc = None; de_album = None; de_year = None;
             de_file = None })
    else None
  | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null | `String _ -> None

let keeper = "seed"

let add db library ~at = match library with
  | `List entries ->
    let songs = List.filter_map song entries in
    Result.map List.length (Masc_result_list.map (fun song -> Tracks.add db song ~by:(Some keeper) ~at) songs)
  | `Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `Null | `String _ -> Error "a library is a list of songs"
