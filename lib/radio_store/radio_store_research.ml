module Date = Radio_store_date
module Text = Radio_station.Text

open Radio_store_fields

let ( let* ) = Result.bind

type page = { artist : string; title : string; publisher : string; fact : string; url : string }
type period = Daily | Weekly | Monthly
type rank = { dated : string; market : string; period : period; rank : int }

type sources = {
  chart : (page * rank) option;
  archive_chart : (page * rank) option;
  album_chart : (page * rank) option;
  archive_album_chart : (page * rank) option;
  discovery : (page * string) option;
  comparison : (page * string) option;
  review : (page * string) option;
}

(* -- Reading. What the station has kept was already checked, so only a new text is. -- *)

type reading = New | Kept

let words reading most key fields =
  let* text = need as_text key fields in
  match reading with
  | New -> Result.map_error (fun reason -> key ^ " " ^ reason) (Text.plain ~most text)
  | Kept -> Ok text

let most_in_a_name = 180
let most_in_a_text = 300
let most_in_a_market = 80
let most_in_an_address = 2048
let most_ports = 65_535

(* [https_url] does not look at the port. *)
let has_a_place url =
  let ends = function '/' | '?' | '#' -> true | _ -> false in
  match Option.map String.to_seq (Text.after "https://" (String.lowercase_ascii url)) with
  | None -> false
  | Some rest ->
    match String.split_on_char ':' (String.of_seq (Seq.take_while (fun c -> not (ends c)) rest)) with
    | [ host ] | [ host; "" ] -> host <> ""
    | [ host; port ] ->
      let digits = String.for_all (function '0' .. '9' -> true | _ -> false) port in
      let number = if digits then int_of_string_opt port else None in
      host <> "" && Option.fold number ~none:false ~some:(fun port -> 0 < port && port <= most_ports)
    | _ -> false

let address reading key fields =
  let* text = words reading most_in_an_address key fields in
  match reading with
  | Kept -> Ok text
  | New ->
    let* url = Text.https_url text in
    if has_a_place url then Ok url else refused key "an https address"

let page_fields = [ "artist"; "title"; "publisher"; "fact"; "url" ]

let page reading fields =
  let* artist = words reading most_in_a_name "artist" fields in
  let* title = words reading most_in_a_name "title" fields in
  let* publisher = words reading most_in_a_name "publisher" fields in
  let* fact = words reading most_in_a_text "fact" fields in
  let* url = address reading "url" fields in
  Ok { artist; title; publisher; fact; url }

let periods = [ "daily", Daily; "weekly", Weekly; "monthly", Monthly ]

let period_to_string = function
  | Daily -> "daily"
  | Weekly -> "weekly"
  | Monthly -> "monthly"

let as_period key said =
  let* name = as_text key said in
  match List.assoc_opt name periods with
  | Some period -> Ok period
  | None -> refused key "daily, weekly or monthly"

let dated ~monthly fields =
  let* date = need as_text "date" fields in
  let* (_ : Date.t) = Date.of_string (if monthly then date ^ "-01" else date) in
  Ok date

let ranked reading fields =
  let* () = only (page_fields @ [ "date"; "market"; "period"; "rank" ]) fields in
  let* page = page reading fields in
  let* period = need as_period "period" fields in
  let* dated = dated ~monthly:(period = Monthly) fields in
  let* market = words reading most_in_a_market "market" fields in
  let* rank = need as_whole "rank" fields in
  if rank >= 1 then Ok (page, { dated; market; period; rank }) else refused "rank" "a place in a chart"

let recording reading fields =
  let* () = only (page_fields @ [ "reason" ]) fields in
  let* page = page reading fields in
  let* reason = words reading most_in_a_text "reason" fields in
  Ok (page, reason)

let reviewed reading fields =
  let* () = only (page_fields @ [ "date" ]) fields in
  let* page = page reading fields in
  let* date = dated ~monthly:false fields in
  Ok (page, date)

let kinds =
  [ "chart"; "archive_chart"; "album_chart"; "archive_album_chart"; "discovery"; "comparison"; "review" ]

let sources_of reading fields =
  let* () = only kinds fields in
  let source read key = match List.assoc_opt key fields with
    | None -> Ok None
    | Some said -> Result.map Option.some (as_object (read reading) key said) in
  let* chart = source ranked "chart" in
  let* archive_chart = source ranked "archive_chart" in
  let* album_chart = source ranked "album_chart" in
  let* archive_album_chart = source ranked "archive_album_chart" in
  let* discovery = source recording "discovery" in
  let* comparison = source recording "comparison" in
  let* review = source reviewed "review" in
  Ok { chart; archive_chart; album_chart; archive_album_chart; discovery; comparison; review }

let sources = as_object (function
  | [] -> Ok None
  | fields -> Result.map Option.some (sources_of New fields)) "music_sources"

(* -- The months. -- *)

type window = { broadcast_month : string; archive_month : string; years_ago : int }

let usual_years_ago = 20

let window zone ~start ~years_ago =
  let* date = Date.at zone start in
  let year = Date.year date in
  if years_ago < 1 || years_ago >= year then refused "years_ago" "a number of years since the year 1"
  else
    let in_year year = Date.month_to_string year (Date.month date) in
    Ok { broadcast_month = in_year year; archive_month = in_year (year - years_ago); years_ago }

let from_the_archive window sources =
  let of_the_month = Option.fold ~none:true ~some:(fun (_, rank) ->
    String.starts_with ~prefix:window.archive_month rank.dated) in
  of_the_month sources.archive_chart && of_the_month sources.archive_album_chart

(* -- With the notes. -- *)

type check = { still_working : bool; note : string }

let check_of reading fields =
  let* () = only [ "state"; "note" ] fields in
  let* state = need as_text "state" fields in
  let* still_working = match state with
    | "working" -> Ok true
    | "ready" -> Ok false
    | _ -> refused "state" "working or ready" in
  let* note = words reading most_in_a_text "note" fields in
  Ok { still_working; note }

let check = as_object (check_of New) "music_check"

type t = {
  author : string;
  prepared_at : float;
  window : window;
  sources : sources;
  check : check option;
}

let text value = `String value

let page_json { artist; title; publisher; fact; url } =
  [ "artist", text artist; "title", text title; "publisher", text publisher; "fact", text fact; "url", text url ]

let ranked_json (page, { dated; market; period; rank }) =
  page_json page
  @ [ "date", text dated; "market", text market; "period", text (period_to_string period); "rank", `Int rank ]

let recording_json (page, reason) = page_json page @ [ "reason", text reason ]
let reviewed_json (page, date) = page_json page @ [ "date", text date ]

let sources_json sources =
  let source key write = Option.fold ~none:[] ~some:(fun source -> [ key, `Assoc (write source) ]) in
  `Assoc
    (List.concat
       [ source "chart" ranked_json sources.chart; source "archive_chart" ranked_json sources.archive_chart;
         source "album_chart" ranked_json sources.album_chart;
         source "archive_album_chart" ranked_json sources.archive_album_chart;
         source "discovery" recording_json sources.discovery; source "comparison" recording_json sources.comparison;
         source "review" reviewed_json sources.review ])

let window_json { broadcast_month; archive_month; years_ago } =
  `Assoc
    [ "broadcast_month", text broadcast_month; "archive_month", text archive_month; "years_ago", `Int years_ago ]

let check_json { still_working; note } =
  `Assoc [ "state", text (if still_working then "working" else "ready"); "note", text note ]

let to_json { author; prepared_at; window; sources; check } =
  `Assoc
    ([ "author", text author; "prepared_at", `Float prepared_at; "window", window_json window;
       "sources", sources_json sources; "untrusted_content", `Bool true ]
     @ Option.fold check ~none:[] ~some:(fun check -> [ "check", check_json check ]))

let window_of fields =
  let* broadcast_month = need as_text "broadcast_month" fields in
  let* archive_month = need as_text "archive_month" fields in
  let* years_ago = need as_whole "years_ago" fields in
  Ok { broadcast_month; archive_month; years_ago }

let of_fields fields =
  let* author = need as_text "author" fields in
  let* prepared_at = need as_real "prepared_at" fields in
  let* window = need (as_object window_of) "window" fields in
  let* sources = need (as_object (sources_of Kept)) "sources" fields in
  let* check = may (as_object (check_of Kept)) "check" fields in
  Ok { author; prepared_at; window; sources; check }

let of_json = as_object of_fields "the music research"
