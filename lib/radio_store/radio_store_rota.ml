module Config = Radio_station.Config
module Database = Radio_store_database
module Date = Radio_store_date
module Instant = Radio_store_instant
module Laws = Radio_shifts_laws
module Presenters = Radio_store_presenters
module Report = Radio_store_shift_report
module Schedule = Radio_station.Schedule
module Shifts = Radio_store_shifts
module Signals = Radio_store_signals
module Table = Radio_station.Table
module Text = Radio_station.Text

open Result.Syntax

type trouble = Radio_store_command.trouble = Refused of { code : string; reason : string } | Failed of string

let refused = Radio_store_command.refused
let failed = Radio_store_command.failed
let in_one_piece = Radio_store_command.in_one_piece

(* -- What is asked. -- *)

type change = Accept | Decline | Release

type request =
  | Day of { channel : string option; host : string option; date : Date.t option }
  | Book of { channel : string option; host : string option; index : int; date : Date.t option; note : string option }
  | Change of { change : change; id : string; note : string option }
  | Review of Report.request

let booking asked =
  let* asked = Table.of_json asked in
  let* asked = Table.table "the request" asked in
  let* () = Table.only [ "action"; "channel"; "host"; "slot_index"; "date"; "shift_id"; "note" ] asked in
  let* action = Table.required Result.ok asked "action" in
  let* channel = Table.given Text.slug asked "channel" in
  let* host = Table.given Text.handle asked "host" in
  let* date = Table.given Date.of_string asked "date" in
  let* note = Table.given Shifts.a_note asked "note" in
  let changes change =
    let+ id = Table.required Result.ok asked "shift_id" in
    Change { change; id; note } in
  match action with
  | "list" -> Ok (Day { channel; host; date })
  | "book" ->
    let+ index =
      Option.to_result ~none:"to book needs the slot_index of a programme"
        (Option.bind (Table.find asked "slot_index") Table.whole_of) in
    Book { channel; host; index; date; note }
  | "accept" -> changes Accept
  | "decline" -> changes Decline
  | "release" -> changes Release
  | _ -> Error "the action must be list, book, accept, decline or release"

let invalid result = Result.map_error (fun reason -> Refused { code = "invalid_input"; reason }) result

let request asked =
  let* fields = invalid (Radio_store_fields.as_object Result.ok "radio_shifts" asked) in
  let* action = invalid (Radio_store_fields.need Radio_store_fields.as_text "action" fields) in
  match action with
  | "report" | "reflect" ->
    let+ report = Report.request fields in
    Review report
  | _ when List.mem_assoc "self_review" fields || List.mem_assoc "reflection_revision" fields ->
    refused "invalid_fields" "Only reflect accepts self_review and reflection_revision"
  | _ -> invalid (booking asked)

let reads_only = function
  | Day _ -> true
  | Review request -> Report.reads_only request
  | Book _ | Change _ -> false

(* -- What is answered. -- *)

let or_null write = function Some value -> write value | None -> `Null
let text value = `String value

let row (kept : Shifts.kept) : Yojson.Safe.t =
  let shift = kept.shift in
  `Assoc
    [ "id", `String shift.sh_id; "channel", `String shift.sh_channel; "slot_start", `Int shift.sh_start;
      "slot_end", `Int shift.sh_end; "show_title", `String shift.sh_title; "host", `String shift.sh_host;
      "status", `String (Shifts.status_to_string shift.sh_status); "note", `String shift.sh_note;
      "roster_managed", `Int (Bool.to_int shift.sh_roster); "programme_booking_id", or_null text kept.booking;
      "breaks_delivered", `Int kept.breaks_delivered; "missed_breaks", `Int kept.missed_breaks;
      "last_checkin_at", or_null (fun at -> `Float at) kept.last_checkin_at; "created_at", `Float kept.created_at;
      "updated_at", `Float kept.updated_at ]

let one kept : Yojson.Safe.t = `Assoc [ "shift", row kept ]

let turned_down (why : Laws.refusal) =
  let code, reason = match why with
    | Is_over -> "past_slot", "this programme is over"
    | Was_let_go -> "shift_occupied", "you let this programme go, and only the operator can give it back"
    | Is_held who -> "shift_occupied", who ^ " has confirmed this programme"
    | Is_confirmed -> "shift_occupied", "they have confirmed it, and an invitation cannot take that back"
    | Is_under_way -> "shift_occupied", "only the operator changes who presents a programme that has begun"
    | Is_on_duty -> "commitment_active", "until it is over only the operator can take you off this programme"
    | Is_elsewhere channel -> "shift_conflict", "they present on " ^ channel ^ " in these hours"
    | Is_planned_for who -> "shift_occupied", "the timetable has " ^ who ^ " here"
    | Is_of who -> "forbidden", "this shift is of " ^ who
    | Has_no_programme -> "invalid_slot", "the programme of this shift was removed"
    | Has_changed -> "invalid_slot", "the programme of this shift has changed"
    | Is_settled status -> "invalid_state", "this shift is " ^ Shifts.status_to_string status in
  refused code reason

(* -- The programmes. -- *)

let named (station : Config.t) id =
  match List.find_opt (fun (channel : Config.channel) -> String.equal channel.id id) station.channels with
  | Some channel -> Ok channel
  | None -> refused "invalid_input" ("there is no channel " ^ id)

let day (station : Config.t) date ~now =
  match date with
  | Some date -> Ok date
  | None -> failed (Date.at station.zone (Instant.second now))

let hours (station : Config.t) date (show : _ Radio_schedule_laws.show) =
  let at hour = Schedule.boundary station.zone ~day:(Date.day date) ~hour in
  at show.sh_start, at show.sh_end

let microphone = Presenters.microphone
let shift_of found = (microphone found).mc_shift

let of_day db station date ~host ~now (channel : Config.channel) (show : Config.programme Radio_schedule_laws.show) =
  let start, until = hours station date show in
  (* The clocks can skip a programme. *)
  if start >= until then Ok None
  else
    let+ found = Presenters.now db station channel ~at:(Float.of_int start) in
    let shift = shift_of found in
    let presenter = Laws.listed until (Instant.second now) (microphone found) in
    let is who = Option.equal String.equal (Some who) in
    let holder = Option.map (fun (shift : Laws.shift) -> shift.sh_host) shift in
    let asked_for = match host with Some who -> is who presenter || is who holder | None -> true in
    if not asked_for then None
    else
      let invited = match shift with
        | Some shift when Laws.same_status shift.sh_status Laws.Invited -> Some shift.sh_host
        | Some _ | None -> None in
      let status = match shift with
        | _ when show.sh_reads -> "reading"
        | Some shift -> Shifts.status_to_string shift.sh_status
        | None -> if Option.is_some presenter then "scheduled" else "open" in
      let count read = Option.fold ~none:0 ~some:read found.shift in
      Some
        (`Assoc
           [ "shift_id", or_null (fun (shift : Laws.shift) -> `String shift.sh_id) shift; "channel", `String channel.id;
             "slot_index", `Int show.sh_about.index; "start_hour", `Int show.sh_start; "end_hour", `Int show.sh_end;
             "slot_start", `Int start; "slot_end", `Int until; "show_title", `String show.sh_about.title;
             "host", or_null text presenter; "scheduled_host", or_null text show.sh_host;
             "invited_host", or_null text invited; "format", `String (if show.sh_reads then "reading" else "hosted");
             "status", `String status;
             "breaks_delivered", `Int (count (fun (kept : Shifts.kept) -> kept.breaks_delivered));
             "missed_breaks", `Int (count (fun (kept : Shifts.kept) -> kept.missed_breaks)) ])

let list db (station : Config.t) ~by ~now channel host date =
  let* channels = match channel with
    | Some id -> Result.map (fun channel -> [ channel ]) (named station id)
    | None -> Ok (List.filter (fun (channel : Config.channel) -> channel.air.ch_enabled) station.channels) in
  let* date = day station date ~now in
  let* programmes =
    failed
      (Masc_result_list.map (fun (channel : Config.channel) ->
         Masc_result_list.map (of_day db station date ~host ~now channel) channel.air.ch_shows) channels) in
  let+ duty = match by with
    | Some who -> failed (Presenters.shift_of db station who ~at:now)
    | None -> Ok None in
  `Assoc
    [ "date", `String (Date.to_string date); "timezone", `String station.timezone;
      "my_active_shift", or_null row duty; "shifts", `List (List.filter_map Fun.id (List.concat programmes)) ]

(* -- A booking. -- *)

let own_channel db (station : Config.t) ~by ~now =
  let* channel = match by with
    | Some who -> failed (Presenters.channel_of db station who ~at:now)
    | None -> Ok None in
  match channel, station.channels with
  | Some channel, _ | None, channel :: _ -> Ok channel
  | None, [] -> refused "invalid_input" "the station has no channel"

type outcome = Unchanged | Shift_changed | Invitation_ready

let invite db station ~route ~by ~now (kept : Shifts.kept) =
  let shift = kept.shift in
  let* binding, returns = route station shift.sh_host in
  Signals.post db ~binding Radio_signals_laws.Shift_invite
    [ "shift_id", `String shift.sh_id; "channel", `String shift.sh_channel; "host", `String shift.sh_host;
      "show_title", `String shift.sh_title; "slot_start", `Int shift.sh_start; "slot_end", `Int shift.sh_end;
      "invited_by", `String by ]
    ~key:(Printf.sprintf "shift-inv:%s:%s" shift.sh_id shift.sh_host) ~returns ~at:now ()

let book db (station : Config.t) ~by ~route ~now channel host index date note =
  let reading = Database.reading db in
  let* () = match by with
    | Some who when not (Presenters.is_host station who) ->
      refused "unauthorized_host" (who ^ " is not among the presenters of this station")
    | Some _ | None -> Ok () in
  let* channel = match channel with
    | Some id -> named station id
    | None -> own_channel reading station ~by ~now in
  let* () = if channel.air.ch_enabled then Ok () else refused "invalid_slot" "this channel is closed" in
  let* host = match host, by with
    | Some host, _ | None, Some host -> Ok host
    | None, None -> refused "invalid_input" "say who is to present" in
  let* () =
    if Presenters.may station host then Ok ()
    else refused "invalid_host" (host ^ " is not among the presenters of this station") in
  let is_asked_for (show : Config.programme Radio_schedule_laws.show) = Int.equal show.sh_about.index index in
  let* show = match List.find_opt is_asked_for channel.air.ch_shows with
    | None -> refused "invalid_slot" (Printf.sprintf "%s has no programme with the slot_index %d" channel.id index)
    | Some show when show.sh_reads -> refused "reading_programme" "the station reads a book then, and nobody presents"
    | Some show -> Ok show in
  let* date = day station date ~now in
  let start, until = hours station date show in
  let* () = if start < until then Ok () else refused "invalid_slot" "the clocks skip this programme on that day" in
  let* found = failed (Presenters.now reading station channel ~at:(Float.of_int start)) in
  let* on_air = failed (Presenters.now reading station channel ~at:now) in
  let* busy = failed (Presenters.in_the_way reading station ~host ~channel:channel.id ~start ~until) in
  let* before = failed (Option.fold ~none:(Ok []) ~some:(Shifts.before reading) (shift_of found)) in
  match
    Laws.to_book by host (Presenters.place found) (Instant.second now) (microphone found) before on_air.presenter busy,
    found.shift
  with
  | Not_booked why, _ -> turned_down why
  | Has_it _, Some kept -> Ok (kept, Unchanged)
  | Has_it _, None -> Error (Failed "the shift was there a moment ago")
  | Booked_as (status, continues), _ ->
    let* asked =
      failed
        (Shifts.shift ~channel:channel.id ~start ~until ~title:show.sh_about.title ~host ~status ~roster:false
           ~note:(Option.value note ~default:"")) in
    let* booked = failed (Shifts.book_with_effect db asked ~continues ~at:now) in
    let+ wakes = match by with
      | Some by when Laws.same_status status Laws.Invited ->
        let+ posted = failed (invite db station ~route ~by ~now booked.kept) in
        posted.wakes
      | Some _ | None -> Ok false in
    let outcome = if wakes then Invitation_ready else if booked.written then Shift_changed else Unchanged in
    booked.kept, outcome

(* -- An answer to one, or its end. -- *)

let change db (station : Config.t) ~by ~now change id note =
  let reading = Database.reading db in
  let* kept = failed (Shifts.find reading id) in
  match kept with
  | None -> refused "not_found" "there is no such shift"
  | Some { shift; _ } ->
    let second = Instant.second now in
    let* verdict = match change with
      | Accept ->
        let+ busy =
          failed
            (Presenters.in_the_way reading station ~host:shift.sh_host ~channel:shift.sh_channel ~start:shift.sh_start
               ~until:shift.sh_end) in
        Laws.to_accept by (Presenters.programme station shift.sh_channel shift.sh_start)
          (Presenters.may station shift.sh_host) second busy shift
      | Decline -> Ok (Laws.to_decline by shift)
      | Release -> Ok (Laws.to_release by second shift) in
    (match verdict with
     | Cannot why -> turned_down why
     | Becomes status ->
       let+ kept = failed (Shifts.move db id status ~by ~note ~at:now) in
       kept, Shift_changed)

let fit ~fits page =
  if fits page then Ok page
  else refused "response_too_large" "The shift reply would not fit in one message"

let staged_reply ~fits = function
  | Error (Failed reason) -> Error reason
  | Error (Refused _ as refusal) -> Ok (Error refusal)
  | Ok (kept, outcome) ->
    let page = fit ~fits (one kept) in
    Ok (Result.map (fun page -> page, outcome) page)

(* A new shift id is allocated inside the writer. Measure the real receipt
   with its invitation still in the savepoint. A size refusal must unwind
   both before [in_one_piece] can finish the transaction. *)
let edit db ~station ~now ~fits ~mark_effect ~signal_ready apply =
  let+ page, outcome = in_one_piece db ~now (fun writer ~now ->
    let* current = station (Database.reading writer) in
    let stage () = staged_reply ~fits (apply writer current ~now) in
    let* staged = failed (Database.trial writer stage) in
    let+ page, outcome = staged in
    (match outcome with Unchanged -> () | Shift_changed | Invitation_ready -> mark_effect ());
    page, outcome) in
  (match outcome with Invitation_ready -> signal_ready () | Unchanged | Shift_changed -> ());
  page

let run db ~station ~by ~route ~now ~fits ~mark_effect ~signal_ready request =
  let edit = edit db ~station ~now ~fits ~mark_effect ~signal_ready in
  match request with
  | Review request -> Report.run db ~station ~by ~now ~fits ~mark_effect request
  | Day { channel; host; date } ->
    Radio_store_command.read db (fun reading ->
      let* current = station reading in
      let* page = list reading current ~by ~now:(now ()) channel host date in
      fit ~fits page)
  | Book { channel; host; index; date; note } ->
    edit (fun writer current ~now ->
      book writer current ~by ~route ~now channel host index date note)
  | Change { change = to_do; id; note } ->
    edit (fun writer current ~now -> change writer current ~by ~now to_do id note)

let supplied ~mic ~returns _station host = Ok (mic host, returns)

let answer db station ~by ~mic ~returns ~now =
  run db ~station:(fun _ -> Ok station) ~by ~route:(supplied ~mic ~returns) ~now
    ~fits:(Fun.const true) ~mark_effect:ignore ~signal_ready:ignore

let invoke db ~load ~by ~mic ~returns ~now ~fits ~mark_effect =
  run db ~station:(fun reading -> Presenters.for_participant reading ~load ~by) ~by
    ~route:(supplied ~mic ~returns) ~now ~fits ~mark_effect ~signal_ready:ignore

let invoke_wired db ~load ~by ~outputs ~now ~fits ~mark_effect ~signal_ready =
  let route station host =
    let* binding = Radio_store_signal.presenter_line ~outputs From_wire (Some host) in
    let+ returns = Radio_store_lines.returns station ~outputs in
    binding, returns in
  run db ~station:(fun reading -> Presenters.for_participant reading ~load ~by) ~by ~route
    ~now ~fits ~mark_effect ~signal_ready
