module Briefs = Radio_store_briefs
module Command = Radio_store_command
module Commissions = Radio_store_commissions
module Config = Radio_station.Config
module Database = Radio_store_database
module Db = Addon_database
module Instant = Radio_store_instant
module Laws = Radio_briefs_laws
module Presenters = Radio_store_presenters
module Schedule = Radio_station.Schedule
module Shifts = Radio_store_shifts

open Result.Syntax

type t = { slot : Briefs.slot; host : string; programme : Config.programme Radio_schedule_laws.show }

let of_place station (place : Presenters.t) ~current ~start =
  let channel = place.channel in
  let hours = place.on_air in
  let hosted = Radio_shifts_laws.hosted (Presenters.place place) in
  match hours.show, place.presenter with
  | Some programme, Some host when Laws.occurrence current hosted start hours.starts ->
    let known = Option.bind place.shift (fun (kept : Shifts.kept) -> kept.booking) in
    let booking = Laws.assignment (Schedule.host channel hours) host known in
    let occurrence = { Schedule.programme; first = start; past = hours.ends } in
    let+ slot = Briefs.slot station ~channel:channel.id occurrence ~host ~booking in
    Some { slot; host; programme }
  | (Some _ | None), _ -> Ok None

let at db station channel ~current ~start =
  let* place = Presenters.now db station channel ~at:(float_of_int start) in
  of_place station place ~current ~start

type prepared = { occurrence : t; note : Briefs.note }

let prepared db station (place : Presenters.t) ~current ~host =
  let* show = at db station place.channel ~current ~start:place.on_air.starts in
  match show with
  | Some occurrence when String.equal host occurrence.host ->
    let+ notes = Briefs.notes db occurrence.slot in
    Option.map (fun note -> { occurrence; note }) notes.now
  | None | Some _ -> Ok None

let cited prepared ~rights id =
  let+ passage = Briefs.passage prepared.occurrence.slot ~rights prepared.note in
  match passage with
  | Some passage when String.equal passage.id id -> Some passage
  | Some _ | None -> None

let editor_line (station : Config.t) ~outputs = function
  | None -> Ok None
  | Some editor ->
    let+ binding = Radio_station.Text.port "desk" editor in
    if Laws.editor_line (List.mem editor station.newsroom) (List.mem binding outputs)
    then Some (editor, binding)
    else None

let desk station ~outputs show =
  let+ line = editor_line station ~outputs show.programme.sh_about.music_editor in
  Option.map (fun (editor, binding) -> { Commissions.slot = show.slot; editor; binding }) line

let coming db (station : Config.t) (channel : Config.channel) ~now =
  let* seen =
    Database.rows db
      "SELECT observed_at FROM shift_airtime WHERE channel = ? AND observed_at > ? \
       ORDER BY observed_at DESC LIMIT 1"
      [ Db.text channel.id; Db.real now ] (fun row -> Db.real_at row 0) in
  let observed = Option.value (List.nth_opt seen 0) ~default:now in
  let+ _ = Instant.exact "programme observation" observed in
  Schedule.future station.zone channel ~after:(Instant.second observed)

let desk_at db station channel ~outputs (hours : Schedule.occurrence) =
  let* show = at db station channel ~current:true ~start:hours.first in
  match show with
  | None -> Ok None
  | Some show -> desk station ~outputs show

let desks db station channel ~outputs ~now =
  let* future = coming db station channel ~now in
  Masc_result_list.map (desk_at db station channel ~outputs) future

let next_desk db station channel ~outputs ~now =
  let* future = coming db station channel ~now in
  match future with
  | [] -> Ok None
  | first :: _ -> desk_at db station channel ~outputs first

let asked db station channel ~outputs ~now show =
  let* editor = desk station ~outputs show in
  match editor with
  | None -> Ok None
  | Some editor ->
    let* live = Radio_store_mode.on_air db in
    let* future = coming db station channel ~now in
    match future with
    | first :: _ when Laws.active_desk live first.first show.slot.start -> Commissions.asked db editor
    | _ :: _ | [] -> Ok None

type working = { show : t; notes : Briefs.notes; asked : Briefs.asked option; revision : string }

let open_to_edit db (station : Config.t) ~channel ~start ~outputs ~actor ~now =
  let missing () =
    Command.refused "no_programme" "Choose the exact start of an active or upcoming hosted show" in
  let named (ch : Config.channel) = String.equal ch.id channel in
  let* channel = match List.find_opt named station.channels with
    | None -> missing ()
    | Some ch -> Ok ch in
  let* current = Command.failed (at db station channel ~current:true ~start) in
  let* show = match current with None -> missing () | Some show -> Ok show in
  let member = Option.fold ~none:false ~some:(fun who -> List.mem who station.newsroom) actor in
  match Laws.open_to_edit (Instant.second now) show.slot.past member actor show.host with
  | Ended -> missing ()
  | Outside_team ->
    Command.refused "unauthorized_host" "Only the assigned presenter and newsroom can edit working copy"
  | May_edit ->
    let* notes = Command.failed (Briefs.notes db show.slot) in
    let* asked = Command.failed (asked db station channel ~outputs ~now show) in
    let+ revision = Command.failed (Briefs.revision db show.slot notes asked) in
    { show; notes; asked; revision }
