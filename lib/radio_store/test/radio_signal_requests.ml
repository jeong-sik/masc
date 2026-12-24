(* The part of radio-store-driver that addons/tests/test_radio_signals_in_ocaml.py
   asks. A signal's id follows from its output, kind and key, so both sides have
   the same ones. *)

module Database = Radio_store.Database
module Laws = Radio_signals_laws
module Mode = Radio_store.Mode
module Signal = Radio_store.Signal
module Signals = Radio_store.Signals

let ( let* ) = Result.bind
let nothing = Radio_shift_requests.nothing
let or_null = Radio_shift_requests.or_null
let or_nothing = Radio_shift_requests.or_nothing
let text = Radio_shift_requests.text
let texts = Masc_result_list.map text

let kind name = Option.to_result (Signal.kind_of_string name) ~none:(name ^ " is no kind")

(* The return line of an output, as the request gives them. *)
let returns wired binding = Signal.text_in wired binding

let signal (kept : Signal.kept) =
  `Assoc
    [ "id", `String kept.id; "line", `String (Signal.line kept);
      "kind", `String (Signal.kind_to_string kept.signal.sg_call.cl_kind); "payload", `Assoc kept.payload;
      "attempts", `Int kept.signal.sg_attempts; "unsent", `Bool kept.signal.sg_unsent;
      "next", `Float kept.next_attempt_at; "stopped", or_null (fun reason -> `String reason) kept.stopped;
      "receipt", or_null (fun receipt -> `String receipt) kept.receipt ]

let signals found = `List (List.map signal found)

let posted ({ id; wakes } : Signals.posted) = `Assoc [ "id", `String id; "wakes", `Bool wakes ]

let opened = function
  | Signals.Not_early -> `String "not early"
  | Signals.Stays -> `String "stays"
  | Signals.Wakes -> `String "wakes"

let watch = function
  | Laws.Unconfirmed -> `String "unconfirmed"
  | Laws.Paused -> `String "paused"
  | Laws.Forgotten -> `String "forgotten"

let never_left = function
  | `Int attempts -> Ok (Some attempts)
  | `Null -> Ok None
  | `Assoc _ | `Bool _ | `Float _ | `Intlit _ | `List _ | `String _ -> Error "a count or nothing"

let act db : Yojson.Safe.t -> (Yojson.Safe.t, string) result = function
  | `List [ `String "post"; `String binding; `String name; `Assoc payload; `String key; coalesce; `Bool again;
            `Assoc wired; `Float at ] ->
    let* kind = kind name in
    let* coalesce = or_nothing coalesce in
    Result.map posted
      (Database.transaction db (fun db ->
         Signals.post db ~binding kind payload ~key ?coalesce ~again ~returns:(returns wired) ~at ()))
  | `List [ `String "needed"; `String binding; `String name; `String key ] ->
    let* kind = kind name in
    let* id = Signal.id ~binding kind ~key in
    Result.map (fun needed -> `Bool needed) (Signals.needed db id)
  | `List [ `String "prepare shift"; `String channel; `Int start; `Int until; `String host; `Assoc payload;
            `Assoc wired; `Float at ] ->
    Result.map (fun told -> `Bool (Option.is_some told))
      (Database.transaction db (fun db ->
         Signals.prepare_shift db ~channel ~start ~until ~host payload ~returns:(returns wired) ~at))
  | `List [ `String "call in voice"; `String binding; `String channel; `String host; `Assoc payload; `String key;
            `Assoc wired; `Float at ] ->
    Result.map (fun ({ wakes; _ } : Signals.posted) -> `Bool wakes)
      (Database.transaction db (fun db ->
         Signals.call_in_voice db ~binding ~channel ~host payload ~key ~returns:(returns wired) ~at))
  | `List [ `String "open"; `String guest; `String key; `List outputs; `Assoc wired; `Float at ] ->
    let* outputs = texts outputs in
    Result.map opened
      (Database.transaction db (fun db ->
         Signals.open_invitation db ~guest ~key ~outputs ~returns:(returns wired) ~at))
  | `List [ `String "due"; `List busy; `Bool early; `Int most; `Float now ] ->
    let* busy = texts busy in
    Result.map signals (Signals.due db ~busy ~early ~most ~now)
  | `List [ `String "claim"; `String id; `Bool sg_unsent; `Int sg_attempts; `Assoc payload ] ->
    let* known = Signal.find db id in
    let* kept = Option.to_result known ~none:"no such signal" in
    let seen = { kept with payload; signal = { kept.signal with sg_unsent; sg_attempts } } in
    Result.map (fun claimed -> `Bool claimed) (Database.transaction db (fun db -> Signals.claim db seen))
  | `List [ `String "delivered"; `String id; `String receipt; `Float at ] ->
    Result.map (fun settled -> `Bool settled)
      (Database.transaction db (fun db -> Signals.delivered db id ~receipt ~at))
  | `List [ `String "refused"; `String id; `String reason; `Float at ] ->
    nothing (Database.transaction db (fun db -> Signals.failed db id (Refused reason) ~at))
  | `List [ `String "lost"; `String id; `Bool reconnected; before; `Float at ] ->
    let* never_left = never_left before in
    nothing (Database.transaction db (fun db -> Signals.failed db id (Lost { reconnected; never_left }) ~at))
  | `List [ `String "hold"; `String id; `Bool expired; `List outputs; `Assoc wired; `Float at ] ->
    let* outputs = texts outputs in
    Result.map (fun moved -> `Bool moved)
      (Database.transaction db (fun db -> Signals.hold db id ~expired ~outputs ~returns:(returns wired) ~at))
  | `List [ `String "put off"; `String id; `Float until ] ->
    nothing (Database.transaction db (fun db -> Signals.put_off db id ~until))
  | `List [ `String "outputs changed"; `List outputs; `Float now ] ->
    let* outputs = texts outputs in
    nothing (Database.transaction db (fun db -> Signals.outputs_changed db ~outputs ~now))
  | `List [ `String "masc is back"; `Float now ] ->
    let* on_air = Mode.on_air db in
    if not on_air then Ok `Null
    else nothing (Database.transaction db (fun db -> Signals.masc_is_back db ~now))
  | `List [ `String "speaks"; `String channel; `String host; `Float at ] ->
    nothing (Database.transaction db (fun db -> Signals.presenter_speaks db ~channel ~host ~at))
  | `List [ `String "withdraw"; `String name; `String ask ] ->
    let* kind = kind name in
    nothing (Database.transaction db (fun db -> Signals.withdraw db kind ~ask ~reason:"panel_withdrawn"))
  | `List [ `String "signal"; `String id ] -> Result.map (or_null signal) (Signal.find db id)
  | `List [ `String "how many wait" ] -> Result.map (fun count -> `Int count) (Signals.how_many_wait db)
  | `List [ `String "urgent"; `String line; `Float now ] -> Result.map signals (Signals.urgent db ~line ~now)
  | `List [ `String "last delivered"; `String binding; `String coalesce ] ->
    Result.map (or_null signal) (Signals.last_delivered db ~binding ~coalesce)
  | `List [ `String "cued"; `String id; `List outputs; `Float until ] ->
    let* outputs = texts outputs in
    Result.map (fun cued -> `Bool cued) (Signals.cued db id ~outputs ~until)
  | `List [ `String "watched"; `List ids ] ->
    let* ids = texts ids in
    let* there = Signals.watched db ids in
    Ok (`Assoc (List.map (fun (id, found) -> id, watch found) there))
  | request -> Radio_shift_requests.act db request
