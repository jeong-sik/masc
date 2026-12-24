(* The part of radio-store-driver that addons/tests/test_radio_shifts_in_ocaml.py
   asks. Ids are random, so a request names a shift by its place and an offer by
   how many there were before it. *)

module Database = Radio_store.Database
module Db = Addon_database
module Laws = Radio_shifts_laws
module Shifts = Radio_store.Shifts
module Standby = Radio_store.Standby

let ( let* ) = Result.bind
let nothing result = Result.map (fun () -> `Null) result
let or_null write = function Some value -> write value | None -> `Null
let written value = `String value
let names values = `List (List.map written values)

let or_nothing = function
  | `String value -> Ok (Some value)
  | `Null -> Ok None
  | `Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ -> Error "a text or nothing"

let instant_or_nothing = function
  | `Float value -> Ok (Some value)
  | `Null -> Ok None
  | `Assoc _ | `Bool _ | `Int _ | `Intlit _ | `List _ | `String _ -> Error "an instant or nothing"

let text = function
  | `String value -> Ok value
  | `Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null -> Error "a text is missing"

let status name = Option.to_result (Shifts.status_of_string name) ~none:(name ^ " is no status")

let shift (kept : Shifts.kept) =
  let shift = kept.shift in
  let booking = match kept.booking with
    | None -> "none"
    | Some id -> if String.equal id shift.sh_id then "own" else "another" in
  `Assoc
    [ "channel", `String shift.sh_channel; "start", `Int shift.sh_start; "end", `Int shift.sh_end;
      "title", `String shift.sh_title; "host", `String shift.sh_host;
      "status", `String (Shifts.status_to_string shift.sh_status); "note", `String shift.sh_note;
      "roster", `Bool shift.sh_roster; "booking", `String booking; "delivered", `Int kept.breaks_delivered;
      "missed", `Int kept.missed_breaks; "checkin", or_null (fun at -> `Float at) kept.last_checkin_at;
      "created", `Float kept.created_at; "updated", `Float kept.updated_at ]

let shifts found = `List (List.map shift found)

let offer (kept : Standby.kept) =
  `Assoc
    [ "channel", `String kept.channel; "start", `Int kept.slot_start; "primary", `String kept.primary;
      "relief", `String kept.relief; "programme", or_null written kept.programme;
      "segment", or_null written kept.accepted_segment; "reason", or_null written kept.reason;
      "created", `Float kept.created_at; "expires", `Float kept.expires_at; "updated", `Float kept.updated_at ]

let at_place db channel start =
  let* found = Shifts.at_place db ~channel ~start in
  Option.to_result found ~none:"nobody has that place"

let id_at db channel start = Result.map (fun (kept : Shifts.kept) -> kept.shift.sh_id) (at_place db channel start)

let nth_offer db before =
  let* found = Database.rows db "SELECT id FROM standby_offers ORDER BY rowid LIMIT 1 OFFSET ?" [ Db.number before ]
      (fun row -> Db.text_at row 0) in
  Ok (Option.value (List.nth_opt found 0) ~default:"no such offer")

let outcome : Yojson.Safe.t list -> (Standby.outcome, string) result = function
  | [ `String "covered"; `String segment ] -> Ok (Covered segment)
  | [ `String "passed"; `String reason ] -> Ok (Passed reason)
  | [ `String "timed out" ] -> Ok Timed_out
  | [ `String "called off"; `String reason ] -> Ok (Called_off reason)
  | _ -> Error "not an outcome"

let relief = function
  | Laws.Comes -> `String "comes"
  | Laws.Nobody_comes -> `String "nobody comes"
  | Laws.Unanswered -> `String "unanswered"

let act db : Yojson.Safe.t -> (Yojson.Safe.t, string) result = function
  | `List [ `String "book"; `String channel; `Int start; `Int until; `String title; `String host; `String name;
            `Bool roster; `Bool continues; `String note; `Float at ] ->
    let* status = status name in
    let* asked = Shifts.shift ~channel ~start ~until ~title ~host ~status ~roster ~note in
    Result.map shift (Database.transaction db (fun db -> Shifts.book db asked ~continues ~at))
  | `List [ `String "move"; `String channel; `Int start; `String name; by; note; `Float at ] ->
    let* status = status name in
    let* by = or_nothing by in
    let* note = or_nothing note in
    let* id = id_at db channel start in
    Result.map shift (Database.transaction db (fun db -> Shifts.move db id status ~by ~note ~at))
  | `List [ `String "move no shift"; `Float at ] ->
    Result.map shift
      (Database.transaction db (fun db -> Shifts.move db "no such shift" Laws.Released ~by:None ~note:None ~at))
  | `List [ `String "complete"; `String channel; `Float now ] ->
    Result.map (fun shifts -> `Int shifts) (Database.transaction db (fun db -> Shifts.complete db ~channel ~now))
  | `List [ `String "observe"; `String channel; `Int start; `String programme; `Float now ] ->
    let* id = id_at db channel start in
    nothing (Database.transaction db (fun db -> Shifts.observe db id ~programme ~now))
  | `List [ `String "leave the air"; `String channel; `Float now ] ->
    nothing (Database.transaction db (fun db -> Shifts.close_channel db channel ~now))
  | `List [ `String "shift"; `String channel; `Int start ] ->
    let* id = id_at db channel start in
    Result.map (or_null shift) (Shifts.find db id)
  | `List [ `String "coming"; `String channel; `Float now ] -> Result.map shifts (Shifts.coming db ~channel ~now)
  | `List [ `String "outstanding"; `Float now ] -> Result.map shifts (Shifts.outstanding db ~now)
  | `List [ `String "on duty"; `String host; `Float now ] ->
    Result.map (or_null shift) (Shifts.on_duty db ~host ~now)
  | `List [ `String "on air" ] -> Result.map names (Shifts.on_air_channels db)
  | `List [ `String "in the way"; `String host; `String channel; `Int start; `Int until; `List counted ] ->
    let among (other : Laws.shift) = List.mem (`String other.sh_channel) counted in
    let* other = Shifts.in_the_way db ~among ~host ~channel ~start ~until () in
    Ok (`Bool (Option.is_some other))
  | `List [ `String "held by"; `String channel; `Int start; `String host; `Float at; `Bool planned ] ->
    let* kept = at_place db channel start in
    Result.map (fun held -> `Bool held) (Shifts.held_by db kept host ~at ~planned)
  | `List [ `String "released by"; `String channel; `Int start; `String host ] ->
    let* kept = at_place db channel start in
    Result.map (fun released -> `Bool released) (Shifts.released_by db kept.shift host)
  | `List [ `String "programme"; `String channel; `Int start ] ->
    Result.map (or_null written) (Result.bind (id_at db channel start) (Shifts.programme db))
  | `List [ `String "offer"; `String channel; `Int slot_start; `String primary; `String relief; programme;
            `Float expires_at; `Float at ] ->
    let* programme = or_nothing programme in
    Result.map offer
      (Database.transaction db (fun db ->
         Standby.offer db ~channel ~slot_start ~primary ~relief ~programme ~expires_at ~at))
  | `List [ `String "settle"; `Int before; `List ended; `Float at ] ->
    let* outcome = outcome ended in
    let* id = nth_offer db before in
    Result.map (fun done_ -> `Bool done_) (Database.transaction db (fun db -> Standby.settle db id outcome ~at))
  | `List [ `String "expire"; channel; `Float now ] ->
    let* channel = or_nothing channel in
    Result.map (fun offers -> `Int offers) (Database.transaction db (fun db -> Standby.expire db ?channel ~now ()))
  | `List [ `String "call off"; `String channel; `String reason; `Float at ] ->
    Result.map (fun offers -> `Int offers)
      (Database.transaction db (fun db -> Standby.call_off db ~channel ~reason ~at ()))
  | `List [ `String "offer number"; `Int before ] ->
    Result.map (or_null offer) (Result.bind (nth_offer db before) (Standby.find db))
  | `List [ `String "awaited"; channel; relief; now ] ->
    let* channel = or_nothing channel in
    let* relief = or_nothing relief in
    let* now = instant_or_nothing now in
    Result.map (fun offers -> `List (List.map offer offers)) (Standby.awaited db ?channel ?relief ?now ())
  | `List [ `String "asked since"; `String channel; `Float since ] ->
    Result.map names (Standby.asked_since db ~channel since)
  | `List [ `String "relief"; `String channel; `String primary; `String programme; `Float since; `String reminder;
            `Float boundary; `List roster ] ->
    let* roster = Masc_result_list.map text roster in
    Result.map relief (Standby.relief db ~channel ~primary ~programme ~since ~reminder ~boundary ~roster)
  | request -> failwith ("not a request: " ^ Yojson.Safe.to_string request)
