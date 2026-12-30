module Json = Addon_records.Json
module Text = Radio_station.Text
module Track = Radio_station.Track
module Tracks = Radio_store.Tracks

open Option.Syntax

type t = {
  song : Tracks.song;
  upload : string option;
  youtube_explicit_credit : bool;
}

type page = {
  place : Track.place;
  artist : string;
  title : string;
  seconds : int option;
  channel : string option;
  album : string option;
  year : int option;
  tags : string list;
  upload : string option;
  youtube_explicit_credit : bool;
}

(* -- Parts of an answer. One of another kind is as good as none. -- *)

let part name : Yojson.Safe.t -> Yojson.Safe.t = function
  | `Assoc fields -> Option.value (List.assoc_opt name fields) ~default:`Null
  | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null | `String _ -> `Null

let each : Yojson.Safe.t -> Yojson.Safe.t list = function
  | `List parts -> parts
  | `Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `Null | `String _ -> []

let text : Yojson.Safe.t -> string option = function
  | `String text -> Some text
  | `Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null -> None

let written part =
  let* text = text part in
  match Json.stripped text with "" -> None | text -> Some text

let number : Yojson.Safe.t -> float option = function
  | `Int number -> Some (float_of_int number)
  | `Float number when Float.is_finite number -> Some number
  | `Assoc _ | `Bool _ | `Float _ | `Intlit _ | `List _ | `Null | `String _ -> None

(* A year, or the first four digits of a date. Year 0 is a service that does not
   know the year. *)
let year : Yojson.Safe.t -> int option = function
  | `Int 0 -> None
  | `Int year -> Some year
  | `String date ->
    let date = Json.stripped date in
    let digit = function '0' .. '9' -> true | _ -> false in
    if String.length date < 4 then None
    else
      let year = String.sub date 0 4 in
      if String.for_all digit year then int_of_string_opt year else None
  | `Assoc _ | `Bool _ | `Float _ | `Intlit _ | `List _ | `Null -> None

let isrc part = Option.bind (text part) Radio_recording.isrc_of_string

(* -- Lengths. -- *)

let rounded seconds =
  let below = Float.floor seconds in
  let rest = seconds -. below in
  let up = rest > 0.5 || (rest = 0.5 && Float.rem below 2. <> 0.) in
  int_of_float (if up then below +. 1. else below)

let measured milliseconds =
  let* milliseconds = number milliseconds in
  if milliseconds <= 0. then None
  else Some (rounded (Float.max 30. (Float.min 1200. (milliseconds /. 1000.))))

let shortest_video = 45
let longest_video = 900
let max_page_seconds = 86_400 * 365

let page_number : Yojson.Safe.t -> float option = function
  | `Int number -> Some (float_of_int number)
  | `Float number when Float.is_finite number -> Some number
  | `String text ->
    (match float_of_string_opt (Json.stripped text) with
     | Some number when Float.is_finite number -> Some number
     | Some _ | None -> None)
  | `Assoc _ | `Bool _ | `Float _ | `Intlit _ | `List _ | `Null -> None

let page_seconds value =
  let* raw = page_number value in
  if raw <= 0. || raw > float_of_int max_page_seconds then None
  else
    let seconds = rounded raw in
    if seconds > 0 && seconds <= max_page_seconds then Some seconds else None

let playable seconds =
  let* seconds = page_seconds seconds in
  if shortest_video <= seconds && seconds <= longest_video then Some seconds else None

(* -- Songs. -- *)

let longest_name = 120
let longest_title = 180
let first_year = 1900
let last_year = 2100

let about ~tags ~artist ~title seconds : Tracks.details =
  { de_artist = artist; de_title = title; de_seconds = seconds; de_channel = None; de_tags = tags; de_isrc = None;
    de_album = None; de_year = None; de_file = None }

let found ?upload ?(youtube_explicit_credit = false) place about =
  let* song = Result.to_option (Tracks.song place about) in
  Some { song; upload; youtube_explicit_credit }

let plain ~most value = Result.to_option (Text.plain ~most value)

let optional_plain ~most = function
  | Some value when not (Json.is_blank value) -> Option.map Option.some (plain ~most value)
  | Some _ | None -> Some None

let valid_year = function
  | Some y when first_year <= y && y <= last_year -> Some y
  | Some _ | None -> None

let make_page ?channel ?album ?year ?upload ?(youtube_explicit_credit = false) ~tags place ~artist ~title ~seconds =
  let* artist = plain ~most:longest_name artist in
  let* title = plain ~most:longest_title title in
  let* channel = optional_plain ~most:longest_name channel in
  let* album = optional_plain ~most:longest_title album in
  Some { place; artist; title; seconds; channel; album; year = valid_year year; tags; upload; youtube_explicit_credit }

let playable_song (page : page) =
  let* seconds = page.seconds in
  if shortest_video <= seconds && seconds <= longest_video then
    found ?upload:page.upload ~youtube_explicit_credit:page.youtube_explicit_credit page.place
      { (about ~tags:page.tags ~artist:page.artist ~title:page.title seconds) with
        de_channel = page.channel; de_album = page.album; de_year = page.year }
  else None

(* -- Apple Music and iTunes. -- *)

let apple id ~artist ~title ~length ~album ~released ~isrc =
  let* place = Result.to_option (Result.bind (Track.of_string ("apple:" ^ id)) Track.place) in
  let* artist = text artist in
  let* title = text title in
  let* seconds = measured length in
  found place
    { (about ~tags:[ "apple-music" ] ~artist ~title seconds) with
      de_album = text album; de_year = year released; de_isrc = isrc }

let apple_song item =
  let* id = text (part "id" item) in
  let said = part "attributes" item in
  apple id ~artist:(part "artistName" said) ~title:(part "name" said) ~length:(part "durationInMillis" said)
    ~album:(part "albumName" said) ~released:(part "releaseDate" said) ~isrc:(isrc (part "isrc" said))

let itunes_song item = match part "trackId" item with
  | `Int id ->
    apple (string_of_int id) ~artist:(part "artistName" item) ~title:(part "trackName" item)
      ~length:(part "trackTimeMillis" item) ~album:(part "collectionName" item)
      ~released:(part "releaseDate" item) ~isrc:None
  | `Assoc _ | `Bool _ | `Float _ | `Intlit _ | `List _ | `Null | `String _ -> None

let no_list = Error "the answer has no list of songs"

let songs read : Yojson.Safe.t -> (t list, string) result = function
  | `List parts -> Ok (List.filter_map read parts)
  | `Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `Null | `String _ -> no_list

let apple_songs answer = songs apple_song (part "data" answer)

(* When Apple Music finds nothing, it leaves out [songs]. *)
let apple_search answer = match part "results" answer with
  | `Assoc results -> Option.fold (List.assoc_opt "songs" results) ~none:(Ok []) ~some:apple_songs
  | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null | `String _ -> no_list

let itunes answer = songs itunes_song (part "results" answer)

(* -- Spotify. -- *)

let spotify_place link =
  let* (place : Track.place) = Track.of_link link in
  match place.id with
  | Spotify_song _ -> Some place
  | Video _ | Apple_song _ | Soundcloud_song _ | Vault_file _ | Local_file _ -> None

let names parts = match List.filter_map written parts with
  | [] -> None
  | names -> Some (String.concat ", " names)

let spotify_song item =
  let* place = Option.bind (text (part "uri" item)) spotify_place in
  let* title = text (part "name" item) in
  let* seconds = measured (part "duration_ms" item) in
  let artist = names (List.map (part "name") (each (part "artists" item))) in
  let album = part "album" item in
  found place
    { (about ~tags:[ "spotify" ] ~artist:(Option.value artist ~default:"Spotify Artist") ~title seconds) with
      de_album = text (part "name" album); de_year = year (part "release_date" album);
      de_isrc = isrc (part "isrc" (part "external_ids" item)) }

let spotify_search answer = songs spotify_song (part "items" (part "tracks" answer))

let spotify_page place answer =
  let* title = text (part "title" answer) in
  let artist = Option.value (written (part "author_name" answer)) ~default:"Spotify" in
  make_page ~tags:[ "spotify" ] place ~artist ~title ~seconds:None

let spotify_token answer =
  let* token = text (part "access_token" answer) in
  Some (token, number (part "expires_in" answer))

(* -- SoundCloud. It writes "<title> by <account>". -- *)

let is_one_song player = List.exists (fun sub -> Json.contains player ~sub) [ "/tracks/"; "tracks%2F"; "tracks%2f" ]

let without_account account title =
  let ending = " by " ^ account in
  if String.ends_with ~suffix:ending title then String.sub title 0 (String.length title - String.length ending)
  else title

let soundcloud_page ?described place answer =
  let* title = written (part "title" answer) in
  let* player = text (part "html" answer) in
  let account = written (part "author_name" answer) in
  if not (is_one_song player) then None
  else
    let title = Option.fold account ~none:title ~some:(fun account -> without_account account title) in
    let artist = Option.value account ~default:"SoundCloud" in
    let seconds = Option.bind described (fun item -> page_seconds (part "duration" item)) in
    make_page ~tags:[ "soundcloud" ] place ~artist ~title ~seconds

(* -- YouTube. -- *)

type upload = {
  title : string;
  uploader : string;
  credit : (string * string) option;  (* The artist and the song, when YouTube names both. *)
  album : string option;
  released : int option;
}

let first_of parts = List.find_map Fun.id parts

let by_yt_dlp item =
  let artist = first_of [ written (part "artist" item); names (each (part "artists" item)) ] in
  let credit = match artist, written (part "track" item) with
    | Some artist, Some song -> Some (artist, song)
    | (Some _ | None), (Some _ | None) -> None in
  match written (part "title" item), credit with
  | None, None -> None
  | title, credit ->
    let uploader = first_of [ written (part "channel" item); written (part "uploader" item) ] in
    Some { title = Option.value title ~default:""; uploader = Option.value uploader ~default:""; credit;
           album = text (part "album" item);
           released = first_of [ year (part "release_year" item); year (part "release_date" item) ] }

let by_youtube answer =
  let* title = written (part "title" answer) in
  let uploader = Option.value (written (part "author_name" answer)) ~default:"" in
  Some { title; uploader; credit = None; album = None; released = None }

let video_page place seconds { title; uploader; credit; album; released } =
  let artist, song = match credit with
    | Some credit -> credit
    | None -> Radio_recording.split_upload ~title ~uploader in
  let artist = if artist = "" then "Unknown Artist" else artist in
  let upload = if title = "" then None else Some title in
  make_page ~tags:[ "youtube"; "search" ] ?upload ~channel:uploader ?album ?year:released
    ~youtube_explicit_credit:(Option.is_some credit) place ~artist ~title:song ~seconds

let video_song place seconds upload =
  let* page = video_page place (Some seconds) upload in
  playable_song page

let video_place item =
  let* link = first_of [ written (part "id" item); text (part "url" item) ] in
  let* (place : Track.place) = Track.of_link link in
  match place.id with
  | Video _ -> Some place
  | Spotify_song _ | Apple_song _ | Soundcloud_song _ | Vault_file _ | Local_file _ -> None

let read_video line =
  let* item = Result.to_option (Json.of_string line) in
  let* place = video_place item in
  let* seconds = playable (part "duration" item) in
  let* upload = by_yt_dlp item in
  Some (place, seconds, upload)

let videos output =
  let once kept ((place : Track.place), _, _ as video) =
    if List.exists (fun ((known : Track.place), _, _) -> known.id = place.id) kept then kept else video :: kept in
  let read = List.filter_map read_video (String.split_on_char '\n' output) in
  List.filter_map (fun (place, seconds, upload) -> video_song place seconds upload)
    (List.rev (List.fold_left once [] read))

let video place ~page ~described =
  let* titled = by_youtube page in
  let seconds = Option.bind described (fun item -> page_seconds (part "duration" item)) in
  let uploads = Option.to_list (Option.bind described by_yt_dlp) @ [ titled ] in
  List.find_map (video_page place seconds) uploads
