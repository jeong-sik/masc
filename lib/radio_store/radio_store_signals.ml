module Column = Radio_store_column
module Database = Radio_store_database
module Db = Addon_database
module Laws = Radio_signals_laws
module Mode = Radio_store_mode
module Signal = Radio_store_signal
module Standby = Radio_store_standby
module Text = Radio_station.Text

open Signal

open Result.Syntax

let rerouted = "rerouted"
let look_again = 1.0
let in_order = "ORDER BY priority DESC, created_at, rowid"
let stop db reason = Masc_result_list.iter (fun kept -> save db { kept with stopped = Some reason })

(* -- Requests. -- *)

type posted = { id : string; wakes : bool }

(* The answer that no relief comes goes where its reminder went. *)
let line_of_the_reminder db ~binding payload =
  let* prior = match text_in payload "reminder_id" with
    | None -> Ok None
    | Some id -> find db id in
  match prior with
  | Some kept when String.equal kept.binding binding && kept.signal.sg_call.cl_kind = Laws.Break_reminder
                   && kept.signal.sg_state = Laws.Delivered -> Ok kept.back
  | Some _ | None -> Error "Standby outcome needs the delivered presenter reminder"

let add db ~interruptible ~id ~binding kind payload ~coalesce ~returns ~at =
  let signal = Laws.added interruptible (call ~binding kind payload) in
  let* back =
    if not (Laws.on_the_return signal.sg_call) then Ok None
    else if kind = Laws.Break_reminder && says payload "standby_unfilled" then
      line_of_the_reminder (Database.reading db) ~binding payload
    else Ok (returns binding) in
  let* written = written payload in
  Result.map ignore
    (Database.change db
       "INSERT INTO signals(id, binding, kind, priority, coalesce_key, payload_json, created_at, attempts, \
        next_attempt_at, return_binding, live_retry_base, reserved) VALUES(?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?7, ?9, \
        ?10, ?11)"
       [ Db.text id; Db.text binding; Db.text (kind_to_string kind); Db.number (Laws.priority kind);
         Db.text_or_null coalesce; Db.text written; Db.real at; Db.number signal.sg_attempts; Db.text_or_null back;
         Db.number_or_null signal.sg_live_from; Column.flag signal.sg_unsent ])

let take_the_place db id = function
  | None -> Ok ()
  | Some coalesce ->
    let* there =
      found (Database.reading db) ("coalesce_key = ? AND id <> ? AND " ^ waiting)
        [ Db.text coalesce; Db.text id ] in
    stop db superseded there

let post_with ?(interruptible = false) db ~binding kind make ~key ?coalesce ?(again = false) ~returns ~at () =
  let* id = id ~binding kind ~key in
  let* known = find (Database.reading db) id in
  match Laws.requested again (Option.map (fun kept -> kept.signal) known) with
  | Laws.Leaves -> Ok { id; wakes = false }
  | Laws.Adds ->
    let* payload = make () in
    let* () = take_the_place db id coalesce in
    let* () = add db ~interruptible ~id ~binding kind payload ~coalesce ~returns ~at in
    Ok { id; wakes = true }
  | Laws.Restores later ->
    let* () = take_the_place db id coalesce in
    let next = if later then "max(next_attempt_at, ?)" else "?" in
    let* (_ : int) =
      Database.change db
        (Printf.sprintf "UPDATE signals SET terminal_error = NULL, next_attempt_at = %s WHERE id = ?" next)
        [ Db.real at; Db.text id ] in
    Ok { id; wakes = true }

let post db ~binding kind payload ~key ?coalesce ?again ~returns ~at () =
  post_with db ~binding kind (fun () -> Ok payload) ~key ?coalesce ?again ~returns ~at ()

let needed db id =
  let* known = find db id in
  Ok (Laws.needed (Option.map (fun kept -> kept.signal) known))

let prepare_shift ?(interruptible = false) db ~channel ~start ~until ~host payload ~returns ~at =
  let* binding = Text.port "mic" host in
  let* key = digest [ `String "shift-prepare"; `String channel; `Int start; `Int until ] in
  let* id = id ~binding Laws.Shift_prepare ~key in
  let* needed = needed (Database.reading db) id in
  if not needed then Ok None
  else
    Result.map Option.some
      (post_with ~interruptible db ~binding Laws.Shift_prepare (fun () -> Ok payload) ~key
         ~coalesce:("shift-prepare:" ^ channel) ~again:true ~returns ~at ())

let once_for_host db ~binding ~host kind make ~key ~coalesce ~returns ~at =
  let* other = if String.equal binding cue then Text.port "mic" host else Ok cue in
  let* id = id ~binding:other kind ~key in
  let* called = find (Database.reading db) id in
  let binding = if Option.is_some called then other else binding in
  post_with db ~binding kind make ~key ~coalesce ~returns ~at ()

let call_in_voice db ~binding ~channel ~host payload ~key ~returns ~at =
  once_for_host db ~binding ~host Laws.Break_due (fun () -> Ok payload) ~key
    ~coalesce:(Printf.sprintf "break:%s:%s" channel host) ~returns ~at

(* -- An invitation whose own line is gone. -- *)

let wires outputs kept law =
  let there output = List.exists (String.equal output) outputs in
  law (there cue) (there kept.binding) (Option.map there kept.back) kept.signal

let move_to_the_cue db kept ~outputs ~returns ~at =
  if not (wires outputs kept Laws.moves_to_the_cue) then Ok None
  else
    let* () = save db { kept with stopped = Some rerouted } in
    let* ask = Option.to_result (text_in kept.payload "ask_id") ~none:"an invitation names no question" in
    Result.map Option.some
      (post db ~binding:cue Laws.Panel_ask (List.remove_assoc "prepare" kept.payload) ~key:(question_key ask) ~returns
         ~at ())

type opened = Not_early | Stays | Wakes

let open_invitation db ~guest ~key ~outputs ~returns ~at =
  let* binding = Text.port "panel" guest in
  let* id = id ~binding Laws.Panel_ask ~key in
  let* known = find (Database.reading db) id in
  match known with
  | None -> Ok Not_early
  | Some kept ->
    match Laws.opened kept.signal with
    | Laws.Not_early -> Ok Not_early
    | Laws.Stays -> Ok Stays
    | Laws.Goes_live ->
      let kept = { kept with stopped = None; next_attempt_at = at; signal = Laws.live kept.signal } in
      let* () = save db kept in
      let* moved = move_to_the_cue db kept ~outputs ~returns ~at in
      Ok (match moved with
          | Some { wakes = false; _ } -> Stays
          | Some { wakes = true; _ } | None -> Wakes)

(* -- Sending. -- *)

let asked_but_queued =
  "EXISTS (SELECT 1 FROM panel_asks a JOIN segments s ON s.id = a.ask_segment_id \
   WHERE a.id = json_extract(signals.payload_json, '$.ask_id') AND a.state = 'open' AND s.status = 'queued' \
   AND s.started_at IS NULL)"

let due db ~busy ~early ~most ~now =
  let* on_air = Mode.on_air db in
  let* there =
    rows_with db asked_but_queued (Printf.sprintf "%s AND next_attempt_at <= ? %s" waiting in_order)
      [ Db.real now ] in
  let goes (kept, queued) =
    Laws.due on_air early queued kept.signal && not (List.exists (String.equal (line kept)) busy) in
  Ok (List.filteri (fun index _ -> index < most) (List.map fst (List.filter goes there)))

let eligible db id ~early ~now =
  let* on_air = Mode.on_air db in
  let+ rows = rows_with db asked_but_queued "id = ? AND next_attempt_at <= ?" [ Db.text id; Db.real now ] in
  List.exists (fun (kept, queued) -> Laws.due on_air early queued kept.signal) rows

let claim db (seen : kept) =
  let* known = find (Database.reading db) seen.id in
  match known with
  | Some kept when Laws.may_send seen.signal kept.signal ->
    let* () =
      if not seen.signal.sg_unsent then Ok ()
      else
        let* written = written seen.payload in
        Result.map ignore
          (Database.change db "UPDATE signals SET payload_json = ? WHERE id = ?"
             [ Db.text written; Db.text seen.id ]) in
    let* () = save db { kept with signal = { kept.signal with sg_unsent = false } } in
    Ok true
  | Some _ | None -> Ok false

let delivered db id ~receipt ~at =
  let* known = find (Database.reading db) id in
  match known with
  | Some kept when Laws.settles true kept.signal ->
    let* () = save db { kept with delivered_at = Some at; receipt = Some receipt; stopped = None } in
    let* () =
      if kept.signal.sg_call.cl_kind = Laws.Script_review then
        Database.invitations db (Radio_store_unread.retain ~message:id ~receipt)
      else Ok () in
    Ok true
  | Some _ | None -> Ok false

type failure = Refused of string | Lost of { reconnected : bool; never_left : int option }

let outcome kept ~at = function
  | Refused reason -> Some reason, kept.next_attempt_at
  | Lost { reconnected; _ } ->
    match Laws.failed reconnected kept.signal with
    | Laws.Gives_up -> Some out_of_attempts, kept.next_attempt_at
    | Laws.Again seconds -> kept.stopped, at +. Float.of_int seconds

let failed db id failure ~at =
  let definitive, never_left = match failure with
    | Refused _ -> true, None
    | Lost { never_left; _ } -> false, never_left in
  let* known = find (Database.reading db) id in
  match known with
  | Some kept when Laws.settles definitive kept.signal ->
    let stopped, next_attempt_at = outcome kept ~at failure in
    let signal =
      { kept.signal with sg_attempts = kept.signal.sg_attempts + 1;
                         sg_unsent = Laws.still_unsent never_left kept.signal } in
    save db { kept with stopped; next_attempt_at; signal }
  | Some _ | None -> Ok ()

type interruption = Preempted | Expired

(* Cancelling a preparation is a scheduling change, never a refusal.
   Preserve the count, the route and any evidence of a possible send.
   Even a row from an older sender with no such flag is uncertain. *)
let interrupt db (seen : kept) why =
  let* known = find (Database.reading db) seen.id in
  match known with
  | None -> Ok false
  | Some current ->
    let stop_as signal reason =
      let+ () = save db { current with stopped = Some reason; signal } in
      true in
    match Laws.interrupt seen.signal.sg_attempts current.signal, why with
    | No_interruption, _ -> Ok false
    | Await_receipt, Preempted -> stop_as current.signal preparation_unconfirmed
    | Never_sent, Preempted -> stop_as current.signal "preparation_preempted"
    | (Never_sent | Await_receipt), Expired ->
      (* The ledger counts a deadline miss. Keep that distinct from
         the bit recording whether an attempt may have left the station. *)
      let signal = { current.signal with sg_attempts = current.signal.sg_attempts + 1 } in
      stop_as signal preparation_expired

let while_waiting db id ~otherwise act =
  let* known = find (Database.reading db) id in
  match known with
  | Some kept when Laws.waits kept.signal -> act kept
  | Some _ | None -> Ok otherwise

let hold db id ~expired ~outputs ~returns ~at =
  while_waiting db id ~otherwise:false (fun kept ->
      let* on_air = Mode.on_air (Database.reading db) in
      let* moved = if expired || not on_air then Ok None else move_to_the_cue db kept ~outputs ~returns ~at in
      match moved with
      | Some posted -> Ok posted.wakes
      | None ->
        let stopped = if expired then Some superseded else None in
        let* () = save db { kept with stopped; next_attempt_at = at +. look_again } in
        Ok false)

let put_off db id ~until =
  while_waiting db id ~otherwise:() (fun kept -> save db { kept with next_attempt_at = until })

let sooner db there ~now = Masc_result_list.iter (fun kept -> save db { kept with next_attempt_at = now }) there

let outputs_changed db ~outputs ~now =
  let* there =
    found (Database.reading db) ("kind = ? AND next_attempt_at > ? AND " ^ waiting)
      [ Db.text (kind_to_string Laws.Panel_ask); Db.real now ] in
  sooner db (List.filter (fun kept -> wires outputs kept Laws.wakes) there) ~now

let masc_is_back db ~now =
  let* there =
    found (Database.reading db) ("next_attempt_at > ?1 AND created_at <= ?1 AND " ^ waiting) [ Db.real now ] in
  sooner db (List.filter (fun kept -> Laws.retries_now kept.signal) there) ~now

(* -- Ends. -- *)

let presenter_speaks db ~channel ~host ~at =
  let* (_ : int) = Standby.call_off db ~channel ~primary:host ~reason:primary_returned ~at () in
  let* there =
    found (Database.reading db) ("json_extract(payload_json, '$.channel') = ? AND " ^ waiting)
      [ Db.text channel ] in
  let theirs kept =
    let name = if kept.signal.sg_call.cl_kind = Laws.Standby_offer then "primary_host" else "host" in
    Option.equal String.equal (text_in kept.payload name) (Some host) in
  stop db primary_returned
    (List.filter (fun kept -> Laws.answered_by_speaking kept.signal.sg_call && theirs kept) there)

let withdraw db kind ~ask ~reason =
  let* there =
    found (Database.reading db) ("kind = ? AND json_extract(payload_json, '$.ask_id') = ? AND " ^ waiting)
      [ Db.text (kind_to_string kind); Db.text ask ] in
  stop db reason there

let call_back db ~coalesce ~at =
  Result.map ignore
    (Database.change db ("UPDATE signals SET delivered_at = ?, receipt_id = ? WHERE coalesce_key = ? AND " ^ waiting)
       [ Db.real at; Db.text superseded; Db.text coalesce ])

let withdraw_talk db ~channel ~reason =
  let* there =
    found (Database.reading db) ("kind IN (?, ?) AND json_extract(payload_json, '$.channel') = ? AND " ^ waiting)
      [ Db.text (kind_to_string Laws.Panel_ask); Db.text (kind_to_string Laws.Panel_reply); Db.text channel ] in
  stop db reason there

(* -- Questions. -- *)

let how_many_wait db =
  let* counted =
    Database.rows db ("SELECT count(*) FROM signals WHERE " ^ waiting) [] (fun row -> Db.number_at row 0) in
  Db.only counted

let urgent db ~line ~now =
  let* there =
    found db (Printf.sprintf "return_binding = ? AND next_attempt_at <= ? AND %s %s" waiting in_order)
      [ Db.text line; Db.real now ] in
  Ok (List.filter (fun kept -> Laws.urgent kept.signal.sg_call.cl_kind) there)

let last_delivered db ~binding ~coalesce =
  Signal.last_delivery db ~binding ~coalesce ~require_receipt:false

let cued db id ~outputs ~until =
  let* known = find db id in
  match known with
  | None -> Ok false
  | Some kept ->
    let in_time = kept.next_attempt_at < until && List.exists (String.equal (line kept)) outputs in
    Ok (Laws.cued in_time kept.signal)

let still_asked =
  "CASE kind WHEN ? THEN EXISTS (SELECT 1 FROM panel_asks a \
   WHERE a.id = json_extract(signals.payload_json, '$.ask_id') AND a.state = 'open') \
   WHEN ? THEN EXISTS (SELECT 1 FROM panel_asks a \
   WHERE a.id = json_extract(signals.payload_json, '$.ask_id') AND a.state IN ('answered', 'declined')) \
   ELSE 1 END"

let watching db ids =
  let* ids = Column.texts ids in
  let kind value = Db.text (kind_to_string value) in
  let* there =
    rows_with db still_asked "id IN (SELECT value FROM json_each(?)) ORDER BY rowid"
      [ kind Laws.Panel_ask; kind Laws.Panel_reply; ids ] in
  Ok (List.filter_map
        (fun ((kept : kept), holds) ->
           match Laws.watched holds kept.signal with
           | Laws.Forgotten -> None
           | (Laws.Unconfirmed | Laws.Paused) as watch -> Some (kept, watch))
        there)

let watched db ids =
  let+ entries = watching db ids in
  List.map (fun ((kept : kept), status) -> kept.id, status) entries
