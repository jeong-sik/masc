(* Every payload goal_events.jsonl holds is spelled here, from typed values.
   Goal_store fills what the commit knows (the phases, the criterion revision,
   the store version) and queues the result in the goals.json outbox. *)

type writing_turn = {
  keeper : string;
  turn : Ids.Turn_ref.t;
  prior_roots : Patchbay_causes.causal_root list;
}
type measurement_work = {
  origin : writing_turn;
  revision : string;
  changed_content : bool;
}

type caller =
  | Person of string
  | Keeper of string
  | Service of string

let measurement_content_revision ~goal_id ~criterion_revision ~observed_value ~evidence =
  let content = `List (List.map (fun s -> `String s)
      [goal_id; criterion_revision; observed_value; evidence]) in
  Agent_core_sha256.(digest_string (Yojson.Safe.to_string content) |> to_hex)

let caller_id = function Person id | Keeper id | Service id -> id

(* Who acted, as a row records it. *)
type actor =
  | Caller of caller
  | Verification_run of string
  | Criterion_review of string

type proof_outcome =
  | Proven
  | Refuted of { reason : string }

type cause =
  | Public_action of { action : Goal_phase.Public_action.t; by : caller }
  | Criterion_edit of { by : caller }
  | Proof_recorded of
      { verification_run_id : string
      ; request_id : string
      ; criterion : Goal_document.criterion
      ; evidence : string
      ; recorded_at : string
      ; outcome : proof_outcome
      }
  | Completion_confirmed of
      { operator_id : string
      ; request_id : string
      ; verification_run_id : string
      }

type criterion_verdict =
  | Viable of { reason : string }
  | Needs_revision of { reason : string }
  | Deferred
  | Superseded

type t =
  | Phase_changed of cause
  | Proof_reopened of { by : caller; previous_completion : Yojson.Safe.t }
  | Criterion_reviewed of
      { request_id : string
      ; criterion_revision : string
      ; verdict : criterion_verdict
      }
  | Measured of
      { measurement_id : string
      ; criterion_revision : string
      ; observed_value : string
      ; evidence : string
      ; by : caller
      ; recorded_at : string
      ; work : measurement_work option
      }

let actor = function
  | Public_action { by; _ } | Criterion_edit { by } -> Caller by
  | Proof_recorded { verification_run_id; _ } -> Verification_run verification_run_id
  | Completion_confirmed { operator_id; _ } -> Caller (Person operator_id)

type actor_kind =
  | Person_actor
  | Keeper_actor
  | Service_actor
  | Verification_run_actor
  | Criterion_review_actor

let actor_kind_to_string = function
  | Person_actor -> "person"
  | Keeper_actor -> "keeper"
  | Service_actor -> "service"
  | Verification_run_actor -> "verification_run"
  | Criterion_review_actor -> "criterion_review"

let actor_kind_of_string = function
  | "person" -> Some Person_actor
  | "keeper" -> Some Keeper_actor
  | "service" -> Some Service_actor
  | "verification_run" -> Some Verification_run_actor
  | "criterion_review" -> Some Criterion_review_actor
  | _ -> None

let actor_to_yojson actor =
  let kind, id =
    match actor with
    | Caller (Person name) -> Person_actor, name
    | Caller (Keeper name) -> Keeper_actor, name
    | Caller (Service name) -> Service_actor, name
    | Verification_run id -> Verification_run_actor, id
    | Criterion_review request_id -> Criterion_review_actor, request_id
  in
  `Assoc [ "kind", `String (actor_kind_to_string kind); "id", `String id ]

let criterion_edit_cause = "criterion_edit"

let cause_to_string = function
  | Public_action { action; _ } -> Goal_phase.Public_action.to_string action
  | Criterion_edit _ -> criterion_edit_cause
  | Proof_recorded { outcome = Proven; _ } ->
      Goal_phase.action_to_string Goal_phase.Record_proof_proven
  | Proof_recorded { outcome = Refuted _; _ } ->
      Goal_phase.action_to_string Goal_phase.Record_proof_refuted
  | Completion_confirmed _ -> Goal_phase.action_to_string Goal_phase.Confirm_completion

(* What a cause adds after the five fields every phase row carries. *)
let cause_details = function
  | Public_action _ | Criterion_edit _ -> []
  | Proof_recorded { verification_run_id; request_id; criterion; evidence; recorded_at; outcome } ->
      [ "verification_run_id", `String verification_run_id
      ; "request_id", `String request_id
      ; "criterion", Goal_document.criterion_to_yojson criterion
      ; "evidence", `String evidence
      ; "recorded_at", `String recorded_at
      ]
      @ (match outcome with
         | Proven -> []
         | Refuted { reason } -> [ "reason", `String reason ])
  | Completion_confirmed { operator_id = _; request_id; verification_run_id } ->
      [ "request_id", `String request_id
      ; "verification_run_id", `String verification_run_id
      ]

let phase_payload ~(previous : Goal_document.goal) (goal : Goal_document.goal) cause =
  `Assoc
    ([ "phase", Goal_phase.to_yojson goal.phase
     ; "previous_phase", Goal_phase.to_yojson previous.phase
     ; "criterion_revision", `String goal.criterion_revision
     ; "actor", actor_to_yojson (actor cause)
     ; "cause", `String (cause_to_string cause)
     ]
     @ cause_details cause)

type review_outcome =
  | Review_viable
  | Review_needs_revision
  | Review_deferred
  | Review_superseded

let review_outcome_to_string = function
  | Review_viable -> "viable"
  | Review_needs_revision -> "needs_revision"
  | Review_deferred -> "deferred"
  | Review_superseded -> "superseded"

let review_outcome_of_string = function
  | "viable" -> Some Review_viable
  | "needs_revision" -> Some Review_needs_revision
  | "deferred" -> Some Review_deferred
  | "superseded" -> Some Review_superseded
  | _ -> None

let review_outcome = function
  | Viable _ -> Review_viable
  | Needs_revision _ -> Review_needs_revision
  | Deferred -> Review_deferred
  | Superseded -> Review_superseded

let verdict_fields verdict =
  ("verdict", `String (review_outcome_to_string (review_outcome verdict)))
  :: (match verdict with
      | Viable { reason } | Needs_revision { reason } -> [ "reason", `String reason ]
      | Deferred | Superseded -> [])

let phase_changed ~(previous : Goal_document.goal) (goal : Goal_document.goal) cause =
  if previous.phase = goal.phase then None
  else Some (Goal_document.Phase, phase_payload ~previous goal cause)

let measurement_work_to_yojson work =
  `Assoc ["keeper", `String work.origin.keeper; "turn", Ids.Turn_ref.to_yojson work.origin.turn;
          "prior_roots", Patchbay_causes.roots_to_yojson work.origin.prior_roots;
          "content_revision", `String work.revision; "changed_content", `Bool work.changed_content]

let encode ~previous_measurement_bound ~(previous : Goal_document.goal) (goal : Goal_document.goal) = function
  | Phase_changed cause ->
      (match phase_changed ~previous goal cause with
       | Some row -> Ok row
       | None ->
           Error
             (Printf.sprintf "goal %s: a phase row needs a phase move; %s kept it %s"
                goal.id (cause_to_string cause) (Goal_phase.to_string goal.phase)))
  | Proof_reopened { by; previous_completion } ->
      Ok
        ( Goal_document.Proof_reopened
        , `Assoc
            [ "phase", Goal_phase.to_yojson goal.phase
            ; "actor", actor_to_yojson (Caller by)
            ; "previous_completion", previous_completion
            ] )
  | Criterion_reviewed { request_id; criterion_revision; verdict } ->
      Ok
        ( Goal_document.Criterion_reviewed
        , `Assoc
            ([ "phase", Goal_phase.to_yojson goal.phase
             ; "criterion_revision", `String criterion_revision
             ; "request_id", `String request_id
             ; "actor", actor_to_yojson (Criterion_review request_id)
             ]
             @ verdict_fields verdict) )
  | Measured { measurement_id; criterion_revision; observed_value; evidence; by; recorded_at; work } ->
      Ok
        ( Goal_document.Measured
        , `Assoc
            ([ "measurement_id", `String measurement_id
            ; "previous_measurement_bound", `Int previous_measurement_bound
            ; "goal_id", `String goal.id
            ; "criterion_revision", `String criterion_revision
            ; "observed_value", `String observed_value
            ; "evidence", `String evidence
            ; "actor", actor_to_yojson (Caller by)
            ; "recorded_at", `String recorded_at
            ] @ Option.to_list (Option.map (fun w -> "turn_work", measurement_work_to_yojson w) work)) )

(* A snapshot row: the Goal as committed, who wrote it and the store version
   the write took. *)
let snapshot ~by ~store_version goal =
  `Assoc
    (("actor", actor_to_yojson (Caller by))
     :: ("store_version", `Int store_version)
     :: Goal_document.goal_fields goal)

let created ~by ~store_version goal = Goal_document.Created, snapshot ~by ~store_version goal

let updated ~by ~store_version goal = Goal_document.Updated, snapshot ~by ~store_version goal

let edited ~by ~(previous : Goal_document.goal) (goal : Goal_document.goal) =
  let change name before after = name, `Assoc [ "from", before; "to", after ] in
  let due_date =
    if previous.due_date = goal.due_date then []
    else
      [ change "due_date"
          (Json_util.string_opt_to_json previous.due_date)
          (Json_util.string_opt_to_json goal.due_date) ]
  in
  let priority =
    if previous.priority = goal.priority then []
    else [ change "priority" (`Int previous.priority) (`Int goal.priority) ]
  in
  match due_date @ priority with
  | [] -> None
  | changes ->
      Some (Goal_document.Edited, `Assoc (("actor", actor_to_yojson (Caller by)) :: changes))

(* {1 Reading the ledger back} *)

type recorded =
  | Created_recorded
  | Updated_recorded
  | Edited_recorded
  | Proof_reopened_recorded
  | Measured_recorded of { criterion_revision : string; observed_value : string; evidence : string }
  | Phase_recorded of
      { phase : Goal_phase.t
      ; criterion_revision : string
      ; actor_kind : actor_kind
      ; actor_id : string
      }
  | Criterion_reviewed_recorded of
      { phase : Goal_phase.t
      ; criterion_revision : string
      ; outcome : review_outcome
      }

type ledger_row = {
  event_id : string;
  goal_id : string;
  recorded : recorded;
  measurement_work : measurement_work option;
}

let is_text_value value = not (String.equal (String.trim value) "")

let text_field payload name =
  match Json_util.assoc_member_opt name payload with
  | Some (`String value) when is_text_value value -> Ok value
  | Some _ | None -> Error (name ^ " must be a non-blank string")

let phase_field payload =
  match Json_util.assoc_member_opt "phase" payload with
  | Some json -> Result.map_error (fun detail -> "phase: " ^ detail) (Goal_phase.of_yojson json)
  | None -> Error "phase is missing"

let actor_field payload =
  let open Result.Syntax in
  match Json_util.assoc_member_opt "actor" payload with
  | Some actor ->
      let* kind = text_field actor "kind" in
      let* id = text_field actor "id" in
      (match actor_kind_of_string kind with
       | Some kind -> Ok (kind, id)
       | None -> Error ("unknown actor kind " ^ kind))
  | None -> Error "actor is missing"

let caller_of_payload payload =
  let open Result.Syntax in
  let* kind, id = actor_field payload in
  match kind with
  | Person_actor -> Ok (Person id)
  | Keeper_actor -> Ok (Keeper id)
  | Service_actor -> Ok (Service id)
  | Verification_run_actor | Criterion_review_actor ->
      Error "a measured row must name the caller that recorded it"

let measurement_work_of_payload payload =
  let open Result.Syntax in
  let members = match payload with
    | `Assoc members -> List.filter_map (fun (key, value) -> if String.equal key "turn_work" then Some value else None) members
    | _ -> [] in
  match members with
  | [] -> Ok None
  | [`Assoc fields] ->
    (match List.sort (fun (a, _) (b, _) -> String.compare a b) fields with
     | ["changed_content", `Bool changed_content; "content_revision", `String revision;
        "keeper", `String keeper; "prior_roots", raw_roots; "turn", raw_turn] ->
       let* actor = caller_of_payload payload in
       (match actor with
        | Keeper id when String.equal id keeper ->
          let* turn = Ids.Turn_ref.of_yojson raw_turn in
          let* prior_roots = Patchbay_causes.roots_of_yojson raw_roots in
          let* goal_id = text_field payload "goal_id" in
          let* criterion_revision = text_field payload "criterion_revision" in
          let* observed_value = text_field payload "observed_value" in
          let* evidence = text_field payload "evidence" in
          let observed = measurement_content_revision ~goal_id ~criterion_revision ~observed_value ~evidence in
          if String.equal revision observed then
            Ok (Some { origin={keeper;turn;prior_roots}; revision; changed_content })
          else Error "measurement turn evidence conflicts with its business revision"
        | Keeper _ | Person _ | Service _ -> Error "measured turn producer differs from its authenticated caller")
     | _ -> Error "invalid measured turn fields")
  | _ -> Error "measured turn evidence must be one object"

let outcome_field payload =
  let open Result.Syntax in
  let* verdict = text_field payload "verdict" in
  match review_outcome_of_string verdict with
  | Some outcome -> Ok outcome
  | None -> Error ("unknown review verdict " ^ verdict)

let is_row_id = Goal_document.is_pending_event_id

let ledger_row_of_event (event : Goal_document.pending_event) =
  let open Result.Syntax in
  let* recorded =
    Result.map_error (fun detail -> Printf.sprintf "Goal event %s: %s" event.event_id detail)
    @@
    match event.kind with
    | Goal_document.Created -> Ok Created_recorded
    | Goal_document.Updated -> Ok Updated_recorded
    | Goal_document.Edited -> Ok Edited_recorded
    | Goal_document.Proof_reopened -> Ok Proof_reopened_recorded
    | Goal_document.Measured ->
        let* criterion_revision = text_field event.payload "criterion_revision" in
        let* observed_value = text_field event.payload "observed_value" in
        let* evidence = text_field event.payload "evidence" in
        Ok (Measured_recorded { criterion_revision; observed_value; evidence })
    | Goal_document.Phase ->
        let* phase = phase_field event.payload in
        let* criterion_revision = text_field event.payload "criterion_revision" in
        let* actor_kind, actor_id = actor_field event.payload in
        Ok (Phase_recorded { phase; criterion_revision; actor_kind; actor_id })
    | Goal_document.Criterion_reviewed ->
        let* phase = phase_field event.payload in
        let* criterion_revision = text_field event.payload "criterion_revision" in
        let* outcome = outcome_field event.payload in
        Ok (Criterion_reviewed_recorded { phase; criterion_revision; outcome })
  in
  let* measurement_work = match event.kind with
    | Goal_document.Measured ->
        let* work = measurement_work_of_payload event.payload in
        (match work with
         | None -> Ok None
         | Some _ ->
             let* measurement_id = text_field event.payload "measurement_id" in
             let* goal_id = text_field event.payload "goal_id" in
             if String.equal measurement_id event.event_id && String.equal goal_id event.goal_id
             then Ok work else Error "measurement identity conflicts with the recorded work")
    | Created | Updated | Phase | Edited | Proof_reopened | Criterion_reviewed -> Ok None in
  Ok { event_id = event.event_id; goal_id = event.goal_id; recorded; measurement_work }

type commit_evidence =
  | Other_goal_write
  | Measurement_write of { work : measurement_work option; previous_bound : int option }

(* Reading a ledger projection only needs a subset of some payloads. Proving
   that a different writer owned a reserved revision needs its commit data. *)
let commit_evidence (event : Goal_document.pending_event) =
  let open Result.Syntax in
  let invalid () = Error ("invalid Goal commit evidence: " ^ event.event_id) in
  let payload = event.payload in
  let* fields = match payload with
    | `Assoc fields when List.compare_lengths fields
          (List.sort_uniq (fun (a,_) (b,_) -> String.compare a b) fields) = 0 -> Ok fields
    | _ -> invalid () in
  let* row = ledger_row_of_event event in
  match event.kind with
  | Measured ->
      let* _ = caller_of_payload payload in
      let* _ = text_field payload "recorded_at" in
      let* previous_bound = match List.assoc_opt "previous_measurement_bound" fields with
        | None -> Ok None
        | Some (`Int bound) when bound >= 0 && bound < event.store_revision -> Ok (Some bound)
        | Some _ -> invalid () in
      if Json_util.get_string payload "measurement_id" = Some event.event_id
         && Json_util.get_string payload "goal_id" = Some event.goal_id
      then Ok (Measurement_write { work=row.measurement_work; previous_bound })
      else invalid ()
  | Created | Updated ->
      let* _ = caller_of_payload payload in
      let goal_fields = List.remove_assoc "actor" (List.remove_assoc "store_version" fields) in
      (match Goal_document.goal_of_yojson (`Assoc goal_fields), List.assoc_opt "store_version" fields with
       | Ok goal, Some (`Int version) when String.equal goal.id event.goal_id
                                   && version = event.store_revision -> Ok Other_goal_write
       | _ -> invalid ())
  | Criterion_reviewed ->
      let* kind,id = actor_field payload in
      let* request_id = text_field payload "request_id" in
      if kind = Criterion_review_actor && String.equal request_id id then Ok Other_goal_write
      else invalid ()
  | Phase ->
      let* _ = text_field payload "cause" in
      (match List.assoc_opt "previous_phase" fields with
       | Some previous when Result.is_ok (Goal_phase.of_yojson previous) -> Ok Other_goal_write
       | Some _ | None -> invalid ())
  | Proof_reopened ->
      let* _ = caller_of_payload payload in
      let* _ = phase_field payload in
      (match List.assoc_opt "previous_completion" fields with
       | Some completion -> let* _ = text_field completion "state" in Ok Other_goal_write
       | None -> invalid ())
  | Edited ->
      let* _ = caller_of_payload payload in
      let changed valid = function
        | `Assoc ["from",before; "to",after] | `Assoc ["to",after; "from",before] ->
            valid before && valid after && before <> after
        | _ -> false in
      let edit = function
        | "priority",diff -> changed (function
            | `Int p -> Goal_document.priority_in_range p | _ -> false) diff
        | "due_date",diff -> changed (function `String _ | `Null -> true | _ -> false) diff
        | _ -> false in
      let edits = List.remove_assoc "actor" fields in
      if edits <> [] && List.for_all edit edits then Ok Other_goal_write else invalid ()

let ledger_row_of_line line =
  let open Result.Syntax in
  let* json =
    match Yojson.Safe.from_string line with
    | json -> Ok json
    | exception Yojson.Json_error detail -> Error ("not JSON: " ^ detail)
  in
  let* (event : Goal_document.pending_event) =
    Result.map_error
      (fun (rejection : Goal_document.schema_rejection) -> "not a Goal event: " ^ rejection.detail)
      (Goal_document.pending_event_of_yojson json)
  in
  ledger_row_of_event event
