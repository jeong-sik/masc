open Result.Syntax

type t = Goal_measurement_snapshot.t = {
  id : string;
  goal_id : string;
  criterion_revision : string;
  observed_value : string;
  evidence : string;
  actor : string;
  recorded_at : string;
}

type observation = (t option, string) result

type receipt = {
  measurement : t;
  changed_content : bool;
  goal_at_recording : Goal_store.goal;
}

type error =
  | Invalid_request of string
  | Conflict of string
  | Store_error of string

type work_notice = Preparing of Patchbay_causes.Measurement.t | Committed of Patchbay_causes.Measurement.t
let work_observer : (work_notice -> unit) Atomic.t = Atomic.make ignore
let set_work_observer f = Atomic.set work_observer f

let turn_capture : (keeper:string -> Goal_event_row.writing_turn option) Atomic.t =
  Atomic.make (fun ~keeper:_ -> None)
let set_turn_capture capture = Atomic.set turn_capture capture
let capture_writing_turn = function
  | Goal_event_row.Keeper id -> (Atomic.get turn_capture) ~keeper:id
  | Person _ | Service _ -> None

let error_to_string = function
  | Invalid_request detail | Conflict detail | Store_error detail -> detail

module Snapshot = Goal_measurement_snapshot
let fields = Snapshot.fields
let text = Snapshot.text
let decode = Snapshot.decode
let to_yojson = Snapshot.to_yojson

let receipt_fields receipt =
  [ "measurement_status", `String "reported_only"
  ; "measurement", to_yojson receipt.measurement
  ; "goal_at_recording", Goal_store.goal_to_yojson receipt.goal_at_recording
  ; "completion_effect", `String "unchanged"
  ]

let filename = Snapshot.filename
let path = Snapshot.path

let load config =
  match Goal_store.load_source config with
  | Unavailable why -> Error (Goal_store.unavailable_to_string why)
  | Uninitialized -> Snapshot.load config
  | Available state when not (Snapshot.has_pending state) -> Snapshot.load config
  | Available _ ->
      (* A concurrent drain can write the snapshot and clear the outbox between
         two reads. Sample both under the writer's lock while a measurement is
         pending. Once acknowledged, the snapshot alone is current. *)
      match Workspace_utils.with_file_lock_r config (Goal_store.goals_path config) (fun () ->
        let* rows = Snapshot.load config in
        match Goal_store.load_source config with
        | Uninitialized -> Ok rows
        | Unavailable why -> Error (Goal_store.unavailable_to_string why)
        | Available state -> Snapshot.with_pending state rows) with
      | Ok result -> result
      | Error error -> Error (Masc_domain.masc_error_to_string error)

let latest rows (goal : Goal_store.goal) =
  List.find_opt
    (fun row ->
       String.equal row.goal_id goal.id
       && String.equal row.criterion_revision goal.criterion_revision)
    rows

let latest_for_goal records (goal : Goal_store.goal) : observation =
  Result.map (fun rows -> latest rows goal) records

let observation_to_yojson (observation : observation) =
  match observation with
  | Error reason ->
      `Assoc [ "state", `String "unavailable"; "reason", `String reason ]
  | Ok measurement ->
      (match measurement with
       | None -> `Assoc [ "state", `String "not_recorded" ]
       | Some row ->
           `Assoc [ "state", `String "reported"
                  ; "record", to_yojson row ])

let observation_of_yojson json : (observation, string) result =
  let label = "goal_measurement observation" in
  let* observation = match Json_util.assoc_member_opt "state" json with
  | Some (`String "not_recorded") ->
      let* _ = fields label [ "state" ] json in
      Ok (Ok None)
  | Some (`String "reported") ->
      let* json = fields label [ "state"; "record" ] json in
      (match Json_util.assoc_member_opt "record" json with
       | Some record ->
           let* row = decode record in
           Ok (Ok (Some row))
       | None -> Error (label ^ ": missing record"))
  | Some (`String "unavailable") ->
      let* json = fields label [ "state"; "reason" ] json in
      (match Json_util.assoc_member_opt "reason" json with
       | Some (`String reason) -> Ok (Error reason)
       | Some _ | None -> Error (label ^ ": reason must be a string"))
  | Some _ | None -> Error (label ^ ": unknown state") in
  (* A stored row decodes with its evidence trimmed, so only the round trip
     shows that these were the exact bytes the observation writes. *)
  if Yojson.Safe.equal (observation_to_yojson observation) json then Ok observation
  else Error (label ^ ": not the exact projection of its observation")

let projection records goal =
  observation_to_yojson (latest_for_goal records goal)

let remove_goal config ~goal_id =
  Workspace_utils.with_file_lock config (Goal_store.goals_path config) (fun () ->
    let* () = Snapshot.remove_goal config ~goal_id in
    Goal_store.projection_source_changed config;
    Ok ())

let content_revision (item : t) =
  Goal_event_row.measurement_content_revision ~goal_id:item.goal_id ~criterion_revision:item.criterion_revision
    ~observed_value:item.observed_value ~evidence:item.evidence

let record ?observe_commit config ~goal_id ~criterion_revision ~observed_value ~evidence ~actor =
  let blank value = String.trim value = "" in
  let actor_name = Goal_event_row.caller_id actor in
  if blank goal_id || blank criterion_revision || blank observed_value
     || blank evidence || blank actor_name
  then Error (Invalid_request "goal_measurement: all fields are required")
  else
    match Snapshot.evidence_reference evidence with
    | Error detail -> Error (Invalid_request detail)
    | Ok evidence ->
    (* The Goal phase is not consulted. An observation never moves the phase,
       so recording one on a Completed or Dropped Goal changes no lifecycle
       truth: it says the metric was seen again after the Goal closed, and a
       Reopen (Completed/Dropped -> Executing, same criterion revision) shows
       that latest value instead of an older one.

       The complete event is committed before either the snapshot or the
       ledger is written. Both views can then be recovered using the same row. *)
    let writing_turn = capture_writing_turn actor in
    let prepared = ref None in
    let effects _goal = function
      | Ok ((item : t), changed_content) ->
          let work = Option.map (fun origin ->
            { Goal_event_row.origin; revision = content_revision item; changed_content }) writing_turn in
          Option.iter (fun (w : Goal_event_row.measurement_work) ->
            if w.changed_content then begin
              let witness : Patchbay_causes.Measurement.t = {
                measurement_id=item.id;goal_id=item.goal_id; keeper=w.origin.keeper;
                turn=w.origin.turn; revision=w.revision; prior_roots=w.origin.prior_roots } in
              prepared := Some witness;
              (Atomic.get work_observer) (Preparing witness)
            end) work;
          [ Goal_event_row.Measured
              { measurement_id = item.id
              ; criterion_revision = item.criterion_revision
              ; observed_value = item.observed_value
              ; evidence = item.evidence
              ; by = actor
              ; recorded_at = item.recorded_at
              ; work
              } ]
      | Error (_ : error) -> []
    in
    let on_primary_commit goal_at_recording = function
      | Ok (measurement, changed_content) ->
          Option.iter (fun w -> (Atomic.get work_observer) (Committed w)) !prepared;
          Option.iter (fun notify -> notify { measurement; changed_content; goal_at_recording }) observe_commit
      | Error (_ : error) -> () in
    match
      Goal_store.transact_goal_with_input_state ~effects ~on_primary_commit config ~goal_id (fun state goal ->
        if not (String.equal goal.criterion_revision criterion_revision) then
          Ok (goal, Error (Conflict "goal_measurement: success criterion changed"))
        else
          let previous = Result.bind (Snapshot.load config) (Snapshot.with_pending state) in
          match previous with
          | Error detail -> Ok (goal, Error (Store_error detail))
          | Ok previous ->
              let item = { id = Random_id.hex ~bytes:16; goal_id; criterion_revision;
                observed_value; evidence; actor = actor_name; recorded_at = Masc_domain.now_iso () } in
              let changed_content = match latest previous goal with
                | None -> true
                | Some row -> not (String.equal (content_revision row) (content_revision item)) in
              Ok (goal, Ok (item, changed_content)))
    with
    | Ok (goal_at_recording, Ok (measurement, changed_content)) ->
        (* The recording call moves the row to the ledger; the maintenance
           pass retries a move that failed. *)
        (match Goal_store.flush_pending_events config with
         | Ok () -> ()
         | Error detail ->
             Log.Misc.warn "goal_measurement: measured row retained for retry goal_id=%s detail=%s"
               goal_id detail);
        Ok { measurement; changed_content; goal_at_recording }
    | Ok (_, Error error) -> Error error
    | Error (Goal_store.Goal_not_found _) ->
        Error (Invalid_request "goal_measurement: Goal not found")
    | Error ((Goal_store.Store_unavailable _ | Goal_store.Goal_identity_ambiguous _
             | Goal_store.Rejected _ | Goal_store.Persist_failed _) as error) ->
        Error (Store_error (Goal_store.write_error_to_string error))

let record_json ?observe_commit config ~actor json =
  let decode =
    let* json =
    fields "goal_measurement.request"
      [ "goal_id"; "criterion_revision"; "observed_value"; "evidence" ] json
    in
    let* goal_id = text json "goal_id" in
    let* criterion_revision = text json "criterion_revision" in
    let* observed_value = text json "observed_value" in
    let* evidence = text json "evidence" in
    Ok (goal_id, criterion_revision, observed_value, evidence)
  in
  match decode with
  | Error detail -> Error (Invalid_request detail)
  | Ok (goal_id, criterion_revision, observed_value, evidence) ->
      record ?observe_commit config ~goal_id ~criterion_revision ~observed_value ~evidence ~actor


let resolve_work config (witnesses : Patchbay_causes.Measurement.t list) =
  if witnesses = [] then [],None else
  let remaining = Hashtbl.create (List.length witnesses) in
  List.iter (fun (w : Patchbay_causes.Measurement.t) -> Hashtbl.replace remaining w.measurement_id w) witnesses;
  let confirmed = ref [] in
  let consider event_id goal_id payload =
    match Hashtbl.find_opt remaining event_id with
    | None -> Ok ()
    | Some (w : Patchbay_causes.Measurement.t) ->
      let* work = Goal_event_row.measurement_work_of_payload payload in
      (match work with
       | Some work when String.equal goal_id w.goal_id && String.equal work.origin.keeper w.keeper
                        && Ids.Turn_ref.equal work.origin.turn w.turn && String.equal work.revision w.revision
                        && work.origin.prior_roots=w.prior_roots && work.changed_content
                        && Json_util.assoc_member_opt "measurement_id" payload=Some (`String event_id) ->
         Hashtbl.remove remaining event_id; confirmed := w :: !confirmed; Ok ()
       | Some _ | None -> Error ("conflicting Goal work receipt " ^ event_id)) in
  let observe (row : Goal_store.pending_event) = match row.kind with
    | Measured -> consider row.event_id row.goal_id row.payload
    | Created | Updated | Phase | Edited | Proof_reopened | Criterion_reviewed -> Ok () in
  (* A row leaves pending only after its immutable ledger append. Serializing
     the primary snapshot with the writer orders concurrent tool admission;
     the potentially longer ledger scan happens after that lock is released. *)
  let read_pending () = match Goal_store.load_source config with
    | Available state -> Ok state.Goal_store.pending_events
    | Uninitialized -> Ok []
    | Unavailable why -> Error (Goal_store.unavailable_to_string why) in
  let check_all () =
    let* pending = match Workspace_utils.with_file_lock_r config (Goal_store.goals_path config) read_pending with
      | Ok result -> result | Error error -> Error (Masc_domain.masc_error_to_string error) in
    let* () = List.fold_left (fun result row -> let* () = result in observe row) (Ok ()) pending in
    if Hashtbl.length remaining=0 then Ok () else
    let path = Goal_store.goal_events_path config in
    try In_channel.with_open_bin path (fun input ->
      let rec read () =
        if Hashtbl.length remaining=0 then Ok () else match input_line input with
        | line when String.trim line = "" -> read ()
        | line ->
          let* json = try Ok (Yojson.Safe.from_string line) with Yojson.Json_error msg -> Error msg in
          let* event = Goal_document.pending_event_of_yojson json
              |> Result.map_error (fun (r:Goal_document.schema_rejection) -> r.detail) in
          let* () = observe event in
          read ()
        | exception End_of_file -> Ok () in
      read ())
    with Sys_error detail -> Error detail in
  let result = check_all () in
  !confirmed, (match result with Ok () -> None | Error detail -> Some detail)
