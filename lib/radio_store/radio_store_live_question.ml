(* A live question holds the floor only for the guest who may still answer it.
   The invitation and its voice, the current microphones and the programme key
   are read on the same connection. *)
module Ask = Radio_store_ask
module Config = Radio_station.Config
module Panel = Radio_panel_laws
module Presenters = Radio_store_presenters
module Schedule = Radio_station.Schedule
module Shifts = Radio_shifts_laws

open Result.Syntax

(* A recorded programme key identifies its exact booking. Older unkeyed
   presenter lines can carry over only under the station's legacy rule. *)
let in_programme (place : Presenters.t) key (asked : Ask.kept) (line : Panel.piece) =
  let scheduled = not (List.is_empty place.channel.air.ch_shows) in
  let start = place.on_air.starts in
  let same_host = match place.presenter with
    | Some host -> String.equal host asked.ask.ak_host
    | None -> not scheduled in
  same_host && (not scheduled || asked.created_at >= float_of_int start) &&
  match line.pc_programme with
  | Some recorded -> String.equal recorded key
  | None ->
    let within = not scheduled || line.pc_created >= Radio_store_instant.parts (float_of_int start) in
    let assigned = scheduled || Option.is_some place.channel.air.ch_default || Option.is_some place.presenter in
    within && (not assigned || Panel.both_named line.pc_speaker place.presenter ||
              Panel.named line.pc_speaker "station" || Option.is_none line.pc_speaker)

(* A line that also reads a news item needs the authority of its reader.
   A story from another channel cannot establish that authority. *)
let reader db (station : Config.t) (place : Presenters.t) ~at (line : Panel.piece) =
  let* item = Radio_store_story.on_piece db line.pc_id in
  match item with
  | None -> Ok true
  | Some story when not (String.equal story.channel place.channel.id) ->
    Error "A question on this programme refers to another channel's bulletin"
  | Some { handled_by = Some "operator"; _ } -> Ok (Panel.named line.pc_speaker "station")
  | Some { handled_by = Some who; _ } when Panel.named line.pc_speaker who ->
    let+ position = Presenters.position db station place.channel ~at who in
    not (Shifts.busy position) &&
    (List.mem who station.newsroom || Shifts.authority (Some position) = Shifts.Can_present)
  | Some _ -> Ok false

let waiting db (station : Config.t) (place : Presenters.t) ~programme ~at =
  let channel = place.channel in
  let panel = Schedule.panel station channel place.on_air in
  let cutoff = at -. float_of_int station.panel_ask_timeout_seconds in
  (* [undecided ~cutoff] applies [Panel.usable] to the linked exchange.
     A queued line can be used to prepare a reply, but cannot hold the
     live microphone. Playout, even before a clock rollback, can. *)
  let* asks = Radio_store_panel.undecided db ~channel:channel.id ~cutoff () in
  let accepts (asked : Ask.kept) =
    let guest = asked.ask.ak_guest in
    match Panel.question (Ask.exchange asked) with
    | Some line when Panel.on_air line && Panel.named asked.ask.ak_question line.pc_id &&
        in_programme place programme asked line &&
        (station.allow_open_hosting || List.mem guest panel) ->
      let* duty = Presenters.position db station channel ~at guest in
      if Shifts.busy duty then Ok false else reader db station place ~at line
    | Some _ | None -> Ok false in
  let rec any = function
    | [] -> Ok false
    | ask :: rest ->
      let* live = accepts ask in
      if live then Ok true else any rest in
  any asks
