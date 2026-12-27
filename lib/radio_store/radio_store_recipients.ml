module Clock = Radio_store_clock
module Cues = Radio_store_cues
module Fields = Radio_store_fields
module Kinds = Radio_signals_laws
module Laws = Radio_recipients_laws
module People = Radio_store_presenters
module Shifts = Radio_shifts_laws
module Signal = Radio_store_signal
module Text = Radio_station.Text

open Result.Syntax

type decision = Laws.decision = Deliver | Wait | Retire

let together = Laws.together
let wired outputs name = List.exists (String.equal name) outputs
let matches payload field expected = Signal.text_in payload field = Some expected

let optional read key expected fields =
  match List.assoc_opt key fields with
  | None -> true
  | Some value ->
    match read key value with
    | Ok found -> found = expected
    | Error _ -> false

let same_slot (place : People.t) (notice : Signal.kept) =
  let slot = place.on_air in
  notice.created_at >= float_of_int slot.starts &&
  optional Fields.as_whole "slot_start" slot.starts notice.payload &&
  optional Fields.as_whole "slot_end" slot.ends notice.payload

let active_assignment (place : People.t) (notice : Signal.kept) =
  match place.channel.air.ch_shows, place.shift with
  | [], _ -> true
  | _ :: _, None -> false
  | _ :: _, Some kept ->
    Shifts.to_cue true true (People.place place) place.presenter kept.shift && same_slot place notice

let presenter (ctx : Clock.context) (notice : Signal.kept) =
  let place = ctx.place and fields = notice.payload in
  let same = matches fields "channel" place.channel.id &&
    Option.fold ~none:false ~some:(matches fields "host") place.presenter in
  let scheduled = not (List.is_empty place.channel.air.ch_shows) in
  let shift = match place.shift with
    | None -> false
    | Some kept ->
      optional Fields.as_text "shift_id" kept.shift.sh_id fields &&
      (Option.is_none notice.back || active_assignment place notice) in
  let programme = Option.fold ~none:false
      ~some:(fun key -> optional Fields.as_text "programme_key" key fields) ctx.programme in
  Laws.presenter same scheduled shift (same_slot place notice) programme

let return_to (notice : Signal.kept) ~outputs ~host =
  match notice.back with
  | None -> Ok Deliver
  | Some back ->
    let* mic = Text.port "mic" host in
    let+ person = Text.port "return" host in
    Laws.returning (String.equal notice.binding mic) (String.equal back person) (wired outputs back)

let guest (notice : Signal.kept) ~outputs ~guest ~started ~early =
  let* panel = Text.port "panel" guest in
  let+ person = Text.port "return" guest in
  let back = Option.is_some notice.back in
  let named = Option.fold ~none:true ~some:(String.equal person) notice.back in
  let shared = String.equal notice.binding Signal.cue in
  let ready = wired outputs (Signal.line notice) in
  let call = notice.signal.sg_call in
  let current = call.cl_kind = Kinds.Panel_ask && matches notice.payload "guest" guest in
  let usable = early && wired outputs panel && ready in
  Laws.together (Laws.route current true)
    (Laws.guest shared started call.cl_early back (String.equal notice.binding panel) named usable ready)

let incoming db (ctx : Clock.context) (notice : Signal.kept) ~current ~outputs ~returns ~reserved =
  let* next = Cues.incoming db ctx ~current in
  match next with
  | None -> Ok Retire
  | Some shift ->
    let successor = notice.signal.sg_call.cl_kind = Kinds.Shift_prepare &&
      Yojson.Safe.equal (`Assoc notice.payload) (`Assoc (Cues.payload shift)) in
    let* mic = Text.port "mic" shift.host in
    let* back = Text.port "return" shift.host in
    let own = String.equal notice.binding mic && Option.equal String.equal notice.back (Some back) in
    let* linked = Cues.lines ~outputs ~returns shift.host in
    let connected = Option.is_some linked in
    let speaking = match ctx.playing with
      | None -> false
      | Some line ->
        line.piece.pc_speaker = Some shift.host &&
        Option.fold ~none:false ~some:(fun ending -> ctx.at < ending) line.ends_at in
    let* busy = People.occupied db ctx.station ctx.place ~at:ctx.at in
    let committed = List.mem shift.host busy in
    let+ queued = reserved shift.host in
    Laws.prepare successor own connected speaking committed queued
