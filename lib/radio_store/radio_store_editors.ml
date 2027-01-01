module Briefs = Radio_store_briefs
module Clock = Radio_store_clock
module Command = Radio_store_command
module Commissions = Radio_store_commissions
module Config = Radio_station.Config
module Database = Radio_store_database
module Date = Radio_store_date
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

(* [Schedule.today] can advance a skipped hour to the next day.
   The edition is for one local date only, even across a clock change. *)
let shows db (station : Config.t) channel (day : Commissions.day) =
  let for_slot (hours : Schedule.occurrence) =
    if not (Laws.in_day day.first day.past hours.first hours.past) then Ok None
    else Shows.at db station channel ~current:true ~start:hours.first in
  let+ chosen = Masc_result_list.map for_slot (Schedule.today station.zone channel day.first) in
  List.filter_map Fun.id chosen

let next_day db (station : Config.t) (channel : Config.channel) ~editor ~at ~heartbeat =
  let _, next = Schedule.broadcast_day station.zone (Instant.second at) in
  let first, past = Schedule.broadcast_day station.zone next in
  let* day = Commissions.day station.zone ~channel:channel.id ~editor ~first ~past in
  let+ ahead = Commissions.is_ahead db day ~heartbeat in
  if ahead then Some day else None

let tomorrow db (station : Config.t) (channel : Config.channel) ~outputs ~at ~heartbeat =
  let* line = Shows.editor_line station ~outputs channel.brief_editor in
  match line with
  | Some (editor, binding) when channel.air.ch_enabled ->
    let* next = next_day db station channel ~editor ~at ~heartbeat in
    (match next with
     | None -> Ok None
     | Some day ->
       let+ entries = shows db station channel day in
       let slots = List.map (fun (show : Shows.t) -> show.slot) entries in
       Some { day; binding; slots })
  | Some _ | None -> Ok None

let has_music_desk (channel : Config.channel) =
  channel.air.ch_enabled &&
  List.exists (fun (show : Config.programme Radio_schedule_laws.show) ->
    Option.is_some show.sh_about.music_editor) channel.air.ch_shows

let next_desk db station channel ~outputs ~at =
  if has_music_desk channel then Shows.next_desk db station channel ~outputs ~now:at else Ok None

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
        let+ desks =
          if has_music_desk channel then Shows.desks db station channel ~outputs ~now:at else Ok [] in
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
        let* first = next_desk db station channel ~outputs ~at in
        Commissions.still_asks db first ~binding fields
      | Idle | Station_fill | Prepare_script | Pre_break | Pre_break_reminder | Panel_timeout
      | Panel_unavailable | Reserve_needed | Calendar_review | Another_reason -> Ok false in
    if asked then Recipients.Deliver else Recipients.Retire

let suggested_call action channel start =
  "suggested_call", `Assoc [ "tool", `String "radio_newsroom"; "action", `String action;
                              "channel", `String channel; "slot_start", `Int start ]

let describe db day (show : Shows.t) =
  let slot = show.slot and p = show.programme.sh_about in
  let+ entry = Commissions.entry db day slot in
  let status = match entry with
    | Prepared -> [ "status", `String "prepared" ]
    | Withdrawn -> [ "status", `String "withdrawn" ]
    | Missing edition ->
      [ "status", `String "missing"; "edition", `String edition;
        suggested_call "brief" slot.channel slot.start ] in
  `Assoc ([ "slot_start", `Int slot.start; "slot_end", `Int slot.past;
            "programme", `String p.title; "host", `String show.host;
            "topic", `String p.topic; "aim", `String p.aim; "concept", `String p.concept;
            "audience", `String p.audience; "direction", `String p.direction;
            "sound", `String p.sound; "lens", `String p.lens ] @ status)

let day_plan db (station : Config.t) ~channel ~actor ~current ~at ~heartbeat ~start =
  let unavailable () = Command.refused "no_programme" "Read the next production day for an assigned channel" in
  let named (ch : Config.channel) = String.equal ch.id channel in
  let* ch = match List.find_opt named station.channels with
    | None -> Command.refused "refused" ("Unknown channel: " ^ channel)
    | Some ch -> Ok ch in
  let member = Option.fold ~none:false ~some:(fun who -> List.mem who station.newsroom) ch.brief_editor in
  let assigned = Option.equal String.equal actor ch.brief_editor in
  match Laws.consult (Option.is_none actor) assigned member current ch.air.ch_enabled, ch.brief_editor with
  | Private_plan, _ ->
    Command.refused "unauthorized_host" "Only the channel's assigned production editor can read this plan"
  | No_plan, _ | Read_plan, None -> unavailable ()
  | Read_plan, Some editor ->
    let* _ = Command.failed (heartbeat_at at heartbeat) in
    let* next = Command.failed (next_day db station ch ~editor ~at ~heartbeat) in
    match next with
    | None -> unavailable ()
    | Some day when Option.fold ~none:false ~some:(fun first -> first <> day.first) start ->
      Command.refused "no_programme"
        "day_plan covers only the next production day. Use the day notice's start or omit slot_start \
         for a fresh plan. Use brief with the show's own start."
    | Some day ->
      let* date = Command.failed (Date.at station.zone day.first) in
      let* schedule = Command.failed (shows db station ch day) in
      let+ rows = Command.failed (Masc_result_list.map (describe db day) schedule) in
      `Assoc [ "channel", `String ch.id; "date", `String (Date.to_string date); "timezone", `String station.timezone;
               "slot_start", `Int day.first; "slot_end", `Int day.past;
               "shows", `List rows; "untrusted_content", `Bool true ]

let pending db station (ch : Config.channel) ~outputs ~at ~heartbeat ~reader =
  if not (Option.equal String.equal ch.brief_editor (Some reader)) then Ok None
  else
    let* plan = tomorrow db station ch ~outputs ~at ~heartbeat in
    match plan with
    | None -> Ok None
    | Some { day; slots; binding = _ } ->
      let+ missing = Commissions.missing db day slots in
      if Laws.remind (String.equal day.editor reader) missing then
        Some (`Assoc [ "missing", `Int missing; suggested_call "day_plan" day.channel day.first ])
      else None

let assigned_music db station ch ~outputs ~at ~reader =
  let* next = next_desk db station ch ~outputs ~at in
  match next with
  | None -> Ok None
  | Some desk ->
    let+ progress = Commissions.progress db desk ~active:(String.equal reader desk.editor) in
    let assignment state =
      let key = desk.slot.channel, desk.slot.start in
      Some (key, `Assoc [ "state", `String state; suggested_call "brief" desk.slot.channel desk.slot.start ]) in
    match progress with
    | Unassigned -> None
    | Assigned -> assignment "assigned"
    | In_progress -> assignment "working"

type work = {
  plans : Yojson.Safe.t list;
  research : Yojson.Safe.t list;
  next_assignment : Yojson.Safe.t option;
}

let work db (station : Config.t) ~actor ~outputs ~current ~at ~heartbeat ~include_plans ~next =
  let empty = { plans = []; research = []; next_assignment = None } in
  let* live = Mode.on_air db in
  if not (Laws.planning live current) then Ok empty
  else
    let* line = match actor with
      | Some editor when List.mem editor station.newsroom -> Shows.editor_line station ~outputs actor
      | None | Some _ -> Ok None in
    match line with
    | None -> Ok empty
    | Some (reader, _) ->
      let* _ = heartbeat_at at heartbeat in
      let for_me ch =
        let* plan =
          if include_plans then pending db station ch ~outputs ~at ~heartbeat ~reader else Ok None in
        let+ assignment = assigned_music db station ch ~outputs ~at ~reader in
        plan, assignment in
      let+ work = Masc_result_list.map for_me station.channels in
      let research = List.filter_map snd work in
      let next_assignment = Option.bind next (fun key -> List.assoc_opt key research) in
      { plans = List.filter_map fst work; research = List.map snd research; next_assignment }

let mine ?next db station ~actor ~outputs ~current ~at ~heartbeat =
  work db station ~actor ~outputs ~current ~at ~heartbeat ~include_plans:true ~next

let assignments db station ~actor ~outputs ~current ~at =
  let+ work = work db station ~actor ~outputs ~current ~at ~heartbeat:None ~include_plans:false ~next:None in
  work.research
