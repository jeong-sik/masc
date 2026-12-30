module Database = Radio_store_database
module Db = Addon_database
module Json = Addon_records.Json
module Laws = Radio_catalog_laws
module Text = Radio_station.Text
module Track = Radio_station.Track

open Result.Syntax

type details = Radio_recording.isrc Laws.details
type song = { place : Track.place; about : details }
type kept = { id : Track.t; address : string; about : details; added_by : string option; added_at : float }

(* -- What somebody says of a song. -- *)

let longest_name = 120
let longest_title = 180
let longest_tag = 40
let most_tags = 16
let most_seconds = 4 * 60 * 60
let first_year = 1900
let last_year = 2100
let release year = if first_year <= year && year <= last_year then Some year else None

let named what most value =
  Result.map_error (fun reason -> Printf.sprintf "the %s of a song %s" what reason) (Text.plain ~most value)

let said what most = function
  | Some value when not (Json.is_blank value) -> Result.map Option.some (named what most value)
  | Some _ | None -> Ok None

let file (id : Track.t) path = match id, path with
  | Local_file _, Some path when path <> "" && not (String.contains path '\000') -> Ok (Some path)
  | Local_file _, (Some _ | None) -> Error "a local file needs its path"
  | (Video _ | Spotify_song _ | Apple_song _ | Soundcloud_song _ | Vault_file _), None -> Ok None
  | (Video _ | Spotify_song _ | Apple_song _ | Soundcloud_song _ | Vault_file _), Some _ ->
    Error "only a local file has a path"

let song (place : Track.place) (about : details) =
  let* artist = named "artist" longest_name about.de_artist in
  let* title = named "title" longest_title about.de_title in
  let* channel = said "channel" longest_name about.de_channel in
  let* album = said "album" longest_title about.de_album in
  let written = List.filter (fun tag -> not (Json.is_blank tag)) about.de_tags in
  let* tags = Masc_result_list.map (named "tag" longest_tag) written in
  let* file = file place.id about.de_file in
  if about.de_seconds < 1 || about.de_seconds > most_seconds then
    Error (Printf.sprintf "a song lasts 1 to %d seconds" most_seconds)
  else
    let tags = List.filteri (fun at _ -> at < most_tags) tags in
    Ok { place;
         about = { de_artist = artist; de_title = title; de_seconds = about.de_seconds; de_channel = channel;
                   de_tags = tags; de_isrc = about.de_isrc; de_album = album;
                   de_year = Option.bind about.de_year release;
                   de_file = file } }

(* -- Rows. A text that nobody gave is an empty one. -- *)

let columns =
  String.concat ", " (List.map (fun column -> "t." ^ column)
    [ "id"; "source"; "artist"; "title"; "seconds"; "channel"; "url"; "local_path"; "tags_json"; "added_by";
      "added_at"; "isrc"; "album"; "release_year" ])

let given_at row column = Result.map (function "" -> None | value -> Some value) (Db.text_at row column)
let given value = Db.text (Option.value value ~default:"")

let isrc_at row column =
  let* written = Db.text_or_null_at row column in
  match written with
  | None -> Ok None
  | Some code ->
    (match Radio_recording.isrc_of_string code with
     | Some isrc -> Ok (Some isrc)
     | None -> Error (Printf.sprintf "%S is not an ISRC" code))

let isrc value = Db.text_or_null (Option.map Radio_recording.isrc_to_string value)

let identity written source =
  let* id = Result.map_error (fun reason -> written ^ " " ^ reason) (Track.of_string written) in
  if String.equal source (Track.source_to_string (Track.source id)) then Ok id
  else Error (Printf.sprintf "%s is not a song of %s" written source)

let read_details row id ~code =
  let* de_artist = Db.text_at row 2 in
  let* de_title = Db.text_at row 3 in
  let* de_seconds = Db.number_at row 4 in
  let* de_channel = given_at row 5 in
  let* address = Db.text_at row 6 in
  let* de_file = Db.text_or_null_at row 7 in
  let* de_tags = Radio_store_column.texts_at row 8 in
  let* added_by = Db.text_or_null_at row 9 in
  let* added_at = Db.real_at row 10 in
  let* de_isrc = code row 11 in
  let* de_album = given_at row 12 in
  let* de_year = Db.number_or_null_at row 13 in
  Ok { id; address; added_by; added_at;
       about = { Laws.de_artist; de_title; de_seconds; de_channel; de_tags; de_isrc; de_album; de_year; de_file } }

let read row =
  let* written = Db.text_at row 0 in
  let* source = Db.text_at row 1 in
  let* id = identity written source in
  read_details row id ~code:isrc_at

(* A historical credit is still a broadcast even if the service no longer
   has a usable identity. Do not manufacture a playback link for it. *)
let for_history row =
  let* written = Db.text_or_null_at row 0 in
  match written with
  | None -> Ok None
  | Some written ->
    let* source = Db.text_at row 1 in
    match identity written source with
    | Error _ -> Ok None
    | Ok id ->
      let code row column =
        let+ value = Db.text_or_null_at row column in
        Option.bind value Radio_recording.isrc_of_string in
      let+ kept = read_details row id ~code in
      let about = { kept.about with de_year = Option.bind kept.about.de_year release } in
      Some { kept with about }

(* -- Questions. -- *)

let find db id =
  let* found =
    Database.rows db (Printf.sprintf "SELECT %s FROM tracks t WHERE t.id = ?" columns)
      [ Db.text (Track.to_string id) ] read in
  Ok (List.nth_opt found 0)

let by_ids db ids = Result.map (List.filter_map Fun.id) (Masc_result_list.map (find db) ids)

let recent db ?source ~most ~without () =
  let condition, values = match source with
    | None -> "", []
    | Some source -> " WHERE t.source = ?", [ Db.text (Track.source_to_string source) ] in
  let without = List.map Track.to_string without in
  let* newest =
    Database.rows db
      (Printf.sprintf "SELECT %s FROM tracks t%s ORDER BY t.added_at DESC LIMIT ?" columns condition)
      (values @ [ Db.number (most + List.length without) ]) read in
  let others = List.filter (fun kept -> not (List.mem (Track.to_string kept.id) without)) newest in
  Ok (List.filteri (fun at _ -> at < most) others)

let count db =
  Result.bind (Database.rows db "SELECT count(*) FROM tracks" [] (fun row -> Db.number_at row 0)) Db.only

(* -- New details. -- *)

let in_use db id =
  let* found =
    Database.rows db
      "SELECT EXISTS(SELECT 1 FROM segments WHERE track_id = ? AND status IN ('queued', 'playing'))"
      [ Db.text (Track.to_string id) ] (fun row -> Db.number_at row 0) in
  Result.map (fun found -> found = 1) (Db.only found)

let updated db known (song : song) =
  let* in_use = in_use db known.id in
  Ok (Laws.updated in_use known.about song.about)

let preview db songs =
  Masc_result_list.map (fun (song : song) ->
    let* known = find db song.place.id in
    match known with
    | None -> Ok song.about
    | Some known -> updated db known song) songs

let values (about : details) =
  let* tags = Radio_store_column.texts about.de_tags in
  Ok [ Db.text about.de_artist; Db.text about.de_title; Db.number about.de_seconds; given about.de_channel;
       Db.text_or_null about.de_file; tags; isrc about.de_isrc; given about.de_album;
       Db.number_or_null about.de_year ]

let insert =
  "INSERT INTO tracks(artist, title, seconds, channel, local_path, tags_json, isrc, album, release_year, \
   id, source, url, added_by, added_at, youtube_credit_names) VALUES(?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, \
   CASE WHEN ? THEN json_array(?, ?) ELSE '' END)"

let update =
  "UPDATE tracks SET artist = ?, title = ?, seconds = ?, channel = ?, local_path = ?, tags_json = ?, isrc = ?, \
   album = ?, release_year = ?, \
   youtube_credit_names = CASE WHEN ? THEN json_array(?, ?) \
   WHEN artist = ? AND title = ? THEN youtube_credit_names ELSE '' END WHERE id = ?"

let add ?(youtube_explicit_credit = false) writing (song : song) ~by ~at =
  let db = Database.reading writing in
  let { Track.id; address } = song.place in
  let named = Db.text (Track.to_string id) in
  let explicit_credit allowed =
    Db.number (if allowed && youtube_explicit_credit && Track.source id = Laws.Youtube then 1 else 0)
  in
  let* known = find db id in
  match known with
  | None ->
    let* added_by = match by with
      | None -> Ok None
      | Some by ->
        Result.map_error (fun reason -> Printf.sprintf "%S %s" by reason) (Result.map Option.some (Text.handle by)) in
    let* about = values song.about in
    let* (_ : int) =
      Database.change writing insert
        (about @ [ named; Db.text (Track.source_to_string (Track.source id)); Db.text address;
                   Db.text_or_null added_by; Db.real at; explicit_credit true;
                   Db.text song.about.de_artist; Db.text song.about.de_title ]) in
    Ok { id; address; about = song.about; added_by; added_at = at }
  | Some known ->
    let* in_use = in_use db id in
    let about = Laws.updated in_use known.about song.about in
    let* written = values about in
    let artist = Db.text about.de_artist and title = Db.text about.de_title in
    let credit = [ explicit_credit (not in_use); artist; title; artist; title ] in
    let* (_ : int) = Database.change writing update (written @ credit @ [ named ]) in
    Ok { known with about }
