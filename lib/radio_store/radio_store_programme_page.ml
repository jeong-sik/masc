module Briefs = Radio_store_briefs
module Clock = Radio_store_clock
module Config = Radio_station.Config
module Document = Radio_station.Document
module Editors = Radio_store_editors
module Instant = Radio_store_instant
module Laws = Radio_briefs_laws
module Presenters = Radio_store_presenters
module Schedule = Radio_station.Schedule
module Shifts = Radio_store_shifts
module Shows = Radio_store_shows
module Songs = Radio_store_show_songs

open Result.Syntax

let text value = `String value
let optional = Option.fold ~none:`Null ~some:text
let field key = function None -> [] | Some item -> [ key, item ]
let named actor name = Option.equal String.equal actor (Some name)
let contains names actor = Option.fold ~none:false ~some:(fun who -> List.mem who names) actor

let panel station (place : Presenters.t) ~actor ~busy =
  let invited = Schedule.panel station place.channel place.on_air in
  let add chosen who =
    let exclude = named actor who || named place.presenter who in
    if Laws.include_guest exclude (List.mem who busy) (List.mem who chosen)
    then who :: chosen else chosen in
  List.rev (List.fold_left add [] invited)

let copy db (station : Config.t) (place : Presenters.t) ~current ~actor ~busy ~rights =
  let* team = Shows.of_place station place ~current ~start:place.on_air.starts in
  match team with
  | None -> Ok []
  | Some show ->
    let allowed = Laws.may_read_brief (Option.is_none actor) (contains station.newsroom actor)
        (named actor show.host) (contains show.programme.sh_panel actor) (contains busy actor) in
    if not allowed then Ok []
    else
      let* notes = Briefs.notes db show.slot in
      let* note = Briefs.preparation show.slot ~rights notes in
      let+ songs = Songs.for_show db show.slot in
      let choices = if List.is_empty songs then [] else [ "song_list", `List songs ] in
      field "preparation" note @ choices

(* The identity of the working copy above uses the timetable, never
   this public rendering of the effective presenter and available seats. *)
let describe station (place : Presenters.t) ~upcoming ~guests =
  let first = place.on_air.starts and past = place.on_air.ends in
  let host = place.presenter in
  match place.on_air.show with
  | None ->
    [ "start", `Int first; "end", `Int past; "title", text place.channel.name;
      "host", optional host; "credit", optional (Option.map (Config.credit station) host) ]
  | Some show ->
    let same = Option.equal String.equal show.sh_host host in
    let sh_about =
      if same && (not upcoming || Option.is_some host) then show.sh_about
      else { show.sh_about with credit = None } in
    let sh_panel = if upcoming then guests else show.sh_panel in
    Document.for_a_presenter station { show with sh_host = host; sh_about; sh_panel } ~first ~past

type live = {
  show : Yojson.Safe.t;
  available : string list;
}

let live db (ctx : Clock.context) ~current ~actor ~rights =
  let* busy = Presenters.occupied db ctx.station ctx.place ~at:ctx.at in
  let available = panel ctx.station ctx.place ~actor ~busy in
  let+ notes = copy db ctx.station ctx.place ~current ~actor ~busy ~rights in
  let fields = describe ctx.station ctx.place ~upcoming:false ~guests:available in
  { show = `Assoc (fields @ notes); available }

let booking (place : Presenters.t) =
  let scheduled = Schedule.host place.channel place.on_air in
  let id, status, invited = match place.shift with
    | None -> None, None, None
    | Some kept ->
      let s = kept.shift in
      let offer = if Radio_shifts_laws.same_status s.sh_status Invited then Some s.sh_host else None in
      Some s.sh_id, Some (Shifts.status_to_string s.sh_status), offer in
  [ "scheduled_host", optional scheduled; "shift_id", optional id;
    "booking_status", optional status; "invited_host", optional invited ]

let next db (ctx : Clock.context) ~current ~actor ~rights ~outputs ~heartbeat =
  let station = ctx.station and channel = ctx.place.channel in
  let later = if current then Schedule.next station.zone channel ~after:(Instant.second ctx.at) else None in
  let next = Option.map (fun (slot : Schedule.occurrence) -> channel.id, slot.first) later in
  let* work = Editors.mine ?next db station ~actor ~outputs ~current ~at:ctx.at ~heartbeat in
  match later with
  | None -> Ok (`Null, work)
  | Some slot ->
    let at = float_of_int slot.first in
    let* place = Presenters.now db station channel ~at in
    let* busy = Presenters.occupied db station place ~at in
    let guests = panel station place ~actor:None ~busy in
    let+ notes = copy db station place ~current ~actor ~busy ~rights in
    let fields = describe station place ~upcoming:true ~guests in
    let assignment = field "my_music_assignment" work.next_assignment in
    `Assoc (fields @ notes @ booking place @ assignment), work
