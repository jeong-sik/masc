module Answers = Radio_search.Answers
module Public = Radio_search.Public
module Track = Radio_station.Track
module Song = Radio_store.Song

let text value : Yojson.Safe.t = `String value

let on_a_page (page : Answers.page) : Song.t =
  { id = page.place.id; address = page.place.address; artist = page.artist; title = page.title;
    seconds = page.seconds; channel = page.channel; album = page.album; year = page.year; isrc = None }

let elsewhere (song : Song.t) =
  let name = Track.to_string song.id in
  match song.id with
  | Track.Video _ -> "youtube", "YouTube", name
  | Track.Spotify_song _ -> "spotify", "Spotify", name
  | Track.Soundcloud_song _ -> "soundcloud", "SoundCloud", song.address
  | Track.Apple_song _ -> "itunes", "Apple Music", song.address
  | Track.Local_file _ | Track.Vault_file _ -> "catalog", "Catalog", name

let offered song (provider, store, name) : Yojson.Safe.t =
  `Assoc (Song.fields song @ [ "provider", text provider; "store", text store; "ref", text name ])

let public kept = `Assoc (Song.fields (Song.from_catalog kept))

let offer : Public.offer -> Yojson.Safe.t = function
  | Known kept ->
    offered (Song.from_catalog kept) ("catalog", "Catalog", Track.to_string kept.id)
  | Sold { song = { place; about }; _ } ->
    let song = Song.described place.id ~address:place.address about in
    offered song (elsewhere song)
  | Described page ->
    let song = on_a_page page in
    offered song (elsewhere song)
