module Track = Radio_station.Track
module Tracks = Radio_store_tracks

type t = {
  id : Track.t;
  address : string;
  artist : string;
  title : string;
  seconds : int option;
  channel : string option;
  album : string option;
  year : int option;
  isrc : Radio_recording.isrc option;
}

let text value : Yojson.Safe.t = `String value
let number value : Yojson.Safe.t = `Int value
let given name write value = Option.to_list (Option.map (fun value -> name, write value) value)

let where song =
  match song.id with
  | Track.Video _ -> []
  | Track.Apple_song number -> [ "apple_song", text number ]
  | Track.Spotify_song id -> [ "spotify_uri", text (Track.to_string song.id); "spotify_id", text id ]
  | Track.Soundcloud_song _ ->
    (* A catalogue imported before URL normalization may contain a mobile
       link. Recover its canonical player address without rewriting the row. *)
    (match Track.of_link song.address with
     | Some { id = Track.Soundcloud_song _; address } -> [ "soundcloud_url", text address ]
     | Some { id = Track.(Video _ | Spotify_song _ | Apple_song _ | Vault_file _ | Local_file _); _ }
     | None -> [])
  | Track.Local_file _ -> [ "audio_url", text ("/track/" ^ Track.to_string song.id) ]
  | Track.Vault_file file -> [ "audio_url", text ("/media/" ^ file); "vault_asset", text file ]

let fields song =
  let video = match song.id with
    | Track.Video id -> text id
    | Track.Apple_song _ | Track.Spotify_song _ | Track.Soundcloud_song _ | Track.Local_file _ | Track.Vault_file _ ->
      `Null in
  [ "id", text (Track.to_string song.id); "video", video;
    "source", text (Track.source_to_string (Track.source song.id)); "artist", text song.artist;
    "title", text song.title; "seconds", Option.fold song.seconds ~none:`Null ~some:number;
    "channel", text (Option.value song.channel ~default:""); "url", text song.address ]
  @ where song
  @ given "isrc" (fun code -> text (Radio_recording.isrc_to_string code)) song.isrc
  @ given "album" text song.album
  @ given "release_year" number song.year

let described id ~address (about : Tracks.details) =
  { id; address; artist = about.de_artist; title = about.de_title; seconds = Some about.de_seconds;
    channel = about.de_channel; album = about.de_album; year = about.de_year; isrc = about.de_isrc }

let from_catalog (kept : Tracks.kept) = described kept.id ~address:kept.address kept.about

(* No tags, local path, uploader or import clock in the public song fields.
   A private catalog edit cannot hide an unrelated broadcast. *)
let public_columns =
  "t.id,t.source,t.artist,t.title,t.seconds,t.channel,t.url,t.isrc,t.album,t.release_year"

let public_at row first =
  let module Db = Addon_database in
  let open Result.Syntax in
  let label offset =
    let+ value = Db.text_at row (first + offset) in
    if String.equal value "" then None else Some value in
  let* written = Db.text_or_null_at row first in
  match written with
  | None -> Ok None
  | Some written ->
    let* source = Db.text_at row (first + 1) in
    match Tracks.identity written source with
    | Error _ -> Ok None
    | Ok id ->
      let* artist = Db.text_at row (first + 2) in
      let* title = Db.text_at row (first + 3) in
      let* seconds = Db.number_at row (first + 4) in
      let* channel = label 5 in
      let* address = Db.text_at row (first + 6) in
      let* code = Db.text_or_null_at row (first + 7) in
      let* album = label 8 in
      let+ year = Db.number_or_null_at row (first + 9) in
      Some { id; artist; title; seconds = Some seconds; channel; address; album;
             isrc = Option.bind code Radio_recording.isrc_of_string; year = Option.bind year Tracks.release }

let keeper_fields song ~tags = fields song @ [ "tags", `List (List.map text tags) ]

let for_a_keeper (kept : Tracks.kept) = keeper_fields (from_catalog kept) ~tags:kept.about.de_tags
