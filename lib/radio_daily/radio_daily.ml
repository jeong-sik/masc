module Archive = Radio_daily_archive
module Fields = Radio_store.Fields
module Json = Addon_records.Json
module Page = Radio_daily_page
module Text = Radio_station.Text

open Result.Syntax

(* Only the private book builder supplies [content], which already contains
   escaped text and its markup. No path or database is accepted here. *)
type publication =
  | Preview of Page.t
  | Edition of { page : Page.t; days : string list; sheets : Yojson.Safe.t }

let date key data =
  let* name = Fields.as_text key data in
  let bad () = Fields.refused key "an ISO calendar date" in
  match String.split_on_char '-' name with
  | [ yyyy; mm; dd ] ->
    (match int_of_string_opt yyyy, int_of_string_opt mm, int_of_string_opt dd with
     | Some y, Some m, Some d
       when y > 0 && Option.is_some (Ptime.of_date (y, m, d)) &&
            String.equal name (Printf.sprintf "%04d-%02d-%02d" y m d) -> Ok name
     | _ -> bad ())
  | _ -> bad ()

(* Only a station master identifies an audio file in the private player.
   Other sources still have a card, without a recording link. *)
let master file =
  let open Option.Syntax in
  let* stem = Filename.chop_suffix_opt ~suffix:".mp3" file in
  let* digest = Text.after "station-" stem in
  Result.to_option (Text.sha256 digest)

let heading = function
  | `Null -> Ok ""
  | value -> Fields.as_text "heading" value

let recording = function
  | `Null -> Ok None
  | value -> Result.map master (Fields.as_text "recording" value)

let card _ : Yojson.Safe.t -> (Page.card, string) result = function
  | `List [ `String channel; `String tag; title; `String caption; `String content; `Bool opened; file ] ->
    let* heading = heading title in
    let+ audio = recording file in
    { Page.channel; tag; heading; caption; content; opened; audio }
  | _ -> Error "Invalid card in the daily edition"

let tab (key, data) =
  let* name = Text.slug key in
  match data with
  | `List [ `String title; `String help; cards ] ->
    let+ cards = Fields.as_list card "daily cards" cards in
    { Page.name; title; help; cards }
  | _ -> Error "Invalid tab in the daily edition"

let tabs fields =
  match fields, Json.repeated (List.map fst fields) with
  | [], _ -> Error "The daily edition needs a tab"
  | _ :: _, Some _ -> Error "Duplicate tab in the daily edition"
  | _ :: _, None -> Masc_result_list.map tab fields

let statistic _ = function
  | `List [ `String label; `Int count ] when count >= 0 -> Ok (label, count)
  | _ -> Error "A daily statistic requires a label and a nonnegative count"

let page fields =
  let* () = Fields.only [ "day"; "station"; "timezone"; "motto"; "timestamp"; "stats"; "tabs" ] fields in
  let field = Fields.need Fields.as_text in
  let* day = Fields.need date "day" fields in
  let* station = field "station" fields in
  let* timezone = field "timezone" fields in
  let* motto = field "motto" fields in
  let* timestamp = field "timestamp" fields in
  let* stats = Fields.need (Fields.as_list statistic) "stats" fields in
  let+ tabs = Fields.need (Fields.as_object tabs) "tabs" fields in
  { Page.day; station; timezone; motto; timestamp; stats; tabs }

let publication fields =
  let* kind = Fields.need Fields.as_text "kind" fields in
  let* page = Fields.need (Fields.as_object page) "page" fields in
  match kind with
  | "preview" ->
    let+ () = Fields.only [ "kind"; "page" ] fields in
    Preview page
  | "edition" ->
    let* () = Fields.only [ "kind"; "page"; "previous"; "sheets" ] fields in
    let* days = Fields.need (Fields.as_list date) "previous" fields in
    let+ sheets = Fields.need (fun _ data -> Ok data) "sheets" fields in
    Edition { page; days; sheets }
  | _ -> Error "Unknown daily edition"

let render input =
  let* data = Json.of_string input in
  let* kind = Fields.as_object publication "daily edition" data in
  match kind with
  | Preview page -> Ok ("preview", Page.render Preview page, "")
  | Edition { page; days; sheets } ->
    let* zip = Archive.make ~html:(Page.render Archive page) sheets in
    Ok ("edition", Page.render (Local days) page, zip)

let main () =
  match render (In_channel.input_all stdin) with
  | Error _ ->
    prerr_endline "Cannot prepare the requested daily edition";
    2
  | Ok (kind, html, archive) ->
    let header = `List [ `String kind; `Int (String.length html); `Int (String.length archive) ] in
    print_endline (Yojson.Safe.to_string header);
    output_string stdout html;
    output_string stdout archive;
    flush stdout;
    0
