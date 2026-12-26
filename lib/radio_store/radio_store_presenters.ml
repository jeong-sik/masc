module Config = Radio_station.Config
module Database = Radio_store_database
module Instant = Radio_store_instant
module Json = Addon_records.Json
module Laws = Radio_shifts_laws
module Schedule = Radio_station.Schedule
module Shifts = Radio_store_shifts

open Result.Syntax

type t = {
  channel : Config.channel;
  on_air : Schedule.on_air;
  presenter : string option;
  shift : Shifts.kept option;
}

(* -- What the laws ask about. -- *)

let slot (channel : Config.channel) (on_air : Schedule.on_air) =
  let title, reads, empty = match on_air.show, channel.air.ch_shows with
    | Some show, _ -> show.sh_about.title, show.sh_reads, false
    | None, [] -> channel.name, false, false
    | None, _ :: _ -> channel.name, false, true in
  { Laws.sl_start = on_air.starts; sl_end = on_air.ends; sl_title = title; sl_host = Schedule.host channel on_air;
    sl_open = channel.air.ch_enabled; sl_empty = empty; sl_reads = reads }

let named (station : Config.t) id =
  List.find_opt (fun (channel : Config.channel) -> String.equal channel.id id) station.channels

let timetable (station : Config.t) id at =
  Option.map (fun channel -> slot channel (Schedule.at station.zone channel at)) (named station id)

let programme (station : Config.t) id at =
  Option.bind (named station id) (fun channel ->
    let on_air = Schedule.at station.zone channel at in
    Option.map (fun (_ : Config.programme Radio_schedule_laws.show) -> slot channel on_air) on_air.show)

let place { channel; on_air; _ } = slot channel on_air

let roster (station : Config.t) =
  let of_channel (channel : Config.channel) =
    channel.air.ch_default :: List.map (fun (show : _ Radio_schedule_laws.show) -> show.sh_host) channel.air.ch_shows in
  station.hosts @ List.filter_map Fun.id (station.default_host :: List.concat_map of_channel station.channels)

let is_host (station : Config.t) =
  Laws.regular station.allow_open_hosting (roster station)

let may (station : Config.t) =
  Laws.may_cover station.allow_open_hosting (roster station) station.standby_hosts

let at_second db (station : Config.t) (channel : Config.channel) second =
  let on_air = Schedule.at station.zone channel second in
  let slot = slot channel on_air in
  let* known = Shifts.at_place db ~channel:channel.id ~start:slot.sl_start in
  let known_shift = Option.map (fun (kept : Shifts.kept) -> kept.shift) known in
  let* before = Option.fold ~none:(Ok []) ~some:(Shifts.before db) known_shift in
  (* Radio_shifts_laws.the_timetables_presenter_is_enough. *)
  let* book = match slot.sl_host with
    | Some host -> Shifts.hours db (Laws.promised channel.id slot host)
    | None -> Ok [] in
  let { Laws.mc_host; mc_shift } =
    Laws.presents (timetable station) (may station) book before channel.id slot known_shift in
  let shift = match known, mc_shift with
    | Some kept, Some shift -> Some { kept with shift }
    | None, _ | _, None -> None in
  Ok { channel; on_air; presenter = mc_host; shift }

let now db station channel ~at = at_second db station channel (Instant.second at)

let key { channel; on_air; presenter; shift } =
  let slot = slot channel on_air in
  if Laws.airing slot then
    let text_or_null = Option.fold ~none:`Null ~some:(fun value -> `String value) in
    let occurrence = match on_air.show with
      | Some show -> `List [ `String show.sh_about.title; `Int on_air.starts; `Int on_air.ends ]
      | None -> `Null in
    let booking = match shift with
      | Some { shift; booking; _ } when Laws.holds shift.sh_status -> booking
      | Some _ | None -> None in
    Result.map Option.some
      (Json.digest_of_values
         [ `String "programme-v1"; `String channel.id; occurrence; text_or_null presenter; text_or_null booking ])
  else Ok None

(* -- One presenter among the channels. -- *)

let rec first_where holds = function
  | [] -> Ok None
  | channel :: rest ->
    let* holds_here = holds channel in
    if holds_here then Ok (Some channel) else first_where holds rest

let presents host now = Option.equal String.equal now.presenter (Some host)

let channel_of db (station : Config.t) host ~at =
  first_where (fun channel -> Result.map (presents host) (now db station channel ~at)) station.channels

let shift_of db station host ~at =
  let* duty = Shifts.on_duty db ~host ~now:at in
  match Option.bind duty (fun (kept : Shifts.kept) -> named station kept.shift.sh_channel) with
  | None -> Ok None
  | Some channel ->
    let+ now = now db station channel ~at in
    let same (kept : Shifts.kept) (other : Shifts.kept) = String.equal kept.shift.sh_id other.shift.sh_id in
    if presents host now && Option.equal same duty now.shift then duty else None

let others (station : Config.t) id =
  List.filter (fun (channel : Config.channel) -> channel.air.ch_enabled && not (String.equal channel.id id))
    station.channels

let elsewhere db station ~channel ~at =
  let+ presenters =
    Masc_result_list.map (fun other -> Result.map (fun now -> now.presenter) (now db station other ~at))
      (others station channel) in
  List.sort_uniq String.compare (List.filter_map Fun.id presenters)

let in_the_way db station ~host ~channel ~start ~until =
  let* booked = Shifts.in_the_way db ~host ~channel ~start ~until () in
  match booked with
  | Some other -> Ok (Some other.sh_channel)
  | None ->
    let rec has_them from there =
      if from >= until then Ok false
      else
        let* now = at_second db station there from in
        if presents host now then Ok true else has_them now.on_air.ends there in
    Result.map (Option.map (fun (other : Config.channel) -> other.id))
      (first_where (has_them start) (others station channel))

(* -- What a tick writes. -- *)

let tidy db (station : Config.t) ~was_on_air ~now =
  let closed id = match named station id with
    | Some channel -> not channel.air.ch_enabled
    | None -> true in
  let* () =
    Masc_result_list.iter (fun channel -> Shifts.close_channel db channel ~now) (List.filter closed was_on_air) in
  let* outstanding = Shifts.outstanding (Database.reading db) ~now in
  let timetable = timetable station and may = may station in
  Masc_result_list.iter (fun (kept : Shifts.kept) ->
    match Laws.tidied timetable may kept.shift with
    | None -> Ok ()
    | Some { sh_id; sh_status; sh_note; _ } ->
      Result.map (fun (_ : Shifts.kept) -> ())
        (Shifts.move db sh_id sh_status ~by:None ~note:(Some sh_note) ~at:now)) outstanding

let enter db station (channel : Config.channel) ~now:at =
  let reading = Database.reading db in
  let* (_ : int) = Shifts.complete db ~channel:channel.id ~now:at in
  let* found = now reading station channel ~at in
  let unless_elsewhere (wanted : Laws.shift) write =
    let* other =
      Shifts.in_the_way reading ~host:wanted.sh_host ~channel:channel.id ~start:wanted.sh_start
        ~until:wanted.sh_end () in
    match other with
    | Some _ -> Ok (found, None)
    | None -> Result.map (fun kept -> { found with shift = Some kept }, found.presenter) (write ()) in
  let shift = Option.map (fun (kept : Shifts.kept) -> kept.shift) found.shift in
  let* entered, presenter = match Laws.entering { mc_host = found.presenter; mc_shift = shift } with
    | Nobody_enters | Goes_on -> Ok (found, found.presenter)
    | Enters_anew host ->
      let shift = Laws.opened channel.id (slot channel found.on_air) host in
      unless_elsewhere shift (fun () -> Shifts.book db shift ~continues:false ~at)
    | Takes_it_up shift ->
      unless_elsewhere shift (fun () -> Shifts.move db shift.sh_id Laws.On_air ~by:None ~note:None ~at) in
  let* key = key entered in
  let+ () = match key, entered.shift with
    | Some programme, Some kept when Laws.same_status kept.shift.sh_status Laws.On_air ->
      Shifts.observe db kept.shift.sh_id ~programme ~now:at
    | (Some _ | None), (Some _ | None) -> Ok () in
  entered, presenter
