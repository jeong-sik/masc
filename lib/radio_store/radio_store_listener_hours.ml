module Audience = Radio_store_audience
module Config = Radio_station.Config
module Date = Radio_store_date
module Fields = Radio_store_fields
module Hours = Map.Make (Int)
module Instant = Radio_store_instant
module Laws = Radio_audience_laws
module Json = Addon_records.Json
module Table = Radio_station.Table
module Text = Radio_station.Text

open Result.Syntax

type trouble = Radio_store_command.trouble =
  | Refused of { code : string; reason : string }
  | Failed of string

type request = Fields.fields
type window = { hours : int; channel : string option }

let request value =
  let check code = Result.map_error (fun reason -> Refused { code; reason }) in
  let* fields = check "invalid_input" (Fields.as_object Result.ok "radio_listeners" value) in
  let+ () = check "invalid_fields" (Fields.only [ "hours"; "channel" ] fields) in
  fields

let parsed values () =
  let* document = Table.of_json (`Assoc values) in
  let* fields = Table.table "radio_listeners" document in
  let* hours = Table.whole ~least:1 ~most:168 ~default:24 fields "hours" in
  let name value =
    if Json.is_blank value || String.contains value '\000' || List.compare_length_with (Text.scalars value) 64 > 0
    then Error "channel must be nonempty text up to 64 characters"
    else Ok value in
  let+ channel = Table.given name fields "channel" in
  { hours; channel }

let width = Audience.seconds_in_an_hour

type sample = { station : Audience.hour option; channels : (string * Audience.hour) list }

let sample (hour : Audience.hour) rows add =
  Hours.update hour.start (fun before ->
    Some (add (Option.value before ~default:{ station = None; channels = [] }))) rows

(* The absence of samples is distinct from an hour with zero listeners.
   A channel may have been removed since an hour was sampled. *)
let read db ~requested ~first ~last =
  let* station = Audience.station_hours db ~first ~last in
  let* channels = Audience.channel_hours db ~first ~last in
  let add_station rows hour = sample hour rows (fun row -> { row with station = Some hour }) in
  let add_channel rows (channel, hours) =
    let add rows hour = sample hour rows (fun row -> { row with channels = (channel, hour) :: row.channels }) in
    if Laws.includes requested channel then List.fold_left add rows hours else rows in
  let rows = List.fold_left add_station Hours.empty station in
  Ok (Hours.bindings (List.fold_left add_channel rows channels))

let summary (hour : Audience.hour) =
  (* Round the stored quotient once, as the station displays it. *)
  let average = float_of_string (Printf.sprintf "%.1f" (Audience.average hour)) in
  `Assoc
    [ "low", `Int hour.low; "high", `Int hour.high; "average", `Float average; "samples", `Int hour.samples ]

let show zone ~now (start, row) =
  let+ label = Date.minute zone start in
  let station = match row.station with
    | None -> []
    | Some hour -> [ "station", summary hour ] in
  let channels = List.rev_map (fun (id, hour) -> id, summary hour) row.channels in
  `Assoc
    ([ "hour", `String label; "complete", `Bool (Laws.complete width start (Instant.second now)) ]
     @ station @ [ "channels", `Assoc channels ])

let page (limits : Config.listener_limits) (counts : Audience.counts) omitted hours =
  let listening =
    `Assoc
      [ "listening", `Int counts.listening; "hidden", `Int counts.hidden; "apple_music", `Int counts.apple;
        "station_audio", `Int counts.station_recording ] in
  let left = if omitted = 0 then [] else [ "older_hours_omitted", `Int omitted ] in
  `Assoc ([ "sample_seconds", `Int limits.period; "now", listening; "hours", `List hours ] @ left)

let answer db (station : Config.t) audience ~now ~fits request =
  let known window = match window.channel with
    | None -> true
    | Some name -> List.exists (fun (ch : Config.channel) -> String.equal ch.id name) station.channels in
  match Laws.report station.listener_counts (parsed request) known with
  | Counting_off -> Error (Refused { code = "listener_counts_off"; reason = "This station does not count listeners" })
  | Invalid_values reason -> Error (Refused { code = "invalid_input"; reason })
  | Unknown_channel request ->
    let reason = match request.channel with
      | Some name when Result.is_ok (Text.slug name) -> "Unknown channel: " ^ name
      | None | Some _ -> "Invalid channel: use lowercase letters, digits, and hyphens" in
    Error (Refused { code = "refused"; reason })
  | Show (limits, request) ->
    let last = Audience.hour_start now in
    let first = Laws.first_hour width last request.hours in
    let counts = Audience.counts ~limits ~now audience in
    let rows =
      let* rows = read db ~requested:request.channel ~first ~last in
      Masc_result_list.map (show station.zone ~now) rows in
    let+ rows = Result.map_error (fun why -> Failed why) rows in
    let render = page limits counts in
    let omitted, kept = Laws.page (fun omitted kept -> fits (render omitted kept)) rows in
    render omitted kept
