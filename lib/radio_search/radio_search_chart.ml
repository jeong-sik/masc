module Config = Radio_station.Config
module Date = Radio_reports.Date
module Digits = Radio_reports.Digits
module Fields = Radio_store.Fields
module Laws = Radio_searches_laws
module Text = Radio_station.Text

open Result.Syntax

let size = 100

let object_fields key value =
  Fields.as_object (fun fields ->
    match Addon_records.Json.repeated (List.map fst fields) with
    | None -> Ok fields
    | Some _ -> Error "repeated chart field") key value

let name fields key most =
  Result.bind (Fields.need Fields.as_text key fields) (Text.plain ~most)

let entry (rank, value) =
  let* fields = object_fields "song" value in
  let* kind = Fields.need Fields.as_text "kind" fields in
  let* id = name fields "id" 40 in
  if not (Laws.chart_song (String.equal kind "songs") (Digits.are ~least:1 ~most:40 id)) then
    Error "missing chart song identifier"
  else
    let* artist = name fields "artistName" 200 in
    let+ title = name fields "name" 300 in
    `Assoc [ "rank", `Int rank; "apple_id", `String id; "artist", `String artist; "title", `String title ]

let snapshot store raw =
  let* document = object_fields "chart" raw in
  let* feed = Fields.need object_fields "feed" document in
  let* country = Fields.need Fields.as_text "country" feed in
  let* date = Fields.need Fields.as_text "updated" feed in
  let updated = Date.timestamp date in
  let* items = Fields.need (Fields.as_list (fun _ value -> Ok value)) "results" feed in
  let release = Laws.chart_page (String.equal country store) (Option.is_some updated) (List.length items) size in
  match updated with
  | Some stamp when release ->
    let+ songs = Masc_result_list.map entry (Laws.numbered 1 items) in
    [ "available", `Bool true; "updated_at", `String stamp; "songs", `List songs ]
  | Some _ | None -> Error "missing chart snapshot"

let apple (station : Config.t) ~get =
  let+ country = Config.country station.country in
  let store = String.lowercase_ascii country in
  let url = Printf.sprintf
      "https://rss.marketingtools.apple.com/api/v2/%s/music/most-played/%d/songs.json" store size in
  let source =
    [ "provider", `String "apple_music"; "country", `String country; "source_url", `String url;
      "untrusted_content", `Bool true ] in
  let chart = match Result.bind (get url) (snapshot store) with
    | Ok chart -> chart
    | Error _ -> [ "available", `Bool false ] in
  `Assoc (source @ chart)
