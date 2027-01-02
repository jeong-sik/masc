(* The part of radio-store-driver that addons/tests/test_radio_reports_in_ocaml.py
   and addons/tests/test_radio_feeds_in_ocaml.py ask. It has nothing to do with
   the records. *)

module Articles = Radio_reports.Articles
module Feeds = Radio_reports.Feeds
module Settings = Radio_reports.Settings
module Traffic = Radio_reports.Traffic
module Weather = Radio_reports.Weather

open Result.Syntax
let words text = `String text

let weather (report : Weather.t) instants =
  let local (reading : Weather.reading) = `List [ `Int reading.point.number; words (Weather.local reading) ] in
  `Assoc
    [ "observed", `Int report.observed;
      "expires", `Int (Weather.expires report);
      "holds", `List (List.map (fun at -> `Bool (Weather.holds report ~at)) instants);
      "readings", `List (List.map Weather.to_json report.readings);
      "national", words (Weather.national report);
      "closing", words (Weather.closing report);
      "local", `List (List.map local (Weather.local_order report)) ]

let traffic (report : Traffic.t) =
  let speed (speed : Traffic.speed) = `Int speed.tenths in
  `Assoc
    [ "checked", `Float report.checked; "city", speed report.city; "centre", speed report.centre;
      "words", words (Traffic.words report) ]

let article (article : Articles.t) =
  `List [ words article.address; words article.headline; `Float article.published_at; `Float article.expires_at ]

let feed (feed : Feeds.t) =
  `List
    [ words feed.id; words feed.credit; words feed.address; words (Feeds.section_to_string feed.section);
      `Int feed.lifetime ]

let feed_named id = Option.to_result (Feeds.find id) ~none:("there is no news feed " ^ id)

let from_catalog source id =
  let* choices, refresh = Feeds.catalog source in
  let selected = List.find_opt (fun (item : Feeds.t) -> String.equal item.id id) choices in
  let+ selected = Option.to_result selected ~none:("there is no news feed " ^ id) in
  choices, refresh, selected

let articles feed text =
  let+ rows = Articles.read feed text in
  `List (List.map article rows)

let act db = function
  | `List [ `String "weather coverage"; `String text ] ->
    let+ rule = Weather.coverage text in
    let area stations = `List (List.map (fun number -> `Int number) stations) in
    `List [ words rule.source; `Int rule.lasts; `List (List.map area rule.areas);
            `Int rule.most_kib; `Int rule.limits.recoveries; `Int rule.limits.cpu_seconds;
            `Int rule.limits.allocated_mib ]
  | `List [ `String "weather"; `String page; `Float now; `List instants ] ->
    let* report = Weather.parse page ~now in
    let* instants = Masc_result_list.map (function `Int at -> Ok at | _ -> Error "not a whole second") instants in
    Ok (weather report instants)
  | `List [ `String "traffic policy"; `String text ] ->
    let+ policy = Traffic.policy text in
    `Assoc [ "source", words policy.source; "valid_seconds", `Int policy.valid_seconds;
             "ahead_seconds", `Int policy.ahead_seconds; "behind_seconds", `Int policy.behind_seconds;
             "retry_seconds", `Int policy.retry_seconds; "demand_seconds", `Int policy.demand_seconds ]
  | `List [ `String "traffic"; `String body; `String date; `String age; `Float now ] ->
    Result.map traffic (Traffic.parse body ~date ~age ~now)
  | `List [ `String "weather channels"; `String path ] ->
    Result.map (fun names -> `List (List.map words names)) (Settings.weather_channels path)
  | `List [ `String "traffic plan"; `String path ] ->
    let* plan = Settings.traffic path in
    Ok (match plan with
        | None -> `Null
        | Some { channels; interval } -> `List [ `List (List.map words channels); `Int interval ])
  | `List [ `String "news feeds" ] -> Ok (`List (List.map feed Feeds.all))
  | `List [ `String "news catalog"; `String source; `String id; `String text ] ->
    let* choices, refresh, selected = from_catalog source id in
    let+ rows = articles selected text in
    `Assoc [ "refresh_seconds", `Int refresh; "feeds", `List (List.map feed choices); "articles", rows ]
  | `List [ `String "articles"; `String id; `String text ] ->
    let* feed = feed_named id in
    articles feed text
  | `List [ `String "article summary"; `String id; `String address; `String headline; `String page ] ->
    let* feed = feed_named id in
    Result.map words (Articles.summary feed.publisher ~address ~headline page)
  | `List [ `String "article summary"; `String source; `String id; `String address; `String headline; `String page ] ->
    let* _, _, feed = from_catalog source id in
    Result.map words (Articles.summary feed.publisher ~address ~headline page)
  | `List [ `String "channel feeds"; `String path ] ->
    let channel (id, feeds) = `List [ words id; `List (List.map (fun (feed : Feeds.t) -> words feed.id) feeds) ] in
    Result.map (fun channels -> `List (List.map channel channels)) (Settings.feeds path)
  | request -> Radio_script_requests.act db request
