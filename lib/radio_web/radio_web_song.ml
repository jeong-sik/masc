module Answers = Radio_search.Answers
module Public = Radio_search.Public
module Track = Radio_station.Track
module Tracks = Radio_store.Tracks

type song = {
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
  | Track.Soundcloud_song _ -> [ "soundcloud_url", text song.address ]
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

let on_a_page (page : Answers.page) =
  { id = page.place.id; address = page.place.address; artist = page.artist; title = page.title;
    seconds = page.seconds; channel = page.channel; album = page.album; year = page.year; isrc = None }

let elsewhere song =
  let name = Track.to_string song.id in
  match song.id with
  | Track.Video _ -> "youtube", "YouTube", name
  | Track.Spotify_song _ -> "spotify", "Spotify", name
  | Track.Soundcloud_song _ -> "soundcloud", "SoundCloud", song.address
  | Track.Apple_song _ -> "itunes", "Apple Music", song.address
  | Track.Local_file _ | Track.Vault_file _ -> "catalog", "Catalog", name

let offered song (provider, store, name) : Yojson.Safe.t =
  `Assoc (fields song @ [ "provider", text provider; "store", text store; "ref", text name ])

let from_catalog (kept : Tracks.kept) = described kept.id ~address:kept.address kept.about
let public kept = `Assoc (fields (from_catalog kept))

let offer : Public.offer -> Yojson.Safe.t = function
  | Known kept ->
    offered (from_catalog kept) ("catalog", "Catalog", Track.to_string kept.id)
  | Sold { song = { place; about }; _ } ->
    let song = described place.id ~address:place.address about in
    offered song (elsewhere song)
  | Described page ->
    let song = on_a_page page in
    offered song (elsewhere song)
