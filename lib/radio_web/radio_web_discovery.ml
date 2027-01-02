module Json = Addon_records.Json
module Laws = Radio_web_laws
module Public = Radio_search.Public
module Table = Radio_station.Table
module Text = Radio_station.Text

open Result.Syntax

type limits = {
  usually : int; most : int; rate : int; simultaneous : int; request : int;
  catalogue_default : int; catalogue_maximum : int;
  words : int; link : int; caption : int;
}

let read_limits document =
  let* document = Otoml.Parser.from_string_result document in
  let* fields = Table.table "public-search.toml" document in
  let* () = Table.only [ "default_results"; "maximum_results"; "requests_per_minute";
                         "catalogue_default_results"; "catalogue_maximum_results";
                         "query_characters"; "link_characters"; "video_caption_characters";
                         "concurrent_searches"; "request_bytes"; "reply_bytes"; "timeout_seconds" ] fields in
  let positive name =
    match Option.bind (Table.find fields name) Table.whole_of with
    | Some value when value > 0 -> Ok value
    | None | Some _ -> Table.error "%s must be a positive integer" name in
  let* usually = positive "default_results" in
  let* most = positive "maximum_results" in
  let* catalogue_default = positive "catalogue_default_results" in
  let* catalogue_maximum = positive "catalogue_maximum_results" in
  let* rate = positive "requests_per_minute" in
  let* simultaneous = positive "concurrent_searches" in
  let* words = positive "query_characters" in
  let* link = positive "link_characters" in
  let* caption = positive "video_caption_characters" in
  let* request = positive "request_bytes" in
  let* _ = positive "reply_bytes" in
  let* _ = positive "timeout_seconds" in
  if usually > most then Error "default_results cannot exceed maximum_results"
  else if catalogue_default > catalogue_maximum then
    Error "catalogue_default_results cannot exceed catalogue_maximum_results"
  else if words > link then Error "query_characters cannot exceed link_characters"
  else if caption >= words then Error "A video caption must leave room for the video ID"
  else Ok { usually; most; catalogue_default; catalogue_maximum; rate; simultaneous; request; words; link; caption }

let limits =
  match read_limits Radio_data.Public_search.text with
  | Ok values -> values
  | Error reason -> invalid_arg ("public-search.toml: " ^ reason)

let searches_a_minute = limits.rate
let most_searching = limits.simultaneous
let request_bytes = limits.request
let longest_words = limits.words
let longest_link_text = limits.link
let longest_caption = limits.caption

type answer = Items of Yojson.Safe.t list | Tracks of Yojson.Safe.t list | No_answer | Invalid_limit | Invalid_encoding

let catalogue ~skipped db ~text ~limit =
  if not (String.is_valid_utf_8 text) then Ok Invalid_encoding
  else
    match Laws.page_size limits.catalogue_default limits.catalogue_maximum (Radio_web_query.count limit) with
    | None -> Ok Invalid_limit
    | Some most ->
      let query = Text.beginning ~most:longest_words (Json.stripped text) in
      let+ { Radio_store.Search.selected = songs; unreadable } = Radio_store.Search.public_matches db ~most query in
      if unreadable > 0 then skipped unreadable;
      Tracks (List.map Radio_web_song.public songs)

let find ~skipped db access ~country ~text ~limit =
  if not (String.is_valid_utf_8 text) then Ok Invalid_encoding
  else
    (* Strip before either limit. Only a link needs more than the words limit. *)
    let text = Text.beginning ~most:longest_link_text (Json.stripped text) in
    let text = match Radio_station.Track.of_link text with
      | Some _ -> text
      | None -> Text.beginning ~most:longest_words text in
    match Laws.discover limits.usually limits.most (String.equal text "") (Radio_web_query.count limit) with
    | No_search -> Ok (Items [])
    | Bad_limit -> Ok Invalid_limit
    | Search_for most ->
      let+ { Public.offers; unanswered; unreadable } = Public.offers db access ~country ~most text in
      if unreadable > 0 then skipped unreadable;
      match offers, unanswered with
      | [], _ :: _ -> No_answer
      | _, _ -> Items (List.map Radio_web_song.offer offers)

let version = 2
let protocol = `Assoc [ "radio_discover", `Int version ]

type notice = Invalid_request | Invalid_country | Catalogue_read | Skipped of int

let exchange ~report db services line =
  let skipped count = report (Skipped count) in
  let count = function `String value -> Some value | _ -> None in
  let request = function
    | `List [ `String "songs"; `String text; ((`Null | `String _) as size) ] ->
      catalogue ~skipped db ~text ~limit:(count size) |> Result.map_error (fun _ -> Catalogue_read)
    | `List [ `String country; `Bool online; `String text; ((`Null | `String _) as size) ] ->
      let* country = Radio_station.Config.country country |> Result.map_error (fun _ -> Invalid_country) in
      let access = if online then Public.Online services else Public.Catalog in
      find ~skipped db access ~country ~text ~limit:(count size) |> Result.map_error (fun _ -> Catalogue_read)
    | _ -> Error Invalid_request in
  let parsed = Json.of_string line |> Result.map_error (fun _ -> Invalid_request) in
  match Result.bind parsed request with
  | Ok (Tracks songs) -> `Assoc [ "tracks", `List songs ]
  | Ok (Items items) -> `Assoc [ "items", `List items ]
  | Ok No_answer -> `Assoc [ "unavailable", `String "service" ]
  | Ok Invalid_limit -> `Assoc [ "invalid", `String "limit" ]
  | Ok Invalid_encoding -> `Assoc [ "invalid", `String "encoding" ]
  | Error failure ->
    report failure;
    `Assoc [ "unavailable", `String "reader" ]
