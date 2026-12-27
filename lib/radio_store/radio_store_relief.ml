module Config = Radio_station.Config
module Database = Radio_store_database
module Instant = Radio_store_instant
module Laws = Radio_shifts_laws
module Presenters = Radio_store_presenters
module Schedule = Radio_station.Schedule
module Shifts = Radio_store_shifts
module Signal = Radio_store_signal
module Signals = Radio_store_signals
module Standby = Radio_store_standby

open Result.Syntax

(* Keep the station's order. A presenter may be named by several shows.
   Repetition affects neither the first choice nor the universal check. *)
let roster (station : Config.t) =
  station.standby_hosts @ Presenters.roster station @ Presenters.guests station

(* Existing station policy for another offer to the same person. *)
let repeat_after_seconds = 600.

let first db station ~channel ~primary ~since ~now ~busy =
  let* awaiting = Standby.awaited db ~now () in
  let pending = List.exists (fun (offer : Standby.kept) -> String.equal offer.channel channel) awaiting in
  let* recent = Standby.asked_since db ~channel (Float.max since (now -. repeat_after_seconds)) in
  let invited = List.map (fun (offer : Standby.kept) -> offer.relief) awaiting in
  let excluded = primary :: invited @ recent @ busy in
  Ok (Laws.choose_relief pending excluded (roster station))

(* The same key and canonical values as the installed station. Only a
   change to another live channel's regular assignments can invalidate
   the plan. An actual booking has its own history. *)
let key channel = "fill_roster:" ^ channel

let fingerprint (station : Config.t) others since =
  let name = function Some host -> `String host | None -> `Null in
  let hours (show : _ Radio_schedule_laws.show) =
    `List [ `Int show.sh_start; `Int show.sh_end; name show.sh_host ] in
  let assignments (ch : Config.channel) =
    ch.id, `List [ name ch.air.ch_default; `List (List.map hours ch.air.ch_shows) ] in
  Signal.digest [ `String "fill-roster-v1"; `Float since; `String station.timezone;
                  `Assoc (List.map assignments others) ]

let remember db station ~channel ~since =
  let* _ = Instant.exact "start of standby wait" since in
  let* stamp = fingerprint station (Presenters.others station channel) since in
  Database.set_meta db (key channel) stamp

let committed db ~planned ~since ~boundary ~at (place : Presenters.t) =
  let future = at >= boundary and ended = float_of_int place.on_air.ends <= boundary in
  match Laws.at_handover future ended (Presenters.microphone place) with
  | From_plan who -> Ok who
  | From_record None -> Ok None
  | From_record (Some who) ->
    match place.shift with
    | None -> Error "a presenter commitment has no shift"
    | Some kept ->
      let planned = planned && float_of_int kept.shift.sh_start > since in
      let+ held = Shifts.held_by db kept who ~at ~planned in
      if held then Some who else None

(* Observe every programme change, even when it occurs on a different
   channel from the previous change. A missing or invalid interval cannot
   establish continuous duty. *)
let handovers db station ~channel ~since ~boundary ~until =
  let others = Presenters.others station channel in
  let* stored = Database.meta db (key channel) in
  let* stamp = fingerprint station others since in
  let planned = Option.equal String.equal stored (Some stamp) in
  let rec loop turns at =
    if at >= until then Ok (List.rev turns)
    else
      let* places = Masc_result_list.map (fun ch -> Presenters.now db station ch ~at) others in
      let next = List.fold_left (fun stop (p : Presenters.t) ->
        Float.min stop (float_of_int p.on_air.ends)) until places in
      if next <= at then Ok []
      else
        let* names = Masc_result_list.map (committed db ~planned ~since ~boundary ~at) places in
        match List.filter_map Fun.id names with
        | [] -> Ok [ [] ]
        | here -> loop (here :: turns) next in
  loop [] since

let outcome db (station : Config.t) ~(channel : Config.channel) ~primary ~programme
    ~since ~reminder ~boundary =
  let* _ = Instant.exact "start of standby wait" since in
  let* _ = Instant.exact "standby reporting boundary" boundary in
  let slot = Schedule.at station.zone channel (Instant.second boundary) in
  let* turns = match slot.show with
    | None -> Ok []
    | Some _ -> handovers db station ~channel:channel.id ~since ~boundary ~until:(float_of_int slot.ends) in
  let roster = Laws.available_for_relief [ primary ] turns (roster station) in
  Standby.relief db ~channel:channel.id ~primary ~programme ~since ~reminder ~boundary ~roster

let line (station : Config.t) ~outputs candidate =
  let* primary =
    if Laws.may_cover false (Presenters.roster station) station.standby_hosts candidate
    then Signal.presenter_line ~outputs Signal.Laws.From_wire (Some candidate)
    else Ok Signal.cue in
  if not (String.equal primary Signal.cue && List.mem candidate (Presenters.guests station))
  then Ok primary
  else
    let+ panel = Radio_station.Text.port "panel" candidate in
    Signal.Laws.using_line (fun port -> List.mem port outputs) panel Signal.cue

let post db station (place : Presenters.t) ~primary ~programme ~relief ~at ~outputs ~returns =
  let slot = Presenters.place place and channel = place.channel.id in
  let* binding = line station ~outputs relief in
  let timeout = at +. float_of_int station.standby_offer_timeout_seconds in
  let expires_at = match place.channel.air.ch_shows with
    | [] -> timeout
    | _ :: _ -> Float.min timeout (float_of_int slot.sl_end) in
  let* offer = Standby.offer db ~channel ~slot_start:slot.sl_start ~primary ~relief
      ~programme:(Some programme) ~expires_at ~at in
  let payload =
    [ "offer_id", `String offer.id; "channel", `String channel;
      "primary_host", `String primary; "primary_host_name", `String (Config.credit station primary);
      "relief_host", `String relief; "show_title", `String slot.sl_title;
      "scope", `String "one_break_relief_only"; "expires_at", `Float offer.expires_at;
      "tools", `List [ `String "radio_inbox"; `String "radio_standby_reply"; `String "radio_search" ] ] in
  let+ posted = Signals.post db ~binding Signal.Laws.Standby_offer payload ~key:("standby:" ^ offer.id)
      ~coalesce:("standby:" ^ channel ^ ":" ^ relief) ~returns ~at () in
  posted.wakes

let invite db (station : Config.t) (place : Presenters.t) ~since ~at ~busy ~outputs ~returns =
  let read = Database.reading db in
  let* live = Radio_store_mode.on_air read in
  let* programme = Presenters.key place in
  match place.presenter, programme with
  | Some primary, Some programme when live && station.standby_failover_seconds > 0 &&
      since <= at && float_of_int place.on_air.starts <= at && at < float_of_int place.on_air.ends ->
    let* choice = first read station ~channel:place.channel.id ~primary ~since ~now:at ~busy in
    (match choice with
     | None -> Ok false
     | Some relief -> post db station place ~primary ~programme ~relief ~at ~outputs ~returns)
  | _ -> Ok false
