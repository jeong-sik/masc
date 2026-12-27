module Briefs = Radio_store_briefs
module Clock = Radio_store_clock
module Commissions = Radio_store_commissions
module Config = Radio_station.Config
module Database = Radio_store_database
module Instant = Radio_store_instant
module Kinds = Radio_signals_laws
module Laws = Radio_briefs_laws
module Mode = Radio_store_mode
module Recipients = Radio_store_recipients
module Schedule = Radio_station.Schedule
module Shows = Radio_store_shows
module Signal = Radio_store_signal

open Result.Syntax

type job = Day_plans | Music_research

let heartbeat_at at heartbeat =
  let at = Option.fold ~none:at ~some:(Float.max at) heartbeat in
  let+ _ = Instant.exact "last broadcast observation" at in
  Instant.second at

let observe writer (station : Config.t) ~live ~current ~at ~heartbeat =
  let editor = List.exists (fun (ch : Config.channel) -> Option.is_some ch.brief_editor) station.channels in
  if not (Laws.production_day live current editor) then Ok ()
  else
    let* latest = heartbeat_at at heartbeat in
    let first, _ = Schedule.broadcast_day station.zone latest in
    Commissions.begin_day writer first

type plan = {
  day : Commissions.day;
  binding : string;
  slots : Briefs.slot list;
}

(* [Schedule.today] can advance a skipped hour to its next occurrence.
   The edition is for one local date only. A programme carried over to
   another date never contributes to the missing work of this plan. *)
let slots db (station : Config.t) channel (day : Commissions.day) =
  let for_slot (hours : Schedule.occurrence) =
    if not (Laws.in_day day.first day.past hours.first hours.past) then Ok None
    else
      let+ show = Shows.at db station channel ~current:true ~start:hours.first in
      Option.map (fun (show : Shows.t) -> show.slot) show in
  let+ chosen = Masc_result_list.map for_slot (Schedule.today station.zone channel day.first) in
  List.filter_map Fun.id chosen

let tomorrow db (station : Config.t) (channel : Config.channel) ~outputs ~at ~heartbeat =
  let* line = Shows.editor_line station ~outputs channel.brief_editor in
  match line with
  | Some (editor, binding) when channel.air.ch_enabled ->
    let _, next = Schedule.broadcast_day station.zone (Instant.second at) in
    let first, past = Schedule.broadcast_day station.zone next in
    let* day = Commissions.day station.zone ~channel:channel.id ~editor ~first ~past in
    let* ahead = Commissions.is_ahead db day ~heartbeat in
    if not ahead then Ok None
    else
      let+ slots = slots db station channel day in
      Some { day; binding; slots }
  | Some _ | None -> Ok None

let music db station (channel : Config.channel) ~outputs ~at =
  if not channel.air.ch_enabled ||
     not (List.exists (fun (show : Config.programme Radio_schedule_laws.show) ->
       Option.is_some show.sh_about.music_editor) channel.air.ch_shows)
  then Ok []
  else Shows.desks db station channel ~outputs ~now:at

let request writer (station : Config.t) job ~outputs ~current ~at ~heartbeat =
  let db = Database.reading writer in
  let* live = Mode.on_air db in
  if not (Laws.planning live current) then Ok ()
  else
    let* _ = Instant.exact "production meeting" at in
    (* Neither kind of editorial request has a private return route.
       Both use the assigned editor's own desk. *)
    let returns _ = None in
    match job with
    | Day_plans ->
      let* () = observe writer station ~live ~current ~at ~heartbeat in
      let ask channel =
        let* plan = tomorrow db station channel ~outputs ~at ~heartbeat in
        match plan with
        | None -> Ok ()
        | Some { day; binding; slots } -> Commissions.ask_for_plan writer day ~binding slots ~returns ~at in
      Masc_result_list.iter ask station.channels
    | Music_research ->
      let lineup channel =
        let+ desks = music db station channel ~outputs ~at in
        channel.id, desks in
      let* channels = Masc_result_list.map lineup station.channels in
      Commissions.ask_editors writer channels ~returns ~at

let check db (ctx : Clock.context) (notice : Signal.kept) ~outputs ~current ~heartbeat =
  let call = notice.signal.sg_call and fields = notice.payload and binding = notice.binding in
  let station = ctx.station and channel = ctx.place.channel and at = ctx.at in
  let* live = Mode.on_air db in
  if call.cl_kind <> Kinds.Newsroom_brief || Signal.text_in fields "source" <> Some "editorial" ||
     Signal.text_in fields "channel" <> Some channel.id || not channel.air.ch_enabled || Option.is_some notice.back
  then Ok Recipients.Retire
  else if not (Laws.planning live current) then Ok Recipients.Wait
  else
    let+ asked = match call.cl_reason with
      | Day_plan ->
        let* _ = heartbeat_at at heartbeat in
        let* plan = tomorrow db station channel ~outputs ~at ~heartbeat in
        (match plan with
         | Some p when String.equal p.binding binding -> Commissions.plan_still_asked db p.day p.slots fields
         | None | Some _ -> Ok false)
      | Music_research ->
        let* desks = music db station channel ~outputs ~at in
        let first = List.nth_opt desks 0 |> Option.join in
        Commissions.still_asks db first ~binding fields
      | Idle | Station_fill | Prepare_script | Pre_break | Pre_break_reminder | Panel_timeout
      | Panel_unavailable | Reserve_needed | Calendar_review | Another_reason -> Ok false in
    if asked then Recipients.Deliver else Recipients.Retire
