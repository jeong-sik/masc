module Absence = Radio_store_absence
module Clock = Radio_store_clock
module Kinds = Radio_signals_laws
module Laws = Radio_recipients_laws
module Recipients = Radio_store_recipients
module Relief = Radio_store_relief
module Script = Radio_store_script
module Signal = Radio_store_signal

open Result.Syntax

type floor = {
  quiet : bool;
  stopped : bool;
  stage : bool;
  question : bool;
  closing : bool;
  queued : bool;
}

let position (ctx : Clock.context) ~last ~sound =
  match ctx.playing with
  | None ->
    let+ last = last () in
    Absence.gap ~slot:ctx.place.on_air.starts ~last, Laws.Silence, true
  | Some line ->
    let+ valid, covering = sound line in
    let air =
      if not covering then Laws.Other_audio
      else match line.started_at, line.ends_at with
        | Some start, Some stop when start <= ctx.at && ctx.at < stop -> Laws.Covering
        | Some _, _ | None, _ -> Laws.Between_cuts in
    Absence.Clip line.piece.pc_id, air, valid

let backlog db ~channel ~host floor =
  if not floor.queued then Ok Laws.Empty
  else
    let+ bulletins = Script.only_news_waits db ~channel ~reader:host () in
    if bulletins then Laws.Bulletins else Laws.Committed

(* Only the original, delivered reminder can report a missing substitute.
   Invitations, refusals and other presenters' duties can have changed
   since this signal was queued. *)
let report db (ctx : Clock.context) (notice : Signal.kept) ~host ~programme ~since =
  let fields = notice.payload in
  if not (Signal.says fields "standby_unfilled") then Ok Laws.Deliver
  else
    let boundary = match ctx.playing with
      | Some line -> line.started_at
      | None -> Some notice.created_at in
    match Signal.text_in fields "reminder_id", boundary with
    | Some reminder, Some boundary when ctx.station.standby_failover_seconds > 0 &&
        notice.signal.sg_call.cl_kind = Kinds.Break_reminder ->
      let+ result = Relief.outcome db ctx.station ~channel:ctx.place.channel
          ~primary:host ~programme ~since ~reminder ~boundary in
      (match result with
       | Nobody_comes -> Laws.Deliver
       | Comes -> Laws.Retire
       | Unanswered -> Laws.Wait)
    | None, _ | Some _, _ -> Ok Laws.Retire

let linked (notice : Signal.kept) ~id ~reminder =
  let report = Signal.says notice.payload "standby_unfilled" in
  if not reminder then Ok (not report)
  else
    let binding = notice.binding in
    let* sent = Signal.id ~binding Break_reminder ~key:(Absence.reminder_key id) in
    if not report then Ok (String.equal notice.id sent)
    else
      let+ answer = Signal.id ~binding Break_reminder ~key:(Absence.report_key id) in
      String.equal notice.id answer && Signal.text_in notice.payload "reminder_id" = Some sent

(* The original call names the clip that opened the break. A reminder
   may name a later clip. Use the outstanding call, its actual receipt
   and the IDs derived from it, including for a substitute report. *)
let original db scope (notice : Signal.kept) ~anchor ~reminder =
  let id = if reminder then Signal.text_in notice.payload "fill_call_id" else Some notice.id in
  let* current = Absence.current db scope anchor in
  match current, id with
  | Some call, Some id when String.equal call.id id ->
    let* linked = linked notice ~id ~reminder in
    let+ receipt = Absence.uncovered db scope id in
    (match receipt with
     | Some before when linked && String.equal before.binding notice.binding &&
         before.signal.sg_call.cl_reason = Kinds.Station_fill &&
         (not reminder || before.signal.sg_state = Delivered) -> Some call.since
     | Some _ | None -> None)
  | Some _, _ | None, _ -> Ok None

let check db (ctx : Clock.context) (notice : Signal.kept) ~floor ~outputs ~last ~sound =
  let call = notice.signal.sg_call and place = ctx.place in
  let channel = place.channel.id and reminder = call.cl_kind = Kinds.Break_reminder in
  match place.presenter, ctx.programme with
  | Some host, Some programme when place.channel.air.ch_enabled &&
      (call.cl_kind = Break_due || reminder) && call.cl_reason = Station_fill &&
      (not reminder || ctx.station.break_reminder_seconds > 0) &&
      Recipients.presenter ctx notice && Signal.text_in notice.payload "programme_key" = Some programme ->
    let* scope = Absence.scope db ~channel ~host ~programme in
    let* anchor, air, valid = position ctx ~last ~sound in
    let* since = original db scope notice ~anchor ~reminder in
    (match since with
     | None -> Ok Laws.Retire
     | Some since ->
       let occupied = floor.stage || floor.question || floor.closing ||
         (Option.is_none ctx.playing && floor.stopped) in
       let* queue = backlog db ~channel ~host floor in
       let* binding = Signal.presenter_line ~outputs From_wire (Some host) in
       let preferred = String.equal binding notice.binding in
       let retried = notice.signal.sg_attempts > 0 in
       let delivery = Laws.heard_during air floor.quiet preferred reminder retried in
       let* report = if queue = Laws.Empty && valid && not occupied
         then report db ctx notice ~host ~programme ~since else Ok Laws.Wait in
       let+ link = Recipients.return_to notice ~outputs ~host in
       Laws.together (Laws.in_break valid occupied queue delivery report) link)
  | None, _ | Some _, _ -> Ok Laws.Retire
