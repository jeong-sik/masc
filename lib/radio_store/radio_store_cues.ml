module Clock = Radio_store_clock
module Database = Radio_store_database
module Handover = Radio_store_handover
module Instant = Radio_store_instant
module Laws = Radio_shifts_laws
module Mode = Radio_store_mode
module Presenters = Radio_store_presenters
module Schedule = Radio_station.Schedule
module Shifts = Radio_store_shifts
module Signal = Radio_store_signal
module Signals = Radio_store_signals
module Text = Radio_station.Text

open Result.Syntax

type preparation = { channel : string; host : string; start : int; until : int }

let scheduled (ctx : Clock.context) = not (List.is_empty ctx.place.channel.air.ch_shows)

let successor db (ctx : Clock.context) ~live ~current =
  let here = Presenters.place ctx.place in
  if not (Laws.preparing live current (scheduled ctx) here (Instant.second ctx.at) ctx.station.handover_seconds)
  then Ok None
  else
    let channel = ctx.place.channel in
    let+ next = Presenters.now db ctx.station channel ~at:(float_of_int here.sl_end) in
    let there = Presenters.place next in
    Option.map (fun host -> { channel = channel.id; host; start = there.sl_start; until = there.sl_end })
      (Laws.incoming here there ctx.place.presenter (Presenters.microphone next))

let incoming db ctx ~current =
  let* live = Mode.on_air db in
  successor db ctx ~live ~current

let lines ~outputs ~returns host =
  let* mic = Text.port "mic" host in
  let+ back = Text.port "return" host in
  let wired name = List.mem name outputs in
  if Laws.private_line (wired mic) (wired back) (returns mic) back then Some (mic, back) else None

let payload { channel; host; start; until } : Signal.payload =
  [ "channel", `String channel; "host", `String host; "slot_start", `Int start; "slot_end", `Int until ]

let prepare db (ctx : Clock.context) ~live ~current ~outputs ~returns =
  let* next = successor (Database.reading db) ctx ~live ~current in
  match next with
  | None -> Ok false
  | Some ({ channel; host; start; until } as shift) ->
    let* route = lines ~outputs ~returns host in
    match route with
    | None -> Ok false
    | Some (mic, back) ->
      let returns line = if String.equal line mic then Some back else None in
      let+ posted = Signals.prepare_shift ~interruptible:true db ~channel ~start ~until ~host (payload shift) ~returns ~at:ctx.at in
      Option.fold ~none:false ~some:(fun (p : Signals.posted) -> p.wakes) posted

let remaining_seconds (ctx : Clock.context) =
  max 0 (int_of_float (float_of_int ctx.place.on_air.ends -. ctx.at))

let remaining_minutes ctx = (remaining_seconds ctx + 59) / 60

(* Old acknowledgements named the occurrence. A replacement in that
   occurrence, even by the same presenter, has its own identity. *)
let occurrence (shift : Laws.shift) =
  let+ old = Signal.digest [ `String "radio-shift-v1"; `String shift.sh_channel; `Int shift.sh_start ] in
  if String.equal old shift.sh_id then
    Printf.sprintf "%s:%d:%s" shift.sh_channel shift.sh_start shift.sh_host
  else shift.sh_id

let tools names = `List (List.map (fun name -> `String name) names)

let announce db (ctx : Clock.context) ~outputs ~returns (shift : Laws.shift) =
  let channel = ctx.place.channel and slot = Presenters.place ctx.place and host = shift.sh_host in
  let* binding = Signal.presenter_line ~outputs Signal.Laws.From_wire (Some host) in
  let* name = occurrence shift in
  let common =
    payload { channel = channel.id; host; start = slot.sl_start; until = slot.sl_end }
    @ [ "shift_id", `String shift.sh_id; "show_title", `String slot.sl_title ] in
  let post phase kind make =
    (* Starting the clock inside the closing window posts both cues in
       this transaction. Only a later cue of the same kind supersedes
       one waiting for this presenter. Keep the receipt key unchanged. *)
    let coalesce = Printf.sprintf "%s:%s:%s" (Signal.kind_to_string kind) channel.id host in
    Signals.once_for_host db ~binding ~host kind make ~key:("shift-" ^ phase ^ ":" ^ name)
      ~coalesce ~returns ~at:ctx.at in
  let* opened = post "start" Signal.Laws.Shift_start (fun () ->
    let+ handover = Handover.before (Database.reading db) ctx.station.zone channel slot.sl_start in
    common @ [ "duration_minutes", `Int (max 1 ((slot.sl_end - slot.sl_start) / 60));
               "remaining_minutes", `Int (remaining_minutes ctx);
               "previous_show_handover", handover;
               "tools", tools [ "radio_status"; "radio_search"; "radio_speak"; "radio_shifts" ] ]) in
  if not (Laws.closing (Instant.second ctx.at) slot.sl_end ctx.station.handover_seconds)
  then Ok opened.wakes
  else
    let+ closing = post "close" Signal.Laws.Shift_closing (fun () ->
      Ok (common @ [ "remaining_seconds", `Int (remaining_seconds ctx);
                     "tools", tools [ "radio_status"; "radio_speak"; "radio_shifts" ] ])) in
    opened.wakes || closing.wakes

let ended db (ctx : Clock.context) ~outputs =
  if not (List.mem Signal.programme_ended outputs) then Ok false
  else
    let channel = ctx.place.channel.id in
    (* Without a programme in the lineup a shift is only an hour of the clock. *)
    let listed ({ shift; _ } : Shifts.kept) =
      Option.is_some (Schedule.at ctx.station.zone ctx.place.channel shift.sh_start).show in
    let* shifts = Shifts.ended (Database.reading db) ~channel ~at:ctx.at in
    let tell ({ shift; _ } : Shifts.kept) =
      Signals.post db ~binding:Signal.programme_ended Signal.Laws.Newsroom_brief
        [ "source", `String Signal.programme; "reason", `String Signal.programme_ended; "channel", `String channel;
          "slot_start", `Int shift.sh_start; "slot_end", `Int shift.sh_end; "shift_id", `String shift.sh_id ]
        ~key:(Signal.programme_ended ^ ":" ^ shift.sh_id) ~returns:(fun _ -> None) ~at:ctx.at () in
    let+ posted = Masc_result_list.map tell (List.filter listed shifts) in
    List.exists (fun (p : Signals.posted) -> p.wakes) posted

let publish db (ctx : Clock.context) ~current ~outputs ~returns =
  let* live = Mode.on_air (Database.reading db) in
  let* told = ended db ctx ~outputs in
  let* prepared = prepare db ctx ~live ~current ~outputs ~returns in
  let woken = told || prepared in
  match ctx.place.shift with
  | Some { shift; _ } when Laws.to_cue live (scheduled ctx) (Presenters.place ctx.place) ctx.place.presenter shift ->
    let+ posted = announce db ctx ~outputs ~returns shift in
    woken || posted
  | Some _ | None -> Ok woken
