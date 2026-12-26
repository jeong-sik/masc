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

type work_notice = Preparing of Patchbay_causes.Measurement.t | Committed of Patchbay_causes.Measurement.t | Uncommitted of Patchbay_causes.Measurement.t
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

(* A complete matching receipt proves a measurement. Exclusions from the
   primary, a rival transaction or a later measurement remain provisional
   until the ledger has been checked for that exact occurrence. *)
type work_proof =
  | Proven of Patchbay_causes.Measurement.resolution
  | Unreadable_interval of string
  | Conflict_in_history of string

let resolve_work config (witnesses : Patchbay_causes.Measurement.t list) =
  let module M = Patchbay_causes.Measurement in
  if witnesses = [] then [],None else
  let by_revision = Hashtbl.create (List.length witnesses) in
  let by_id = Hashtbl.create (List.length witnesses) in
  List.iter (fun (w : M.t) ->
    Hashtbl.replace by_id w.measurement_id w;
    Hashtbl.add by_revision w.store_revision w) witnesses;
  let add answers (w : M.t) proof =
    let next = match List.assoc_opt w answers,proof with
      | None,_ -> proof
      | Some (Conflict_in_history _ as prior),_ -> prior
      | Some _,Conflict_in_history _ -> proof
      | Some (Proven prior),Proven current when prior <> current ->
          Conflict_in_history ("contradictory Goal measurement history " ^ w.measurement_id)
      | Some (Proven _),Proven _ -> proof
      | Some (Proven Recorded),Unreadable_interval _
      | Some (Unreadable_interval _),Proven Recorded -> Proven Recorded
      | Some (Unreadable_interval _),Unreadable_interval _ -> proof
      | Some (Unreadable_interval why),Proven Aborted
      | Some (Proven Aborted),Unreadable_interval why -> Conflict_in_history why in
    (w,next) :: List.remove_assoc w answers in
  let interval ~after ~through =
    List.filter (fun (w:M.t) -> after < w.store_revision && w.store_revision <= through) witnesses in
  let mark answers candidates proof =
    List.fold_left (fun acc w -> add acc w proof) answers candidates in
  let observe ~current_revision answers (row : Goal_store.pending_event) =
    let answers = match Hashtbl.find_opt by_id row.event_id with
      | Some (w:M.t) when row.store_revision <> w.store_revision ->
          add answers w (Conflict_in_history ("Goal measurement revision conflicts: " ^ row.event_id))
      | Some _ | None -> answers in
    let direct = Hashtbl.find_all by_revision row.store_revision in
    (* This inexpensive check selects potentially relevant rows. Only the
       validated commit below can actually certify a gap. *)
    let preceding =
      if row.kind <> Measured || row.store_revision > current_revision then [] else
      match Json_util.assoc_member_opt "previous_measurement_bound" row.payload with
      | Some (`Int after) -> interval ~after ~through:(row.store_revision - 1)
      | Some _ | None -> [] in
    if direct = [] && preceding = [] then answers
    else if row.store_revision > current_revision then
      mark answers direct (Conflict_in_history ("Goal receipt ahead of the primary: " ^ row.event_id))
    else match Goal_event_row.commit_evidence row with
    | Error reason ->
        let answers = mark answers direct (Conflict_in_history reason) in
        mark answers preceding (Unreadable_interval reason)
    | Ok evidence ->
        let answers = match evidence with
          | Measurement_write {previous_bound=Some _;_} -> mark answers preceding (Proven M.Aborted)
          | Measurement_write {previous_bound=None;_} | Other_goal_write | Supporting_row -> answers in
        List.fold_left (fun acc (w:M.t) ->
          match evidence,String.equal row.event_id w.measurement_id with
          | Supporting_row,false -> acc
          | (Other_goal_write | Measurement_write _),false -> add acc w (Proven M.Aborted)
          | Measurement_write {work=Some work;_},true
            when String.equal row.goal_id w.goal_id && String.equal work.origin.keeper w.keeper
                 && Ids.Turn_ref.equal work.origin.turn w.turn && String.equal work.revision w.revision
                 && work.origin.prior_roots=w.prior_roots && work.changed_content -> add acc w (Proven M.Recorded)
          | (Measurement_write _ | Other_goal_write | Supporting_row),true ->
              add acc w (Conflict_in_history ("conflicting Goal work receipt " ^ row.event_id))) answers direct in
  let primary () = match Goal_store.load_source config with
    | Available state -> Ok (state.version,state.pending_events,state.measurement_revision_bound)
    | Uninitialized -> Error "original Goal primary is missing"
    | Unavailable why -> Error (Goal_store.unavailable_to_string why) in
  match Workspace_utils.with_file_lock_r config (Goal_store.goals_path config) primary with
  | Error issue -> [],Some (Masc_domain.masc_error_to_string issue)
  | Ok (Error reason) -> [],Some reason
  | Ok (Ok (current_revision,pending,bound)) ->
    let certified = match bound with
      | Some after -> mark [] (interval ~after ~through:current_revision) (Proven M.Aborted)
      | None -> [] in
    let observe = observe ~current_revision in
    let primary = List.fold_left observe certified pending in
    let finish answers ~can_abort issue =
      List.fold_left (fun (results,issue) (w:M.t) ->
        match List.assoc_opt w answers with
        | Some (Proven Recorded) -> (w,M.Recorded) :: results,issue
        | Some (Conflict_in_history why | Unreadable_interval why) -> results,Some why
        | Some (Proven Aborted) when can_abort w -> (w,M.Aborted) :: results,issue
        | None when current_revision=w.store_revision - 1 && can_abort w -> (w,M.Aborted) :: results,issue
        | None when current_revision >= w.store_revision && Option.is_none issue ->
            results,Some ("missing Goal commit evidence for " ^ w.measurement_id)
        | Some (Proven Aborted) | None -> results,issue) ([],issue) witnesses in
    let fold ((answers,issue,has_rows) as state) line =
      if String.trim line = "" then state else
      let decoded =
        let* json = try Ok (Yojson.Safe.from_string line) with Yojson.Json_error msg -> Error msg in
        Goal_document.pending_event_of_yojson json
        |> Result.map_error (fun (r : Goal_document.schema_rejection) -> r.detail) in
      match decoded with
      | Ok row -> observe answers row,issue,true
      | Error reason -> answers,Some reason,has_rows in
    let path = Goal_store.goal_events_path config in
    let outcome = Fs_compat.fold_private_jsonl_locked_result path ~init:(primary,None,false) ~f:fold in
    let reply = function
      | Fs_compat.Private_jsonl_fold.Missing ->
          (* The very first Goal may itself still be in the outbox. Only the
             pre-write primary with its intact predecessor can exclude this
             attempt without a ledger. *)
          let awaiting_predecessor (w : M.t) =
            current_revision=w.store_revision - 1 &&
            List.exists (fun (row : Goal_store.pending_event) ->
              row.store_revision=current_revision && String.equal row.goal_id w.goal_id
              && (match Goal_event_row.commit_evidence row with
                  | Ok (Other_goal_write | Measurement_write _) -> true
                  | Ok Supporting_row | Error _ -> false)) pending in
          finish primary ~can_abort:awaiting_predecessor (Some "Goal ledger is missing")
      | Present {value=(answers,issue,has_rows);rows_end;end_offset} ->
          let issue =
            if rows_end <> end_offset then Some "Goal ledger ends in an uncommitted partial line"
            else if not has_rows then Some "Goal ledger has no complete receipts"
            else issue in
          finish answers ~can_abort:(fun _ -> Option.is_none issue) issue in
    match outcome with
    | Private_file_succeeded value -> reply value
    | Private_file_succeeded_with_cleanup_failure {value;cleanup_failure} ->
        let answers,_ = reply value in answers,Some (Fs_compat.private_jsonl_operation_failure_to_string cleanup_failure)
    | Private_file_failed (Read_error error)
    | Private_file_failed_with_cleanup_failure {error=Read_error error;_} ->
        finish primary ~can_abort:(fun _ -> false) (Some (Fs_compat.Private_jsonl_rows.error_to_string error))
    | Private_file_failed Snapshot_changed | Private_file_failed_with_cleanup_failure {error=Snapshot_changed;_} ->
        finish primary ~can_abort:(fun _ -> false) (Some "Goal ledger changed during recovery")

let record ?observe_commit config ~goal_id ~criterion_revision ~observed_value ~evidence ~actor =
  (* The words as goals.json keeps them, so that the checks, the content
     revision and the comparison with the previous reading are about the row
     that is kept. *)
  let observed_value = Safe_ops.sanitize_text_utf8 observed_value in
  let evidence = Safe_ops.sanitize_text_utf8 evidence in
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
      | Ok ((item : t), changed_content, store_revision) ->
          let work = Option.map (fun origin ->
            { Goal_event_row.origin; revision = content_revision item; changed_content }) writing_turn in
          Option.iter (fun (w : Goal_event_row.measurement_work) ->
            if w.changed_content then begin
              let witness : Patchbay_causes.Measurement.t = {
                measurement_id=item.id;goal_id=item.goal_id; keeper=w.origin.keeper;
                turn=w.origin.turn; revision=w.revision; prior_roots=w.origin.prior_roots; store_revision } in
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
      | Ok (measurement, changed_content, _) ->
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
              Ok (goal, Ok (item, changed_content, state.version + 1)))
    with
    | Ok (goal_at_recording, Ok (measurement, changed_content, _)) ->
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
        Option.iter (fun w ->
            let decisions,_ = resolve_work config [w] in
            List.iter (fun (w, decision) ->
              (Atomic.get work_observer) (match decision with
                | Patchbay_causes.Measurement.Recorded -> Committed w
                | Aborted -> Uncommitted w)) decisions) !prepared;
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
