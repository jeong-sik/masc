(* Every payload goal_events.jsonl holds is spelled here, from typed values.
   Goal_store fills what the commit knows (the phases, the criterion revision,
   the store version) and queues the result in the goals.json outbox. *)

type caller =
  | Person of string
  | Keeper of string
  | Service of string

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
      }

let actor = function
  | Public_action { by; _ } | Criterion_edit { by } -> Caller by
  | Proof_recorded { verification_run_id; _ } -> Verification_run verification_run_id
  | Completion_confirmed { operator_id; _ } -> Caller (Person operator_id)

let actor_to_yojson actor =
  let kind, id =
    match actor with
    | Caller (Person name) -> "person", name
    | Caller (Keeper name) -> "keeper", name
    | Caller (Service name) -> "service", name
    | Verification_run id -> "verification_run", id
    | Criterion_review request_id -> "criterion_review", request_id
  in
  `Assoc [ "kind", `String kind; "id", `String id ]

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

let verdict_fields = function
  | Viable { reason } -> [ "verdict", `String "viable"; "reason", `String reason ]
  | Needs_revision { reason } ->
      [ "verdict", `String "needs_revision"; "reason", `String reason ]
  | Deferred -> [ "verdict", `String "deferred" ]
  | Superseded -> [ "verdict", `String "superseded" ]

let phase_changed ~(previous : Goal_document.goal) (goal : Goal_document.goal) cause =
  if previous.phase = goal.phase then None
  else Some (Goal_document.Phase, phase_payload ~previous goal cause)

let encode ~(previous : Goal_document.goal) (goal : Goal_document.goal) = function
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
  | Measured { measurement_id; criterion_revision; observed_value; evidence; by; recorded_at } ->
      Ok
        ( Goal_document.Measured
        , `Assoc
            [ "measurement_id", `String measurement_id
            ; "goal_id", `String goal.id
            ; "criterion_revision", `String criterion_revision
            ; "observed_value", `String observed_value
            ; "evidence", `String evidence
            ; "actor", actor_to_yojson (Caller by)
            ; "recorded_at", `String recorded_at
            ] )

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
