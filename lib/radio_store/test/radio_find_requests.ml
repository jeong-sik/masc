(* The part of radio-store-driver that addons/tests/test_radio_finds_in_ocaml.py
   asks. It has nothing to do with the records. *)

module Answers = Radio_search.Answers
module Laws = Radio_catalog_laws
module Order = Radio_search.Order
module Track = Radio_station.Track

open Result.Syntax

let or_null shown = Option.fold ~none:`Null ~some:shown
let words text = `String text

let found ({ song; upload; _ } : Answers.t) =
  let about = song.about in
  `List
    [ words (Track.to_string song.place.id); words about.de_artist; words about.de_title; `Int about.de_seconds;
      or_null words about.de_channel; or_null words about.de_album;
      or_null (fun year -> `Int year) about.de_year;
      or_null (fun isrc -> words (Radio_recording.isrc_to_string isrc)) about.de_isrc; or_null words upload ]

let found_page ({ place; artist; title; seconds; channel; album; year; upload; _ } : Answers.page) =
  `List
    [ words (Track.to_string place.id); words artist; words title;
      or_null (fun s -> `Int s) seconds;
      or_null words channel; or_null words album;
      or_null (fun y -> `Int y) year; `Null; or_null words upload ]

let all_found songs = Ok (`List (List.map found songs))
let list_found songs = Result.bind songs all_found
let one_found song = all_found (Option.to_list song)
let one_page page = Ok (`List (List.map found_page (Option.to_list page)))

(* -- A song of the order: its id, artist, title and channel, whether it was
   played, and whether everybody hears it. -- *)

let texts = Masc_result_list.map (function `String text -> Ok text | _ -> Error "not a text")

let choice asked = function
  | `List [ `String id; `String artist; `String title; `String channel; `Bool played; `Bool automatic ] ->
    let* track = Track.of_string id in
    let about : string Laws.details =
      { de_artist = artist; de_title = title; de_seconds = 200; de_channel = Some channel; de_tags = [];
        de_isrc = None; de_album = None; de_year = None; de_file = None } in
    Ok (Order.choice ~asked ~played ~automatic track about id)
  | _ -> Error "not a song"

let act db = function
  | `List [ `String "apple search"; answer ] -> list_found (Answers.apple_search answer)
  | `List [ `String "apple songs"; answer ] -> list_found (Answers.apple_songs answer)
  | `List [ `String "itunes"; answer ] -> list_found (Answers.itunes answer)
  | `List [ `String "spotify search"; answer ] -> list_found (Answers.spotify_search answer)
  | `List [ `String "spotify song"; answer ] -> one_found (Answers.spotify_song answer)
  | `List [ `String "page"; `String link; answer ] ->
    let* place = Option.to_result (Track.of_link link) ~none:"not a link of a song" in
    (match place.id with
     | Spotify_song _ -> one_page (Answers.spotify_page place answer)
     | Soundcloud_song _ -> one_page (Answers.soundcloud_page place answer)
     | Video _ | Apple_song _ | Vault_file _ | Local_file _ -> Error "not a link with such a page")
  | `List [ `String "page"; `String link; answer; described ] ->
    let* place = Option.to_result (Track.of_link link) ~none:"not a link of a song" in
    let described = match described with `Null -> None | described -> Some described in
    (match place.id with
     | Soundcloud_song _ -> one_page (Answers.soundcloud_page ?described place answer)
     | Spotify_song _ | Video _ | Apple_song _ | Vault_file _ | Local_file _ -> Error "not a link with such a page")
  | `List [ `String "videos"; `String output ] -> all_found (Answers.videos output)
  | `List [ `String "video"; `String link; page; described ] ->
    let* place = Option.to_result (Track.of_link link) ~none:"not a link of a video" in
    let described = match described with `Null -> None | described -> Some described in
    one_page (Answers.video place ~page ~described)
  | `List [ `String "page of songs"; `String asked; `Int most; `List saved; `List songs ] ->
    let* saved = texts saved in
    let* choices = Masc_result_list.map (choice asked) songs in
    Ok (`List (List.map words (Order.page ~saved:(fun id -> List.mem id saved) ~most choices)))
  | `List [ `String "shortlist"; `String asked; `Int most; `List there; `List songs ] ->
    let* there = texts there in
    let* choices = Masc_result_list.map (choice asked) songs in
    let looked_at = ref [] in
    let ready id = looked_at := id :: !looked_at; List.mem id there in
    let chosen = Order.shortlist ~ready ~most choices in
    Ok (`List [ `List (List.map words chosen); `List (List.rev_map words !looked_at) ])
  | request -> Radio_audience_requests.act db request
