(** Workspace_goals - Handlers for goal management tools. *)

open Workspace_types
open Tool_args

(* Handlers return [Tool_result.result]. A failure is
   built by [Tool_args.error_result_typed] or [Tool_args.validation_error_result],
   which take the class from the error code. A goal store this build cannot
   read answers through [Goal_unavailable_envelope]. *)
let ok_result ~tool_name ~start_time fields : Tool_result.result =
  Tool_result.make_ok ~tool_name ~start_time ~data:(ok_assoc fields) ()
;;

let unavailable_result = Goal_unavailable_envelope.tool_result
;;

(* Derive the accepted-value sets from the Goal_phase ADT (the goal
   lifecycle SSOT) instead of hand-rolling them here, so the validator, the MCP
   schema enum, and the type can never drift apart. *)
let goal_phase_strings = List.map Goal_phase.Kind.to_string Goal_phase.Kind.all

let goal_transition_action_strings =
  List.map Goal_phase.Public_action.to_string Goal_phase.Public_action.all
;;

let make_enum_field_error ~field ~allowed ~received =
  { field
  ; constraint_violated = One_of allowed
  ; message = Printf.sprintf "%s must be one of: %s" field (String.concat ", " allowed)
  ; expected = Some (String.concat "|" allowed)
  ; received = Some received
  }
;;

let make_type_field_error ~field ~constraint_violated ~expected ~received =
  { field
  ; constraint_violated
  ; message = Printf.sprintf "%s must be a %s" field expected
  ; expected = Some expected
  ; received = Some received
  }
;;

let parse_optional_goal_phase args field =
  match Json_util.assoc_member_opt field args with
  | None | Some `Null -> Ok None
  | Some (`String raw) when String.trim raw = "" -> Ok None
  | Some (`String raw) ->
    (match Goal_phase.Kind.parse raw with
     | Some phase -> Ok (Some phase)
     | None ->
       Error (make_enum_field_error ~field ~allowed:goal_phase_strings ~received:raw))
  | Some json ->
    Error
      (make_type_field_error
         ~field
         ~constraint_violated:Type_string
         ~expected:"string"
         ~received:(Yojson.Safe.to_string json))
;;

(* A Goal id is looked up as written: the id the lifecycle tools take has no
   surrounding whitespace, so a padded one is a miss, not a trimmed match. A
   missing key, an explicit [null] and a blank string count as not supplied,
   the convention of [parse_optional_goal_phase]. *)
let parse_optional_goal_id args field =
  match Json_util.assoc_member_opt field args with
  | None | Some `Null -> Ok None
  | Some (`String raw) when String.trim raw = "" -> Ok None
  | Some (`String raw) -> Ok (Some raw)
  | Some json ->
    Error
      (make_type_field_error
         ~field
         ~constraint_violated:Type_string
         ~expected:"string"
         ~received:(Yojson.Safe.to_string json))
;;

let reject_retired_goal_list_status args =
  match args with
  | `Assoc fields ->
    (match List.assoc_opt "status" fields with
     | None -> Ok ()
     | Some json ->
       Error
         { field = "status"
         ; constraint_violated = One_of goal_phase_strings
         ; message = "status filter was removed from masc_goal_list; use phase"
         ; expected = Some "phase"
         ; received = Some (Yojson.Safe.to_string json)
         })
  | _ -> Ok ()
;;

let goal_upsert_lifecycle_error ~tool_name ~start_time field =
  error_result_typed ~effect_disposition:Tool_result.Proven_pre_effect
    ~tool_name
    ~start_time
    ~code:Validation_error
    (Printf.sprintf
       "masc_goal_upsert does not accept lifecycle field %s; use masc_goal_transition"
       field)
;;

let parse_optional_priority args field =
  match Json_util.assoc_member_opt field args with
  | None | Some `Null -> Ok None
  | Some (`Int n) ->
    if Goal_store.priority_in_range n
    then Ok (Some n)
    else
      Error
        { field
        ; constraint_violated =
            (if n < Goal_store.min_priority
             then Min_int Goal_store.min_priority
             else Max_int Goal_store.max_priority)
        ; message =
            Printf.sprintf
              "priority must be between %d and %d"
              Goal_store.min_priority
              Goal_store.max_priority
        ; expected =
            Some (Printf.sprintf "%d..%d" Goal_store.min_priority Goal_store.max_priority)
        ; received = Some (Int.to_string n)
        }
  | Some json ->
    Error
      (make_type_field_error
         ~field
         ~constraint_violated:Type_int
         ~expected:"integer"
         ~received:(Yojson.Safe.to_string json))
;;

let parse_optional_transition_action args field =
  match Json_util.assoc_member_opt field args with
  | None | Some `Null -> Ok None
  | Some (`String raw) ->
    (match Goal_phase.Public_action.parse raw with
     | Some action -> Ok (Some action)
     | None ->
       Error
         (make_enum_field_error
            ~field
            ~allowed:goal_transition_action_strings
            ~received:raw))
  | Some json ->
    Error
      (make_type_field_error
         ~field
         ~constraint_violated:Type_string
         ~expected:"string"
         ~received:(Yojson.Safe.to_string json))
;;

type expected_verification_phase = Expect_executing | Expect_verifying

type expected_verification =
  { phase : expected_verification_phase
  ; criterion_revision : string
  ; request_id : string option
  }

let parse_expected_verification args =
  match Json_util.assoc_member_opt "expected_verification" args with
  | None -> Ok None
  | Some (`Assoc fields) ->
    let open Result.Syntax in
    let* () = Json_util.reject_unknown_fields ~surface:"expected_verification"
        ~allowed:["phase"; "criterion_revision"; "request_id"] fields in
    let* phase =
      match List.assoc_opt "phase" fields with
      | Some (`String raw) ->
        (match Goal_phase.parse raw with
         | Some Goal_phase.Executing -> Ok Expect_executing
         | Some Goal_phase.Verifying -> Ok Expect_verifying
         | Some
             (Goal_phase.Awaiting_confirmation | Goal_phase.Completed
             | Goal_phase.Dropped | Goal_phase.Paused _ | Goal_phase.Blocked _)
           | None ->
           Error "expected_verification.phase must be executing or verifying")
      | None | Some _ -> Error "expected_verification.phase must be executing or verifying"
    in
    let* criterion_revision = Json_util.require_field_string
        ~surface:"expected_verification" "criterion_revision" fields in
    let* request_id = match List.assoc_opt "request_id" fields with
      | None -> Ok None
      | Some (`String id) when String.trim id <> "" -> Ok (Some id)
      | Some _ -> Error "expected_verification.request_id must be a non-blank string" in
    if String.trim criterion_revision = "" then
      Error "expected_verification.criterion_revision must be non-blank"
    else Ok (Some { phase; criterion_revision; request_id })
  | Some _ -> Error "expected_verification must be an object"
;;

let matches_expected_verification expected (goal : Goal_store.goal) record =
  let request = match record with
    | None | Some { Goal_verification.completion = Completion_idle; _ } -> Some None
    | Some { completion = Proof_pending pending; _ } -> Some (Some pending.request_id)
    | Some { completion = (Proof_proven verdict | Proof_refuted verdict | Human_confirmed (verdict, _)); _ } ->
      Some (Some verdict.request_id) in
  (match expected.phase, goal.phase with
   | Expect_executing, Goal_phase.Executing | Expect_verifying, Goal_phase.Verifying -> true
   | (Expect_executing | Expect_verifying),
     (Goal_phase.Executing | Verifying | Awaiting_confirmation | Completed | Dropped | Paused _ | Blocked _) -> false)
  && String.equal goal.criterion_revision expected.criterion_revision
  && Option.equal (Option.equal String.equal) request (Some expected.request_id)
;;

let goal_event_recording_to_yojson delivery (event : Goal_store.pending_event) =
  let fields = match delivery with
    | Ok () -> [ "status", `String "recorded" ]
    | Error detail ->
        [ "status", `String "failed"; "error", `String detail;
          "payload", event.payload; "durable_retry", `Bool true ] in
  `Assoc (("event_type", `String (Goal_store.event_kind_to_string event.kind))
          :: ("event_id", `String event.event_id) :: fields)
;;

(* Wake the goal verifier lane after a durable
   [Proof_pending] request committed. The wake is
   scheduling only — the same discipline as the task-side
   [verification_submitted_fn] call: a raised hook must not fail (or roll
   back) a commit that already landed. A repeated [request_complete] on a
   standing [Proof_pending] request sends the explicit event-driven wake
   again. *)
let notify_goal_verification_pending (ctx : context) ~goal_id =
  try
    (Atomic.get Workspace_hooks.goal_verification_pending_fn) ctx.config ~goal_id
  with
  | exn ->
    (* cancel-guard-ok: the hook leaves a note and wakes the verifier, so what it
       raises is its own failure. A cancelled caller keeps its own cancellation. *)
    Log.Misc.error
      "goal verification wake degraded after durable request commit goal_id=%s detail=%s"
      goal_id
      (Printexc.to_string exn)
;;

(* A Drop, a Reopen or a criterion edit moved the Goal. A verifier review still
   running for it can no longer commit, so the lane cancels it and frees its
   slot. *)
let notify_goal_verification_abandoned (ctx : context) ~goal_id =
  try
    (Atomic.get Workspace_hooks.goal_verification_abandoned_fn) ctx.config ~goal_id
  with
  | Eio.Cancel.Cancelled _ as exn -> raise exn
  | exn ->
    Log.Misc.error
      "goal verification abandon failed after the phase write goal_id=%s detail=%s"
      goal_id
      (Printexc.to_string exn)
;;

(* Phases in which the Goal still takes the verdict of a review bound to its
   pending request: Verifying, and a pause or block that resumes into it (a
   bound review may commit while the Goal is suspended, see
   [commit_verifier_decision]). An update that leaves this set strands the
   running review. *)
let admits_bound_review_verdict = function
  | Goal_phase.Verifying
  | Goal_phase.Paused Goal_phase.Resume_verifying
  | Goal_phase.Blocked Goal_phase.Resume_verifying -> true
  | Goal_phase.Executing | Awaiting_confirmation | Completed | Dropped
  | Paused (Resume_executing | Resume_awaiting_confirmation)
  | Blocked (Resume_executing | Resume_awaiting_confirmation) -> false
;;

(* A criterion edit sends a verifying Goal back to Executing, or a suspended
   one back to Resume_executing ([Goal_phase.criterion_changed]). Edits that
   keep the criterion keep the phase and the running review. *)
let upsert_strands_running_review ~(previous : Goal_store.goal)
    ~(goal : Goal_store.goal) =
  admits_bound_review_verdict previous.phase
  && not (admits_bound_review_verdict goal.phase)
;;

(* What a list row carries. A short row names the Goal and says where it
   stands: id, criterion_revision, title, priority, phase, created_at and
   updated_at. A whole row adds the criterion fields, the review note and the
   verification, criterion review and measurement joins, which are most of
   the bytes of a row. *)
type goal_list_rows =
  | Short_rows
  | Whole_rows

let goal_list_short_row (goal : Goal_store.goal) =
  `Assoc
    [ "id", `String goal.id
    ; "criterion_revision", `String goal.criterion_revision
    ; "title", `String goal.title
    ; "priority", `Int goal.priority
    ; "phase", `String (Goal_phase.to_string goal.phase)
    ; "created_at", `String goal.created_at
    ; "updated_at", `String goal.updated_at
    ]
;;

let goal_list_whole_rows config (goals : Goal_store.goal list) =
  (* The verification ledger joins each goal here (not
     in [Goal_store.goal_to_yojson], which is the persistence codec). The
     ledger is loaded ONCE per request and joined in memory; a store that
     does not decode renders the explicit [ledger_error] marker per goal —
     never the pre-verification default, which would disguise corruption as
     "not verified yet". *)
  let records_by_goal_id =
    Goal_verification.load_records_by_goal_id_authoritative config
  in
  let measurements = Goal_measurement.load config in
  (* A row carries the review's verdict. The reviewer's evidence is left out:
     it was 517,662 of the 941,529 bytes of one 62-goal result. *)
  let criterion_review_for_goal =
    Goal_criterion_review.summary_projector (Goal_criterion_review.load config)
  in
  let goal_json (goal : Goal_store.goal) =
    let verification =
      match records_by_goal_id with
      | Error detail -> Goal_verification.ledger_error_to_yojson detail
      | Ok records_by_goal_id ->
        (match Goal_store.Goal_id_map.find_opt goal.id records_by_goal_id with
         | Some record -> record
         | None -> Goal_verification.default_record ~goal_id:goal.id)
        |> Goal_verification.record_to_yojson_for_goal ~goal
    in
    match Goal_store.goal_to_yojson goal with
    | `Assoc fields ->
        `Assoc (fields @ [ "verification", verification
                         ; "criterion_review", criterion_review_for_goal goal
                         ; "measurement", Goal_measurement.projection measurements goal ])
    | json -> json
  in
  List.map goal_json goals
;;

(* The short rows read only the goals, so they skip the verification ledger,
   the criterion reviews and the measurements the whole rows join. *)
let goal_list_answer ~tool_name ~start_time (ctx : context) ~rows
    (goals : Goal_store.goal list) : Tool_result.result =
  let rendered =
    match rows with
    | Short_rows -> List.map goal_list_short_row goals
    | Whole_rows -> goal_list_whole_rows ctx.config goals
  in
  ok_result
    ~tool_name
    ~start_time
    [ "generated_at", `String (Masc_domain.now_iso ())
    ; "count", `Int (List.length goals)
    ; "goals", `List rendered
    ; "rollup", Goal_store.rollup_to_yojson (Goal_store.compute_rollup goals)
    ]
;;

(* A refused [expected_workspace] precondition: one that is not well formed is
   a validation error, one that names another workspace is a conflict. *)
let expected_workspace_refusal ~tool_name ~start_time error =
  let message = Workspace.expected_workspace_error_message error in
  match error with
  | Workspace.Invalid_workspace_precondition ->
    error_result_typed ~effect_disposition:Tool_result.Proven_pre_effect
      ~tool_name ~start_time ~code:Validation_error message
  | Workspace.Workspace_precondition_failed ->
    error_result_typed ~effect_disposition:Tool_result.Proven_pre_effect
      ~tool_name ~start_time ~code:Conflict message
;;

let checked_goal_lookup ~tool_name ~start_time (ctx : context) ~workspace ~goal_id =
  let observed found response =
    Tool_result.with_metadata
      (`Assoc [ "goal_lookup", `Assoc
          [ "goal_id", `String goal_id; "workspace", workspace; "found", `Bool found ] ])
      response
  in
  match Goal_store.read_creation ctx.config ~goal_id with
  | Error unavailable -> unavailable_result ~tool_name ~start_time unavailable
  | Ok Goal_store.Creation_ambiguous ->
      error_result_typed ~tool_name ~start_time ~code:Conflict "goal ID is ambiguous"
  | Ok Goal_store.Creation_absent ->
      error_result_typed ~tool_name ~start_time ~code:Not_found "goal not found" |> observed false
  | Ok (Goal_store.Creation_found goal) ->
      goal_list_answer ~tool_name ~start_time ctx ~rows:Whole_rows [ goal ] |> observed true
;;

let list_in_workspace ~tool_name ~start_time (ctx : context) ~expected args =
  match
    ( reject_retired_goal_list_status args
    , parse_optional_goal_phase args "phase"
    , parse_optional_goal_id args "goal_id" )
  with
  | Error err, _, _ | _, Error err, _ | _, _, Error err ->
    validation_error_result ~tool_name ~start_time [ err ]
  | Ok (), Ok phase, Ok goal_id ->
    (match goal_id, phase, expected with
     | Some _, Some _, _ ->
       error_result_typed ~tool_name ~start_time ~code:Validation_error
         "goal_id reads one Goal and phase filters the list; pass one of them"
     | None, _, Some _ ->
       error_result_typed ~tool_name ~start_time ~code:Validation_error
         "expected_workspace requires a single goal_id"
     | Some goal_id, None, Some workspace ->
       (match args with
        | `Assoc fields when String_assoc.find "goal_id" fields = String_assoc.One (`String goal_id)
                             && Result.is_ok (Goal_store.validate_goal_id goal_id) ->
            checked_goal_lookup ~tool_name ~start_time ctx ~workspace ~goal_id
        | `Assoc _ | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
            error_result_typed ~tool_name ~start_time ~code:Validation_error
              "expected_workspace requires exactly one canonical goal_id")
     (* A read that names a Goal is a read of that one Goal, so it keeps the
        whole row whatever [detailed] says. *)
     | Some goal_id, None, None ->
       (match Goal_store.find_goal ctx.config ~goal_id with
        | Goal_store.Goal_absent ->
          error_result_typed ~tool_name ~start_time ~code:Not_found "goal not found"
        (* A store this build cannot read is never "goal not found": it
           answers the typed Unavailable envelope. *)
        | Goal_store.Store_unavailable unavailable ->
          unavailable_result ~tool_name ~start_time unavailable
        | Goal_store.Goal_found goal ->
          goal_list_answer ~tool_name ~start_time ctx ~rows:Whole_rows [ goal ])
     | None, phase, None ->
       let rows = if get_bool args "detailed" false then Whole_rows else Short_rows in
       (match Goal_store.list_goals_result ctx.config ?kind:phase () with
        (* A store this build cannot read is the typed
           envelope, never [goals:[]]. [Uninitialized] reads as [Ok []]. *)
        | Error unavailable -> unavailable_result ~tool_name ~start_time unavailable
        | Ok goals -> goal_list_answer ~tool_name ~start_time ctx ~rows goals))
;;
let handle_goal_list ~tool_name ~start_time (ctx : context) args : Tool_result.result =
  match Json_util.assoc_member_opt "expected_workspace" args with
  | None -> list_in_workspace ~tool_name ~start_time ctx ~expected:None args
  | Some _ as expected ->
      (match Workspace.validate_expected_workspace ~config:ctx.config args with
       | Error error -> expected_workspace_refusal ~tool_name ~start_time error
       | Ok args -> list_in_workspace ~tool_name ~start_time ctx ~expected args)
;;

(* "Supplied" follows this module's optional-field convention: a missing key,
   an explicit [null], and a blank string all count as not supplied — the same
   three shapes the removed [parse_optional_goal_status] mapped to [Ok None].
   Anything else is a lifecycle value the caller meant to set. *)
let goal_upsert_lifecycle_field_supplied args =
  List.find_opt
    (fun field ->
      match Json_util.assoc_member_opt field args with
      | None | Some `Null -> false
      | Some (`String raw) -> String.trim raw <> ""
      | Some _ -> true)
    [ "phase"; "status" ]
;;

let expected_goal = function
  | `Assoc fields as json ->
    let open Result.Syntax in
    let* () =
      Json_decode_fields.object_members ~context:"expected_goal"
        ~required:[ "criterion_revision"; "priority"; "due_date"; "phase" ]
        ~optional:[ "resume_phase" ] fields
    in
    let* criterion_revision = Json_decode_fields.required_string_field json "criterion_revision" in
    let* priority = Json_decode_fields.required_int_field json "priority" in
    let* due_date = Json_decode_fields.required_nullable_string_field json "due_date" in
    let* phase = Goal_phase.of_fields json in
    Ok (Goal_store.Require_current { criterion_revision; priority; due_date; phase })
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
    Error "expected_goal must be the Goal fields read before editing"
;;

let goal_upsert_precondition = function
  | `Assoc fields ->
    let open Result.Syntax in
    let* create_only =
      match String_assoc.find "if_absent" fields with
      | Missing -> Ok false
      | One (`Bool value) -> Ok value
      | One _ | Duplicate -> Error "if_absent must be a boolean and may appear only once"
    in
    (match String_assoc.find "expected_goal" fields with
     | Missing -> Ok (if create_only then Goal_store.Require_absent else Goal_store.Unconditional)
     | Duplicate -> Error "expected_goal may appear only once"
     | One _ when create_only -> Error "expected_goal cannot accompany if_absent=true"
     | One expected ->
       (match String_assoc.find "id" fields with
        | One (`String id) when String.trim id <> "" -> expected_goal expected
        | Missing | One _ | Duplicate -> Error "expected_goal requires one Goal id"))
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
    Error "the Goal arguments must be an object"
;;

let goal_upsert_due_date args =
  match Json_util.assoc_member_opt "due_date" args with
  | None -> Ok Goal_store.Keep_due_date
  | Some `Null -> Ok Goal_store.Clear_due_date
  | Some (`String raw) -> Ok (Goal_store.Set_due_date raw)
  | Some _ -> Error "due_date must be a calendar date written YYYY-MM-DD or null"
;;

(* A Goal write names its caller in the ledger. When the entry point could
   not tell whether the credential belongs to a Keeper, the write is refused
   rather than recorded under a guessed kind. *)
let refuse_unresolved_actor ~tool_name ~start_time detail =
  error_result_typed ~tool_name ~start_time ~code:Internal_error
    ("the Keeper registry could not say who holds this credential, so no Goal row \
      can name the caller: " ^ detail)
;;

let handle_goal_upsert_validated ~actor ~tool_name ~start_time (ctx : context) args : Tool_result.result =
  (* The words as goals.json keeps them. A title that is sent again is then
     equal to the stored one, and the Goal answered is the Goal that is kept. *)
  let args = Safe_ops.sanitize_json_utf8 args in
  (* Lifecycle fields are rejected as soon as they are supplied, before any value
     validation. Validating the value first answered "in_progress" with the enum
     message "allowed: active, paused, done, dropped", which sent the caller back
     with a value this handler also rejects — two turns to reach one verdict. *)
  match goal_upsert_lifecycle_field_supplied args with
  | Some field -> goal_upsert_lifecycle_error ~tool_name ~start_time field
  | None ->
  match goal_upsert_precondition args with
  | Error detail ->
    error_result_typed ~effect_disposition:Tool_result.Proven_pre_effect
      ~tool_name ~start_time ~code:Validation_error detail
  | Ok precondition ->
  match parse_optional_priority args "priority" with
  | Error err ->
    validation_error_result ~effect_disposition:Tool_result.Proven_pre_effect
      ~tool_name ~start_time [ err ]
  | Ok priority ->
  match goal_upsert_due_date args with
  | Error detail ->
    error_result_typed ~effect_disposition:Tool_result.Proven_pre_effect
      ~tool_name ~start_time ~code:Validation_error detail
  | Ok due_date ->
  (* RFC a-goal-states-its-measure-as-a-typed-value §2.1: a supplied measure
     is read through Goal_measure's constructors; a malformed one is refused
     here, never defaulted. *)
  match
    (match args with
     | `Assoc fields ->
       (match List.assoc_opt "measure" fields with
        | None | Some `Null -> Ok None
        | Some measure_json -> Result.map Option.some (Goal_measure.of_yojson measure_json))
     | _ -> Ok None)
  with
  | Error detail ->
    error_result_typed ~effect_disposition:Tool_result.Proven_pre_effect
      ~tool_name ~start_time ~code:Validation_error detail
  | Ok measure ->
    let id = get_string_opt args "id" in
    (* Explicit empty criterion fields are input, not omission. The store
       validates the merged condition under its authoritative write lock. *)
    let title = Safe_ops.json_string_opt "title" args in
    let procedure = Safe_ops.json_string_opt "procedure" args in
    (match
          Goal_store.upsert_goal_with_events
            ctx.config ~actor ~precondition
            ?id
            ?title
            ?measure
            ?procedure
            ~due_date
            ?priority
            ()
        with
        | Error (Goal_store.Rejected msg) ->
          error_result_typed ~effect_disposition:Tool_result.Proven_pre_effect
            ~tool_name ~start_time ~code:Validation_error msg
        | Error (Goal_store.Store_unavailable unavailable) ->
          unavailable_result ~tool_name ~start_time unavailable
        | Error (Goal_store.Goal_identity_ambiguous _ as error) ->
          error_result_typed ~effect_disposition:Tool_result.Proven_pre_effect
            ~tool_name ~start_time ~code:Conflict
            (Goal_store.write_error_to_string error)
        | Error (Goal_store.Goal_not_found _ as error) ->
          error_result_typed ~effect_disposition:Tool_result.Proven_pre_effect
            ~tool_name ~start_time ~code:Not_found
            (Goal_store.write_error_to_string error)
        | Error (Goal_store.Persist_failed _ as error) ->
          error_result_typed ~tool_name ~start_time ~code:Internal_error
            (Goal_store.write_error_to_string error)
        | Ok (goal, action, events) ->
          (match action with
           | `created -> ()
           | `updated previous ->
             if upsert_strands_running_review ~previous ~goal
             then notify_goal_verification_abandoned ctx ~goal_id:goal.id);
          let criterion_review = Goal_criterion_review.request
            ~expected_criterion:(Goal_store.criterion_of_goal goal)
            ctx.config ~goal_id:goal.id ~actor:ctx.agent_name ~retry:true in
          (match criterion_review with
           | Error error -> Log.Misc.warn
               "goal criterion request deferred after Goal commit goal_id=%s detail=%s"
               goal.id (Goal_criterion_review.error_to_string error)
           | Ok _ ->
             (try (Atomic.get Workspace_hooks.goal_criterion_review_pending_fn) ctx.config ~goal_id:goal.id with
              | Eio.Cancel.Cancelled _ as exn -> raise exn
              | exn -> Log.Misc.warn "goal criterion wake failed after durable request goal_id=%s detail=%s"
                  goal.id (Printexc.to_string exn)));
          let action_name = match action with
            | `created -> "created" | `updated _ -> "updated" in
          let delivery = Goal_store.flush_pending_events ctx.config in
          (match delivery with
           | Ok () -> ()
           | Error detail ->
               Log.Misc.error "goal audit delivery deferred after durable commit goal_id=%s detail=%s"
                 goal.id detail);
          ok_result
            ~tool_name
            ~start_time
            [ "action", `String action_name
            ; "goal_id", `String goal.id
            ; "goal", Goal_store.goal_to_yojson goal
            ; "criterion_review", Goal_criterion_review.projection
                (Result.map (fun record -> [record]) criterion_review) goal
            ; "event_recordings", `List
                (List.map (goal_event_recording_to_yojson delivery) events)
            ; ( "task_goal_id_example"
              , `String
                  (Printf.sprintf
                     {|masc_add_task({title: "Implement %s", goal_id: "%s"})|}
                     goal.title
                     goal.id) )
            ; "task_link_field", `String "goal_id"
            ; "task_link_mode", `String "structured_goal_id"
            ; ( "linked_task_title_example"
              , `String (Printf.sprintf "[child] %s" goal.title) )
            ])
;;

let with_expected_workspace handle ~actor ~tool_name ~start_time (ctx : context) args =
  match Workspace.validate_expected_workspace ~config:ctx.config args with
  | Ok args -> handle ~actor ~tool_name ~start_time ctx args
  | Error error -> expected_workspace_refusal ~tool_name ~start_time error
;;

let handle_goal_upsert = with_expected_workspace handle_goal_upsert_validated

let handle_goal_measure_validated ~actor ~tool_name ~start_time (ctx : context) args
    : Tool_result.result =
  match Goal_measurement.record_json ctx.config ~actor args with
  | Ok receipt ->
      ok_result ~tool_name ~start_time
        (Goal_measurement.receipt_fields receipt)
  | Error error ->
      let code, effect_disposition =
        match error with
        | Goal_measurement.Invalid_request _ -> Validation_error, Tool_result.Proven_pre_effect
        | Goal_measurement.Conflict _ -> Conflict, Tool_result.Proven_pre_effect
        | Goal_measurement.Store_error _ -> Internal_error, Tool_result.Effect_outcome_unknown
      in
      error_result_typed ~tool_name ~start_time ~code ~effect_disposition
        (Goal_measurement.error_to_string error)
;;

let handle_goal_measure = with_expected_workspace handle_goal_measure_validated

(* The completion gate.

   Ordering for every gated action: [Goal_phase.decide_transition] first (the
   FSM is the ONLY transition decider), then the ledger commit, then the phase
   write, then the event. The ledger never judges a transition — it records
   durable requests ([mark_*_pending]) and verdicts, and its commit failure
   vetoes the phase write, which is what keeps a crashed write reconcilable
   instead of wedged. *)

(* The gate actions carry a verdict; a verdict without evidence is not a
   judgment, so [evidence] is required non-blank. *)
let gate_action_requires_evidence = function
  | Goal_phase.Record_proof_proven
  | Goal_phase.Record_proof_refuted -> true
  | Goal_phase.Confirm_completion
  | Goal_phase.Request_complete
  | Goal_phase.Drop
  | Goal_phase.Reopen | Goal_phase.Pause | Goal_phase.Resume
  | Goal_phase.Block | Goal_phase.Unblock -> false
;;

let validate_gate_evidence args action =
  if not (gate_action_requires_evidence action)
  then Ok ""
  else
    match get_string_opt args "evidence" with
    | Some evidence when String.trim evidence <> "" -> Ok evidence
    | received ->
      Error
        [ { field = "evidence"
          ; constraint_violated = Required
          ; message =
              Printf.sprintf
                "%s requires non-blank evidence — a verdict without evidence \
                 is not a judgment"
                (Goal_phase.action_to_string action)
          ; expected = Some "non-blank string"
          ; received
          }
        ]
;;

type verifier_decision =
  | Proof_proven
  | Proof_refuted of { reason : string }

type proof_reconciliation =
  | No_committed_proof
  | Reconciled of Goal_phase.t
  | Reconciliation_not_needed of Goal_phase.t

let validate_verification_run_id verification_run_id =
  if String.trim verification_run_id <> ""
  then Ok verification_run_id
  else
    Error
      [ { field = "verification_run_id"
        ; constraint_violated = Required
        ; message =
            "a verifier verdict must name the exact durable verification run"
        ; expected = Some "non-blank run ID"
        ; received = Some verification_run_id
        }
      ]
;;

(* The authority is constructed inside the application boundary. It is not a
   field accepted from an MCP caller and cannot be replaced by a Keeper/session
   name. [Standalone_lane.to_id Verifier] is the runtime configuration SSOT. *)
let verifier_authority =
  Masc_domain.System_llm_agent
    { agent_run_id = Standalone_lane.to_id Standalone_lane.Verifier }
;;

let gate_verdict
      (outcome : Goal_verification.verdict_outcome)
      ~verification_run_id
      ~request_id
      ~criterion
      ~evidence
    : Goal_verification.verdict
  =
  { Goal_verification.outcome
  ; verification_run_id
  ; request_id
  ; criterion
  ; authority = verifier_authority
  ; evidence
  ; recorded_at = Masc_domain.now_iso ()
  }
;;

(* The phase row a committed verdict adds. The verification run is its
   actor, so no caller name can stand in for the verifier. *)
let proof_row (verdict : Goal_verification.verdict) =
  let outcome =
    match verdict.outcome with
    | Goal_verification.Proven -> Goal_event_row.Proven
    | Goal_verification.Refuted { reason } -> Goal_event_row.Refuted { reason }
  in
  Goal_event_row.Phase_changed
    (Goal_event_row.Proof_recorded
       { verification_run_id = verdict.verification_run_id
       ; request_id = verdict.request_id
       ; criterion = verdict.criterion
       ; evidence = verdict.evidence
       ; recorded_at = verdict.recorded_at
       ; outcome
       })
;;

(* The phase row of a lifecycle action someone asked for. *)
let action_row ~actor action =
  Goal_event_row.Phase_changed (Goal_event_row.Public_action { action; by = actor })
;;

let recorded_proof (record : Goal_verification.record) = match record.completion with
  | Goal_verification.Proof_proven verdict | Proof_refuted verdict | Human_confirmed (verdict, _) -> Ok verdict
  | Completion_idle | Proof_pending _ -> Error "committed proof record has no verdict"
;;

let deliver_goal_effects config =
  match Goal_store.flush_pending_events config with
  | Ok () -> `Assoc ["status", `String "delivered"]
  | Error detail ->
      Log.Misc.warn "Goal effects retained for retry: %s" detail;
      `Assoc ["status", `String "deferred"; "durable_retry", `Bool true; "detail", `String detail]
;;

(* [effect_delivery] is what the outbox drain answered, for a repeated call
   that drained it. *)
let already_goal_response ?effect_delivery ~tool_name ~start_time ~goal_id ~action ~phase goal
    verification =
  ok_result
    ~tool_name
    ~start_time
    ([ "goal_id", `String goal_id
     ; "action", `String (Goal_phase.action_to_string action)
     ; "noop", `Bool true
     ; "phase", Goal_phase.to_yojson phase
     ; "goal", Goal_store.goal_to_yojson goal
     ]
     @ (match effect_delivery with
        | Some delivery -> [ "effect_delivery", delivery ]
        | None -> [])
     @
     match verification with
     | Some (record : Goal_verification.record) ->
       [ "verification", Goal_verification.record_to_yojson_for_goal ~goal record ]
     | None -> [])
;;

let verifier_decision_parts = function
  | Proof_proven -> Goal_phase.Record_proof_proven, Goal_verification.Proven
  | Proof_refuted { reason } ->
    Goal_phase.Record_proof_refuted, Goal_verification.Refuted { reason }
;;

(* A verdict is a transition without a note. Its outcome and its reason are in
   the verification ledger, under the criterion they were given for. *)
let goal_after_proof (goal : Goal_store.goal) phase =
  { goal with phase
  ; last_review_note = None
  ; last_review_at = Some (Masc_domain.now_iso ()) }
;;

type proof_step = Goal_store.goal -> Goal_verification.verdict -> (unit, string) result

type confirmation_step =
  Goal_store.goal
  -> Goal_verification.verdict
  -> Goal_verification.confirmation
  -> (unit, string) result

(* The caller's step runs for a passing verdict only: a refutation sends the
   Goal back to Executing and is not a completion. *)
let run_before_proof_commit step (goal : Goal_store.goal)
    (verdict : Goal_verification.verdict) =
  match step, verdict.Goal_verification.outcome with
  | Some step, Goal_verification.Proven -> step goal verdict
  | Some _, Goal_verification.Refuted _ -> Ok ()
  | None, (Goal_verification.Proven | Goal_verification.Refuted _) -> Ok ()
;;

let commit_verifier_decision ?before_proof_commit ~tool_name ~start_time config
    ~goal_id ~verification_run_id ~request_id ~criterion ~decision ~evidence =
  let action, verdict_outcome = verifier_decision_parts decision in
  match validate_verification_run_id verification_run_id,
        validate_gate_evidence (`Assoc [ "evidence", `String evidence ]) action with
  | Error errors, _ | _, Error errors -> validation_error_result ~tool_name ~start_time errors
  | Ok verification_run_id, Ok evidence ->
    let verdict = gate_verdict verdict_outcome ~verification_run_id ~request_id ~criterion ~evidence in
    let effects _goal (_, changed, verdict) = if changed then [ proof_row verdict ] else [] in
    let committed = Goal_store.transact_goal ~effects config ~goal_id (fun goal ->
      if not (Goal_store.criterion_equal criterion (Goal_store.criterion_of_goal goal)) then
        Error "proof criterion has been superseded"
      else
        let persist ~changed phase =
          let open Result.Syntax in
          let before_commit () = run_before_proof_commit before_proof_commit goal verdict in
          let* record = Goal_verification.record_proof_verdict ~before_commit config ~goal_id verdict in
          let* stored = recorded_proof record in
          let updated = if changed then goal_after_proof goal phase else goal in
          Ok (updated, (record, changed, stored)) in
        match Goal_phase.decide_transition ~phase:goal.phase ~action with
        | Error _ when goal.phase = Goal_phase.Paused Goal_phase.Resume_verifying
                    || goal.phase = Goal_phase.Blocked Goal_phase.Resume_verifying ->
            persist ~changed:false goal.phase
        | Ok (Goal_phase.Move_to phase) -> persist ~changed:true phase
        | Error detail ->
          (* A delivered verdict may be retried after its phase write committed.
             Require the exact stored proof; a same-outcome answer from another
             request or run must never license a replay. *)
          Result.bind (Goal_verification.get_record_authoritative config ~goal_id)
            (function
              | Some ({ Goal_verification.completion =
                  (Goal_verification.Proof_proven stored | Goal_verification.Proof_refuted stored
                   | Goal_verification.Human_confirmed (stored, _)); _ } as record)
                when stored = { verdict with recorded_at = stored.recorded_at }
                  && (match goal.phase, stored.outcome with
                      | (Goal_phase.Awaiting_confirmation | Goal_phase.Completed), Goal_verification.Proven
                      | Goal_phase.Executing, Goal_verification.Refuted _ -> true
                      | (Goal_phase.Awaiting_confirmation, Goal_verification.Refuted _)
                      | (Goal_phase.Completed, Goal_verification.Refuted _)
                      | (Goal_phase.Executing, Goal_verification.Proven)
                      | ((Goal_phase.Verifying | (Goal_phase.Dropped | (Goal_phase.Paused _ | Goal_phase.Blocked _))), _) -> false) -> Ok (goal, (record, false, stored))
              | Some { completion = (Goal_verification.Completion_idle | Goal_verification.Proof_pending _);_}
              | None | Some {completion=(Proof_proven _|Proof_refuted _|Human_confirmed (_, _)); _ } -> Error detail)
        | Ok (Goal_phase.Already _) -> Error "proof verdict did not name a phase transition") in
    (match committed with
     | Error (Goal_store.Store_unavailable unavailable) ->
       unavailable_result ~tool_name ~start_time unavailable
     | Error (Goal_store.Goal_not_found _ | Goal_store.Goal_identity_ambiguous _ | Goal_store.Rejected _
             | Goal_store.Persist_failed _ as error) ->
       error_result_typed ~tool_name ~start_time ~code:Conflict
         (Goal_store.write_error_to_string error)
     | Ok (goal, (record, changed, _)) ->
       let delivery = deliver_goal_effects config in
       ok_result ~tool_name ~start_time
         [ "goal_id", `String goal_id
         ; "action", `String (Goal_phase.action_to_string action)
         ; "noop", `Bool (not changed)
         ; "effect_delivery", delivery
         ; "goal", Goal_store.goal_to_yojson goal
         ; "verification", Goal_verification.record_to_yojson_for_goal ~goal record ])
;;

let current_committed_verdict (goal : Goal_store.goal) record =
  match record with
  | Some { Goal_verification.completion =
      (Goal_verification.Proof_proven verdict | Goal_verification.Proof_refuted verdict); _ }
    when Goal_store.criterion_equal verdict.criterion (Goal_store.criterion_of_goal goal) ->
      Some verdict
  | None | Some { completion =
      (Goal_verification.Completion_idle | Goal_verification.Proof_pending _
      | Goal_verification.Proof_proven _ | Goal_verification.Proof_refuted _
      | Goal_verification.Human_confirmed _); _ } -> None
;;

let apply_committed_verdict (goal : Goal_store.goal) (verdict : Goal_verification.verdict) =
  let action = match verdict.outcome with
    | Goal_verification.Proven -> Goal_phase.Record_proof_proven
    | Goal_verification.Refuted _ -> Goal_phase.Record_proof_refuted in
  match Goal_phase.decide_transition ~phase:goal.phase ~action with
  | Error detail -> Error detail
  | Ok (Goal_phase.Already _) -> Error "proof reconciliation did not name a phase transition"
  | Ok (Goal_phase.Move_to phase) -> Ok (goal_after_proof goal phase)
;;

let reconcile_committed_proof config ~goal_id =
  let effects _goal (_, verdict) = Option.to_list (Option.map proof_row verdict) in
  let result = Goal_store.transact_goal ~effects config ~goal_id (fun goal ->
    if goal.phase <> Goal_phase.Verifying then
      Ok (goal, (Reconciliation_not_needed goal.phase, None))
    else
      Result.bind (Goal_verification.get_record_authoritative config ~goal_id) (fun record ->
        match current_committed_verdict goal record with
        | None -> Ok (goal, (No_committed_proof, None))
        | Some verdict ->
          Result.map (fun (updated : Goal_store.goal) -> updated, (Reconciled updated.phase, Some verdict))
            (apply_committed_verdict goal verdict))) in
  (* This locked re-read keeps its write_error typed — including a store that
     became unavailable after the verifier scan listed it. The scan records
     only its own list read as [Scan_skipped]; a failure here
     reaches it as an unreconciled goal the Goal rows show. *)
  Result.map (fun (_, (outcome, _)) ->
    ignore (deliver_goal_effects config);
    outcome) result
;;

let parse_goal_evidence_refs args =
  match Json_util.assoc_member_opt "evidence_refs" args with
  | None -> Ok None
  | Some (`List rows) ->
      let rec collect acc = function
        | [] -> Ok (Some (List.rev acc))
        | `String reference :: rest ->
            (match Workspace_verification_store.collaboration_reference reference with
             | Some _ -> collect (reference :: acc) rest
             | None when Option.is_some
                 (Verification_collaboration_evidence.board_image_reference reference) ->
                 collect (reference :: acc) rest
             | None -> Error "evidence_refs accepts board:, task:, or board-image: references")
        | _ -> Error "evidence_refs must contain strings" in
      collect [] rows
  | _ -> Error "evidence_refs must be a list"

type goal_refusal = { code : error_code; message : string }

type proof_request_error =
  | Store of Goal_store.write_error
  | Refused of goal_refusal

let refuse code message = { code; message }

let refusal_of_evidence_error (failure : Verification_collaboration_evidence.capture_error) =
  let code =
    match failure.cause with
    | Verification_collaboration_evidence.Invalid_request _ -> Validation_error
    | Access_denied _ -> Permission_denied
    | Source_unavailable _ -> Not_found
    | Storage_failed _ -> Internal_error
  in
  refuse code (Verification_collaboration_evidence.capture_error_to_string failure)
;;

let capture_goal_evidence config = function
  | None -> Ok None
  | Some references ->
      Verification_collaboration_evidence.capture ~config
        ~authority:Verification_collaboration_evidence.Goal_workspace ~references
      |> Result.map Option.some
      |> Result.map_error refusal_of_evidence_error

let mark_proof_pending ?request_id ?submitted_evidence config ~goal_id goal =
  Goal_verification.mark_proof_pending ?request_id ?submitted_evidence config ~goal_id
    ~criterion:(Goal_store.criterion_of_goal goal)
  |> Result.map_error (refuse Internal_error)
;;

let remove_uncommitted_goal_images config ~goal_id ~request_id =
  (* Re-read the primary after a write error. A committed request can still
     need its files, and an unavailable ledger cannot prove it is absent. *)
  let absent = match Goal_verification.get_record_authoritative config ~goal_id with
    | Error _ -> false
    | Ok None -> true
    | Ok (Some record) ->
      match record.completion with
      | Completion_idle -> true
      | Proof_pending pending -> pending.request_id <> request_id
      | Proof_proven verdict | Proof_refuted verdict | Human_confirmed (verdict, _) ->
        verdict.request_id <> request_id in
  if absent then
    match Workspace_verification_store.delete_filed_bodies
        ~base_path:config.Workspace.base_path ~request_id with
    | Ok () -> ()
    | Error msg -> Log.Misc.warn "could not remove uncommitted Goal proof images: %s" msg
;;

(* A Verifying retry can wake the existing request, but replacing its source
   snapshot would create a new identity while the old review may still run. *)
let preserve_pending_evidence config evidence_refs (record : Goal_verification.record) =
  let different () = Error (refuse Conflict
    "the active proof request has different evidence; its earlier review may still be active") in
  let has_image = List.exists (function
    | Workspace_verification_store.Evidence_artifact_binary _ -> true
    | Evidence_invalid_reference | Evidence_note _ | Evidence_artifact _
    | Evidence_artifact_body _ | Evidence_artifact_unreadable _
    | Evidence_check _ | Evidence_collaboration _ -> false) record.submitted_evidence in
  match evidence_refs with
  | None -> Ok ()
  | Some refs when has_image ->
    let recorded_refs = List.filter_map (function
      | Workspace_verification_store.Evidence_collaboration { reference; _ }
      | Evidence_artifact_binary { reference; _ } -> Some reference
      | Evidence_invalid_reference | Evidence_note _ | Evidence_artifact _
      | Evidence_artifact_body _ | Evidence_artifact_unreadable _
      | Evidence_check _ -> None) record.submitted_evidence in
    if List.sort_uniq String.compare refs = List.sort String.compare recorded_refs
    then Ok () else different ()
  | Some refs when List.exists (fun reference -> Option.is_some
      (Verification_collaboration_evidence.board_image_reference reference)) refs -> different ()
  | Some _ ->
    Result.bind (capture_goal_evidence config evidence_refs) (function
      | None -> Ok ()
      | Some submitted when submitted = record.submitted_evidence -> Ok ()
      | Some _ -> different ())
;;

(* A refusal travels in the transaction's result with the goal unchanged, so
   [Goal_store.transact_goal] writes nothing and the refusal keeps its code
   instead of becoming [Goal_store.Rejected]'s string. *)
let transact_or_refuse ?effects config ~goal_id decide =
  match
    Goal_store.transact_goal ?effects:(Option.map (fun make goal -> function
      | Ok result -> make goal result | Error _ -> []) effects) config ~goal_id (fun goal ->
      match decide goal with
      | Ok (updated, result) -> Ok (updated, Ok result)
      | Error refusal -> Ok (goal, Error refusal))
  with
  | Error error -> Error (Store error)
  | Ok (_, Error refusal) -> Error (Refused refusal)
  | Ok (goal, Ok result) -> Ok (goal, result)
;;

let proof_request_failure ~tool_name ~start_time = function
  | Store (Goal_store.Store_unavailable unavailable) ->
    unavailable_result ~tool_name ~start_time unavailable
  | Store (Goal_store.Goal_not_found _ as error) ->
    error_result_typed ~tool_name ~start_time ~code:Not_found
      (Goal_store.write_error_to_string error)
  | Store (Goal_store.Goal_identity_ambiguous _ as error) ->
    error_result_typed ~tool_name ~start_time ~code:Conflict
      (Goal_store.write_error_to_string error)
  | Store (Goal_store.Rejected _ | Goal_store.Persist_failed _ as error) ->
    error_result_typed ~tool_name ~start_time ~code:Internal_error
      (Goal_store.write_error_to_string error)
  | Refused { code; message } -> error_result_typed ~tool_name ~start_time ~code message
;;

(* The phase comes from [Goal_phase.decide_transition], so a proof request
   and a completion request cannot disagree on where the goal goes. Only a goal
   that now enters [Verifying] gets a pending proof. Its phase event is an
   audit intent in the same Goal write, so an append the ledger refuses now is
   delivered later from the outbox. *)
let request_current_proof_bound ?evidence_refs ?expected_verification config ~goal_id ~actor =
  let effects _goal _ = [ action_row ~actor Goal_phase.Public_action.Request_complete ] in
  transact_or_refuse ~effects config ~goal_id (fun goal ->
    let open Result.Syntax in
    let* () = match expected_verification with
      | None -> Ok ()
      | Some expected ->
        let* record = Goal_verification.get_record_authoritative config ~goal_id
          |> Result.map_error (refuse Internal_error) in
        if matches_expected_verification expected goal record then Ok ()
        else Error (refuse Conflict "The Goal or verification request changed; refresh before requesting completion") in
    match Goal_phase.decide_transition ~phase:goal.phase ~action:Goal_phase.Request_complete with
    | Ok (Goal_phase.Move_to (Goal_phase.Verifying as phase)) ->
      let* () = Goal_verification.check_authority_backend config
        |> Result.map_error (fun error ->
             refuse Internal_error (Goal_verification.authority_backend_error_to_string error)) in
      let* request_id, submitted_evidence =
        match evidence_refs with
        | Some refs when List.exists (fun reference -> Option.is_some
            (Verification_collaboration_evidence.board_image_reference reference)) refs ->
          let request_id = Random_id.hex ~bytes:16 in
          let+ items = Verification_collaboration_evidence.capture_goal ~config
              ~request_id ~references:refs
            |> Result.map_error refusal_of_evidence_error in
          Some request_id, Some items
        | _ ->
          let+ items = capture_goal_evidence config evidence_refs in
          None, items in
      (match mark_proof_pending ?request_id ?submitted_evidence config ~goal_id goal with
       | Ok record -> Ok ({ goal with phase }, record)
       | Error _ as error ->
         Option.iter (fun request_id -> remove_uncommitted_goal_images config ~goal_id ~request_id)
           request_id;
         error)
    | Ok (Goal_phase.Already Goal_phase.Verifying) ->
      Error (refuse Conflict "The Goal changed before this completion request; refresh before retrying")
    | Ok (Goal_phase.Move_to
            ( Goal_phase.Executing | Goal_phase.Awaiting_confirmation | Goal_phase.Completed
            | Goal_phase.Dropped | Goal_phase.Paused _ | Goal_phase.Blocked _ )
         | Goal_phase.Already
             ( Goal_phase.Executing | Goal_phase.Awaiting_confirmation | Goal_phase.Completed
             | Goal_phase.Dropped | Goal_phase.Paused _ | Goal_phase.Blocked _ ))
    | Error _ ->
      Error (refuse Precondition_failed "goal is not requesting verification"))
;;

let recover_current_proof config ~goal_id =
  let effects _goal (_, verdict) = Option.to_list (Option.map proof_row verdict) in
  Goal_store.transact_goal ~effects config ~goal_id (fun goal ->
    match goal.phase with
    | Goal_phase.Verifying ->
        Result.bind (Goal_verification.get_record_authoritative config ~goal_id) (fun record ->
          match Goal_verification.classify_verifying_record ~goal record with
          | Goal_verification.Current_verdict (_, verdict) ->
              Result.map (fun updated -> updated, (false, Some verdict))
                (apply_committed_verdict goal verdict)
          | Goal_verification.Current_pending _ -> Ok (goal, (true, None))
          | Goal_verification.Unavailable_request issue ->
              Error (Goal_verification.verifying_issue_to_string issue))
    | Goal_phase.Awaiting_confirmation | Goal_phase.Executing | Goal_phase.Completed | Goal_phase.Dropped
    | Goal_phase.Paused _ | Goal_phase.Blocked _ ->
        Ok (goal, (false, None)))
  |> Result.map (fun (_, (rearmed, verdict)) ->
       (match verdict with None -> () | Some _ -> ignore (deliver_goal_effects config));
       rearmed)
;;

(* A repeated [request_complete] on [Verifying] wakes the same pending request
   or reconciles its committed verdict. An unavailable or inconsistent record
   does not prove that an earlier review ended, so it cannot create a new ID. *)
let answer_verifying_repeat ?evidence_refs ?expected_verification ~tool_name ~start_time (ctx : context) ~goal_id ~action =
  let effects _goal (_, reconciled) =
    Option.to_list (Option.map (fun (verdict, _) -> proof_row verdict) reconciled) in
  let result = transact_or_refuse ~effects ctx.config ~goal_id (fun goal ->
    Result.bind
      (Goal_verification.get_record_authoritative ctx.config ~goal_id
       |> Result.map_error (refuse Internal_error))
      (fun record ->
        if Option.exists (fun expected -> not (matches_expected_verification expected goal record)) expected_verification then
          Error (refuse Conflict "The Goal or verification request changed; refresh before retrying")
        else match Goal_phase.decide_transition ~phase:goal.phase ~action with
        | Error detail -> Error (refuse Conflict detail)
        | Ok (Goal_phase.Move_to
                (Goal_phase.Executing | Goal_phase.Verifying | Goal_phase.Awaiting_confirmation
                | Goal_phase.Completed | Goal_phase.Dropped | Goal_phase.Paused _ | Goal_phase.Blocked _))
        | Ok (Goal_phase.Already
                (Goal_phase.Executing | Goal_phase.Dropped | Goal_phase.Paused _ | Goal_phase.Blocked _)) ->
            Error (refuse Conflict "The Goal changed before this verification retry; refresh before requesting completion")
        | Ok (Goal_phase.Already (Goal_phase.Awaiting_confirmation | Goal_phase.Completed)) ->
            if Option.is_some evidence_refs then
              Error (refuse Precondition_failed "this Goal has no active proof request that can accept evidence_refs")
            else Ok (goal, (record, None))
        | Ok (Goal_phase.Already Goal_phase.Verifying) ->
          match Goal_verification.classify_verifying_record ~goal record with
          | Goal_verification.Current_verdict (record, verdict) ->
              if Option.is_some evidence_refs then
                Error
                  (refuse Validation_error
                     "proof result is already committed; reconcile it without evidence_refs before submitting new evidence")
              else
              let proof_action = match verdict.outcome with
                | Goal_verification.Proven -> Goal_phase.Record_proof_proven
                | Goal_verification.Refuted _ -> Goal_phase.Record_proof_refuted in
              (match Goal_phase.decide_transition ~phase:goal.phase ~action:proof_action with
               | Ok (Goal_phase.Move_to phase) ->
                   Ok (goal_after_proof goal phase, (Some record, Some (verdict, record)))
               | Ok (Goal_phase.Already _) ->
                   Error (refuse Internal_error "proof reconciliation did not name a transition")
               | Error detail -> Error (refuse Conflict detail))
          | Goal_verification.Current_pending (record, _, _) ->
              Result.map (fun () -> goal, (Some record, None))
                (preserve_pending_evidence ctx.config evidence_refs record)
          | Goal_verification.Unavailable_request issue ->
              Error (refuse Conflict (Goal_verification.verifying_issue_to_string issue)))) in
  match result with
  | Error error -> proof_request_failure ~tool_name ~start_time error
  | Ok (goal, (record, reconciled)) ->
      let retry = match goal.phase, record with
        | Goal_phase.Verifying, Some {Goal_verification.completion=Proof_pending {request_id; _}; _} ->
          (* The review is asked for as the retry ends, however it ends. The retry keeps
             the next attempt and then reads it back, and a turn that is stopped or a read
             that fails between the two would leave an attempt that nobody was asked to
             review. A refusal that is sure to come before anything is kept asks for none,
             because asking also ends the wait of a review that is to be tried later. *)
          let kept_nothing = ref false in
          let refused code detail = kept_nothing := true; Refused (refuse code detail) in
          Fun.protect ~finally:(fun () ->
            if not !kept_nothing then notify_goal_verification_pending ctx ~goal_id) (fun () ->
          let store = Lane_addon_store.of_config ctx.config in
          Goal_verifier_worker.request_retry ~store
            ~authority:(fun () -> Verification_authority_tools.create_goal_review ~config:ctx.config ~goal_id)
            ~installation_id:Goal_verifier_worker.host_installation_id
            ~package_id:Goal_verifier_worker.host_package_id ~goal_id ~request_id
            ~requested_by:ctx.agent_name ~new_run:(fun () ->
              {Goal_verifier_worker.run_id=Random_id.uuid_v7 (); started_at=Time_compat.now ()})
          |> Result.map_error (function
            | Goal_verifier_worker.Execution_pending detail -> refused Conflict detail
            (* Both are found before this request stages a next attempt, so
               the refusal is definite. *)
            | Goal_verifier_worker.Question_changed as error ->
              refused Conflict (Goal_verifier_worker.error_to_string error)
            | Goal_verifier_worker.Authority_unavailable _ as error ->
              refused Internal_error
                ("Goal retry not staged: " ^ Goal_verifier_worker.error_to_string error)
            | (Goal_verifier_worker.Store_unavailable _ | Original_invalid _ | Destination_mismatch _
              | Authority_changed _ | Owner_exited) as error ->
              Refused (refuse Internal_error
                ("Goal retry publication unconfirmed: " ^ Goal_verifier_worker.error_to_string error))))
        | (Goal_phase.Executing | Awaiting_confirmation | Completed | Dropped | Paused _ | Blocked _), _
        | Verifying, (None | Some {completion=(Completion_idle | Proof_proven _ | Proof_refuted _ | Human_confirmed _); _}) -> Ok () in
      (match retry with
       | Error error -> proof_request_failure ~tool_name ~start_time error
       | Ok () ->
      let delivery = deliver_goal_effects ctx.config in
      (match reconciled with
       | None -> already_goal_response ~tool_name ~start_time ~goal_id ~action
           ~phase:goal.phase goal record
       | Some (_, proof_record) ->
           ok_result ~tool_name ~start_time
             [ "goal_id", `String goal_id; "action", `String (Goal_phase.action_to_string action)
             ; "noop", `Bool false; "reconciled", `Bool true; "effect_delivery", delivery
             ; "phase", Goal_phase.to_yojson goal.phase; "goal", Goal_store.goal_to_yojson goal
             ; "verification", Goal_verification.record_to_yojson_for_goal ~goal proof_record ]))
;;

(* The drop and its audit intent share the Goal transaction. Decide from the
   locked row, including its current review metadata, rather than applying a
   phase calculated from the earlier tool-level read. Delivery is retryable
   even when a subsequent call finds the Goal already dropped. The reason
   becomes the Goal's review note. *)
let finish_goal_drop ~actor ~tool_name ~start_time (ctx : context) ~goal_id ~reason =
  let effects _goal changed =
    if changed then [ action_row ~actor Goal_phase.Public_action.Drop ] else [] in
  match Goal_store.transact_goal ~effects ctx.config ~goal_id (fun goal ->
    match Goal_phase.decide_transition ~phase:goal.phase ~action:Goal_phase.Drop with
    | Error detail -> Error detail
    | Ok (Goal_phase.Already _) -> Ok (goal, false)
    | Ok (Goal_phase.Move_to phase) ->
        Ok ({ goal with phase; last_review_note = Some reason
                      ; last_review_at = Some (Masc_domain.now_iso ()) }, true)) with
  | Error (Goal_store.Store_unavailable unavailable) ->
      unavailable_result ~tool_name ~start_time unavailable
  | Error (Goal_store.Goal_not_found _ as error) ->
      error_result_typed ~tool_name ~start_time ~code:Not_found
        (Goal_store.write_error_to_string error)
  | Error (Goal_store.Goal_identity_ambiguous _ as error) ->
      error_result_typed ~tool_name ~start_time ~code:Conflict
        (Goal_store.write_error_to_string error)
  | Error (Goal_store.Rejected detail) ->
      error_result_typed ~tool_name ~start_time ~code:Conflict detail
  | Error (Goal_store.Persist_failed _ as error) ->
      error_result_typed ~tool_name ~start_time ~code:Internal_error
        (Goal_store.write_error_to_string error)
  | Ok (goal, changed) ->
      if changed then notify_goal_verification_abandoned ctx ~goal_id;
      let delivery = deliver_goal_effects ctx.config in
      ok_result ~tool_name ~start_time
        [ "goal_id", `String goal_id
        ; "action", `String (Goal_phase.action_to_string Goal_phase.Drop)
        ; "noop", `Bool (not changed)
        ; "phase", Goal_phase.to_yojson goal.phase
        ; "goal", Goal_store.goal_to_yojson goal
        ; "effect_delivery", delivery ]
;;

(* The reopened phase and its archive and phase rows share the single Goal
   write: [Goal_verification.reopen_goal] queues [goal_proof_reopened] ahead
   of the reopened [goal_phase] row in the Goal outbox at that revision, so
   reopen succeeds even while the audit ledger refuses appends, and repeated
   reopen drains the outbox as a lifecycle no-op (#53259). *)
let finish_goal_reopen ~actor ~tool_name ~start_time (ctx : context) ~note goal =
  let goal_id = goal.Goal_store.id in
  match Goal_verification.reopen_goal ctx.config ~goal_id ~actor ~note with
  | Error msg -> error_result_typed ~tool_name ~start_time ~code:Internal_error msg
  | Ok (goal, outcome, phase_changed) ->
    let verification, proof_reset =
      match outcome with
      | Goal_verification.Proof_unchanged record -> record, false
      | Goal_verification.Proof_reset record -> Some record, true
    in
    if phase_changed then notify_goal_verification_abandoned ctx ~goal_id;
    let delivery = deliver_goal_effects ctx.config in
    if not phase_changed && not proof_reset then
      already_goal_response ~effect_delivery:delivery ~tool_name ~start_time ~goal_id
        ~action:Goal_phase.Reopen ~phase:goal.phase goal verification
    else
      ok_result ~tool_name ~start_time
        ([ "goal_id", `String goal_id
         ; "action", `String (Goal_phase.action_to_string Goal_phase.Reopen)
         ; "noop", `Bool false
         ; "goal", Goal_store.goal_to_yojson goal
         ; "effect_delivery", delivery
         ]
         @ match verification with
           | None -> []
           | Some record -> [ "verification", Goal_verification.record_to_yojson_for_goal ~goal record ])
;;

(* Suspension decisions use the current complete lifecycle under the same
   Goal lock as proof commits and criterion edits. Linked Tasks are untouched. *)
let finish_goal_suspension ~actor ~tool_name ~start_time (ctx : context) ~goal_id
    ~public_action ~note =
  let action = Goal_phase.Public_action.to_action public_action in
  let effects _goal changed = if changed then [ action_row ~actor public_action ] else [] in
  match Goal_store.transact_goal ~effects ctx.config ~goal_id (fun goal ->
      match Goal_phase.decide_transition ~phase:goal.phase ~action with
      | Error detail -> Error detail
      | Ok (Goal_phase.Already _) -> Ok (goal, false)
      | Ok (Goal_phase.Move_to phase) ->
          let last_review_note, last_review_at = match note with
            | None -> goal.last_review_note, goal.last_review_at
            | Some text -> Some text, Some (Masc_domain.now_iso ()) in
          Ok ({ goal with phase; last_review_note; last_review_at }, true)) with
  | Error (Goal_store.Store_unavailable unavailable) -> unavailable_result ~tool_name ~start_time unavailable
  | Error ((Goal_store.Goal_not_found _ | Goal_store.Goal_identity_ambiguous _ | Goal_store.Rejected _ | Goal_store.Persist_failed _) as error) ->
      error_result_typed ~tool_name ~start_time ~code:Conflict
        (Goal_store.write_error_to_string error)
  | Ok (goal, changed) ->
      (* An explicit restore re-arms verification even on a repeated delivery.
         The daemon binds again under the Goal lock before admitting work. *)
      (match action, goal.phase with
       | (Goal_phase.Resume | Goal_phase.Unblock), Goal_phase.Verifying ->
           notify_goal_verification_pending ctx ~goal_id
       | ((Goal_phase.Resume | Goal_phase.Unblock), (Goal_phase.Executing | (Goal_phase.Awaiting_confirmation | (Goal_phase.Completed | (Goal_phase.Dropped | (Goal_phase.Paused _ | Goal_phase.Blocked _))))))
       | ((Goal_phase.Request_complete | (Goal_phase.Drop | (Goal_phase.Reopen | (Goal_phase.Pause | (Goal_phase.Block | (Goal_phase.Record_proof_proven | (Goal_phase.Confirm_completion | Goal_phase.Record_proof_refuted))))))), _) -> ());
      let delivery = deliver_goal_effects ctx.config in
      ok_result ~tool_name ~start_time
        [ "goal_id", `String goal_id; "action", `String (Goal_phase.action_to_string action)
        ; "noop", `Bool (not changed); "effect_delivery", delivery
        ; "goal", Goal_store.goal_to_yojson goal ]
;;

let finish_goal_request_complete ?evidence_refs ?expected_verification
    ~actor ~tool_name ~start_time (ctx : context) ~goal_id ~action =
  match request_current_proof_bound ?evidence_refs ?expected_verification
      ctx.config ~goal_id ~actor with
  | Error error -> proof_request_failure ~tool_name ~start_time error
  | Ok (updated_goal, record) ->
    notify_goal_verification_pending ctx ~goal_id;
    let delivery = deliver_goal_effects ctx.config in
    ok_result ~tool_name ~start_time
      [ "goal_id", `String goal_id
      ; "action", `String (Goal_phase.action_to_string action)
      ; "goal", Goal_store.goal_to_yojson updated_goal
      ; "verification", Goal_verification.record_to_yojson_for_goal ~goal:updated_goal record
      ; "effect_delivery", delivery ]
;;

(* A transition targets the ID the caller supplied. The shared string
   validator trims input, which could otherwise redirect a stored legacy ID
   to a different Goal before the transaction checks its identity. *)
let validate_transition_goal_id = function
  | `Assoc fields ->
    (match List.filter (fun (key, _) -> String.equal key "goal_id") fields with
     | [_, `String raw] ->
       (match Goal_store.validate_goal_id raw with
        | Ok () | Error Goal_store.Goal_id_blank -> Ok ()
        | Error (Goal_id_padded _ as error) -> Error (Goal_store.goal_id_error_to_string error))
     | _ :: _ :: _ -> Error "goal_id must occur exactly once"
     (* Leave missing or non-string fields to the standard field validator. *)
     | [] | [_] -> Ok ())
  | `Null | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `String _ -> Ok ()
;;

let handle_goal_transition_validated ~actor ~tool_name ~start_time (ctx : context) args
    : Tool_result.result =
  match validate_transition_goal_id args, parse_goal_evidence_refs args, parse_expected_verification args with
  | Error detail, _, _ | Ok (), Error detail, _ | Ok (), _, Error detail ->
    error_result_typed ~effect_disposition:Tool_result.Proven_pre_effect
      ~tool_name ~start_time ~code:Validation_error detail
  | Ok (), Ok evidence_refs, Ok expected_verification ->
  match
    ( validate_string_required args "goal_id"
    , parse_optional_transition_action args "action" )
  with
  | Error err, _ | _, Error err ->
    validation_error_result ~tool_name ~start_time [ err ]
  | Ok _, Ok (Some public_action)
      when Option.is_some evidence_refs && public_action <> Goal_phase.Public_action.Request_complete ->
      error_result_typed ~tool_name ~start_time ~code:Validation_error
        "evidence_refs is only accepted for request_complete"
  | Ok _, Ok (Some public_action)
      when Option.is_some expected_verification && public_action <> Goal_phase.Public_action.Request_complete ->
      error_result_typed ~tool_name ~start_time ~code:Validation_error
        "expected_verification is only accepted for request_complete"
  | Ok goal_id, Ok (Some public_action) ->
    let action = Goal_phase.Public_action.to_action public_action in
    let note = get_string_opt args "note" in
    (* A drop records why in the Goal's review note. *)
    let drop () = match Option.map String.trim note with
      | Some reason when not (String.equal reason "") ->
          finish_goal_drop ~actor ~tool_name ~start_time ctx ~goal_id ~reason
      | Some _ | None ->
          error_result_typed ~tool_name ~start_time ~code:Validation_error
            "drop needs a note that says why the Goal is dropped: it becomes the Goal's review note" in
    (match public_action with
     | Goal_phase.Public_action.Pause | Goal_phase.Public_action.Resume
     | Goal_phase.Public_action.Block | Goal_phase.Public_action.Unblock ->
         finish_goal_suspension ~actor ~tool_name ~start_time ctx ~goal_id ~public_action ~note
     | Goal_phase.Public_action.Request_complete when Option.is_some expected_verification ->
         (match expected_verification with
          | Some ({phase=Expect_executing; _} as expected) ->
            finish_goal_request_complete ?evidence_refs ~expected_verification:expected
              ~actor ~tool_name ~start_time ctx ~goal_id ~action
          | Some ({phase=Expect_verifying; _} as expected) ->
            answer_verifying_repeat ?evidence_refs ~expected_verification:expected
              ~tool_name ~start_time ctx ~goal_id ~action
          | None -> error_result_typed ~tool_name ~start_time ~code:Internal_error
              "completion binding disappeared")
     | Goal_phase.Public_action.Request_complete | Goal_phase.Public_action.Drop | Goal_phase.Public_action.Reopen ->
    (match Goal_store.find_goal ctx.config ~goal_id with
     | Goal_store.Goal_absent ->
       error_result_typed ~tool_name ~start_time ~code:Not_found "goal not found"
     (* A store this build cannot read is never "goal not found": it
        answers the typed Unavailable envelope. *)
     | Goal_store.Store_unavailable unavailable ->
       unavailable_result ~tool_name ~start_time unavailable
     | Goal_store.Goal_found goal when Option.is_some evidence_refs &&
         (match goal.Goal_store.phase with
          | Goal_phase.Executing | Goal_phase.Verifying -> false
          | Goal_phase.Awaiting_confirmation | Goal_phase.Completed | Goal_phase.Dropped
    | Goal_phase.Paused _ | Goal_phase.Blocked _ -> true) ->
       (* The phase decides this, not the arguments. *)
       error_result_typed ~tool_name ~start_time ~code:Precondition_failed
         "this Goal has no active proof request that can accept evidence_refs"
     | Goal_store.Goal_found goal ->
       (match Goal_phase.decide_transition ~phase:goal.phase ~action with
        | Error msg ->
          error_result_typed ~tool_name ~start_time ~code:Conflict msg
        (* The goal already occupies the phase this public lifecycle request
           targets. Verifier verdicts cannot enter this branch because they
           are absent from [Goal_phase.Public_action]. *)
        | Ok (Goal_phase.Already phase) ->
          (match public_action with
           | Goal_phase.Public_action.Request_complete ->
             (match phase with
              | Goal_phase.Verifying ->
                answer_verifying_repeat ?evidence_refs
                  ~tool_name ~start_time ctx ~goal_id ~action
              | Goal_phase.Awaiting_confirmation
              | Goal_phase.Executing
              | Goal_phase.Completed
              | Goal_phase.Dropped | Goal_phase.Paused _ | Goal_phase.Blocked _ ->
                already_goal_response
                  ~tool_name ~start_time ~goal_id ~action ~phase goal None)
           | Goal_phase.Public_action.Reopen ->
             finish_goal_reopen ~actor ~tool_name ~start_time ctx ~note goal
           | Goal_phase.Public_action.Pause | Goal_phase.Public_action.Resume
           | Goal_phase.Public_action.Block | Goal_phase.Public_action.Unblock ->
             finish_goal_suspension ~actor ~tool_name ~start_time ctx ~goal_id ~public_action ~note
           | Goal_phase.Public_action.Drop ->
             drop ())
        | Ok (Goal_phase.Move_to _) ->
          (match public_action with
           | Goal_phase.Public_action.Request_complete ->
                (* Executing -> Verifying: persist the proof
                   request BEFORE the phase write — if the ledger write fails
                   the phase does not move, so a crash between the two leaves a
                   request the verifier can still pick up.

                   Nothing is consulted here to decide whether the request is
                   allowed. Asking to be judged is not a claim; the judgement is
                   the verdict, and refusing the request only hides the goal
                   from the thing that would judge it. *)
                   finish_goal_request_complete ?evidence_refs ~actor ~tool_name ~start_time ctx ~goal_id ~action
           | Goal_phase.Public_action.Reopen ->
                finish_goal_reopen ~actor ~tool_name ~start_time ctx ~note goal
           | Goal_phase.Public_action.Pause | Goal_phase.Public_action.Resume
           | Goal_phase.Public_action.Block | Goal_phase.Public_action.Unblock ->
             finish_goal_suspension ~actor ~tool_name ~start_time ctx ~goal_id ~public_action ~note
           | Goal_phase.Public_action.Drop ->
                drop ()))))
  | Ok _, Ok None ->
    validation_error_result
      ~tool_name
      ~start_time
      [ { field = "action"
        ; constraint_violated = Required
        ; message = "action is required"
        ; expected = Some "string"
        ; received = None
        }
      ]
;;

let handle_goal_transition = with_expected_workspace handle_goal_transition_validated

(* The completed phase and its audit intent share the Goal write: [effects]
   names the row only when the confirmation moves the phase, so a repeated
   confirmation adds none. The outbox is drained before returning, also for
   a repeated confirmation that finds the Goal already completed, so an event
   the ledger refused earlier is delivered then. *)
let confirm_completion ?after_confirmation config ~goal_id ~operator_id
    ~request_id ~verification_run_id ~criterion_revision =
  (* The operator the confirmation ledger kept is the actor, also when a
     retry after a crash names another operator. *)
  let effects _goal (confirming_operator, moved) =
    if moved then
      [ Goal_event_row.Phase_changed
          (Goal_event_row.Completion_confirmed
             { operator_id = confirming_operator; request_id; verification_run_id }) ]
    else []
  in
  Goal_store.transact_goal ~effects config ~goal_id (fun goal ->
    let open Result.Syntax in
    let* record = Goal_verification.get_record_authoritative config ~goal_id in
    let* verdict = match record with
      | Some {Goal_verification.completion =
          (Goal_verification.Proof_proven verdict | Goal_verification.Human_confirmed (verdict, _)); _}
        when Goal_store.criterion_equal verdict.criterion (Goal_store.criterion_of_goal goal)
          && String.equal goal.criterion_revision criterion_revision
          && String.equal verdict.request_id request_id
          && String.equal verdict.verification_run_id verification_run_id -> Ok verdict
      | Some { completion = (Goal_verification.Completion_idle | (Goal_verification.Proof_pending _ | Goal_verification.Proof_refuted _));_}
      | None | Some {completion=(Proof_proven _|Human_confirmed (_, _)); _ } -> Error "confirmation must name the current proven criterion, request and verifier run" in
    let* transition = Goal_phase.decide_transition ~phase:goal.phase ~action:Goal_phase.Confirm_completion in
    let* record = Goal_verification.record_human_confirmation config ~goal_id verdict ~operator_id in
    let* stored_verdict, confirmation = match record.Goal_verification.completion with
      | Goal_verification.Human_confirmed (stored, confirmation) -> Ok (stored, confirmation)
      | Goal_verification.Completion_idle | Goal_verification.Proof_pending _
      | Goal_verification.Proof_proven _ | Goal_verification.Proof_refuted _ -> Error "confirmation store did not retain operator authority" in
    let confirming_operator = confirmation.Goal_verification.operator_id in
    let* () = match after_confirmation with
      | Some step -> step goal stored_verdict confirmation
      | None -> Ok () in
    let updated, moved = match transition with
      | Goal_phase.Move_to phase ->
          { goal with phase; last_review_at = Some (Masc_domain.now_iso ()) }, true
      | Goal_phase.Already _ -> goal, false in
    Ok (updated, (confirming_operator, moved)))
  |> Result.map (fun (goal, _) ->
    ignore (deliver_goal_effects config);
    goal)
