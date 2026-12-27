module Config = Radio_station.Config
module Db = Addon_database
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

let microphone { presenter; shift; _ } =
  let mc_shift = Option.map (fun (kept : Shifts.kept) -> kept.shift) shift in
  { Laws.mc_host = presenter; mc_shift }

let identity channel occurrence presenter booking =
  let text_or_null = Option.fold ~none:`Null ~some:(fun value -> `String value) in
  let programme = match occurrence with
    | Some (title, first, past) -> `List [ `String title; `Int first; `Int past ]
    | None -> `Null in
  Json.digest_of_values
    [ `String "programme-v1"; `String channel; programme; text_or_null presenter; text_or_null booking ]

let booking_key (kept : Shifts.kept) =
  let s = kept.shift in
  identity s.sh_channel (Some (s.sh_title, s.sh_start, s.sh_end)) (Some s.sh_host) kept.booking

let key { channel; on_air; presenter; shift } =
  let slot = slot channel on_air in
  if Laws.airing slot then
    let occurrence = Option.map (fun (show : Config.programme Radio_schedule_laws.show) ->
      show.sh_about.title, on_air.starts, on_air.ends) on_air.show in
    let booking = match shift with
      | Some { shift; booking; _ } when Laws.holds shift.sh_status -> booking
      | Some _ | None -> None in
    Result.map Option.some (identity channel.id occurrence presenter booking)
  else Ok None

(* -- One presenter among the channels. -- *)

let rec first_where holds = function
  | [] -> Ok None
  | channel :: rest ->
    let* holds_here = holds channel in
    if holds_here then Ok (Some channel) else first_where holds rest

let presents host now = Option.equal String.equal now.presenter (Some host)

let on_duty now ~host =
  presents host now &&
  match now.shift with
  | None -> List.is_empty now.channel.air.ch_shows
  | Some kept -> kept.shift.sh_status = On_air && String.equal kept.shift.sh_host host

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

let other_places db station ~channel ~at =
  Masc_result_list.map (fun other -> now db station other ~at) (others station channel)

let elsewhere db station ~channel ~at =
  let+ places = other_places db station ~channel ~at in
  List.sort_uniq String.compare (List.filter_map (fun place -> place.presenter) places)

(* Relief offers are accepted on the introduction. Its song still occupies
   the relief presenter after the introduction finishes. A guest or a reader
   speaking as such is not covering a microphone. *)
type work = { other : string; programme : string; speaker : string; panel : bool; news : bool }

let contributions db ~channel ~who ~at =
  let speaker, values = match who with
    | Some who -> "AND s.speaker = ?", [ Db.text who ]
    | None -> "", [] in
  Database.rows db
    ("SELECT DISTINCT s.channel, s.programme_key, s.speaker, s.is_panel, \
        n.aired_segment_id IS NOT NULL OR v.script_id IS NOT NULL \
      FROM segments s \
      LEFT JOIN track_intros i ON i.track_segment_id = s.id \
      LEFT JOIN standby_offers o ON o.accepted_segment_id = COALESCE(i.intro_segment_id, s.id) \
        AND o.state = 'accepted' AND o.channel = s.channel AND o.relief_host = s.speaker \
      LEFT JOIN newsroom_items n ON n.aired_segment_id = s.id AND n.handled_by = s.speaker \
      LEFT JOIN radio_scripts r ON r.voice_segment_id = s.id AND r.state = 'queued' \
      LEFT JOIN radio_script_versions v ON v.script_id = r.script_id AND v.revision = r.revision \
        AND json_type(v.copy_json, '$.newsroom') IS NOT NULL \
      WHERE s.channel <> ? AND s.programme_key IS NOT NULL AND s.speaker IS NOT NULL \
        AND (s.status = 'queued' OR s.status = 'playing') AND (s.status = 'queued' OR s.ends_at > ?) \
        AND (s.is_panel OR n.aired_segment_id IS NOT NULL OR v.script_id IS NOT NULL \
             OR o.accepted_segment_id IS NOT NULL) " ^ speaker)
    (Db.text channel :: Db.real at :: values) (fun row ->
      let* other = Db.text_at row 0 in
      let* programme = Db.text_at row 1 in
      let* speaker = Db.text_at row 2 in
      let* panel = Radio_store_column.flag_at row 3 in
      let+ news = Radio_store_column.flag_at row 4 in
      { other; programme; speaker; panel; news })

let assignment there work =
  match List.find_opt (fun place -> String.equal place.channel.id work.other) there with
  | None -> Ok None
  | Some place ->
    let+ programme = key place in
    if Option.equal String.equal (Some work.programme) programme then Some place else None

let guests (station : Config.t) =
  let invited (ch : Config.channel) =
    List.concat_map (fun (show : _ Radio_schedule_laws.show) -> show.sh_panel) ch.air.ch_shows in
  station.panelists @ List.concat_map invited station.channels

let guest station who = List.mem who (guests station)

let occupied db (station : Config.t) (place : t) ~at =
  let channel = place.channel.id in
  let* there = other_places db station ~channel ~at in
  let* work = contributions db ~channel ~who:None ~at in
  let hosts = List.filter_map (fun other -> other.presenter) there in
  let valid (other : t) work =
    if work.panel then
      station.allow_open_hosting || List.mem work.speaker (Schedule.panel station other.channel other.on_air)
    else if work.news then List.mem work.speaker station.newsroom
    else Laws.may_relieve (is_host station work.speaker)
        (List.mem work.speaker station.standby_hosts) (guest station work.speaker) in
  let rec add busy = function
    | [] -> Ok (List.sort_uniq String.compare busy)
    | line :: rest when presents line.speaker place || List.mem line.speaker busy -> add busy rest
    | line :: rest ->
      let* other = assignment there line in
      match other with
      | Some other when valid other line -> add (line.speaker :: busy) rest
      | Some _ | None -> add busy rest in
  add hosts work

let require_participant station ~by =
  match by with
  | None -> Ok ()
  | Some who ->
    if Laws.participant (is_host station who) (List.mem who station.standby_hosts)
         (guest station who) (List.mem who station.newsroom)
    then Ok ()
    else Radio_store_command.refused "unauthorized_participant"
        (Printf.sprintf "'%s' is not in the station participant roster" who)

let for_participant db ~load ~by =
  let* base = Radio_store_command.failed (load ()) in
  let* station = Radio_store_command.failed (Radio_store_channels.on_air db base) in
  let+ () = require_participant station ~by in
  station

let position db (station : Config.t) (channel : Config.channel) ~at who =
  let* here = now db station channel ~at in
  let* there = other_places db station ~channel:channel.id ~at in
  let* work = contributions db ~channel:channel.id ~who:(Some who) ~at in
  let current line =
    if line.panel || line.news then Ok false
    else Result.map Option.is_some (assignment there line) in
  let+ other = first_where current work in
  { Laws.at_name = who; at_mic = microphone here; at_enabled = channel.air.ch_enabled;
    at_scheduled = not (List.is_empty channel.air.ch_shows); at_open = station.allow_open_hosting;
    at_regular = is_host station who; at_standby = List.mem who station.standby_hosts;
    at_guest = guest station who; at_elsewhere = List.exists (presents who) there; at_cover = Option.is_some other }

let require_authority db station channel ~by ~at =
  let* evidence = Radio_store_command.failed (match by with
    | None -> Ok None
    | Some who -> Result.map Option.some (position db station channel ~at who)) in
  let denied = Radio_store_command.refused "refused" in
  let actor = Option.value by ~default:"operator" in
  match Laws.authority evidence with
  | Can_present -> Ok ()
  | Disabled -> denied (Printf.sprintf "Channel '%s' is currently disabled" channel.id)
  | Already_presenting -> denied (Printf.sprintf "'%s' is already hosting another channel" actor)
  | Not_registered -> denied (Printf.sprintf "'%s' is not configured as a broadcast host" actor)
  | Unassigned -> denied (Printf.sprintf "Channel '%s' has no assigned host for this time" channel.id)
  | Other_presenter host -> denied (Printf.sprintf "Channel '%s' is currently hosted by '%s'" channel.id host)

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
