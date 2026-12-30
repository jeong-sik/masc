open Result.Syntax

type t = Goal_measurement_snapshot.t = {
  id : string;
  goal_id : string;
  criterion_revision : string;
  observed_value : Goal_reading.t;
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

let error_to_string = function
  | Invalid_request detail | Conflict detail | Store_error detail -> detail

module Snapshot = Goal_measurement_snapshot
let fields = Snapshot.fields
let text = Snapshot.text
let decode = Snapshot.decode
let to_yojson = Snapshot.to_yojson

let comparison_fields measurement =
  let state name fields = [ "comparison", `Assoc (("state", `String name) :: fields) ] in
  match Goal_reading.comparison measurement.observed_value with
  | Unstructured -> []
  | First_window -> state "first_window" []
  | Different_source -> state "different_source" []
  | Different_scope -> state "different_scope" []
  | Different_duration -> state "different_duration" []
  | Not_adjacent -> state "not_adjacent" []
  | Missing_value -> state "missing_value" []
  | Comparable { previous = before; current } ->
      let change = if current > before then "increased" else if current < before then "decreased" else "unchanged" in
      state "comparable" [ "change", `String change ]

let receipt_fields receipt =
  [ "measurement_status", `String "reported_only"
  ; "measurement", to_yojson receipt.measurement
  ; "goal_at_recording", Goal_store.goal_to_yojson receipt.goal_at_recording
  ; "completion_effect", `String "unchanged"
  ] @ comparison_fields receipt.measurement

let filename = Snapshot.filename
let path = Snapshot.path

let load config =
  (* Read without the Goal lock: a job of the shared pool asks for this, and the
     holder of that lock may need the pool to go on. The Goal store is read
     first and the snapshot after it. A drain writes a measurement into the
     snapshot before it takes it out of the outbox, so one that this state no
     longer holds is in the snapshot read next. A Goal measured again between
     the two reads may show as it stood before, until the next read. *)
  Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
    match Goal_store.load_source config with
    | Unavailable why -> Error (Goal_store.unavailable_to_string why)
    | Available state when Snapshot.has_pending state ->
        let* rows = Snapshot.load config in
        Snapshot.with_pending state rows
    | Available _ | Uninitialized -> Snapshot.load config)

let latest rows (goal : Goal_store.goal) =
  List.find_opt
    (fun row ->
       String.equal row.goal_id goal.id
       && String.equal row.criterion_revision goal.criterion_revision)
    rows

let latest_for_goal records (goal : Goal_store.goal) : observation =
  let* rows = records in
  match latest rows goal with
  | None -> Ok None
  | Some row ->
      let+ () = Goal_reading.check ~recorded_at:row.recorded_at goal.measure row.observed_value in
      Some row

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

let record_reading ?observe_commit config ~goal_id ~criterion_revision ~observed_value ~evidence ~actor =
  let evidence = Safe_ops.sanitize_text_utf8 evidence in
  let blank value = String.trim value = "" in
  let actor_name = Goal_event_row.caller_id actor in
  if blank goal_id || blank criterion_revision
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
    let effects _goal = function
      | Ok ((item : t), _) ->
          [ Goal_event_row.Measured
              { measurement_id = item.id
              ; criterion_revision = item.criterion_revision
              ; observed_value = item.observed_value
              ; evidence = item.evidence
              ; by = actor
              ; recorded_at = item.recorded_at
              } ]
      | Error (_ : error) -> []
    in
    let on_primary_commit goal_at_recording = function
      | Ok (measurement, changed_content) ->
          Option.iter (fun notify -> notify { measurement; changed_content; goal_at_recording }) observe_commit
      | Error (_ : error) -> () in
    match
      Goal_store.transact_goal_with_input_state ~effects ~on_primary_commit config ~goal_id (fun state goal ->
        let recorded_at = Masc_domain.now_iso () in
        if not (String.equal goal.criterion_revision criterion_revision) then
          Ok (goal, Error (Conflict "goal_measurement: success criterion changed"))
        else match Goal_reading.check ~recorded_at goal.measure observed_value with
        | Error why -> Ok (goal, Error (Conflict why))
        | Ok () ->
          let rows = Result.bind (Snapshot.load config) (Snapshot.with_pending state) in
          match latest_for_goal rows goal with
          | Error detail -> Ok (goal, Error (Store_error detail))
          | Ok previous ->
              let observed_value = Goal_reading.with_previous
                ~previous:(Option.map (fun (row : t) -> row.id, row.evidence, row.observed_value) previous)
                observed_value in
              let item = { id = Random_id.hex ~bytes:16; goal_id; criterion_revision;
                observed_value; evidence; actor = actor_name; recorded_at } in
              let changed_content = match previous with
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

let record ?observe_commit config ~goal_id ~criterion_revision ~observed_value ~evidence ~actor =
  let* observed_value = Result.map_error (fun detail -> Invalid_request detail)
      (Goal_reading.text observed_value) in
  record_reading ?observe_commit config ~goal_id ~criterion_revision ~observed_value ~evidence ~actor

let record_json ?observe_commit config ~actor json =
  let decode =
    let* _ = Json_decode_fields.object_fields ~context:"goal_measurement.request"
      ~required:["goal_id"; "criterion_revision"; "evidence"]
      ~optional:["observed_value"; "window"] json
    in
    let* goal_id = text json "goal_id" in
    let* criterion_revision = text json "criterion_revision" in
    let* observed_value = Goal_reading.of_fields json in
    let* evidence = text json "evidence" in
    Ok (goal_id, criterion_revision, observed_value, evidence)
  in
  match decode with
  | Error detail -> Error (Invalid_request detail)
  | Ok (goal_id, criterion_revision, observed_value, evidence) ->
      record_reading ?observe_commit config ~goal_id ~criterion_revision ~observed_value ~evidence ~actor
