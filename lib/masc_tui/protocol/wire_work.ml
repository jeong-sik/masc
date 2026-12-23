open Masc_tui_core
open Json_decode_fields
open Wire_common

let ( let* ) = Result.bind

let planning_path = Planning_graphql_query.get_path
let execution_tasks_path = Tasks_graphql_query.get_path
let goal_confirmation_path = "/api/v1/goals/confirmation"

let goal_confirmation_get_path ~goal_id =
  goal_confirmation_path ^ "?goal_id=" ^ percent_encode (String.trim goal_id)

let task_link_goal_path ~task_id =
  "/api/v1/tasks/" ^ percent_encode (String.trim task_id) ^ "/link-goal"

let verification_requests_path ~view ~limit ~offset =
  Verification_requests_graphql_query.get_path
    ~view:
      (match view with
       | `Pending -> Verification_requests_graphql_t.Requests_awaiting
       | `All -> Verification_requests_graphql_t.Requests_all)
    ~limit:(max 1 limit) ~offset:(max 0 offset)

let verification_verdict_path = "/api/v1/verification/verdict"

(* Active schedules only: the Keepers list reads each keeper's next due time
   from this list, and ended one-shot rows outnumber live ones by about
   twenty to one, so a mixed first page leaves most keepers out. *)
let schedules_path ?cursor () =
  Scheduled_automation_page_graphql_query.get_path ~active_only:true
    ~payload_target:None ~cursor

let keeper_asks_path ?keeper ?(include_resolved = false) () =
  Keeper_asks_graphql_query.get_path ~keeper ~include_resolved

let keeper_ask_answer_path = "/api/v1/keepers/ask-answer"
let keeper_tool_approvals_path = Keeper_tool_approvals_graphql_query.get_path
let keeper_tool_approval_path = "/api/v1/keepers/tool-approval"
let gate_path = Dashboard_gate_graphql_query.get_path
let gate_resolve_path = "/api/v1/dashboard/gate/resolve"
let gate_mode_path = "/api/v1/dashboard/gate/mode"
let gate_external_mode_path = "/api/v1/dashboard/gate/external-mode"
let gate_rules_delete_path = "/api/v1/dashboard/gate/rules/delete"
let gate_retry_path = "/api/v1/dashboard/gate/retry"

let gate_tool_events_path ?(window_minutes = 60) () =
  Gate_tool_events_graphql_query.get_path ~window_minutes:(max 1 window_minutes)

let keeper_tool_approval_mode_path = "/api/v1/keepers/tool-approval-mode"
let tool_approval_modes_path = Keeper_tool_approval_modes_graphql_query.get_path
let hitl_late_approval_attempts_path =
  Keeper_late_approval_attempts_graphql_query.get_path
let hitl_late_approval_restore_path =
  "/api/v1/keepers/hitl/late-approval-restore"

let hitl_approval_recover_path ~approval_id =
  Printf.sprintf "/api/v1/keepers/hitl/approvals/%s/recover"
    (percent_encode (String.trim approval_id))

let candle_ledger_path ?limit () =
  let limit = Option.map (fun n -> max 1 n) limit in
  Candle_ledger_graphql_query.get_path ~limit

type goal_resumable =
  | Resume_executing
  | Resume_verifying
  | Resume_awaiting_confirmation

type goal_phase =
  | Executing
  | Verifying
  | Awaiting_confirmation
  | Completed
  | Dropped
  | Paused of goal_resumable
  | Blocked of goal_resumable

type goal_action =
  | Request_complete
  | Drop
  | Reopen
  | Pause
  | Resume
  | Block
  | Unblock

type goal_criterion_verdict =
  | Criterion_pending
  | Criterion_valid
  | Criterion_invalid of string
  | Criterion_unavailable of string

type goal = {
  id : string;
  title : string;
  phase : goal_phase;
  priority : int;
  due_date : string option;
  measure : string;
  procedure : string;
  criterion_revision : string option;
  criterion_verdict : goal_criterion_verdict;
  last_review_note : string option;
  last_review_at : string option;
  created_at : string option;
  updated_at : string option;
  linked_task_count : int Observed.t;
}

type expected_workspace = {
  base_path : string;
  masc_root : string;
}

type goal_confirmation_request = {
  goal_id : string;
  criterion_revision : string;
  request_id : string;
  verification_run_id : string;
  expected_workspace : expected_workspace;
  expected_operator_id : string;
  expected_runtime_instance_id : string;
}

type goal_confirmation_proof_state =
  | Proof_proven
  | Human_confirmed
  | Proof_pending
  | Proof_no_record
  | Proof_state_other of string

let goal_confirmation_proof_state_to_string = function
  | Proof_proven -> "proof_proven"
  | Human_confirmed -> "human_confirmed"
  | Proof_pending -> "proof_pending"
  | Proof_no_record -> "no_record"
  | Proof_state_other s -> s

type goal_confirmation_proof = {
  goal_id : string;
  criterion_revision : string;
  request_id : string option;
  verification_run_id : string option;
  inspection_operator_id : string;
  state : goal_confirmation_proof_state;
}

let goal_phase_to_string = function
  | Executing -> "executing"
  | Verifying -> "verifying"
  | Awaiting_confirmation -> "awaiting_confirmation"
  | Completed -> "completed"
  | Dropped -> "dropped"
  | Paused _ -> "paused"
  | Blocked _ -> "blocked"

let goal_action_to_string = function
  | Request_complete -> "request_complete"
  | Drop -> "drop"
  | Reopen -> "reopen"
  | Pause -> "pause"
  | Resume -> "resume"
  | Block -> "block"
  | Unblock -> "unblock"

let format_measure_float f =
  if Float.is_integer f && Float.abs f < 1e15 then
    Printf.sprintf "%.0f" f
  else Printf.sprintf "%.6g" f

let nonblank_opt = function
  | None -> None
  | Some s ->
      let trimmed = String.trim s in
      if String.equal trimmed "" then None else Some trimmed

let require_nonblank_str field s =
  let trimmed = String.trim s in
  if String.equal trimmed "" then
    Error (Printf.sprintf "goal.%s must not be blank" field)
  else Ok trimmed

let map_graphql_resumable : Planning_graphql_t.goal_resumable_phase -> goal_resumable =
  function
  | Planning_graphql_t.Resume_executing -> Resume_executing
  | Planning_graphql_t.Resume_verifying -> Resume_verifying
  | Planning_graphql_t.Resume_awaiting_confirmation ->
      Resume_awaiting_confirmation

let map_graphql_goal_phase (p : Planning_graphql_t.goal_phase) =
  match (p.Planning_graphql_t.kind, p.Planning_graphql_t.resume_phase) with
  | Planning_graphql_t.PAUSED, Some r -> Ok (Paused (map_graphql_resumable r))
  | Planning_graphql_t.BLOCKED, Some r -> Ok (Blocked (map_graphql_resumable r))
  | (Planning_graphql_t.PAUSED | Planning_graphql_t.BLOCKED), None ->
      Error "suspended goal requires non-null resumePhase"
  | Planning_graphql_t.EXECUTING, None -> Ok Executing
  | Planning_graphql_t.VERIFYING, None -> Ok Verifying
  | Planning_graphql_t.AWAITING_CONFIRMATION, None -> Ok Awaiting_confirmation
  | Planning_graphql_t.COMPLETED, None -> Ok Completed
  | Planning_graphql_t.DROPPED, None -> Ok Dropped
  | ( ( Planning_graphql_t.EXECUTING
      | Planning_graphql_t.VERIFYING
      | Planning_graphql_t.AWAITING_CONFIRMATION
      | Planning_graphql_t.COMPLETED
      | Planning_graphql_t.DROPPED ),
      Some _ ) ->
      Error "only PAUSED or BLOCKED goals may carry resumePhase"

let map_graphql_measure : Planning_graphql_t.goal_measure -> (string, string) result =
  function
  | Planning_graphql_t.GoalCountMeasure m ->
      let noun = String.trim m.Planning_graphql_t.noun in
      if String.equal noun "" then
        Error "goal.measure.noun must not be blank"
      else Ok (Printf.sprintf "%d %s" m.Planning_graphql_t.total noun)
  | Planning_graphql_t.GoalQuantityMeasure m ->
      if not (Float.is_finite m.Planning_graphql_t.target) then
        Error "goal.measure.target must be finite"
      else
        let unit_s = String.trim m.Planning_graphql_t.unit in
        if String.equal unit_s "" then
          Error "goal.measure.unit must not be blank"
        else
          let dir_sym =
            match m.Planning_graphql_t.direction with
            | Planning_graphql_t.At_least -> ">="
            | Planning_graphql_t.At_most -> "<="
          in
          Ok
            (Printf.sprintf "%s %s %s" dir_sym
               (format_measure_float m.Planning_graphql_t.target)
               unit_s)
  | Planning_graphql_t.GoalDoneWhenMeasure m ->
      let cond = String.trim m.Planning_graphql_t.condition in
      if String.equal cond "" then
        Error "goal.measure.condition must not be blank"
      else Ok cond

let map_graphql_criterion_review (cr : Planning_graphql_t.goal_criterion_review) =
  let first_note primary fallback =
    match nonblank_opt primary with
    | Some s -> s
    | None -> fallback
  in
  match cr with
  | Planning_graphql_t.GoalCriterionReviewUnchecked _
  | Planning_graphql_t.GoalCriterionReviewPending _
  | Planning_graphql_t.GoalCriterionReviewDispatching _
  | Planning_graphql_t.GoalCriterionReviewJudgmentPending _
  | Planning_graphql_t.GoalCriterionReviewDeferred _
  | Planning_graphql_t.GoalCriterionReviewSuperseded _ ->
      Criterion_pending
  | Planning_graphql_t.GoalCriterionReviewViable _ -> Criterion_valid
  | Planning_graphql_t.GoalCriterionReviewNeedsRevision r ->
      Criterion_invalid
        (first_note (Some r.Planning_graphql_t.reason) "criterion rejected")
  | Planning_graphql_t.GoalCriterionReviewUnavailable r ->
      Criterion_unavailable
        (first_note (Some r.Planning_graphql_t.detail) "unavailable")
  | Planning_graphql_t.GoalCriterionReviewExecutionUnknown r ->
      Criterion_unavailable
        (first_note (Some r.Planning_graphql_t.detail) "unavailable")

let map_graphql_goal (g : Planning_graphql_t.goal) : (goal, string) result =
  let* id = require_nonblank_str "goalId" g.Planning_graphql_t.goal_id in
  let* title = require_nonblank_str "title" g.Planning_graphql_t.title in
  let* phase = map_graphql_goal_phase g.Planning_graphql_t.phase in
  let* measure = map_graphql_measure g.Planning_graphql_t.measure in
  let* procedure =
    require_nonblank_str "procedure" g.Planning_graphql_t.procedure
  in
  Ok
    {
      id;
      title;
      phase;
      priority = g.Planning_graphql_t.priority;
      due_date = nonblank_opt g.Planning_graphql_t.due_date;
      measure;
      procedure;
      criterion_revision =
        nonblank_opt (Some g.Planning_graphql_t.criterion_revision);
      criterion_verdict =
        map_graphql_criterion_review g.Planning_graphql_t.criterion_review;
      last_review_note = nonblank_opt g.Planning_graphql_t.last_review_note;
      last_review_at = nonblank_opt g.Planning_graphql_t.last_review_at;
      created_at = nonblank_opt (Some g.Planning_graphql_t.created_at);
      updated_at = nonblank_opt (Some g.Planning_graphql_t.updated_at);
      linked_task_count = Observed.unreported;
    }

let string_of_unavailable_reason :
    Planning_graphql_t.goal_unavailable_reason_kind -> string = function
  | Planning_graphql_t.MISSING_AFTER_INIT -> "MISSING_AFTER_INIT"
  | Planning_graphql_t.UNREADABLE -> "UNREADABLE"
  | Planning_graphql_t.NONREGULAR -> "NONREGULAR"
  | Planning_graphql_t.NOT_JSON -> "NOT_JSON"
  | Planning_graphql_t.SCHEMA_REJECTED -> "SCHEMA_REJECTED"

let string_of_mirror_status :
    Planning_graphql_t.goal_mirror_status_kind -> string = function
  | Planning_graphql_t.MIRROR_ABSENT -> "MIRROR_ABSENT"
  | Planning_graphql_t.MIRROR_UNREADABLE -> "MIRROR_UNREADABLE"
  | Planning_graphql_t.MIRROR_NONREGULAR -> "MIRROR_NONREGULAR"
  | Planning_graphql_t.MIRROR_DECODES -> "MIRROR_DECODES"
  | Planning_graphql_t.MIRROR_REJECTED -> "MIRROR_REJECTED"

let string_of_reset_step : Planning_graphql_t.goal_reset_step_kind -> string =
  function
  | Planning_graphql_t.REPAIR_FIELD -> "REPAIR_FIELD"
  | Planning_graphql_t.RESET_GOAL_STORE -> "RESET_GOAL_STORE"
  | Planning_graphql_t.RESTORE_PERMISSION -> "RESTORE_PERMISSION"
  | Planning_graphql_t.INSPECT_PATH -> "INSPECT_PATH"

let encode_expected_workspace (ws : expected_workspace) =
  `Assoc
    [ ("base_path", `String ws.base_path); ("masc_root", `String ws.masc_root) ]

(* The route refuses a transition that does not name the workspace the
   operator read the Goal from ([validate_goal_workspace] in
   server_routes_http_routes_activity.ml), so the field is not optional. *)
let encode_goal_transition ~goal_id ~action ~note ~expected_workspace =
  let note_field =
    match note with
    | None -> []
    | Some n -> [ ("note", `String n) ]
  in
  `Assoc
    ([
       ("goal_id", `String goal_id);
       ("action", `String (goal_action_to_string action));
     ]
    @ note_field
    @ [ ("expected_workspace", encode_expected_workspace expected_workspace) ])

let encode_goal_confirmation (req : goal_confirmation_request) =
  (* Exact 7-field allowlist enforced by [server_routes_http_routes_verification.ml:204]. *)
  `Assoc
    [
      ("goal_id", `String req.goal_id);
      ("criterion_revision", `String req.criterion_revision);
      ("request_id", `String req.request_id);
      ("verification_run_id", `String req.verification_run_id);
      ("expected_workspace", encode_expected_workspace req.expected_workspace);
      ("expected_operator_id", `String req.expected_operator_id);
      ("expected_runtime_instance_id", `String req.expected_runtime_instance_id);
    ]

(* Decode [GET /api/v1/goals/confirmation?goal_id=...], which returns
   [inspection_operator_id], the full [goal], and the authoritative
   [verification] record. Only the proof fields the confirmation modal
   needs are extracted; anything else is ignored. *)
let decode_goal_confirmation json =
  let* inspection_operator_id =
    required_nonblank_string json "inspection_operator_id"
  in
  let* (goal_json, verification_json) =
    match (member "goal" json, member "verification" json) with
    | (`Assoc _ as g, v) -> Ok (g, v)
    | _ -> Error "goal confirmation requires goal and verification fields"
  in
  let* goal_id = required_nonblank_string goal_json "id" in
  let* criterion_revision =
    match optional_nonblank_string goal_json "criterion_revision" with
    | Ok (Some r) -> Ok r
    | Ok None ->
        (* A Goal without a criterion revision has no proof to name; surface
           it as a decode error rather than prefilling a bogus revision. *)
        Error "goal confirmation requires goal.criterion_revision"
    | Error _ as err -> err
  in
  let state, request_id, verification_run_id =
    match verification_json with
    | `Null -> (Proof_no_record, None, None)
    | `Assoc _ as v -> (
        let completion =
          match member "completion" v with `Assoc _ as c -> c | _ -> v
        in
        match optional_nonblank_string completion "state" with
        | Ok (Some (("proof_proven" | "human_confirmed") as raw_state)) -> (
            let parsed_state =
              if String.equal raw_state "proof_proven" then Proof_proven
              else Human_confirmed
            in
            match member "verdict" completion with
            | `Assoc _ as verdict ->
                let rid = optional_nonblank_string verdict "request_id" in
                let run =
                  optional_nonblank_string verdict "verification_run_id"
                in
                ( parsed_state
                , (match rid with Ok r -> r | Error _ -> None)
                , (match run with Ok r -> r | Error _ -> None) )
            | _ -> (parsed_state, None, None))
        | Ok (Some "proof_pending") ->
            let rid = optional_nonblank_string completion "request_id" in
            (Proof_pending, (match rid with Ok r -> r | Error _ -> None), None)
        | Ok (Some state) -> (Proof_state_other state, None, None)
        | Ok None -> (Proof_state_other "unknown", None, None)
        | Error _ -> (Proof_state_other "unknown", None, None))
    | _ -> (Proof_state_other "unknown", None, None)
  in
  Ok
    {
      goal_id;
      criterion_revision;
      request_id;
      verification_run_id;
      inspection_operator_id;
      state;
    }

type goal_measure_direction =
  | At_least
  | At_most

type goal_measure =
  | Measure_done_when of { condition : string }
  | Measure_count of {
      noun : string;
      total : int;
    }
  | Measure_quantity of {
      unit : string;
      direction : goal_measure_direction;
      target : float;
    }

let split_first_word raw =
  let s = String.trim raw in
  let len = String.length s in
  let rec find_ws i =
    if i >= len then len
    else
      match s.[i] with
      | ' ' | '\t' | '\n' | '\r' -> i
      | _ -> find_ws (i + 1)
  in
  let ws = find_ws 0 in
  let first = String.sub s 0 ws in
  let rest =
    if ws >= len then "" else String.trim (String.sub s ws (len - ws))
  in
  (first, rest)

let parse_goal_measure_input ~kind ~spec =
  let spec = String.trim spec in
  if String.equal spec "" then Error "Goal measure value is required"
  else
    match String.lowercase_ascii (String.trim kind) with
    | "done_when" -> Ok (Measure_done_when { condition = spec })
    | "count" -> (
        let total_s, noun = split_first_word spec in
        match int_of_string_opt total_s with
        | Some total when total > 0 && not (String.equal noun "") ->
            Ok (Measure_count { noun; total })
        | Some _ | None ->
            Error
              "Count measure must be '<positive-int> <noun>' (e.g. '14 files')")
    | "quantity" -> (
        let dir_tok, rest1 = split_first_word spec in
        let dir_opt =
          match String.lowercase_ascii dir_tok with
          | ">=" | "at_least" -> Some At_least
          | "<=" | "at_most" -> Some At_most
          | _ -> None
        in
        match dir_opt with
        | None ->
            Error
              "Quantity measure must start with '>=' (at_least) or '<=' (at_most), e.g. '<= 100 ms'"
        | Some direction -> (
            let target_s, unit = split_first_word rest1 in
            match float_of_string_opt target_s with
            | Some target
              when Float.is_finite target && not (String.equal unit "") ->
                Ok (Measure_quantity { unit; direction; target })
            | Some _ | None ->
                Error
                  "Quantity measure must be '<=|>= <number> <unit>' (e.g. '<= 100 ms')"))
    | _ ->
        Error "Measure kind must be 'done_when', 'count', or 'quantity'"

let encode_goal_measure = function
  | Measure_done_when { condition } ->
      `Assoc [ ("kind", `String "done_when"); ("condition", `String condition) ]
  | Measure_count { noun; total } ->
      `Assoc
        [
          ("kind", `String "count");
          ("noun", `String noun);
          ("total", `Int total);
        ]
  | Measure_quantity { unit; direction; target } ->
      let dir_str =
        match direction with At_least -> "at_least" | At_most -> "at_most"
      in
      `Assoc
        [
          ("kind", `String "quantity");
          ("unit", `String unit);
          ("direction", `String dir_str);
          ("target", `Float target);
        ]

let encode_goal_upsert ?id ~title ?measure ~procedure ?priority ?due_date
    ?expected_workspace () =
  let opt_str key = function
    | Some v when not (String.equal (String.trim v) "") ->
        [ (key, `String (String.trim v)) ]
    | Some _ | None -> []
  in
  let measure_field =
    match measure with
    | Some m -> [ ("measure", encode_goal_measure m) ]
    | None -> []
  in
  let priority_field =
    match priority with
    | Some p when p >= 1 && p <= 5 -> [ ("priority", `Int p) ]
    | Some _ | None -> []
  in
  let ws_field =
    match expected_workspace with
    | Some ws -> [ ("expected_workspace", encode_expected_workspace ws) ]
    | None -> []
  in
  `Assoc
    (opt_str "id" id
    @ [ ("title", `String (String.trim title)) ]
    @ measure_field
    @ [ ("procedure", `String (String.trim procedure)) ]
    @ priority_field
    @ opt_str "due_date" due_date
    @ ws_field)

let extract_mcp_result_error_text result_json =
  match member "content" result_json with
  | `List items -> (
      let texts =
        List.filter_map
          (fun item ->
            match member "text" item with
            | `String s when not (String.equal (String.trim s) "") ->
                Some (String.trim s)
            | `String _ | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _
            | `Assoc _ | `List _ ->
                None)
          items
      in
      match texts with
      | [] -> "MCP tool call failed (isError=true)"
      | xs -> String.concat " " xs)
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `Assoc _ ->
      "MCP tool call failed (isError=true)"

type mcp_tool_ack = Accepted | Refused of string

let decode_mcp_tool_call_ack json =
  let refuse reason = Ok (Refused reason) in
  match member "error" json with
  | `Assoc _ as err_obj -> (
      match member "message" err_obj with
      | `String msg when not (String.equal (String.trim msg) "") ->
          refuse (String.trim msg)
      | `String _ | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _
      | `Assoc _ | `List _ ->
          refuse (Yojson.Safe.to_string err_obj))
  | `Null -> (
      match member "result" json with
      | `Assoc _ as res_obj -> (
          match member "isError" res_obj with
          | `Bool true -> refuse (extract_mcp_result_error_text res_obj)
          | `Bool false | `Null | `Int _ | `Intlit _ | `Float _
          | `String _ | `Assoc _ | `List _ -> (
              match member "structuredContent" res_obj with
              | `Assoc _ as sc -> (
                  match member "ok" sc with
                  | `Bool false -> (
                      match member "error" sc with
                      | `String s
                        when not (String.equal (String.trim s) "") ->
                          refuse (String.trim s)
                      | `String _ | `Null | `Bool _ | `Int _ | `Intlit _
                      | `Float _ | `Assoc _ | `List _ ->
                          refuse (extract_mcp_result_error_text res_obj))
                  | `Bool true | `Null | `Int _ | `Intlit _ | `Float _
                  | `String _ | `Assoc _ | `List _ ->
                      Ok Accepted)
              | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _
              | `String _ | `List _ ->
                  Ok Accepted))
      | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _
      | `List _ ->
          Error "expected an MCP tool result object")
  | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
      Error ("unexpected MCP error field: " ^ Yojson.Safe.to_string json)

type task_status =
  | Todo
  | Claimed of { assignee : string; claimed_at : string }
  | InProgress of { assignee : string; started_at : string }
  | AwaitingVerification of {
      assignee : string;
      started_at : string;
      submitted_at : string;
      verification_id : string;
    }
  | Done of {
      assignee : string;
      completed_at : string;
      notes : string option;
    }
  | Cancelled of {
      cancelled_by : string;
      cancelled_at : string;
      reason : string option;
    }

type task_goal_link =
  | Unlinked
  | Linked of string

type rejection_delivery = Shared_types.Completion_rejection_delivery.t =
  | Awaiting_delivery
  | Delivered

type unanswered_rejection = {
  committed_at : string;
  delivery : rejection_delivery;
}

type task = {
  id : string;
  title : string;
  description : string option;
  priority : int;
  status : task_status;
  goal_link : task_goal_link;
  created_at : string option;
  updated_at : string option;
  unanswered_rejection : unanswered_rejection option;
}

type planning_snapshot = {
  goals : goal list;
  tasks : task list;
}

type task_backlog_counts = {
  todo : int;
  claimed : int;
  in_progress : int;
  awaiting_verification : int;
  done_total : int;
  cancelled : int;
}

exception Task_decode_err of string

let[@inline] fail_task_result = function
  | Ok v -> v
  | Error msg -> raise (Task_decode_err msg)

let[@inline] trim_fast s =
  let len = String.length s in
  if len = 0 then ""
  else
    let c0 = String.unsafe_get s 0 in
    let c1 = String.unsafe_get s (len - 1) in
    let is_ws c =
      c = ' ' || c = '\t' || c = '\n' || c = '\r' || c = '\012'
    in
    if (not (is_ws c0)) && not (is_ws c1) then s else String.trim s

let[@inline] task_req_str key = function
  | Some (`String s) -> s
  | None | Some `Null -> fail_task_result (missing_field key)
  | Some bad -> fail_task_result (field_type_error key "a string" bad)

let[@inline] task_req_nonblank key opt =
  let raw = task_req_str key opt in
  let trimmed = trim_fast raw in
  if String.equal trimmed "" then
    raise (Task_decode_err (Printf.sprintf "field %S must not be blank" key))
  else trimmed

let[@inline] task_opt_nonblank key = function
  | None | Some `Null -> None
  | Some (`String s) ->
      let trimmed = trim_fast s in
      if String.equal trimmed "" then None else Some trimmed
  | Some bad -> fail_task_result (field_type_error key "a string or null" bad)

(* The row's ["unanswered_rejection"]: null or absent for a Task with none.
   Only when the rejection was committed and whether it reached the producer's
   queue are read; the screens show nothing else of it. *)
let decode_unanswered_rejection = function
  | None | Some `Null -> Ok None
  | Some (`Assoc _ as obj) -> (
      let key = Shared_types.Unanswered_rejection_key.to_string in
      let* committed_at = required_nonblank_string obj (key Committed_at) in
      let* delivery =
        decode_enum ~field:(key Delivery)
          Shared_types.Completion_rejection_delivery.of_string obj
      in
      Ok (Some { committed_at; delivery }))
  | Some bad -> field_type_error "unanswered_rejection" "an object or null" bad

let[@inline] task_req_int key = function
  | Some (`Int n) -> n
  | Some (`Intlit raw) -> (
      match int_of_string_opt raw with
      | Some n -> n
      | None ->
          raise
            (Task_decode_err (Printf.sprintf "field '%s' has invalid int %S" key raw)))
  | None | Some `Null -> fail_task_result (missing_field key)
  | Some bad -> fail_task_result (field_type_error key "an int" bad)

(* A Task row's keys are named through [Shared_types.Task_row_key], the list
   the server writes and filters them by. *)
let row_key = Shared_types.Task_row_key.to_string

let decode_task_status_fields kind obj =
  let k =
    match kind with
    | "todo" | "claimed" | "in_progress"
    | "awaiting_verification" | "done" | "cancelled" ->
        kind
    | _ -> String.lowercase_ascii kind
  in
  match k with
  | "todo" -> Ok Todo
  | "claimed" ->
      let* assignee = required_string_field obj (row_key Assignee) in
      let* claimed_at = required_nonblank_string obj (row_key Claimed_at) in
      Ok (Claimed { assignee; claimed_at })
  | "in_progress" ->
      let* assignee = required_string_field obj (row_key Assignee) in
      let* started_at = required_nonblank_string obj (row_key Started_at) in
      Ok (InProgress { assignee; started_at })
  | "awaiting_verification" ->
      let* assignee = required_string_field obj (row_key Assignee) in
      let* started_at = required_nonblank_string obj (row_key Started_at) in
      let* submitted_at = required_nonblank_string obj (row_key Submitted_at) in
      let* verification_id = required_nonblank_string obj (row_key Verification_id) in
      Ok
        (AwaitingVerification
           { assignee; started_at; submitted_at; verification_id })
  | "done" ->
      let* assignee = required_string_field obj (row_key Assignee) in
      let* completed_at = required_nonblank_string obj (row_key Completed_at) in
      let* notes = optional_nonblank_string obj (row_key Notes) in
      Ok (Done { assignee; completed_at; notes })
  | "cancelled" ->
      let* cancelled_by = required_string_field obj (row_key Cancelled_by) in
      let* cancelled_at = required_nonblank_string obj (row_key Cancelled_at) in
      let* reason = optional_nonblank_string obj (row_key Reason) in
      Ok (Cancelled { cancelled_by; cancelled_at; reason })
  | other -> Error (Printf.sprintf "unknown task_status %S" other)

let decode_task_status json =
  match required_member json (row_key Status) with
  | Ok (`String kind) -> decode_task_status_fields kind json
  | Ok (`Assoc _ as obj) ->
      let* kind = required_nonblank_string obj "kind" in
      decode_task_status_fields kind obj
  | Ok bad -> field_type_error (row_key Status) "a task status" bad
  | Error _ as err -> err

let decode_task json =
  match json with
  | `Assoc fields -> (
      let f_id = ref None in
      let f_title = ref None in
      let f_description = ref None in
      let f_priority = ref None in
      let f_status = ref None in
      let f_goal_id = ref None in
      let f_created_at = ref None in
      let f_updated_at = ref None in
      let f_assignee = ref None in
      let f_claimed_at = ref None in
      let f_started_at = ref None in
      let f_submitted_at = ref None in
      let f_verification_id = ref None in
      let f_completed_at = ref None in
      let f_notes = ref None in
      let f_cancelled_by = ref None in
      let f_cancelled_at = ref None in
      let f_reason = ref None in
      let f_unanswered_rejection = ref None in
      let[@inline] set_once r v =
        if Option.is_none !r then r := Some v
      in
      List.iter
        (fun (k, v) ->
          match Shared_types.Task_row_key.of_string k with
          | Some Id -> set_once f_id v
          | Some Title -> set_once f_title v
          | Some Description -> set_once f_description v
          | Some Priority -> set_once f_priority v
          | Some Status -> set_once f_status v
          | Some Goal_id -> set_once f_goal_id v
          | Some Created_at -> set_once f_created_at v
          | Some Updated_at -> set_once f_updated_at v
          | Some Assignee -> set_once f_assignee v
          | Some Claimed_at -> set_once f_claimed_at v
          | Some Started_at -> set_once f_started_at v
          | Some Submitted_at -> set_once f_submitted_at v
          | Some Verification_id -> set_once f_verification_id v
          | Some Completed_at -> set_once f_completed_at v
          | Some Notes -> set_once f_notes v
          | Some Cancelled_by -> set_once f_cancelled_by v
          | Some Cancelled_at -> set_once f_cancelled_at v
          | Some Reason -> set_once f_reason v
          | Some Unanswered_rejection -> set_once f_unanswered_rejection v
          (* Keys this screen does not read. A key added to the row is decided
             here, not dropped by a default arm. *)
          | Some
              ( Files
              | Created_by
              | Predecessor_task_id
              | Contract
              | Execution_links
              | Handoff_context
              | Cycle_count
              | Flaw_rejections
              | Detail_level
              | Description_revision ) ->
              ()
          | None -> ())
        fields;
      try
        let id = task_req_nonblank (row_key Id) !f_id in
        let title = task_req_nonblank (row_key Title) !f_title in
        let description = task_opt_nonblank (row_key Description) !f_description in
        let priority = task_req_int (row_key Priority) !f_priority in
        let decode_flat_status kind =
          let k =
            match kind with
            | "todo" | "claimed" | "in_progress"
            | "awaiting_verification" | "done" | "cancelled" ->
                kind
            | _ -> String.lowercase_ascii kind
          in
          match k with
          | "todo" -> Todo
          | "claimed" ->
              let assignee = task_req_str (row_key Assignee) !f_assignee in
              let claimed_at = task_req_nonblank (row_key Claimed_at) !f_claimed_at in
              Claimed { assignee; claimed_at }
          | "in_progress" ->
              let assignee = task_req_str (row_key Assignee) !f_assignee in
              let started_at = task_req_nonblank (row_key Started_at) !f_started_at in
              InProgress { assignee; started_at }
          | "awaiting_verification" ->
              let assignee = task_req_str (row_key Assignee) !f_assignee in
              let started_at = task_req_nonblank (row_key Started_at) !f_started_at in
              let submitted_at =
                task_req_nonblank (row_key Submitted_at) !f_submitted_at
              in
              let verification_id =
                task_req_nonblank (row_key Verification_id) !f_verification_id
              in
              AwaitingVerification
                { assignee; started_at; submitted_at; verification_id }
          | "done" ->
              let assignee = task_req_str (row_key Assignee) !f_assignee in
              let completed_at =
                task_req_nonblank (row_key Completed_at) !f_completed_at
              in
              let notes = task_opt_nonblank (row_key Notes) !f_notes in
              Done { assignee; completed_at; notes }
          | "cancelled" ->
              let cancelled_by = task_req_str (row_key Cancelled_by) !f_cancelled_by in
              let cancelled_at =
                task_req_nonblank (row_key Cancelled_at) !f_cancelled_at
              in
              let reason = task_opt_nonblank (row_key Reason) !f_reason in
              Cancelled { cancelled_by; cancelled_at; reason }
          | other ->
              raise (Task_decode_err (Printf.sprintf "unknown task_status %S" other))
        in
        let status =
          match !f_status with
          | Some (`String kind) -> decode_flat_status kind
          | Some (`Assoc _ as obj) ->
              let kind =
                fail_task_result (required_nonblank_string obj "kind")
              in
              fail_task_result (decode_task_status_fields kind obj)
          | Some bad ->
              fail_task_result
                (field_type_error (row_key Status) "a task status" bad)
          | None -> fail_task_result (missing_field (row_key Status))
        in
        let goal_id = task_opt_nonblank (row_key Goal_id) !f_goal_id in
        let goal_link =
          match goal_id with None -> Unlinked | Some g -> Linked g
        in
        let created_at = task_opt_nonblank (row_key Created_at) !f_created_at in
        let updated_at = task_opt_nonblank (row_key Updated_at) !f_updated_at in
        let unanswered_rejection =
          fail_task_result (decode_unanswered_rejection !f_unanswered_rejection)
        in
        Ok
          {
            id;
            title;
            description;
            priority;
            status;
            goal_link;
            created_at;
            updated_at;
            unanswered_rejection;
          }
      with Task_decode_err msg -> Error msg)
  | _ ->
      let* id = required_nonblank_string json (row_key Id) in
      let* title = required_nonblank_string json (row_key Title) in
      let* description = optional_nonblank_string json (row_key Description) in
      let* priority = required_int_field json (row_key Priority) in
      let* status = decode_task_status json in
      let* goal_id = optional_nonblank_string json (row_key Goal_id) in
      let goal_link = match goal_id with None -> Unlinked | Some g -> Linked g in
      let* created_at = optional_nonblank_string json (row_key Created_at) in
      let* updated_at = optional_nonblank_string json (row_key Updated_at) in
      (* A row that is not an object has no such key. *)
      let* unanswered_rejection = decode_unanswered_rejection None in
      Ok
        {
          id;
          title;
          description;
          priority;
          status;
          goal_link;
          created_at;
          updated_at;
          unanswered_rejection;
        }

let check_goal_link_assignable (t : task) =
  match t.goal_link with
  | Unlinked -> Ok ()
  | Linked goal_id ->
      Error
        (Printf.sprintf "task %S is already assigned to goal %S" t.id goal_id)

(* The route's allowlist is exactly these three fields, and it refuses a body
   without [expected_workspace] ([commit_operator_cancel_json] in
   server_routes_http_routes_verification.ml). A blank reason is left out. *)
let encode_task_cancel ~task_id ~reason ~expected_workspace =
  let reason_field =
    match reason with
    | Some r when not (String.equal (String.trim r) "") ->
        [ ("reason", `String (String.trim r)) ]
    | Some _ | None -> []
  in
  `Assoc
    ([ ("task_id", `String task_id) ]
    @ reason_field
    @ [ ("expected_workspace", encode_expected_workspace expected_workspace) ])

type task_transition_action =
  | Task_claim
  | Task_start
  | Task_release
  | Task_submit_for_verification

let task_transition_action_to_string = function
  | Task_claim -> "claim"
  | Task_start -> "start"
  | Task_release -> "release"
  | Task_submit_for_verification -> "submit_for_verification"

let task_transition_action_of_string raw =
  match String.lowercase_ascii (String.trim raw) with
  | "claim" -> Some Task_claim
  | "start" -> Some Task_start
  | "release" -> Some Task_release
  | "submit_for_verification" -> Some Task_submit_for_verification
  | _ -> None

let encode_task_create ~title ~priority ?description ?goal_id
    ?expected_workspace () =
  let opt_str key = function
    | Some s when not (String.equal (String.trim s) "") ->
        [ (key, `String (String.trim s)) ]
    | Some _ | None -> []
  in
  let ws_field =
    match expected_workspace with
    | Some ws -> [ ("expected_workspace", encode_expected_workspace ws) ]
    | None -> []
  in
  `Assoc
    ([ ("title", `String (String.trim title)); ("priority", `Int priority) ]
    @ opt_str "description" description
    @ opt_str "goal_id" goal_id
    @ ws_field)

let encode_task_transition ~task_id ~action ?notes ?expected_workspace () =
  let notes_field =
    match notes with
    | Some n when not (String.equal (String.trim n) "") ->
        [ ("notes", `String (String.trim n)) ]
    | Some _ | None -> []
  in
  let ws_field =
    match expected_workspace with
    | Some ws -> [ ("expected_workspace", encode_expected_workspace ws) ]
    | None -> []
  in
  `Assoc
    ([
       ("task_id", `String (String.trim task_id));
       ("action", `String (task_transition_action_to_string action));
     ]
    @ notes_field
    @ ws_field)

let encode_task_link_goal ~goal_id ~expected_workspace =
  `Assoc
    [
      ("goal_id", `String (String.trim goal_id));
      ("expected_workspace", encode_expected_workspace expected_workspace);
    ]

let enrich_planning_with_tasks ~observed_at (snap : planning_snapshot) tasks =
  let needs_enrichment =
    List.exists
      (fun (g : goal) ->
        match g.linked_task_count with
        | Observed.Absent | Observed.Unreported -> true
        | Observed.Value _ | Observed.Loading _ | Observed.Failed _ -> false)
      snap.goals
  in
  if not needs_enrichment then { goals = snap.goals; tasks }
  else
    let counts : (string, int) Hashtbl.t = Hashtbl.create 16 in
    List.iter
      (fun (t : task) ->
        match t.goal_link with
        | Linked gid ->
            let prev =
              match Hashtbl.find_opt counts gid with Some n -> n | None -> 0
            in
            Hashtbl.replace counts gid (prev + 1)
        | Unlinked -> ())
      tasks;
    let goals =
      List.map
        (fun (g : goal) ->
          match g.linked_task_count with
          | Observed.Absent | Observed.Unreported ->
              let n =
                match Hashtbl.find_opt counts g.id with Some c -> c | None -> 0
              in
              { g with linked_task_count = Observed.known ~observed_at n }
          | Observed.Value _ | Observed.Loading _ | Observed.Failed _ -> g)
        snap.goals
    in
    { goals; tasks }

let map_graphql_backlog_counts (tb : Planning_graphql_t.task_backlog_counts) :
    (task_backlog_counts, string) result =
  let check_nonneg name n =
    if n >= 0 then Ok n
    else Error (Printf.sprintf "taskBacklog.%s must be >= 0, got %d" name n)
  in
  let* todo = check_nonneg "todo" tb.Planning_graphql_t.todo in
  let* claimed = check_nonneg "claimed" tb.Planning_graphql_t.claimed in
  let* in_progress =
    check_nonneg "inProgress" tb.Planning_graphql_t.in_progress
  in
  let* awaiting_verification =
    check_nonneg "awaitingVerification"
      tb.Planning_graphql_t.awaiting_verification
  in
  let* done_total = check_nonneg "done" tb.Planning_graphql_t.done_count in
  let* cancelled = check_nonneg "cancelled" tb.Planning_graphql_t.cancelled in
  Ok { todo; claimed; in_progress; awaiting_verification; done_total; cancelled }

let decode_planning_graphql ~observed_at:_ json =
  let* normalized = Planning_graphql_normalize.extract_normalized_data json in
  let* (root : Planning_graphql_t.query_root) =
    try
      Ok
        (Planning_graphql_j.query_root_of_string
           (Yojson.Safe.to_string normalized))
    with
    | Atdgen_runtime.Oj_run.Error msg ->
        Error ("planning GraphQL decode failed: " ^ msg)
    | Yojson.Json_error msg ->
        Error ("planning GraphQL JSON error: " ^ msg)
  in
  match root.Planning_graphql_t.planning with
  | Planning_graphql_t.GoalStoreUnavailable u ->
      let reason_s =
        string_of_unavailable_reason u.Planning_graphql_t.reason
      in
      let field_s =
        match nonblank_opt u.Planning_graphql_t.field with
        | Some f -> Printf.sprintf ", field=%s" f
        | None -> ""
      in
      let mirror = u.Planning_graphql_t.mirror in
      let mirror_base = string_of_mirror_status mirror.Planning_graphql_t.status in
      let mirror_s =
        match mirror.Planning_graphql_t.goal_count with
        | Some n -> Printf.sprintf "%s(%d)" mirror_base n
        | None -> mirror_base
      in
      let reset_s = string_of_reset_step u.Planning_graphql_t.reset_step in
      Error
        (Printf.sprintf "goal store unavailable (%s%s) at %s [mirror=%s, reset=%s]"
           reason_s field_s u.Planning_graphql_t.file mirror_s reset_s)
  | Planning_graphql_t.PlanningSnapshot snap ->
      let* goals =
        decode_list "planning.goals" map_graphql_goal
          snap.Planning_graphql_t.goals
      in
      let* counts =
        map_graphql_backlog_counts snap.Planning_graphql_t.task_backlog
      in
      Ok ({ goals; tasks = [] }, counts)

let require_task_nonblank field s =
  let trimmed = String.trim s in
  if String.equal trimmed "" then
    Error (Printf.sprintf "task.%s must not be blank" field)
  else Ok trimmed

let map_graphql_task (n : Tasks_graphql_t.task_node) : (task, string) result =
  let* id = require_task_nonblank "taskId" n.Tasks_graphql_t.task_id in
  let* title = require_task_nonblank "title" n.Tasks_graphql_t.title in
  let description = nonblank_opt (Some n.Tasks_graphql_t.description) in
  let priority = n.Tasks_graphql_t.priority in
  let created_at = nonblank_opt (Some n.Tasks_graphql_t.created_at) in
  let updated_at = nonblank_opt (Some n.Tasks_graphql_t.last_transition_at) in
  let goal_link =
    match nonblank_opt n.Tasks_graphql_t.goal_id with
    | None -> Unlinked
    | Some gid -> Linked gid
  in
  let* status =
    match n.Tasks_graphql_t.lifecycle with
    | Tasks_graphql_t.TaskTodo _ -> Ok Todo
    | Tasks_graphql_t.TaskClaimed c ->
        let* claimed_at =
          require_task_nonblank "claimedAt" c.Tasks_graphql_t.claimed_at
        in
        Ok (Claimed { assignee = c.Tasks_graphql_t.assignee; claimed_at })
    | Tasks_graphql_t.TaskInProgress p ->
        let* started_at =
          require_task_nonblank "startedAt" p.Tasks_graphql_t.started_at
        in
        Ok (InProgress { assignee = p.Tasks_graphql_t.assignee; started_at })
    | Tasks_graphql_t.TaskAwaitingVerification v ->
        let* started_at =
          require_task_nonblank "startedAt" v.Tasks_graphql_t.started_at
        in
        let* submitted_at =
          require_task_nonblank "submittedAt" v.Tasks_graphql_t.submitted_at
        in
        let* verification_id =
          require_task_nonblank "verificationId"
            v.Tasks_graphql_t.verification_id
        in
        Ok
          (AwaitingVerification
             {
               assignee = v.Tasks_graphql_t.assignee;
               started_at;
               submitted_at;
               verification_id;
             })
    | Tasks_graphql_t.TaskDone d ->
        let* completed_at =
          require_task_nonblank "completedAt" d.Tasks_graphql_t.completed_at
        in
        Ok
          (Done
             {
               assignee = d.Tasks_graphql_t.assignee;
               completed_at;
               notes = nonblank_opt d.Tasks_graphql_t.notes;
             })
    | Tasks_graphql_t.TaskCancelled c ->
        let* cancelled_at =
          require_task_nonblank "cancelledAt" c.Tasks_graphql_t.cancelled_at
        in
        Ok
          (Cancelled
             {
               cancelled_by = c.Tasks_graphql_t.cancelled_by;
               cancelled_at;
               reason = nonblank_opt c.Tasks_graphql_t.reason;
             })
  in
  let* unanswered_rejection =
    match n.Tasks_graphql_t.unanswered_rejection with
    | None -> Ok None
    | Some r ->
        let* committed_at =
          require_task_nonblank "unansweredRejection.committedAt"
            r.Tasks_graphql_t.committed_at
        in
        let delivery =
          match r.Tasks_graphql_t.delivery with
          | Tasks_graphql_t.AWAITING_DELIVERY -> Awaiting_delivery
          | Tasks_graphql_t.DELIVERED -> Delivered
        in
        Ok (Some { committed_at; delivery })
  in
  Ok
    {
      id;
      title;
      description;
      priority;
      status;
      goal_link;
      created_at;
      updated_at;
      unanswered_rejection;
    }

let decode_tasks_graphql json =
  let* normalized = Planning_graphql_normalize.extract_normalized_data json in
  let* (root : Tasks_graphql_t.query_root) =
    try
      Ok
        (Tasks_graphql_j.query_root_of_string
           (Yojson.Safe.to_string normalized))
    with
    | Atdgen_runtime.Oj_run.Error msg ->
        Error ("tasks GraphQL decode failed: " ^ msg)
    | Yojson.Json_error msg ->
        Error ("tasks GraphQL JSON error: " ^ msg)
  in
  match root.Tasks_graphql_t.tasks with
  | Tasks_graphql_t.TasksBacklogUnavailable u ->
      Error ("tasks backlog unavailable: " ^ u.Tasks_graphql_t.detail)
  | Tasks_graphql_t.TasksSnapshot snap ->
      decode_list "tasks.currentTasks" map_graphql_task
        snap.Tasks_graphql_t.current_tasks

type review_observation_state =
  | Review_unobserved
  | Review_running
  | Review_approved
  | Review_rejected
  | Review_unavailable
  | Review_not_reviewed
  | Review_commit_failed
  | Review_execution_pending
  | Review_execution_repair_required
  | Review_failed
  | Review_cancelled
  | Review_superseded

type review_observation = {
  state : review_observation_state;
  detail : string;
  actor : string;
}

type submission_gap = Submission_unavailable of string

type submitted_evidence = Submitted of string list | Submission_gap of submission_gap

type verification_outcome =
  | Verification_passed
  | Verification_rejected
  | Verification_pending
  | Verification_without_verdict
  | Verification_superseded

type verification_request = {
  request_id : string;
  task_id : string;
  task_title : string;
  submitted_by : string;
  created_at_unix : float option;
  completion_contract : string list;
  required_artifacts : string list;
  submitted_evidence : submitted_evidence;
  evidence_projection_error : string option;
  review_observation : review_observation option;
}

let verification_outcome request =
  match Option.map (fun observation -> observation.state) request.review_observation with
  | Some Review_approved -> Verification_passed
  | Some Review_rejected -> Verification_rejected
  | None | Some (Review_unobserved | Review_running | Review_execution_pending) ->
      Verification_pending
  | Some (Review_unavailable | Review_not_reviewed | Review_commit_failed
         | Review_execution_repair_required | Review_failed | Review_cancelled) ->
      Verification_without_verdict
  | Some Review_superseded -> Verification_superseded

let submitted_evidence_json = function
  | Submitted lines -> `List (List.map (fun s -> `String s) lines)
  | Submission_gap _ -> `Null

let other_evidence_error request =
  match request.submitted_evidence, request.evidence_projection_error with
  | Submission_gap (Submission_unavailable reason), Some aggregate
    when String.equal reason aggregate -> None
  | (Submitted _ | Submission_gap (Submission_unavailable _)), aggregate ->
      aggregate

(* The server says whether the list could be read in its own field, so an
   empty list with no error is an empty list. *)
let submitted_evidence_of_graphql ~error lines =
  match error with
  | Some reason -> Submission_gap (Submission_unavailable reason)
  | None -> Submitted lines

type operator_verdict =
  | Verdict_approve
  | Verdict_reject of { reason : string }

let review_state_of_graphql = function
  | Verification_requests_graphql_t.Review_state_unobserved -> Review_unobserved
  | Review_state_running -> Review_running
  | Review_state_approved -> Review_approved
  | Review_state_rejected -> Review_rejected
  | Review_state_unavailable -> Review_unavailable
  | Review_state_not_reviewed -> Review_not_reviewed
  | Review_state_commit_failed -> Review_commit_failed
  | Review_state_execution_pending -> Review_execution_pending
  | Review_state_execution_repair_required -> Review_execution_repair_required
  | Review_state_failed -> Review_failed
  | Review_state_cancelled -> Review_cancelled
  | Review_state_superseded -> Review_superseded

let nonblank_text ~what raw =
  let trimmed = String.trim raw in
  if String.equal trimmed "" then
    Error (Printf.sprintf "verification request %s must not be blank" what)
  else Ok trimmed

(* A blank text is no text: the server fills a field it has nothing to say
   about with the empty string. *)
let optional_text = function
  | None -> None
  | Some raw ->
      let trimmed = String.trim raw in
      if String.equal trimmed "" then None else Some trimmed

let decode_verification_request (r : Verification_requests_graphql_t.request) =
  let* request_id = nonblank_text ~what:"requestId" r.request_id in
  let* task_id = nonblank_text ~what:"taskId" r.task_id in
  let* task_title = nonblank_text ~what:"taskTitle" r.task_title in
  let* submitted_by = nonblank_text ~what:"submittedBy" r.submitted_by in
  let* created_at_unix =
    if String.equal (String.trim r.created_at) "" then Ok None
    else
      let* ts = parse_rfc3339_unix r.created_at in
      Ok (Some ts)
  in
  let review_observation : review_observation option =
    Some
      { state = review_state_of_graphql r.review.state
      ; detail = r.review.detail
      ; actor = r.review.actor
      }
  in
  Ok
    {
      request_id;
      task_id;
      task_title;
      submitted_by;
      created_at_unix;
      completion_contract = r.completion_contract;
      required_artifacts = r.required_artifacts;
      submitted_evidence =
        submitted_evidence_of_graphql
          ~error:(optional_text r.submitted_evidence_error)
          r.submitted_evidence;
      evidence_projection_error = optional_text r.evidence_projection_error;
      review_observation;
    }

type verification_backlog_issue =
  | Backlog_recovered of string
  | Backlog_unreadable of string

type verification_coverage = {
  backlog_issue : verification_backlog_issue option;
  awaiting_unresolved_total : int option;
  unreadable_total : int option;
  truncated : bool;
}

type verification_snapshot = {
  requests : verification_request list;
  coverage : verification_coverage;
}

(* The query can report a backlog read failure and verification record
   coverage in the same receipt. The All view carries no backlog fields. *)
let decode_verification_snapshot json =
  let* normalized = Planning_graphql_normalize.extract_normalized_data json in
  let* (root : Verification_requests_graphql_t.query_root) =
    try
      Ok
        (Verification_requests_graphql_j.query_root_of_string
           (Yojson.Safe.to_string normalized))
    with
    | Atdgen_runtime.Oj_run.Error msg ->
        Error ("verification requests GraphQL decode failed: " ^ msg)
    | Yojson.Json_error msg ->
        Error ("verification requests GraphQL JSON error: " ^ msg)
  in
  let page = root.verification_requests in
  let backlog_issue =
    match optional_text page.backlog_error with
    | Some reason -> Some (Backlog_unreadable reason)
    | None ->
        Option.map
          (fun reason -> Backlog_recovered reason)
          (optional_text page.backlog_recovery)
  in
  let* requests =
    decode_list "requests" decode_verification_request page.requests
  in
  let non_negative key = function
    | Some n when n < 0 ->
        Error (Printf.sprintf "field '%s' must be non-negative" key)
    | count -> Ok count
  in
  let* awaiting_unresolved_total =
    non_negative "awaitingUnresolvedTotal" page.awaiting_unresolved_total
  in
  let* unreadable_total =
    non_negative "unreadableTotal" (Some page.unreadable_total)
  in
  Ok
    { requests
    ; coverage =
        { backlog_issue
        ; awaiting_unresolved_total
        ; unreadable_total
        ; truncated = page.truncated
        }
    }

let encode_verification_verdict ~task_id ~verification_id ~verdict ~notes =
  (* Strict allowlist: [task_id; verification_id; verdict; reason; notes]. *)
  let verdict_fields =
    match verdict with
    | Verdict_approve -> [ ("verdict", `String "approve") ]
    | Verdict_reject { reason } ->
        [ ("verdict", `String "reject"); ("reason", `String reason) ]
  in
  let notes_field =
    match notes with None -> [] | Some n -> [ ("notes", `String n) ]
  in
  `Assoc
    ([
       ("task_id", `String task_id);
       ("verification_id", `String verification_id);
     ]
    @ verdict_fields @ notes_field)

type schedule_status =
  | Sched_scheduled
  | Sched_due
  | Sched_running
  | Sched_succeeded
  | Sched_failed
  | Sched_cancelled
  | Sched_expired

(* Read from the server's wake statuses (Schedule_contract_values.wake_status).
   A failed wake carries its reason in the wake's [error] field, which may be
   absent. [Wake_never] is the TUI's own state for a schedule with no wake yet. *)
type wake_disposition =
  | Wake_succeeded
  | Wake_failed of string option
  | Wake_running
  | Wake_never

type schedule_turn_result =
  | Turn_completed | Turn_checkpointed | Turn_input_required | Turn_cancelled
  | Turn_skipped | Turn_failed | Turn_rested

type schedule_reaction_stage = Schedule_contract_values.reaction_projection_status =
  | Reaction_conflicting_terminal_evidence
  | Reaction_matched_terminal_cancelled
  | Reaction_matched_consumed_ack
  | Reaction_matched_turn_finished
  | Reaction_matched_turn_started
  | Reaction_matched_stimulus
  | Reaction_not_found
  | Reaction_quarantined
  | Reaction_read_error
  | Reaction_missing_stimulus_id
  | Reaction_invalid_stimulus_id
  | Reaction_unrecognized_receipt

type schedule_queue_status = Schedule_contract_values.queue_projection_status =
  | Queue_matched_pending
  | Queue_retained_terminal_wake
  | Queue_withdrawn_at_cancel
  | Queue_not_found
  | Queue_matched_terminal_completed
  | Queue_matched_terminal_cancelled
  | Queue_terminal_projection_pending
  | Queue_transfer_projection_pending
  | Queue_evidence_invalid
  | Queue_read_error
  | Queue_unrecognized_receipt

type schedule_reaction = {
  stage : schedule_reaction_stage;
  outcome : schedule_turn_result option;
  turn_started_at : float option;
  turn_finished_at : float option;
  acked_at : float option;
  cancelled_at : float option;
  reason : string option;
}

type schedule_payload_text = Schedule_prompt of string | Schedule_action of string

type schedule_run = {
  planned_at : float option;
  dispatch_started_at : float option;
  dispatch_finished_at : float option;
  dispatch : wake_disposition;
  reaction : schedule_reaction option;
}

type schedule_observation = {
  requested_at : float option;
  created_at : float option;
  edited_at : float option;
  scheduled_by : string option;
  payload_text : schedule_payload_text option;
  last_run : schedule_run option;
  queue : schedule_queue_status option;
  hold_reason : string option;
}

type schedule_row = {
  schedule_instance_id : string;
  schedule_id : string;
  status : schedule_status;
  source : string;
  due_at_unix : float;
  next_due_at_unix : float option;
  recurrence_kind : string;
  recurrence_summary : string;
  payload_kind : string option;
  payload_support : string;
  payload_target : string option;
  payload_keeper_name : string option;
  payload_summary : string option;
  last_wake_unix : float option;
  last_disposition : wake_disposition;
  observation : schedule_observation option;
}

type schedule_page_query = {
  active_only : bool;
  keeper : string option;
  cursor : string option;
  generation : int;
}

type schedule_history_query = {
  schedule_id : string;
  instance_id : string;
  generation : int;
}

type schedule_page = {
  rows : schedule_row list;
  next_cursor : string option;
  total : int option;
  active : int option;
  due : int option;
  delivered : int option;
  dispatch_failed : int option;
}

type schedule_history = {
  request : schedule_row;
  runs : schedule_run list;
  prior_runs : schedule_run list;
  retention : int option;
}

let schedule_page_path (query : schedule_page_query) =
  Scheduled_automation_page_graphql_query.get_path ~active_only:query.active_only
    ~payload_target:
      (Option.map (fun keeper -> "keeper:" ^ keeper) query.keeper)
    ~cursor:query.cursor

let schedule_history_path (query : schedule_history_query) =
  Scheduled_automation_detail_graphql_query.get_path
    ~schedule_id:query.schedule_id

let sched_nonblank ~field raw =
  let trimmed = String.trim raw in
  if String.equal trimmed "" then
    Error (Printf.sprintf "field %S must not be blank" field)
  else Ok trimmed

let sched_opt_nonblank = function
  | None -> None
  | Some raw ->
      let trimmed = String.trim raw in
      if String.equal trimmed "" then None else Some trimmed

let sched_nonneg_int ~field value =
  if value < 0 then
    Error (Printf.sprintf "field %S must not be negative" field)
  else Ok value

let sched_finite_float ~field value =
  if Float.is_finite value then Ok value
  else Error (Printf.sprintf "field %S must be a finite number" field)

let sched_opt_finite_float ~field = function
  | None -> Ok None
  | Some f ->
      let* checked = sched_finite_float ~field f in
      Ok (Some checked)

let decode_lane_act_action_json raw =
  try Yojson.Safe.pretty_to_string (Yojson.Safe.from_string raw)
  with Yojson.Json_error _ -> raw

let make_schedule_reaction ~prefix ~stage ~outcome ~turn_started_at
    ~turn_finished_at ~acked_at ~cancelled_at ~reason =
  let* turn_started_at =
    sched_opt_finite_float ~field:(prefix ^ ".turnStartedRecordedAt")
      turn_started_at
  in
  let* turn_finished_at =
    sched_opt_finite_float ~field:(prefix ^ ".turnFinishedRecordedAt")
      turn_finished_at
  in
  let* acked_at =
    sched_opt_finite_float ~field:(prefix ^ ".eventQueueAckRecordedAt") acked_at
  in
  let* cancelled_at =
    sched_opt_finite_float ~field:(prefix ^ ".eventQueueCancelledRecordedAt")
      cancelled_at
  in
  Ok
    {
      stage;
      outcome;
      turn_started_at;
      turn_finished_at;
      acked_at;
      cancelled_at;
      reason = sched_opt_nonblank reason;
    }

let make_schedule_run ~prefix ~due_at ~started_at ~finished_at ~dispatch
    ~reaction =
  let* planned_at = sched_finite_float ~field:(prefix ^ ".dueAt") due_at in
  let* dispatch_started_at =
    sched_finite_float ~field:(prefix ^ ".startedAt") started_at
  in
  let* dispatch_finished_at =
    sched_opt_finite_float ~field:(prefix ^ ".finishedAt") finished_at
  in
  Ok
    {
      planned_at = Some planned_at;
      dispatch_started_at = Some dispatch_started_at;
      dispatch_finished_at;
      dispatch;
      reaction;
    }

let make_schedule_row ~prefix ~schedule_instance_id ~schedule_id ~status ~source
    ~scheduled_by_id ~requested_at ~created_at ~edited_at ~due_at ~next_due_at
    ~recurrence_kind ~recurrence_summary ~payload_kind ~payload_support
    ~payload_target ~payload_keeper_name ~payload_summary ~payload_text
    ~last_run ~queue ~hold_reason =
  let* schedule_instance_id =
    sched_nonblank ~field:(prefix ^ ".scheduleInstanceId") schedule_instance_id
  in
  let* schedule_id =
    sched_nonblank ~field:(prefix ^ ".scheduleId") schedule_id
  in
  let* requested_at =
    sched_finite_float ~field:(prefix ^ ".requestedAt") requested_at
  in
  let* created_at =
    sched_opt_finite_float ~field:(prefix ^ ".createdAt") created_at
  in
  let* edited_at =
    sched_opt_finite_float ~field:(prefix ^ ".editedAt") edited_at
  in
  let* due_at_unix = sched_finite_float ~field:(prefix ^ ".dueAt") due_at in
  let* next_due_at_unix =
    sched_opt_finite_float ~field:(prefix ^ ".nextDueAt") next_due_at
  in
  let* recurrence_kind =
    sched_nonblank ~field:(prefix ^ ".recurrenceKind") recurrence_kind
  in
  let observation =
    {
      requested_at = Some requested_at;
      created_at;
      edited_at;
      scheduled_by = sched_opt_nonblank (Some scheduled_by_id);
      payload_text;
      last_run;
      queue;
      hold_reason;
    }
  in
  let last_wake_unix, last_disposition =
    match last_run with
    | None -> (None, Wake_never)
    | Some run ->
        ( (match run.dispatch_finished_at with
          | Some _ as finished -> finished
          | None -> run.dispatch_started_at),
          run.dispatch )
  in
  Ok
    {
      schedule_instance_id;
      schedule_id;
      status;
      source;
      due_at_unix;
      next_due_at_unix;
      recurrence_kind;
      recurrence_summary;
      payload_kind = sched_opt_nonblank payload_kind;
      payload_support;
      payload_target = sched_opt_nonblank payload_target;
      payload_keeper_name = sched_opt_nonblank payload_keeper_name;
      payload_summary = sched_opt_nonblank payload_summary;
      last_wake_unix;
      last_disposition;
      observation = Some observation;
    }

let page_schedule_status = function
  | Scheduled_automation_page_graphql_t.Sched_scheduled -> Sched_scheduled
  | Scheduled_automation_page_graphql_t.Sched_due -> Sched_due
  | Scheduled_automation_page_graphql_t.Sched_running -> Sched_running
  | Scheduled_automation_page_graphql_t.Sched_succeeded -> Sched_succeeded
  | Scheduled_automation_page_graphql_t.Sched_failed -> Sched_failed
  | Scheduled_automation_page_graphql_t.Sched_cancelled -> Sched_cancelled
  | Scheduled_automation_page_graphql_t.Sched_expired -> Sched_expired

let page_schedule_source = function
  | Scheduled_automation_page_graphql_t.Src_operator_request ->
      "operator_request"
  | Scheduled_automation_page_graphql_t.Src_automated_request ->
      "automated_request"
  | Scheduled_automation_page_graphql_t.Src_system_request -> "system_request"

let page_payload_support = function
  | Scheduled_automation_page_graphql_t.Support_supported -> "supported"
  | Scheduled_automation_page_graphql_t.Support_unsupported -> "unsupported"
  | Scheduled_automation_page_graphql_t.Support_unknown -> "unknown"

let page_wake_disposition ~error = function
  | Scheduled_automation_page_graphql_t.Wake_running -> Wake_running
  | Scheduled_automation_page_graphql_t.Wake_succeeded -> Wake_succeeded
  | Scheduled_automation_page_graphql_t.Wake_failed -> Wake_failed error

let page_turn_disposition = function
  | Scheduled_automation_page_graphql_t.Turn_completed -> Turn_completed
  | Scheduled_automation_page_graphql_t.Turn_checkpointed -> Turn_checkpointed
  | Scheduled_automation_page_graphql_t.Turn_input_required ->
      Turn_input_required
  | Scheduled_automation_page_graphql_t.Turn_cancelled -> Turn_cancelled
  | Scheduled_automation_page_graphql_t.Turn_skipped -> Turn_skipped
  | Scheduled_automation_page_graphql_t.Turn_failed -> Turn_failed
  | Scheduled_automation_page_graphql_t.Turn_rested -> Turn_rested

let page_reaction_stage = function
  | Scheduled_automation_page_graphql_t.Rx_conflicting_terminal_evidence ->
      Reaction_conflicting_terminal_evidence
  | Scheduled_automation_page_graphql_t.Rx_matched_terminal_cancelled ->
      Reaction_matched_terminal_cancelled
  | Scheduled_automation_page_graphql_t.Rx_matched_consumed_ack ->
      Reaction_matched_consumed_ack
  | Scheduled_automation_page_graphql_t.Rx_matched_turn_finished ->
      Reaction_matched_turn_finished
  | Scheduled_automation_page_graphql_t.Rx_matched_turn_started ->
      Reaction_matched_turn_started
  | Scheduled_automation_page_graphql_t.Rx_matched_stimulus ->
      Reaction_matched_stimulus
  | Scheduled_automation_page_graphql_t.Rx_not_found -> Reaction_not_found
  | Scheduled_automation_page_graphql_t.Rx_quarantined -> Reaction_quarantined
  | Scheduled_automation_page_graphql_t.Rx_read_error -> Reaction_read_error
  | Scheduled_automation_page_graphql_t.Rx_missing_stimulus_id ->
      Reaction_missing_stimulus_id
  | Scheduled_automation_page_graphql_t.Rx_invalid_stimulus_id ->
      Reaction_invalid_stimulus_id
  | Scheduled_automation_page_graphql_t.Rx_unrecognized_receipt ->
      Reaction_unrecognized_receipt

let page_queue_status = function
  | Scheduled_automation_page_graphql_t.Q_matched_pending ->
      Queue_matched_pending
  | Scheduled_automation_page_graphql_t.Q_retained_terminal_wake ->
      Queue_retained_terminal_wake
  | Scheduled_automation_page_graphql_t.Q_withdrawn_at_cancel ->
      Queue_withdrawn_at_cancel
  | Scheduled_automation_page_graphql_t.Q_not_found -> Queue_not_found
  | Scheduled_automation_page_graphql_t.Q_matched_terminal_completed ->
      Queue_matched_terminal_completed
  | Scheduled_automation_page_graphql_t.Q_matched_terminal_cancelled ->
      Queue_matched_terminal_cancelled
  | Scheduled_automation_page_graphql_t.Q_terminal_projection_pending ->
      Queue_terminal_projection_pending
  | Scheduled_automation_page_graphql_t.Q_transfer_projection_pending ->
      Queue_transfer_projection_pending
  | Scheduled_automation_page_graphql_t.Q_evidence_invalid ->
      Queue_evidence_invalid
  | Scheduled_automation_page_graphql_t.Q_read_error -> Queue_read_error
  | Scheduled_automation_page_graphql_t.Q_unrecognized_receipt ->
      Queue_unrecognized_receipt

let page_payload_text = function
  | Scheduled_automation_page_graphql_t.ScheduleKeeperWakeDefinition { message }
    ->
      Some (Schedule_prompt message)
  | Scheduled_automation_page_graphql_t.ScheduleLaneActDefinition { action_json }
    ->
      Some (Schedule_action (decode_lane_act_action_json action_json))
  | Scheduled_automation_page_graphql_t.ScheduleOpaquePayloadDefinition _ ->
      None

let page_hold_reason = function
  | Scheduled_automation_page_graphql_t.ScheduleHoldWaitingUntil _ ->
      "waiting_until"
  | Scheduled_automation_page_graphql_t.ScheduleHoldPreviousOccurrenceUnconsumed
      _ ->
      "previous_occurrence_unconsumed"
  | Scheduled_automation_page_graphql_t.ScheduleHoldTargetIntakeFenced _ ->
      "target_intake_fenced"

let decode_page_schedule_wake
    (w : Scheduled_automation_page_graphql_t.schedule_wake) =
  let* reaction =
    match w.keeper_reaction_evidence with
    | None -> Ok None
    | Some (ev : Scheduled_automation_page_graphql_t.schedule_reaction_evidence)
      ->
        make_schedule_reaction
          ~prefix:"scheduledAutomation.requests[].lastWake.keeperReactionEvidence"
          ~stage:(page_reaction_stage ev.status)
          ~outcome:
            (Option.map page_turn_disposition ev.turn_finished_disposition)
          ~turn_started_at:ev.turn_started_recorded_at
          ~turn_finished_at:ev.turn_finished_recorded_at
          ~acked_at:ev.event_queue_ack_recorded_at
          ~cancelled_at:ev.event_queue_cancelled_recorded_at ~reason:ev.reason
        |> Result.map Option.some
  in
  make_schedule_run ~prefix:"scheduledAutomation.requests[].lastWake"
    ~due_at:w.due_at ~started_at:w.started_at ~finished_at:w.finished_at
    ~dispatch:
      (page_wake_disposition ~error:(sched_opt_nonblank w.error) w.status)
    ~reaction

let decode_page_schedule_row
    (r : Scheduled_automation_page_graphql_t.schedule_request) =
  let* last_run =
    match r.last_wake with
    | None -> Ok None
    | Some w -> decode_page_schedule_wake w |> Result.map Option.some
  in
  let queue =
    Option.map
      (fun (q : Scheduled_automation_page_graphql_t.schedule_queue_evidence) ->
        page_queue_status q.status)
      r.keeper_queue_evidence
  in
  let hold_reason =
    Option.map
      (fun (h : Scheduled_automation_page_graphql_t.schedule_runner_hold) ->
        page_hold_reason h.reason)
      r.runner_hold
  in
  make_schedule_row ~prefix:"scheduledAutomation.requests[]"
    ~schedule_instance_id:r.schedule_instance_id ~schedule_id:r.schedule_id
    ~status:(page_schedule_status r.status)
    ~source:(page_schedule_source r.source)
    ~scheduled_by_id:r.scheduled_by.actor_id ~requested_at:r.requested_at
    ~created_at:r.created_at ~edited_at:r.edited_at ~due_at:r.due_at
    ~next_due_at:r.next_due_at ~recurrence_kind:r.recurrence_kind
    ~recurrence_summary:r.recurrence_summary ~payload_kind:r.payload_kind
    ~payload_support:(page_payload_support r.payload_support)
    ~payload_target:r.payload_target ~payload_keeper_name:r.payload_keeper_name
    ~payload_summary:r.payload_summary
    ~payload_text:(page_payload_text r.definition)
    ~last_run ~queue ~hold_reason

let decode_schedule_page json =
  let* data = Planning_graphql_normalize.extract_normalized_data json in
  let* (root : Scheduled_automation_page_graphql_t.query_root) =
    try
      Ok
        (Scheduled_automation_page_graphql_j.query_root_of_string
           (Yojson.Safe.to_string data))
    with
    | Atdgen_runtime.Oj_run.Error msg ->
        Error ("scheduledAutomation GraphQL decode failed: " ^ msg)
    | Yojson.Json_error msg ->
        Error ("scheduledAutomation GraphQL JSON error: " ^ msg)
  in
  match root.Scheduled_automation_page_graphql_t.scheduled_automation with
  | Scheduled_automation_page_graphql_t.ScheduledAutomationPage page ->
      let* rows =
        decode_list "scheduledAutomation.requests" decode_page_schedule_row
          page.requests
      in
      let* total =
        sched_nonneg_int ~field:"scheduledAutomation.requestCount"
          page.request_count
      in
      let* active =
        sched_nonneg_int ~field:"scheduledAutomation.fsm.activeCount"
          page.fsm.active_count
      in
      let* due =
        sched_nonneg_int ~field:"scheduledAutomation.counts.due" page.counts.due
      in
      let* delivered =
        sched_nonneg_int ~field:"scheduledAutomation.wakeCounts.succeeded"
          page.wake_counts.succeeded
      in
      let* dispatch_failed =
        sched_nonneg_int ~field:"scheduledAutomation.wakeCounts.failed"
          page.wake_counts.failed
      in
      Ok
        {
          rows;
          next_cursor = sched_opt_nonblank page.next_cursor;
          total = Some total;
          active = Some active;
          due = Some due;
          delivered = Some delivered;
          dispatch_failed = Some dispatch_failed;
        }
  | Scheduled_automation_page_graphql_t.ScheduledAutomationUnavailable { detail }
    ->
      Error detail
  | Scheduled_automation_page_graphql_t.ScheduledAutomationInvalidCursor
      { detail } ->
      Error ("schedule cursor rejected: " ^ detail)
  | Scheduled_automation_page_graphql_t.ScheduledAutomationInvalidId { detail }
    ->
      Error detail
  | Scheduled_automation_page_graphql_t.ScheduledAutomationNotFound _ ->
      Error "schedule is no longer in the ledger"
  | Scheduled_automation_page_graphql_t.ScheduledAutomationDetail _ ->
      Error "expected ScheduledAutomationPage, got ScheduledAutomationDetail"

let decode_schedules_snapshot json =
  decode_schedule_page json
  |> Result.map (fun page -> (page.rows, page.next_cursor))

let detail_schedule_status = function
  | Scheduled_automation_detail_graphql_t.Sched_scheduled -> Sched_scheduled
  | Scheduled_automation_detail_graphql_t.Sched_due -> Sched_due
  | Scheduled_automation_detail_graphql_t.Sched_running -> Sched_running
  | Scheduled_automation_detail_graphql_t.Sched_succeeded -> Sched_succeeded
  | Scheduled_automation_detail_graphql_t.Sched_failed -> Sched_failed
  | Scheduled_automation_detail_graphql_t.Sched_cancelled -> Sched_cancelled
  | Scheduled_automation_detail_graphql_t.Sched_expired -> Sched_expired

let detail_schedule_source = function
  | Scheduled_automation_detail_graphql_t.Src_operator_request ->
      "operator_request"
  | Scheduled_automation_detail_graphql_t.Src_automated_request ->
      "automated_request"
  | Scheduled_automation_detail_graphql_t.Src_system_request -> "system_request"

let detail_payload_support = function
  | Scheduled_automation_detail_graphql_t.Support_supported -> "supported"
  | Scheduled_automation_detail_graphql_t.Support_unsupported -> "unsupported"
  | Scheduled_automation_detail_graphql_t.Support_unknown -> "unknown"

let detail_wake_disposition ~error = function
  | Scheduled_automation_detail_graphql_t.Wake_running -> Wake_running
  | Scheduled_automation_detail_graphql_t.Wake_succeeded -> Wake_succeeded
  | Scheduled_automation_detail_graphql_t.Wake_failed -> Wake_failed error

let detail_turn_disposition = function
  | Scheduled_automation_detail_graphql_t.Turn_completed -> Turn_completed
  | Scheduled_automation_detail_graphql_t.Turn_checkpointed -> Turn_checkpointed
  | Scheduled_automation_detail_graphql_t.Turn_input_required ->
      Turn_input_required
  | Scheduled_automation_detail_graphql_t.Turn_cancelled -> Turn_cancelled
  | Scheduled_automation_detail_graphql_t.Turn_skipped -> Turn_skipped
  | Scheduled_automation_detail_graphql_t.Turn_failed -> Turn_failed
  | Scheduled_automation_detail_graphql_t.Turn_rested -> Turn_rested

let detail_reaction_stage = function
  | Scheduled_automation_detail_graphql_t.Rx_conflicting_terminal_evidence ->
      Reaction_conflicting_terminal_evidence
  | Scheduled_automation_detail_graphql_t.Rx_matched_terminal_cancelled ->
      Reaction_matched_terminal_cancelled
  | Scheduled_automation_detail_graphql_t.Rx_matched_consumed_ack ->
      Reaction_matched_consumed_ack
  | Scheduled_automation_detail_graphql_t.Rx_matched_turn_finished ->
      Reaction_matched_turn_finished
  | Scheduled_automation_detail_graphql_t.Rx_matched_turn_started ->
      Reaction_matched_turn_started
  | Scheduled_automation_detail_graphql_t.Rx_matched_stimulus ->
      Reaction_matched_stimulus
  | Scheduled_automation_detail_graphql_t.Rx_not_found -> Reaction_not_found
  | Scheduled_automation_detail_graphql_t.Rx_quarantined -> Reaction_quarantined
  | Scheduled_automation_detail_graphql_t.Rx_read_error -> Reaction_read_error
  | Scheduled_automation_detail_graphql_t.Rx_missing_stimulus_id ->
      Reaction_missing_stimulus_id
  | Scheduled_automation_detail_graphql_t.Rx_invalid_stimulus_id ->
      Reaction_invalid_stimulus_id
  | Scheduled_automation_detail_graphql_t.Rx_unrecognized_receipt ->
      Reaction_unrecognized_receipt

let detail_queue_status = function
  | Scheduled_automation_detail_graphql_t.Q_matched_pending ->
      Queue_matched_pending
  | Scheduled_automation_detail_graphql_t.Q_retained_terminal_wake ->
      Queue_retained_terminal_wake
  | Scheduled_automation_detail_graphql_t.Q_withdrawn_at_cancel ->
      Queue_withdrawn_at_cancel
  | Scheduled_automation_detail_graphql_t.Q_not_found -> Queue_not_found
  | Scheduled_automation_detail_graphql_t.Q_matched_terminal_completed ->
      Queue_matched_terminal_completed
  | Scheduled_automation_detail_graphql_t.Q_matched_terminal_cancelled ->
      Queue_matched_terminal_cancelled
  | Scheduled_automation_detail_graphql_t.Q_terminal_projection_pending ->
      Queue_terminal_projection_pending
  | Scheduled_automation_detail_graphql_t.Q_transfer_projection_pending ->
      Queue_transfer_projection_pending
  | Scheduled_automation_detail_graphql_t.Q_evidence_invalid ->
      Queue_evidence_invalid
  | Scheduled_automation_detail_graphql_t.Q_read_error -> Queue_read_error
  | Scheduled_automation_detail_graphql_t.Q_unrecognized_receipt ->
      Queue_unrecognized_receipt

let detail_payload_text = function
  | Scheduled_automation_detail_graphql_t.ScheduleKeeperWakeDefinition
      { message } ->
      Some (Schedule_prompt message)
  | Scheduled_automation_detail_graphql_t.ScheduleLaneActDefinition
      { action_json } ->
      Some (Schedule_action (decode_lane_act_action_json action_json))
  | Scheduled_automation_detail_graphql_t.ScheduleOpaquePayloadDefinition _ ->
      None

let detail_hold_reason = function
  | Scheduled_automation_detail_graphql_t.ScheduleHoldWaitingUntil _ ->
      "waiting_until"
  | Scheduled_automation_detail_graphql_t
    .ScheduleHoldPreviousOccurrenceUnconsumed _ ->
      "previous_occurrence_unconsumed"
  | Scheduled_automation_detail_graphql_t.ScheduleHoldTargetIntakeFenced _ ->
      "target_intake_fenced"

let decode_detail_schedule_wake ~prefix
    (w : Scheduled_automation_detail_graphql_t.schedule_wake) =
  let* reaction =
    match w.keeper_reaction_evidence with
    | None -> Ok None
    | Some
        (ev : Scheduled_automation_detail_graphql_t.schedule_reaction_evidence)
      ->
        make_schedule_reaction
          ~prefix:(prefix ^ ".keeperReactionEvidence")
          ~stage:(detail_reaction_stage ev.status)
          ~outcome:
            (Option.map detail_turn_disposition ev.turn_finished_disposition)
          ~turn_started_at:ev.turn_started_recorded_at
          ~turn_finished_at:ev.turn_finished_recorded_at
          ~acked_at:ev.event_queue_ack_recorded_at
          ~cancelled_at:ev.event_queue_cancelled_recorded_at ~reason:ev.reason
        |> Result.map Option.some
  in
  make_schedule_run ~prefix ~due_at:w.due_at ~started_at:w.started_at
    ~finished_at:w.finished_at
    ~dispatch:
      (detail_wake_disposition ~error:(sched_opt_nonblank w.error) w.status)
    ~reaction

let decode_detail_schedule_row
    (r : Scheduled_automation_detail_graphql_t.schedule_request) =
  let* last_run =
    match r.last_wake with
    | None -> Ok None
    | Some w ->
        decode_detail_schedule_wake
          ~prefix:"scheduledAutomation.request.lastWake" w
        |> Result.map Option.some
  in
  let queue =
    Option.map
      (fun (q : Scheduled_automation_detail_graphql_t.schedule_queue_evidence) ->
        detail_queue_status q.status)
      r.keeper_queue_evidence
  in
  let hold_reason =
    Option.map
      (fun (h : Scheduled_automation_detail_graphql_t.schedule_runner_hold) ->
        detail_hold_reason h.reason)
      r.runner_hold
  in
  make_schedule_row ~prefix:"scheduledAutomation.request"
    ~schedule_instance_id:r.schedule_instance_id ~schedule_id:r.schedule_id
    ~status:(detail_schedule_status r.status)
    ~source:(detail_schedule_source r.source)
    ~scheduled_by_id:r.scheduled_by.actor_id ~requested_at:r.requested_at
    ~created_at:r.created_at ~edited_at:r.edited_at ~due_at:r.due_at
    ~next_due_at:r.next_due_at ~recurrence_kind:r.recurrence_kind
    ~recurrence_summary:r.recurrence_summary ~payload_kind:r.payload_kind
    ~payload_support:(detail_payload_support r.payload_support)
    ~payload_target:r.payload_target ~payload_keeper_name:r.payload_keeper_name
    ~payload_summary:r.payload_summary
    ~payload_text:(detail_payload_text r.definition)
    ~last_run ~queue ~hold_reason

let decode_schedule_history (query : schedule_history_query) json =
  let* data = Planning_graphql_normalize.extract_normalized_data json in
  let* (root : Scheduled_automation_detail_graphql_t.query_root) =
    try
      Ok
        (Scheduled_automation_detail_graphql_j.query_root_of_string
           (Yojson.Safe.to_string data))
    with
    | Atdgen_runtime.Oj_run.Error msg ->
        Error ("scheduledAutomation detail GraphQL decode failed: " ^ msg)
    | Yojson.Json_error msg ->
        Error ("scheduledAutomation detail GraphQL JSON error: " ^ msg)
  in
  match root.Scheduled_automation_detail_graphql_t.scheduled_automation with
  | Scheduled_automation_detail_graphql_t.ScheduledAutomationNotFound _ ->
      Error "schedule is no longer in the ledger"
  | Scheduled_automation_detail_graphql_t.ScheduledAutomationUnavailable
      { detail }
  | Scheduled_automation_detail_graphql_t.ScheduledAutomationInvalidId
      { detail } ->
      Error detail
  | Scheduled_automation_detail_graphql_t.ScheduledAutomationInvalidCursor
      { detail } ->
      Error ("schedule cursor rejected: " ^ detail)
  | Scheduled_automation_detail_graphql_t.ScheduledAutomationPage _ ->
      Error "expected ScheduledAutomationDetail, got ScheduledAutomationPage"
  | Scheduled_automation_detail_graphql_t.ScheduledAutomationDetail detail ->
      let* echoed =
        sched_nonblank ~field:"scheduledAutomation.scheduleId" detail.schedule_id
      in
      let* request = decode_detail_schedule_row detail.request in
      if
        not
          (String.equal echoed query.schedule_id
          && String.equal request.schedule_id query.schedule_id
          && String.equal request.schedule_instance_id query.instance_id)
      then Error "schedule changed; refresh the schedule list"
      else
        let* retention =
          sched_nonneg_int
            ~field:"scheduledAutomation.wakeRetentionPerSchedule"
            detail.wake_retention_per_schedule
        in
        let decode_run ~prior ~prefix
            (w : Scheduled_automation_detail_graphql_t.schedule_wake) =
          let* schedule_id =
            sched_nonblank ~field:(prefix ^ ".scheduleId") w.schedule_id
          in
          let* instance_id =
            sched_nonblank ~field:(prefix ^ ".scheduleInstanceId")
              w.schedule_instance_id
          in
          let is_current = String.equal instance_id query.instance_id in
          if
            (not (String.equal schedule_id query.schedule_id))
            || Bool.equal is_current prior
          then Error "schedule run belongs to a different schedule instance"
          else decode_detail_schedule_wake ~prefix w
        in
        let* runs =
          decode_list "scheduledAutomation.wakes"
            (decode_run ~prior:false ~prefix:"scheduledAutomation.wakes[]")
            detail.wakes
        in
        let* prior_runs =
          decode_list "scheduledAutomation.priorWakes"
            (decode_run ~prior:true ~prefix:"scheduledAutomation.priorWakes[]")
            detail.prior_wakes
        in
        let runs =
          match (runs, Option.bind request.observation (fun o -> o.last_run)) with
          | ({ reaction = None; _ } as first) :: rest, Some latest ->
              { first with reaction = latest.reaction } :: rest
          | [], _ | _ :: _, None | { reaction = Some _; _ } :: _, Some _ -> runs
        in
        Ok { request; runs; prior_runs; retention = Some retention }

type schedule_repeat =
  | Repeat_once
  | Repeat_every of { interval_sec : int }

type schedule_create_request = {
  keeper_name : string;
  message : string;
  first_due_in_sec : int;
  repeat : schedule_repeat;
}

(* The route validates the body against the [masc_schedule_create] tool
   schema, which takes no other field (config/tools/masc_schedule_create.toml).
   The first due time is a delay, so it counts from the server's clock and
   not the terminal's. *)
let encode_schedule_create (req : schedule_create_request) =
  let recurrence =
    match req.repeat with
    | Repeat_once -> [ ("recurrence_kind", `String "one_shot") ]
    | Repeat_every { interval_sec } ->
        [
          ("recurrence_kind", `String "interval");
          ("recurrence_interval_sec", `Int interval_sec);
        ]
  in
  `Assoc
    ([
       ("keeper_name", `String req.keeper_name);
       ("message", `String req.message);
       ("due_in_sec", `Int req.first_due_in_sec);
     ]
    @ recurrence)

type ask_mode =
  | Ask_single
  | Ask_multi

type ask_choice = {
  choice_id : string;
  label : string;
  description : string option;
}

type ask_question = {
  question_id : string;
  header : string;
  prompt : string;
  mode : ask_mode;
  allow_free_text : bool;
  free_text_hint : string option;
  choices : ask_choice list;
}

type ask_resolution =
  | Ask_open
  | Ask_answered of { answered_at : float; question_ids : string list }
  | Ask_withdrawn of { reason : string; withdrawn_at : float }

type ask_row = {
  ask_id : string;
  keeper : string;
  asked_at : float;
  context : string option;
  questions : ask_question list;
  resolution : ask_resolution;
}

type ask_response =
  | Ask_chose of string list
  | Ask_wrote of string
  | Ask_skipped

type held_tool_approval = {
  approval_id : string;
  tool_call_id : string;
  keeper : string;
  tool : string;
  args_preview : string;
  question : string;
  because : string option;
  asked_at : float;
  timeout_sec : float option;
}

type tool_approval_decision =
  | Tool_approve
  | Tool_deny

type gate_pending = {
  id : string;
  keeper : string;
  tool_name : string;
  input_preview : string option;
  waiting_s : float option;
  phase : string;
}

let decode_ask_choice json =
  let* choice_id = required_nonblank_string json "choice_id" in
  let* label = required_nonblank_string json "label" in
  let* description = optional_nonblank_string json "description" in
  Ok { choice_id; label; description }

let ask_mode_of_string = function
  | "single" -> Some Ask_single
  | "multi" -> Some Ask_multi
  | _ -> None

let decode_ask_question json =
  let* question_id = required_nonblank_string json "question_id" in
  let* header = required_string_field json "header" in
  let* prompt = required_nonblank_string json "prompt" in
  let* mode = decode_enum ~field:"mode" ask_mode_of_string json in
  let* allow_free_text, free_text_hint =
    match member "free_text" json with
    | `Null -> Ok (false, None)
    | `Assoc _ as ft ->
        let* allowed = required_bool_field ft "allowed" in
        let* hint = optional_nonblank_string ft "hint" in
        Ok (allowed, hint)
    | bad -> field_type_error "free_text" "an object or null" bad
  in
  let* choice_items = optional_list_field json "choices" in
  let* choices = decode_list "choices" decode_ask_choice choice_items in
  Ok
    {
      question_id;
      header;
      prompt;
      mode;
      allow_free_text;
      free_text_hint;
      choices;
    }

let decode_ask_resolution json =
  let* state = required_nonblank_string json "state" in
  match state with
  | "open" -> Ok Ask_open
  | "answered" ->
      let* answered_at = required_finite_float json "answered_at" in
      let* question_ids = required_string_list json "answered_question_ids" in
      Ok (Ask_answered { answered_at; question_ids })
  | "withdrawn" ->
      let* reason = required_string_field json "reason" in
      let* withdrawn_at = required_finite_float json "withdrawn_at" in
      Ok (Ask_withdrawn { reason; withdrawn_at })
  | other -> Error (Printf.sprintf "unknown ask resolution state %S" other)

let decode_graphql_ask_choice (c : Keeper_asks_graphql_t.keeper_ask_choice) =
  let* choice_id =
    sched_nonblank ~field:"keeperAsks.asks[].questions[].choices[].choiceId"
      c.choice_id
  in
  let* label =
    sched_nonblank ~field:"keeperAsks.asks[].questions[].choices[].label"
      c.label
  in
  Ok { choice_id; label; description = sched_opt_nonblank c.description }

let decode_graphql_ask_question (q : Keeper_asks_graphql_t.keeper_ask_question) =
  let* question_id =
    sched_nonblank ~field:"keeperAsks.asks[].questions[].questionId"
      q.question_id
  in
  let* prompt =
    sched_nonblank ~field:"keeperAsks.asks[].questions[].prompt" q.prompt
  in
  let mode =
    match q.mode with
    | Keeper_asks_graphql_t.Mode_single -> Ask_single
    | Keeper_asks_graphql_t.Mode_multi -> Ask_multi
  in
  let* choices =
    decode_list "keeperAsks.asks[].questions[].choices" decode_graphql_ask_choice
      q.choices
  in
  Ok
    {
      question_id;
      header = q.header;
      prompt;
      mode;
      allow_free_text = q.free_text.allowed;
      free_text_hint = sched_opt_nonblank q.free_text.hint;
      choices;
    }

let decode_graphql_ask_resolution = function
  | Keeper_asks_graphql_t.KeeperAskOpen _ -> Ok Ask_open
  | Keeper_asks_graphql_t.KeeperAskAnswered
      { answered_at; answered_question_ids } ->
      let* answered_at =
        sched_finite_float ~field:"keeperAsks.asks[].resolution.answeredAt"
          answered_at
      in
      Ok (Ask_answered { answered_at; question_ids = answered_question_ids })
  | Keeper_asks_graphql_t.KeeperAskWithdrawn { reason; withdrawn_at } ->
      let* withdrawn_at =
        sched_finite_float ~field:"keeperAsks.asks[].resolution.withdrawnAt"
          withdrawn_at
      in
      Ok (Ask_withdrawn { reason; withdrawn_at })

let decode_graphql_ask_row (row : Keeper_asks_graphql_t.keeper_ask) =
  let* ask_id = sched_nonblank ~field:"keeperAsks.asks[].askId" row.ask_id in
  let* keeper = sched_nonblank ~field:"keeperAsks.asks[].keeperName" row.keeper in
  let* asked_at =
    sched_finite_float ~field:"keeperAsks.asks[].askedAt" row.asked_at
  in
  let* questions =
    decode_list "keeperAsks.asks[].questions" decode_graphql_ask_question
      row.questions
  in
  let* resolution = decode_graphql_ask_resolution row.resolution in
  Ok
    {
      ask_id;
      keeper;
      asked_at;
      context = sched_opt_nonblank row.context;
      questions;
      resolution;
    }

let decode_asks_snapshot json =
  let* data = Planning_graphql_normalize.extract_normalized_data json in
  let* (root : Keeper_asks_graphql_t.query_root) =
    try
      Ok
        (Keeper_asks_graphql_j.query_root_of_string (Yojson.Safe.to_string data))
    with
    | Atdgen_runtime.Oj_run.Error msg ->
        Error ("keeperAsks GraphQL decode failed: " ^ msg)
    | Yojson.Json_error msg ->
        Error ("keeperAsks GraphQL JSON error: " ^ msg)
  in
  match root.Keeper_asks_graphql_t.keeper_asks with
  | Keeper_asks_graphql_t.KeeperAsksList { asks } ->
      decode_list "keeperAsks.asks" decode_graphql_ask_row asks
  | Keeper_asks_graphql_t.KeeperAsksNotFound { keeper_name = _; detail } ->
      Error detail
  | Keeper_asks_graphql_t.KeeperAsksUnavailable { detail } -> Error detail

let require_nonblank_approval_field field s =
  let trimmed = String.trim s in
  if String.equal trimmed "" then
    Error (Printf.sprintf "keeperToolApprovals[].%s must not be blank" field)
  else Ok trimmed

let require_approval_seconds ~non_negative field f =
  if not (Float.is_finite f) then
    Error (Printf.sprintf "keeperToolApprovals[].%s must be finite" field)
  else if non_negative && f < 0.0 then
    Error (Printf.sprintf "keeperToolApprovals[].%s must be non-negative" field)
  else Ok f

let decode_tool_approval_row
    (row : Keeper_tool_approvals_graphql_t.keeper_tool_approval) =
  let* approval_id = require_nonblank_approval_field "approvalId" row.approval_id in
  let* tool_call_id = require_nonblank_approval_field "toolCallId" row.tool_call_id in
  let* keeper = require_nonblank_approval_field "keeper" row.keeper in
  let* tool = require_nonblank_approval_field "tool" row.tool in
  let* asked_at = require_approval_seconds ~non_negative:false "askedAt" row.asked_at in
  let* timeout_sec =
    match row.timeout_sec with
    | None -> Ok None
    | Some secs ->
      Result.map Option.some
        (require_approval_seconds ~non_negative:true "timeoutSec" secs)
  in
  Ok
    {
      approval_id;
      tool_call_id;
      keeper;
      tool;
      args_preview = row.args;
      question = row.question;
      because = nonblank_opt (Some row.because);
      asked_at;
      timeout_sec;
    }

let decode_tool_approvals json =
  let* data = Planning_graphql_normalize.extract_normalized_data json in
  let* (root : Keeper_tool_approvals_graphql_t.query_root) =
    try
      Ok
        (Keeper_tool_approvals_graphql_j.query_root_of_string
           (Yojson.Safe.to_string data))
    with
    | Atdgen_runtime.Oj_run.Error msg ->
        Error ("keeperToolApprovals GraphQL decode failed: " ^ msg)
    | Yojson.Json_error msg ->
        Error ("keeperToolApprovals GraphQL JSON error: " ^ msg)
  in
  decode_list "keeperToolApprovals" decode_tool_approval_row
    root.Keeper_tool_approvals_graphql_t.keeper_tool_approvals

let decode_ask_answers json =
  let* items = match json with
    | `List items -> Ok items
    | `Assoc _ | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ ->
        Error "answers: expected array"
  in
  let decode_answer item =
    let* question_id = required_string_field item "question_id" in
    let* response = required_object_field item "response" in
    let* kind = required_string_field response "kind" in
    let* value =
      match kind with
      | "chose" ->
          let* ids = required_list_field response "choice_ids" in
          let* choices = decode_list "choice_ids" (function
            | `String id -> Ok id
            | `List _ | `Assoc _ | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ ->
                Error "choice ID must be a string") ids in
          Ok (Ask_chose choices)
      | "wrote" ->
          let* text = required_string_field response "text" in
          Ok (Ask_wrote text)
      | "skipped" -> Ok Ask_skipped
      | other -> Error ("Unknown answer kind: " ^ other)
    in
    Ok (question_id, value)
  in
  decode_list "answers" decode_answer items

let encode_ask_response = function
  | Ask_chose choice_ids ->
      `Assoc
        [
          ("kind", `String "chose");
          ("choice_ids", `List (List.map (fun c -> `String c) choice_ids));
        ]
  | Ask_wrote text ->
      `Assoc [ ("kind", `String "wrote"); ("text", `String text) ]
  | Ask_skipped -> `Assoc [ ("kind", `String "skipped") ]

let encode_ask_answer ~keeper ~ask_id ?session_id ~answers () =
  let session_field =
    match session_id with
    | None -> []
    | Some sid -> [ ("session_id", `String sid) ]
  in
  `Assoc
    ([
       ("name", `String keeper);
       ("ask_id", `String ask_id);
       ( "answers"
       , `List
           (List.map
              (fun (question_id, response) ->
                `Assoc
                  [
                    ("question_id", `String question_id);
                    ("response", encode_ask_response response);
                  ])
              answers) );
     ]
    @ session_field)

let encode_tool_approval_decision ~keeper ~tool_call_id ~approval_id ~decision
    ?expected_workspace () =
  let decision_str =
    match decision with Tool_approve -> "approve" | Tool_deny -> "deny"
  in
  let ws_field =
    match expected_workspace with
    | None -> []
    | Some ws -> [ ("expected_workspace", encode_expected_workspace ws) ]
  in
  `Assoc
    ([
       ("name", `String keeper);
       ("tool_call_id", `String tool_call_id);
       ("approval_id", `String approval_id);
       ("decision", `String decision_str);
     ]
    @ ws_field)

(* The tool-approval route answers 200 with [settled] and [remembered]
   (server_routes_http_keeper_control.ml). [remembered] is only read when
   [settled] is false, so the server never sends both as true. *)
type tool_approval_outcome =
  | Tool_approval_settled
  | Tool_approval_remembered
  | Tool_approval_no_waiting_call

let decode_tool_approval_outcome json =
  let* settled = required_bool_field json "settled" in
  let* remembered = required_bool_field json "remembered" in
  match (settled, remembered) with
  | true, false -> Ok Tool_approval_settled
  | false, true -> Ok Tool_approval_remembered
  | false, false -> Ok Tool_approval_no_waiting_call
  | true, true -> Error "tool approval answer is both settled and remembered"

let encode_gate_resolution ~id ~approved ~reason =
  `Assoc
    ([
       ("id", `String id);
       ("decision", `String (if approved then "approve" else "reject"));
     ]
    @ match reason with None -> [] | Some r -> [ ("reason", `String r) ])

type candle_ledger_state =
  | Ledger_present
  | Ledger_missing
  | Ledger_unavailable of string

type candle_allocation = {
  keeper : string;
  amount_milli : int;
  weight : int;
}

type candle_event_kind =
  | Candle_paid of {
      goal_id : string;
      total_milli : int;
      allocations : candle_allocation list;
    }
  | Candle_purchased of { keeper : string; item : string; amount_milli : int; equipped : bool }
  | Candle_granted of { keeper : string; amount_milli : int; reason : string }
  | Candle_gifted of {
      from_keeper : string;
      to_keeper : string;
      amount_milli : int;
      reason : string;
    }
  | Candle_gifted_item of {
      from_keeper : string;
      to_keeper : string;
      item : string;
    }
  | Candle_equipped of { keeper : string; slot : string; choice : string }
  | Candle_half_life_set of {
      mode : string;
      half_life_hours : int option;
      half_life_sec : float option;
    }
  | Candle_snapshot of {
      goal_id : string;
      title : string;
      linked_task_count : int;
    }
  | Candle_payout_owed of { goal_id : string }
  | Candle_candidates of {
      goal_id : string;
      observation : string;
      candidate_task_count : int;
      candidate_keeper_count : int;
    }
  | Candle_candidates_fenced of {
      goal_id : string;
      observation : string;
      candidate_task_count : int;
      candidate_keeper_count : int;
    }
  | Candle_window_held of { goal_id : string; task_count : int }
  | Candle_window_released of { goal_id : string }
  | Candle_unattributed of {
      goal_id : string;
      reason : string;
      observation : string;
      diagnostic_hint : string option;
    }
  | Candle_payout_failed of { goal_id : string; due_date : string }

type candle_event = {
  seq : int;
  at_unix : float;
  kind : candle_event_kind;
}

type candle_balance_row = {
  keeper : string;
  balance_milli : int;
  decayed_milli : string;
  last_event_unix : float option;
  owned_items : string list;
}

type candle_diagnostics = {
  unattributed_count : int;
  backlog_fenced_count : int;
  zero_linked_tasks_goals : int;
  held_windows_count : int;
}

type candle_ledger = {
  ledger_state : candle_ledger_state;
  total_events : int;
  balance_error : string option;
  policy_configuration : string;
  pricing_mode : string;
  disabled_reason : string option;
  half_life_sec : float option;
  issued_milli : string;
  burned_milli : string;
  circulating_milli : string;
  total_supply_milli : string;
  active_keepers : int;
  diagnostics : candle_diagnostics;
  balances : candle_balance_row list;
  recent_events : candle_event list;
}

type candle_ledger_read =
  | Candle_ledger_ready of candle_ledger
  | Candle_ledger_unavailable of { reason : string }

let candle_nonblank ~field s =
  let trimmed = String.trim s in
  if String.equal trimmed "" then
    Error (Printf.sprintf "candleLedger.%s must not be blank" field)
  else Ok trimmed

let candle_nonblank_opt = function
  | None -> None
  | Some s ->
      let trimmed = String.trim s in
      if String.equal trimmed "" then None else Some trimmed

let candle_require_opt_nonblank ~field = function
  | None -> Error (Printf.sprintf "candleLedger.%s is required" field)
  | Some s -> candle_nonblank ~field s

let candle_require_opt_string ~field = function
  | None -> Error (Printf.sprintf "candleLedger.%s is required" field)
  | Some s -> Ok s

let candle_require_nonneg_int ~field n =
  if n >= 0 then Ok n
  else Error (Printf.sprintf "candleLedger.%s must be non-negative: %d" field n)

let candle_require_opt_nonneg_int ~field = function
  | None -> Error (Printf.sprintf "candleLedger.%s is required" field)
  | Some n -> candle_require_nonneg_int ~field n

let candle_parse_nonneg_decimal_int ~field raw =
  let trimmed = String.trim raw in
  let len = String.length trimmed in
  let rec all_digits i =
    if i = len then true
    else
      let c = trimmed.[i] in
      if c >= '0' && c <= '9' then all_digits (i + 1) else false
  in
  if len = 0 || not (all_digits 0) then
    Error
      (Printf.sprintf "candleLedger.%s must be a non-negative decimal integer: %S"
         field raw)
  else
    match int_of_string_opt trimmed with
    | Some n when n >= 0 -> Ok n
    | Some _ | None ->
        Error
          (Printf.sprintf "candleLedger.%s out of int range: %S" field raw)

let candle_require_opt_nonneg_decimal_int ~field = function
  | None -> Error (Printf.sprintf "candleLedger.%s is required" field)
  | Some raw -> candle_parse_nonneg_decimal_int ~field raw

let candle_require_finite_float ~field f =
  if Float.is_finite f then Ok f
  else Error (Printf.sprintf "candleLedger.%s must be finite" field)

let candle_require_opt_finite_float ~field = function
  | None -> Ok None
  | Some f -> Result.map Option.some (candle_require_finite_float ~field f)

let candle_configuration_to_string = function
  | Candle_ledger_graphql_t.Cfg_off -> "off"
  | Candle_ledger_graphql_t.Cfg_disabled -> "disabled"
  | Candle_ledger_graphql_t.Cfg_enabled -> "enabled"

let candle_pricing_mode_to_string = function
  | Candle_ledger_graphql_t.Pricing_off -> "off"
  | Candle_ledger_graphql_t.Pricing_disabled -> "disabled"
  | Candle_ledger_graphql_t.Pricing_fixed -> "fixed"
  | Candle_ledger_graphql_t.Pricing_supply_scaled -> "supply_scaled"

let candle_half_life_mode_to_string = function
  | Candle_ledger_graphql_t.Half_life_off -> "off"
  | Candle_ledger_graphql_t.Half_life_decay -> "decay"

let candle_unattributed_reason_to_string = function
  | Candle_ledger_graphql_t.Reason_no_candidates -> "no_candidates"
  | Candle_ledger_graphql_t.Reason_all_unrelated -> "all_unrelated"
  | Candle_ledger_graphql_t.Reason_no_related_keepers -> "no_related_keepers"
  | Candle_ledger_graphql_t.Reason_window_released -> "window_released"

let decode_candle_balance_graphql
    (row : Candle_ledger_graphql_t.candle_balance_row) =
  let* keeper = candle_nonblank ~field:"balances[].keeper" row.bal_keeper in
  let* balance_milli =
    candle_parse_nonneg_decimal_int ~field:"balances[].balanceMilli"
      row.bal_balance_milli
  in
  let* last_event_unix =
    candle_require_opt_finite_float ~field:"balances[].lastEventUnix"
      row.bal_last_event_unix
  in
  Ok
    {
      keeper;
      balance_milli;
      decayed_milli = row.bal_decayed_milli;
      last_event_unix;
      owned_items = row.bal_owned_items;
    }

let decode_candle_allocation_graphql
    (alloc : Candle_ledger_graphql_t.candle_allocation) =
  let* keeper = candle_nonblank ~field:"allocations[].keeper" alloc.alloc_keeper in
  let* amount_milli =
    candle_parse_nonneg_decimal_int ~field:"allocations[].amountMilli"
      alloc.alloc_amount_milli
  in
  let* weight =
    candle_require_nonneg_int ~field:"allocations[].weight" alloc.alloc_weight
  in
  Ok { keeper; amount_milli; weight }

let decode_candle_event_graphql (ev : Candle_ledger_graphql_t.candle_event) =
  let* at_unix =
    candle_require_finite_float ~field:"recentEvents[].atUnix" ev.ev_at_unix
  in
  let* kind =
    match ev.ev_kind with
    | Candle_ledger_graphql_t.Ev_paid ->
        let* goal_id =
          candle_require_opt_nonblank ~field:"recentEvents[].goalId" ev.ev_goal_id
        in
        let* total_milli =
          candle_require_opt_nonneg_decimal_int ~field:"recentEvents[].totalMilli"
            ev.ev_total_milli
        in
        let* allocations =
          decode_list "allocations" decode_candle_allocation_graphql
            ev.ev_allocations
        in
        Ok (Candle_paid { goal_id; total_milli; allocations })
    | Candle_ledger_graphql_t.Ev_purchased ->
        let* keeper =
          candle_require_opt_nonblank ~field:"recentEvents[].keeper" ev.ev_keeper
        in
        let* item =
          candle_require_opt_nonblank ~field:"recentEvents[].item" ev.ev_item
        in
        let* amount_milli =
          candle_require_opt_nonneg_decimal_int ~field:"recentEvents[].amountMilli"
            ev.ev_amount_milli
        in
        let* equipped =
          match ev.ev_equipped with
          | Some b -> Ok b
          | None -> Error "candleLedger.recentEvents[].equipped is required"
        in
        Ok (Candle_purchased { keeper; item; amount_milli; equipped })
    | Candle_ledger_graphql_t.Ev_granted ->
        let* keeper =
          candle_require_opt_nonblank ~field:"recentEvents[].keeper" ev.ev_keeper
        in
        let* amount_milli =
          candle_require_opt_nonneg_decimal_int ~field:"recentEvents[].amountMilli"
            ev.ev_amount_milli
        in
        let* reason =
          candle_require_opt_string ~field:"recentEvents[].reason" ev.ev_reason
        in
        Ok (Candle_granted { keeper; amount_milli; reason })
    | Candle_ledger_graphql_t.Ev_gifted ->
        let* from_keeper =
          candle_require_opt_nonblank ~field:"recentEvents[].fromKeeper"
            ev.ev_from_keeper
        in
        let* to_keeper =
          candle_require_opt_nonblank ~field:"recentEvents[].toKeeper"
            ev.ev_to_keeper
        in
        let* amount_milli =
          candle_require_opt_nonneg_decimal_int ~field:"recentEvents[].amountMilli"
            ev.ev_amount_milli
        in
        let* reason =
          candle_require_opt_string ~field:"recentEvents[].reason" ev.ev_reason
        in
        Ok (Candle_gifted { from_keeper; to_keeper; amount_milli; reason })
    | Candle_ledger_graphql_t.Ev_gifted_item ->
        let* from_keeper =
          candle_require_opt_nonblank ~field:"recentEvents[].fromKeeper"
            ev.ev_from_keeper
        in
        let* to_keeper =
          candle_require_opt_nonblank ~field:"recentEvents[].toKeeper"
            ev.ev_to_keeper
        in
        let* item =
          candle_require_opt_nonblank ~field:"recentEvents[].item" ev.ev_item
        in
        Ok (Candle_gifted_item { from_keeper; to_keeper; item })
    | Candle_ledger_graphql_t.Ev_equipped ->
        let* keeper =
          candle_require_opt_nonblank ~field:"recentEvents[].keeper" ev.ev_keeper
        in
        let* slot =
          candle_require_opt_nonblank ~field:"recentEvents[].slot" ev.ev_slot
        in
        let* choice =
          candle_require_opt_nonblank ~field:"recentEvents[].choice" ev.ev_choice
        in
        Ok (Candle_equipped { keeper; slot; choice })
    | Candle_ledger_graphql_t.Ev_half_life_set -> (
        match ev.ev_half_life with
        | None -> Error "candleLedger.recentEvents[].halfLife is required"
        | Some hl ->
            let mode = candle_half_life_mode_to_string hl.hl_mode in
            let* half_life_sec =
              candle_require_opt_finite_float
                ~field:"recentEvents[].halfLife.halfLifeSec" hl.hl_sec
            in
            Ok
              (Candle_half_life_set
                 { mode; half_life_hours = hl.hl_hours; half_life_sec }))
    | Candle_ledger_graphql_t.Ev_snapshot ->
        let* goal_id =
          candle_require_opt_nonblank ~field:"recentEvents[].goalId" ev.ev_goal_id
        in
        let* title =
          candle_require_opt_string ~field:"recentEvents[].title" ev.ev_title
        in
        let* linked_task_count =
          candle_require_opt_nonneg_int ~field:"recentEvents[].linkedTaskCount"
            ev.ev_linked_task_count
        in
        Ok (Candle_snapshot { goal_id; title; linked_task_count })
    | Candle_ledger_graphql_t.Ev_payout_owed ->
        let* goal_id =
          candle_require_opt_nonblank ~field:"recentEvents[].goalId" ev.ev_goal_id
        in
        Ok (Candle_payout_owed { goal_id })
    | Candle_ledger_graphql_t.Ev_candidates ->
        let* goal_id =
          candle_require_opt_nonblank ~field:"recentEvents[].goalId" ev.ev_goal_id
        in
        let* observation =
          candle_require_opt_nonblank ~field:"recentEvents[].observation"
            ev.ev_observation
        in
        let* candidate_task_count =
          candle_require_opt_nonneg_int ~field:"recentEvents[].candidateTaskCount"
            ev.ev_candidate_task_count
        in
        let* candidate_keeper_count =
          candle_require_opt_nonneg_int
            ~field:"recentEvents[].candidateKeeperCount"
            ev.ev_candidate_keeper_count
        in
        Ok
          (Candle_candidates
             {
               goal_id;
               observation;
               candidate_task_count;
               candidate_keeper_count;
             })
    | Candle_ledger_graphql_t.Ev_candidates_fenced ->
        let* goal_id =
          candle_require_opt_nonblank ~field:"recentEvents[].goalId" ev.ev_goal_id
        in
        let* observation =
          candle_require_opt_nonblank ~field:"recentEvents[].observation"
            ev.ev_observation
        in
        let* candidate_task_count =
          candle_require_opt_nonneg_int ~field:"recentEvents[].candidateTaskCount"
            ev.ev_candidate_task_count
        in
        let* candidate_keeper_count =
          candle_require_opt_nonneg_int
            ~field:"recentEvents[].candidateKeeperCount"
            ev.ev_candidate_keeper_count
        in
        Ok
          (Candle_candidates_fenced
             {
               goal_id;
               observation;
               candidate_task_count;
               candidate_keeper_count;
             })
    | Candle_ledger_graphql_t.Ev_candidate_window_held ->
        let* goal_id =
          candle_require_opt_nonblank ~field:"recentEvents[].goalId" ev.ev_goal_id
        in
        let* task_count =
          candle_require_opt_nonneg_int ~field:"recentEvents[].taskCount"
            ev.ev_task_count
        in
        Ok (Candle_window_held { goal_id; task_count })
    | Candle_ledger_graphql_t.Ev_candidate_window_released ->
        let* goal_id =
          candle_require_opt_nonblank ~field:"recentEvents[].goalId" ev.ev_goal_id
        in
        Ok (Candle_window_released { goal_id })
    | Candle_ledger_graphql_t.Ev_unattributed ->
        let* goal_id =
          candle_require_opt_nonblank ~field:"recentEvents[].goalId" ev.ev_goal_id
        in
        let* reason =
          match ev.ev_unattributed_reason with
          | None ->
              Error "candleLedger.recentEvents[].unattributedReason is required"
          | Some r -> Ok (candle_unattributed_reason_to_string r)
        in
        let* observation =
          candle_require_opt_nonblank ~field:"recentEvents[].observation"
            ev.ev_observation
        in
        let diagnostic_hint = candle_nonblank_opt ev.ev_diagnostic_hint in
        Ok (Candle_unattributed { goal_id; reason; observation; diagnostic_hint })
    | Candle_ledger_graphql_t.Ev_payout_failed ->
        let* goal_id =
          candle_require_opt_nonblank ~field:"recentEvents[].goalId" ev.ev_goal_id
        in
        let* due_date =
          candle_require_opt_nonblank ~field:"recentEvents[].dueDate"
            ev.ev_due_date
        in
        Ok (Candle_payout_failed { goal_id; due_date })
  in
  Ok { seq = ev.ev_seq; at_unix; kind }

let decode_candle_diagnostics_graphql
    (diag : Candle_ledger_graphql_t.candle_diagnostics) =
  let* unattributed_count =
    candle_require_nonneg_int ~field:"diagnostics.unattributedCount"
      diag.unattributed_count
  in
  let* backlog_fenced_count =
    candle_require_nonneg_int ~field:"diagnostics.backlogFencedCount"
      diag.backlog_fenced_count
  in
  let* zero_linked_tasks_goals =
    candle_require_nonneg_int ~field:"diagnostics.zeroLinkedTasksGoals"
      diag.zero_linked_tasks_goals
  in
  let* held_windows_count =
    candle_require_nonneg_int ~field:"diagnostics.heldWindowsCount"
      diag.held_windows_count
  in
  Ok
    {
      unattributed_count;
      backlog_fenced_count;
      zero_linked_tasks_goals;
      held_windows_count;
    }

let decode_candle_ledger_read json =
  let* normalized = Planning_graphql_normalize.extract_normalized_data json in
  let* (root : Candle_ledger_graphql_t.query_root) =
    try
      Ok
        (Candle_ledger_graphql_j.read_query_root
           (Yojson.Safe.init_lexer ())
           (Lexing.from_string (Yojson.Safe.to_string normalized)))
    with
    | Atdgen_runtime.Oj_run.Error msg ->
        Error ("candleLedger GraphQL decode failed: " ^ msg)
    | Yojson.Json_error msg ->
        Error ("candleLedger GraphQL JSON error: " ^ msg)
  in
  match root.Candle_ledger_graphql_t.candle_ledger with
  | Candle_ledger_graphql_t.CandleLedgerUnavailable u ->
      let reason =
        match candle_nonblank_opt (Some u.unavail_reason) with
        | Some r -> r
        | None -> "candle ledger unavailable"
      in
      Ok (Candle_ledger_unavailable { reason })
  | Candle_ledger_graphql_t.CandleLedgerReady ready ->
      let ledger_state =
        match ready.ledger_state with
        | Candle_ledger_graphql_t.State_present -> Ledger_present
        | Candle_ledger_graphql_t.State_missing -> Ledger_missing
      in
      let* total_events =
        candle_require_nonneg_int ~field:"totalEvents" ready.total_events
      in
      let balance_error = candle_nonblank_opt ready.balance_error in
      let policy_configuration =
        candle_configuration_to_string ready.policy.pol_configuration
      in
      let pricing_mode =
        candle_pricing_mode_to_string ready.policy.pol_pricing_mode
      in
      let disabled_reason = candle_nonblank_opt ready.policy.pol_disabled_reason in
      let* half_life_sec =
        candle_require_opt_finite_float ~field:"policy.halfLife.halfLifeSec"
          ready.policy.pol_half_life.hl_sec
      in
      let* active_keepers =
        candle_require_nonneg_int ~field:"supply.activeKeepers"
          ready.supply.active_keepers
      in
      let* diagnostics = decode_candle_diagnostics_graphql ready.diagnostics in
      let* balances =
        decode_list "balances" decode_candle_balance_graphql ready.balances
      in
      let* recent_events =
        decode_list "recentEvents" decode_candle_event_graphql ready.recent_events
      in
      Ok
        (Candle_ledger_ready
           {
             ledger_state;
             total_events;
             balance_error;
             policy_configuration;
             pricing_mode;
             disabled_reason;
             half_life_sec;
             issued_milli = ready.supply.issued_milli;
             burned_milli = ready.supply.burned_milli;
             circulating_milli = ready.supply.circulating_milli;
             total_supply_milli = ready.supply.total_supply_milli;
             active_keepers;
             diagnostics;
             balances;
             recent_events;
           })

let decode_candle_ledger json =
  match decode_candle_ledger_read json with
  | Error _ as err -> err
  | Ok (Candle_ledger_ready ledger) -> Ok ledger
  | Ok (Candle_ledger_unavailable { reason }) ->
      Error ("candle ledger unavailable: " ^ reason)

(* --- Wave 3: Harness Health & Verification Evidence / Summary / Rocq --- *)

let harness_health_path = Harness_health_graphql_query.get_path

let verification_evidence_path ~task_id ~verification_id =
  Verification_evidence_graphql_query.get_path ~task_id ~verification_id

let verification_summary_path = Verification_summary_graphql_query.get_path
let verification_rocq_path = Verification_rocq_graphql_query.get_path

type harness_verdict_decision =
  | Harness_approve
  | Harness_reject

type harness_verdict_row = {
  timestamp : float;
  task_id : string;
  task_title : string;
  agent_name : string;
  gate : string;
  decision : harness_verdict_decision;
  reason : string;
  evaluator_runtime : string;
  fallback_reason : string option;
  notes_hash : string;
}

type harness_calibration = {
  total_verdicts : int;
  approve_count : int;
  reject_count : int;
  labeled_count : int;
  false_positive_count : int;
  false_negative_count : int;
  agreement_rate : float option;
  fallback_count : int;
  distinct_runtime_count : int;
  verdicts_with_generator_runtime : int;
  distinct_runtime_rate : float option;
  recent_fallback_reasons : string list;
  unreadable_record_count : int;
}

type harness_health = {
  generated_at : float;
  scope_note : string;
  evaluator_status : string;
  fallback_ratio : float option;
  last_signal_at : float option;
  calibration : harness_calibration;
  recent_verdicts : harness_verdict_row list;
  unreadable_verdicts_count : int;
}

let is_valid_notes_hash s =
  let len = String.length s in
  if len <> 64 then false
  else
    let rec loop i =
      if i = 64 then true
      else
        let c = s.[i] in
        if (c >= '0' && c <= '9') || (c >= 'a' && c <= 'f') then loop (i + 1)
        else false
    in
    loop 0

let harness_rail_status_to_string = function
  | Harness_health_graphql_t.HEALTHY -> "healthy"
  | Harness_health_graphql_t.WARNING -> "warning"
  | Harness_health_graphql_t.STALE -> "stale"
  | Harness_health_graphql_t.IDLE -> "idle"

let harness_evaluation_gate_to_string = function
  | Harness_health_graphql_t.STRUCTURED_TOOL -> "structured_tool"
  | Harness_health_graphql_t.INVALID_VERDICT -> "invalid_verdict"
  | Harness_health_graphql_t.EVALUATOR_UNAVAILABLE -> "evaluator_unavailable"

let harness_verdict_decision_to_string = function
  | Harness_approve -> "approve"
  | Harness_reject -> "reject"

let format_harness_verdict decision reason =
  match reason with
  | "" -> harness_verdict_decision_to_string decision
  | r -> harness_verdict_decision_to_string decision ^ ":" ^ r

let harness_verdict_label (row : harness_verdict_row) =
  format_harness_verdict row.decision row.reason

let require_finite_float label f =
  if Float.is_finite f then Ok f
  else Error (Printf.sprintf "harnessHealth.%s must be finite" label)

let require_optional_finite_float label = function
  | None -> Ok None
  | Some f -> Result.map Option.some (require_finite_float label f)

let decode_harness_verdict_row_graphql
    (row : Harness_health_graphql_t.harness_verdict_row) :
    (harness_verdict_row, string) result =
  let* timestamp = require_finite_float "recentVerdicts[].timestamp" row.timestamp in
  let task_id = String.trim row.task_id in
  if String.equal task_id "" then
    Error "harnessHealth.recentVerdicts[].taskId must not be blank"
  else
    let decision =
      match row.decision with
      | Harness_health_graphql_t.APPROVE -> Harness_approve
      | Harness_health_graphql_t.REJECT -> Harness_reject
    in
    let fallback_reason =
      match row.fallback_reason with
      | None -> None
      | Some s ->
          let trimmed = String.trim s in
          if String.equal trimmed "" then None else Some trimmed
    in
    Ok
      {
        timestamp;
        task_id;
        task_title = row.task_title;
        agent_name = row.agent_name;
        gate = harness_evaluation_gate_to_string row.gate;
        decision;
        reason = row.reason;
        evaluator_runtime = row.evaluator_runtime;
        fallback_reason;
        notes_hash = String.trim row.notes_hash;
      }

let decode_harness_health json =
  let* normalized = Planning_graphql_normalize.extract_normalized_data json in
  let* (root : Harness_health_graphql_t.query_root) =
    try
      Ok
        (Harness_health_graphql_j.read_query_root
           (Yojson.Safe.init_lexer ())
           (Lexing.from_string (Yojson.Safe.to_string normalized)))
    with
    | Atdgen_runtime.Oj_run.Error msg ->
        Error ("harnessHealth GraphQL decode failed: " ^ msg)
    | Yojson.Json_error msg ->
        Error ("harnessHealth GraphQL JSON error: " ^ msg)
  in
  let snap = root.Harness_health_graphql_t.harness_health in
  let* generated_at = require_finite_float "generatedAt" snap.generated_at in
  let ov = snap.overview in
  let* fallback_ratio =
    require_optional_finite_float "overview.fallbackRatio" ov.fallback_ratio
  in
  let* last_signal_at =
    require_optional_finite_float "overview.lastSignalAt" ov.last_signal_at
  in
  let cal = snap.calibration in
  let* agreement_rate =
    require_optional_finite_float "calibration.agreementRate" cal.agreement_rate
  in
  let* distinct_runtime_rate =
    require_optional_finite_float "calibration.distinctRuntimeRate"
      cal.distinct_runtime_rate
  in
  let* recent_verdicts =
    List.fold_left
      (fun acc row ->
        let* xs = acc in
        let* decoded = decode_harness_verdict_row_graphql row in
        Ok (decoded :: xs))
      (Ok []) snap.recent_verdicts
    |> Result.map List.rev
  in
  Ok
    {
      generated_at;
      scope_note = snap.scope_note;
      evaluator_status = harness_rail_status_to_string ov.evaluator_status;
      fallback_ratio;
      last_signal_at;
      calibration =
        {
          total_verdicts = cal.total_verdicts;
          approve_count = cal.approve_count;
          reject_count = cal.reject_count;
          labeled_count = cal.labeled_count;
          false_positive_count = cal.false_positive_count;
          false_negative_count = cal.false_negative_count;
          agreement_rate;
          fallback_count = cal.fallback_count;
          distinct_runtime_count = cal.distinct_runtime_count;
          verdicts_with_generator_runtime = cal.verdicts_with_generator_runtime;
          distinct_runtime_rate;
          recent_fallback_reasons = cal.recent_fallback_reasons;
          unreadable_record_count = cal.unreadable_record_count;
        };
      recent_verdicts;
      unreadable_verdicts_count = snap.recent_verdicts_unreadable_count;
    }

type verification_evidence_item =
  | Verif_ev_note of string
  | Verif_ev_artifact of {
      reference : string;
      content : string;
      bytes : int;
    }
  | Verif_ev_stored_body of {
      reference : string;
      bytes : int;
      sha256 : string;
    }
  | Verif_ev_binary of {
      reference : string;
      bytes : int;
      sha256 : string;
      format : string;
      body : string option;
    }
  | Verif_ev_check of {
      reference : string;
      run : string;
      files : string;
    }
  | Verif_ev_collab of {
      reference : string;
      content : string;
      sha256 : string;
    }
  | Verif_ev_unreadable of {
      reference : string option;
      code : string;
      detail : string option;
    }

type verification_evidence_bundle = {
  task_id : string;
  verification_id : string;
  producer : string option;
  authority_kind : string;
  authority_actor : string;
  available : bool;
  unavailable_reason : string option;
  items : verification_evidence_item list;
}

type verification_unreadable = {
  unreadable_path : string;
  unreadable_detail : string;
}

type fd_observation = {
  process_exhaustion_total : int;
  system_exhaustion_total : int;
  last_exhaustion_at : float option;
  external_warn_total : int;
  external_crit_total : int;
  last_external_signal_at : float option;
  last_external_signal_reason : string option;
}

type verification_summary = {
  updated_at : string;
  total : int;
  unreadable : verification_unreadable list;
  fd_observation : fd_observation;
}

module Rocq = Wire_rocq

type verification_rocq = {
  rocq : Rocq.t;
  updated_at : string;
}

(* A blank text is no text: the server fills a field it has nothing to say
   about with the empty string. *)
let evidence_optional_text = function
  | None -> None
  | Some raw ->
      let trimmed = String.trim raw in
      if String.equal trimmed "" then None else Some trimmed

let evidence_nonblank_text ~what raw =
  match evidence_optional_text (Some raw) with
  | Some text -> Ok text
  | None -> Error (Printf.sprintf "verification evidence %s must not be blank" what)

(* The code a reader sees beside an unreadable artifact: the word the server
   has always named the reason by, so the line reads as it did. *)
let unreadable_code_word : Verification_evidence_graphql_t.unreadable_code -> string
  = function
  | Code_missing -> "missing"
  | Code_not_regular_file -> "not_regular_file"
  | Code_outside_worker_playground -> "outside_worker_playground"
  | Code_invalid_utf8 -> "invalid_utf8"
  | Code_symbolic_link -> "symbolic_link"
  | Code_changed_during_read -> "changed_during_read"
  | Code_read_error -> "read_error"
  | Code_too_large -> "too_large"
  | Code_storage_failed -> "storage_failed"

(* A text over the read ceiling names its size and the ceiling as numbers; the
   view shows them as one sentence. *)
let unreadable_detail (u : Verification_evidence_graphql_t.evidence_unreadable) =
  match u.code, u.cap, u.at_least with
  | Code_too_large, Some cap, Some at_least ->
      Some (Printf.sprintf "at least %d bytes, ceiling %d bytes" at_least cap)
  | ( Code_missing | Code_not_regular_file | Code_outside_worker_playground
    | Code_invalid_utf8 | Code_symbolic_link | Code_changed_during_read
    | Code_read_error | Code_too_large | Code_storage_failed ), _, _ ->
      evidence_optional_text u.detail

(* What a reader needs to know before weighing the run's outcome. *)
let submitted_files_line (c : Verification_evidence_graphql_t.evidence_check) =
  match c.submitted_files, c.uncompared_file with
  | Files_same_as_checked, _ -> "the run saw these files"
  | Files_partly_checked, _ ->
      Printf.sprintf "the run saw these files, but not %s"
        (String.concat ", " c.unchecked_files)
  | Files_differ_from_checked, _ ->
      "a file the run saw was left out or changed since"
  | Files_not_compared, Some { reference; reason } ->
      Printf.sprintf "not compared with these files: %s: %s" reference reason
  | Files_not_compared, None -> "not compared with these files"

let verification_evidence_item_of_graphql
    : Verification_evidence_graphql_t.evidence_item -> verification_evidence_item
  = function
  | VerificationEvidenceNote { content } -> Verif_ev_note content
  | VerificationEvidenceArtifact { reference; content; bytes } ->
      Verif_ev_artifact { reference; content; bytes }
  | VerificationEvidenceStoredBody { reference; bytes; sha256 } ->
      Verif_ev_stored_body { reference; bytes; sha256 }
  | VerificationEvidenceBinary { reference; bytes; sha256; format; body } ->
      Verif_ev_binary
        { reference; bytes; sha256; format; body = evidence_optional_text body }
  | VerificationEvidenceCheck ({ reference; run; _ } as check) ->
      Verif_ev_check { reference; run; files = submitted_files_line check }
  | VerificationEvidenceCollaboration { reference; content; sha256 } ->
      Verif_ev_collab { reference; content; sha256 }
  | VerificationEvidenceUnreadable u ->
      Verif_ev_unreadable
        { reference = evidence_optional_text (Some u.reference)
        ; code = unreadable_code_word u.code
        ; detail = unreadable_detail u
        }
  | VerificationEvidenceInvalidReference { invalid_reference = _ } ->
      Verif_ev_unreadable
        { reference = None; code = "invalid_reference"; detail = None }

let decode_verification_evidence json =
  let* normalized = Planning_graphql_normalize.extract_normalized_data json in
  let* (root : Verification_evidence_graphql_t.query_root) =
    try
      Ok
        (Verification_evidence_graphql_j.query_root_of_string
           (Yojson.Safe.to_string normalized))
    with
    | Atdgen_runtime.Oj_run.Error msg ->
        Error ("verification evidence GraphQL decode failed: " ^ msg)
    | Yojson.Json_error msg ->
        Error ("verification evidence GraphQL JSON error: " ^ msg)
  in
  let evidence = root.verification_evidence in
  let* task_id = evidence_nonblank_text ~what:"taskId" evidence.task_id in
  let* verification_id =
    evidence_nonblank_text ~what:"verificationId" evidence.verification_id
  in
  let available, unavailable_reason, items =
    match evidence.access with
    | VerificationEvidenceAvailable { items } ->
        (true, None, List.map verification_evidence_item_of_graphql items)
    | VerificationEvidenceUnavailable { reason } ->
        (false, evidence_optional_text (Some reason), [])
  in
  Ok
    { task_id
    ; verification_id
    ; producer = evidence_optional_text evidence.producer
    ; authority_kind =
        (match evidence.authority_kind with
         | Verification_evidence_graphql_t.Authority_system_llm_agent ->
           "system_llm_agent"
         | Verification_evidence_graphql_t.Authority_human_operator ->
           "human_operator")
    ; authority_actor = evidence.authority_actor
    ; available
    ; unavailable_reason
    ; items
    }

let require_summary_count path n =
  if n < 0 then
    Error (Printf.sprintf "verificationSummary.%s must not be negative" path)
  else Ok n

let require_summary_nonblank path s =
  if String.equal (String.trim s) "" then
    Error (Printf.sprintf "verificationSummary.%s must not be blank" path)
  else Ok s

let decode_verification_unreadable
    (row : Verification_summary_graphql_t.unreadable_request) =
  let* path = require_summary_nonblank "unreadable[].path" row.path in
  Ok { unreadable_path = path; unreadable_detail = row.detail }

let decode_fd_observation (o : Verification_summary_graphql_t.fd_observation) =
  let* process_exhaustion_total =
    require_summary_count "fdObservation.processExhaustionTotal"
      o.process_exhaustion_total
  in
  let* system_exhaustion_total =
    require_summary_count "fdObservation.systemExhaustionTotal"
      o.system_exhaustion_total
  in
  let* external_warn_total =
    require_summary_count "fdObservation.externalWarnTotal" o.external_warn_total
  in
  let* external_crit_total =
    require_summary_count "fdObservation.externalCritTotal" o.external_crit_total
  in
  Ok
    {
      process_exhaustion_total;
      system_exhaustion_total;
      last_exhaustion_at = o.last_exhaustion_at;
      external_warn_total;
      external_crit_total;
      last_external_signal_at = o.last_external_signal_at;
      last_external_signal_reason = o.last_external_signal_reason;
    }

let decode_verification_summary json =
  let* data = Planning_graphql_normalize.extract_normalized_data json in
  let* (root : Verification_summary_graphql_t.query_root) =
    try
      Ok
        (Verification_summary_graphql_j.query_root_of_string
           (Yojson.Safe.to_string data))
    with
    | Atdgen_runtime.Oj_run.Error msg ->
        Error ("verificationSummary GraphQL decode failed: " ^ msg)
    | Yojson.Json_error msg ->
        Error ("verificationSummary GraphQL JSON error: " ^ msg)
  in
  match root.Verification_summary_graphql_t.verification_summary with
  | Verification_summary_graphql_t.VerificationSummaryUnavailable u ->
      Error ("verification summary unavailable: " ^ u.detail)
  | Verification_summary_graphql_t.VerificationSummary s ->
      let* total = require_summary_count "total" s.total in
      let* unreadable =
        decode_list "verificationSummary.unreadable"
          decode_verification_unreadable s.unreadable
      in
      let* fd_observation = decode_fd_observation s.fd_observation in
      Ok { updated_at = s.generated_at; total; unreadable; fd_observation }

(* atdgen keeps the last duplicate. Check the entire envelope first. *)
let rec unique_verification_fields (json : Yojson.Safe.t) =
  match json with
  | `Assoc fields ->
    let keys = List.map fst fields in
    List.length keys = List.length (List.sort_uniq String.compare keys)
    && List.for_all (fun (_, v) -> unique_verification_fields v) fields
  | `List values -> List.for_all unique_verification_fields values
  | `Bool _ | `Float _ | `Int _ | `Intlit _ | `Null | `String _ -> true

let decode_verification_rocq json =
  let* () =
    if unique_verification_fields json then Ok ()
    else Error "duplicate verification data"
  in
  let* data = Planning_graphql_normalize.extract_normalized_data json in
  let* root =
    match Verification_rocq_graphql_j.query_root_of_string (Yojson.Safe.to_string data) with
    | value -> Ok value
    | exception (Atdgen_runtime.Oj_run.Error msg | Yojson.Json_error msg) ->
        Error ("verificationRocq GraphQL decode failed: " ^ msg)
  in
  let snapshot = root.verification_rocq in
  let* observed_at = Time_codec.parse_rfc3339_whole_seconds snapshot.generated_at
    |> Result.map_error (fun _ -> "invalid verificationRocq.generatedAt") in
  let* rocq = Rocq.decode ~observed_at snapshot in
  Ok { rocq; updated_at = snapshot.generated_at }

(* ========================================================================= *)
(* Wave 4 Layer 2: HITL Gate Policy, Rules CRUD, Modes, Retry & Recovery     *)
(* ========================================================================= *)

type gate_mode =
  | Gate_manual
  | Gate_auto_judge
  | Gate_always_allow

let gate_mode_of_string raw =
  match String.lowercase_ascii (String.trim raw) with
  | "manual" -> Some Gate_manual
  | "auto_judge" -> Some Gate_auto_judge
  | "always_allow" -> Some Gate_always_allow
  | _ -> None

let gate_mode_to_string = function
  | Gate_manual -> "manual"
  | Gate_auto_judge -> "auto_judge"
  | Gate_always_allow -> "always_allow"

type gate_mode_status = {
  mode : gate_mode;
  configured : bool;
  state : string;
  read_error : string option;
}

type judge_lane_status =
  | Judge_lane_available of { lane_id : string; slots : string list }
  | Judge_lane_unavailable of { lane_id : string; reason : string }

type hitl_status = {
  gate_mode : gate_mode_status;
  external_gate_mode : gate_mode_status;
  judge_lane : judge_lane_status;
}

type gate_retry_meta = {
  id : string;
  input_hash : string;
  sequence : int;
  exact_attempt : Yojson.Safe.t;
  summary_attempt_disposition : Yojson.Safe.t;
  summary_text : string option;
  summary_judgment : string option;
}

type gate_rule = {
  id : string;
  keeper_name : string;
  tool_name : string;
  request_fingerprint : string;
  created_at : float;
  created_by : string option;
  source_approval_id : string option;
  expires_at : float option;
}

type gate_resolved_row = {
  id : string;
  event : string;
  keeper : string;
  tool : string;
  decision : string;
  decision_kind : string option;
  decision_reason : string option;
  decision_source : string option;
  authorization_source : string option;
  actor : string option;
  ts : float;
}

type gate_snapshot = {
  generated_at : string option;
  pending : gate_pending list;
  pending_error : string option;
  retry_meta : gate_retry_meta list;
  rules : gate_rule list;
  rules_error : string option;
  recent_resolved : gate_resolved_row list;
  recent_resolved_error : string option;
  recent_resolved_partial : bool;
  hitl : hitl_status option;
}

let gql_gate_nonblank_opt raw =
  let trimmed = String.trim raw in
  if String.equal trimmed "" then None else Some trimmed

let gql_gate_require_nonblank ~field raw =
  match gql_gate_nonblank_opt raw with
  | Some v -> Ok v
  | None -> Error (Printf.sprintf "field %S must not be blank" field)

let gql_gate_require_finite ~field v =
  if Float.is_finite v then Ok v
  else Error (Printf.sprintf "field %S must be a finite number" field)

let gate_mode_of_gql = function
  | Dashboard_gate_graphql_t.Mode_manual -> Gate_manual
  | Dashboard_gate_graphql_t.Mode_auto_judge -> Gate_auto_judge
  | Dashboard_gate_graphql_t.Mode_always_allow -> Gate_always_allow

let gate_phase_of_gql = function
  | Dashboard_gate_graphql_t.Phase_queued -> "queued"
  | Dashboard_gate_graphql_t.Phase_judging -> "judging"
  | Dashboard_gate_graphql_t.Phase_human_required -> "human_required"
  | Dashboard_gate_graphql_t.Phase_blocked -> "blocked"

let gate_advisory_judgment_of_gql = function
  | Dashboard_gate_graphql_t.Adv_approve -> "approve"
  | Dashboard_gate_graphql_t.Adv_deny -> "deny"
  | Dashboard_gate_graphql_t.Adv_require_human -> "require_human"

let gate_exact_status_of_gql = function
  | Dashboard_gate_graphql_t.Exact_dispatch_uncertain -> "dispatch_uncertain"
  | Dashboard_gate_graphql_t.Exact_released_before_dispatch ->
      "released_before_dispatch"
  | Dashboard_gate_graphql_t.Exact_released_recovery_required ->
      "released_recovery_required"
  | Dashboard_gate_graphql_t.Exact_quarantined -> "quarantined"
  | Dashboard_gate_graphql_t.Exact_restart_quarantined -> "restart_quarantined"
  | Dashboard_gate_graphql_t.Exact_completed -> "completed"

let gate_quarantine_cause_of_gql = function
  | Dashboard_gate_graphql_t.Cause_flow_execution_failed ->
      "flow_execution_failed"
  | Dashboard_gate_graphql_t.Cause_cancellation -> "cancellation"
  | Dashboard_gate_graphql_t.Cause_attempt_replay -> "attempt_replay"
  | Dashboard_gate_graphql_t.Cause_domain_invalid_output ->
      "domain_invalid_output"
  | Dashboard_gate_graphql_t.Cause_terminal_persistence_failure ->
      "terminal_persistence_failure"

let gate_pre_worker_code_of_gql = function
  | Dashboard_gate_graphql_t.Pre_auto_judge_unavailable ->
      "auto_judge_unavailable"
  | Dashboard_gate_graphql_t.Pre_mode_state_invalid -> "mode_state_invalid"
  | Dashboard_gate_graphql_t.Pre_start_reserved -> "start_reserved"

let gate_exact_attempt_to_yojson = function
  | Dashboard_gate_graphql_t.DashboardGateExactAttemptUnbound _ ->
      `Assoc [ ("state", `String "unbound") ]
  | Dashboard_gate_graphql_t.DashboardGateExactAttemptBound b ->
      let quarantine_cause =
        match b.quarantine_cause with
        | None -> `Null
        | Some cause -> `String (gate_quarantine_cause_of_gql cause)
      in
      `Assoc
        [
          ("state", `String "bound");
          ("approval_id", `String b.bound_approval_id);
          ("input_hash", `String b.bound_input_hash);
          ("sequence", `Int b.bound_sequence);
          ("slot_id", `String b.slot_id);
          ("call_id", `String b.call_id);
          ("plan_fingerprint", `String b.plan_fingerprint);
          ("request_body_sha256", `String b.request_body_sha256);
          ("status", `String (gate_exact_status_of_gql b.bound_status));
          ("quarantine_cause", quarantine_cause);
        ]

let gate_disposition_to_yojson = function
  | Dashboard_gate_graphql_t.DashboardGateDispositionReady _ ->
      `Assoc [ ("code", `String "ready") ]
  | Dashboard_gate_graphql_t.DashboardGateDispositionInFlight _ ->
      `Assoc [ ("code", `String "in_flight") ]
  | Dashboard_gate_graphql_t.DashboardGateDispositionIdentityUnbound d ->
      `Assoc
        [
          ("code", `String "identity_unbound");
          ("operator_detail", `String d.id_unbound_detail);
        ]
  | Dashboard_gate_graphql_t.DashboardGateDispositionPersistenceUncertain d ->
      `Assoc
        [
          ("code", `String "persistence_uncertain");
          ("operator_detail", `String d.persist_uncertain_detail);
        ]
  | Dashboard_gate_graphql_t.DashboardGateDispositionPreWorkerUnavailable d ->
      `Assoc
        [
          ("code", `String "pre_worker_unavailable");
          ("reason_code", `String (gate_pre_worker_code_of_gql d.reason_code));
          ("operator_detail", `String d.pre_worker_detail);
        ]
  | Dashboard_gate_graphql_t.DashboardGateDispositionSettled _ ->
      `Assoc [ ("code", `String "settled") ]

let decode_gql_gate_mode_status = function
  | Dashboard_gate_graphql_t.DashboardGateModeReady m ->
      {
        mode = gate_mode_of_gql m.ready_mode;
        configured = m.ready_configured;
        state = "ready";
        read_error = None;
      }
  | Dashboard_gate_graphql_t.DashboardGateModeUnavailable m ->
      {
        mode = gate_mode_of_gql m.unavail_mode;
        configured = m.unavail_configured;
        state = "unavailable";
        read_error = gql_gate_nonblank_opt m.unavail_read_error;
      }
  | Dashboard_gate_graphql_t.DashboardGateModeInvalid m ->
      {
        mode = gate_mode_of_gql m.invalid_mode;
        configured = m.invalid_configured;
        state = "invalid";
        read_error = gql_gate_nonblank_opt m.invalid_read_error;
      }

let decode_gql_judge_lane = function
  | Dashboard_gate_graphql_t.DashboardGateJudgeLaneAvailable lane ->
      let* lane_id =
        gql_gate_require_nonblank ~field:"judgeLane.laneId" lane.avail_lane_id
      in
      Ok (Judge_lane_available { lane_id; slots = lane.slots })
  | Dashboard_gate_graphql_t.DashboardGateJudgeLaneUnavailable lane ->
      let* lane_id =
        gql_gate_require_nonblank ~field:"judgeLane.laneId" lane.unavail_lane_id
      in
      let reason =
        Option.value (gql_gate_nonblank_opt lane.unavail_reason)
          ~default:"unavailable"
      in
      Ok (Judge_lane_unavailable { lane_id; reason })

let decode_gql_gate_pending
    (p : Dashboard_gate_graphql_t.dashboard_gate_pending_approval) =
  let* id =
    gql_gate_require_nonblank ~field:"approvalQueue.items[].approvalId"
      p.pending_approval_id
  in
  let* keeper =
    gql_gate_require_nonblank ~field:"approvalQueue.items[].keeperName"
      p.pending_keeper_name
  in
  let* tool_name =
    gql_gate_require_nonblank ~field:"approvalQueue.items[].toolName"
      p.pending_tool_name
  in
  let* waiting_sec =
    gql_gate_require_finite ~field:"approvalQueue.items[].waitingSec"
      p.waiting_sec
  in
  let pending =
    {
      id;
      keeper;
      tool_name;
      input_preview = Option.bind p.input_preview gql_gate_nonblank_opt;
      waiting_s = Some waiting_sec;
      phase = gate_phase_of_gql p.phase;
    }
  in
  let retry_meta =
    match gql_gate_nonblank_opt p.pending_input_hash with
    | Some input_hash when p.pending_sequence > 0 ->
        let summary_text, summary_judgment =
          match p.summary_status with
          | Dashboard_gate_graphql_t.DashboardGateSummaryAvailable s ->
              ( gql_gate_nonblank_opt s.summary.context_summary,
                Some (gate_advisory_judgment_of_gql s.summary.judgment) )
          | Dashboard_gate_graphql_t.DashboardGateSummaryFailed f ->
              (gql_gate_nonblank_opt f.summary_failed_reason, None)
          | Dashboard_gate_graphql_t.DashboardGateSummaryNotRequested _
          | Dashboard_gate_graphql_t.DashboardGateSummaryPending _ ->
              (None, None)
        in
        Some
          {
            id;
            input_hash;
            sequence = p.pending_sequence;
            exact_attempt = gate_exact_attempt_to_yojson p.exact_attempt;
            summary_attempt_disposition =
              gate_disposition_to_yojson p.summary_attempt_disposition;
            summary_text;
            summary_judgment;
          }
    | Some _ | None -> None
  in
  Ok (pending, retry_meta)

let decode_gql_gate_rule
    (r : Dashboard_gate_graphql_t.dashboard_gate_approval_rule) =
  let* id =
    gql_gate_require_nonblank ~field:"approvalRules.rules[].ruleId" r.rule_id
  in
  let* keeper_name =
    gql_gate_require_nonblank ~field:"approvalRules.rules[].keeperName"
      r.rule_keeper_name
  in
  let* tool_name =
    gql_gate_require_nonblank ~field:"approvalRules.rules[].toolName"
      r.rule_tool_name
  in
  let* request_fingerprint =
    gql_gate_require_nonblank
      ~field:"approvalRules.rules[].requestFingerprint" r.request_fingerprint
  in
  let* created_at =
    gql_gate_require_finite ~field:"approvalRules.rules[].createdAt"
      r.created_at
  in
  let* expires_at =
    match r.expires_at with
    | None -> Ok None
    | Some v ->
        let* f =
          gql_gate_require_finite ~field:"approvalRules.rules[].expiresAt" v
        in
        Ok (Some f)
  in
  Ok
    {
      id;
      keeper_name;
      tool_name;
      request_fingerprint;
      created_at;
      created_by = Option.bind r.created_by gql_gate_nonblank_opt;
      source_approval_id =
        Option.bind r.source_approval_id gql_gate_nonblank_opt;
      expires_at;
    }

type gate_decision_kind =
  | Gate_approved
  | Gate_rejected_or_other of string

let classify_gate_decision (r : gate_resolved_row) =
  let raw = Option.value r.decision_kind ~default:r.decision in
  match String.lowercase_ascii (String.trim raw) with
  | "approve" | "approved" | "allow" -> Gate_approved
  | other -> Gate_rejected_or_other other

let decode_gql_gate_resolved
    (r : Dashboard_gate_graphql_t.dashboard_gate_resolved_approval) =
  let* id =
    gql_gate_require_nonblank ~field:"recentResolved.items[].approvalId"
      r.resolved_approval_id
  in
  let* event =
    gql_gate_require_nonblank ~field:"recentResolved.items[].event" r.event
  in
  let* keeper =
    gql_gate_require_nonblank ~field:"recentResolved.items[].keeperName"
      r.resolved_keeper_name
  in
  let* tool =
    gql_gate_require_nonblank ~field:"recentResolved.items[].toolName"
      r.resolved_tool_name
  in
  let* ts =
    gql_gate_require_finite ~field:"recentResolved.items[].resolvedAt"
      r.resolved_at
  in
  let decision_kind =
    match r.decision_kind with
    | Dashboard_gate_graphql_t.Decision_approve -> Some "approve"
    | Dashboard_gate_graphql_t.Decision_reject -> Some "reject"
  in
  let decision_source =
    match r.decision_source with
    | Dashboard_gate_graphql_t.Source_always_allowed -> Some "always_allowed"
    | Dashboard_gate_graphql_t.Source_auto_judge -> Some "auto_judge"
    | Dashboard_gate_graphql_t.Source_human_operator -> Some "human_operator"
  in
  Ok
    {
      id;
      event;
      keeper;
      tool;
      decision = r.decision;
      decision_kind;
      decision_reason = Option.bind r.decision_reason gql_gate_nonblank_opt;
      decision_source;
      authorization_source = None;
      actor = Option.bind r.actor gql_gate_nonblank_opt;
      ts;
    }

let decode_gate_snapshot json =
  let* data = Planning_graphql_normalize.extract_normalized_data json in
  let* (root : Dashboard_gate_graphql_t.query_root) =
    try
      Ok
        (Dashboard_gate_graphql_j.query_root_of_string
           (Yojson.Safe.to_string data))
    with
    | Atdgen_runtime.Oj_run.Error msg ->
        Error ("dashboardGate GraphQL decode failed: " ^ msg)
    | Yojson.Json_error msg ->
        Error ("dashboardGate GraphQL JSON error: " ^ msg)
  in
  let gate = root.Dashboard_gate_graphql_t.dashboard_gate in
  let generated_at = gql_gate_nonblank_opt gate.generated_at in
  let* pending, retry_meta, pending_error =
    match gate.approval_queue with
    | Dashboard_gate_graphql_t.DashboardGateApprovalQueueReady ready ->
        let* decoded =
          decode_list "dashboardGate.approvalQueue.items"
            decode_gql_gate_pending ready.queue_items
        in
        let pend = List.map fst decoded in
        let meta = List.filter_map snd decoded in
        Ok (pend, meta, None)
    | Dashboard_gate_graphql_t.DashboardGateApprovalQueueUnavailable unavail ->
        let* title =
          gql_gate_require_nonblank ~field:"approvalQueue.title"
            unavail.queue_title
        in
        let* detail =
          gql_gate_require_nonblank ~field:"approvalQueue.operatorDetail"
            unavail.queue_operator_detail
        in
        Ok ([], [], Some (title ^ ": " ^ detail))
  in
  let* rules, rules_error =
    match gate.approval_rules with
    | Dashboard_gate_graphql_t.DashboardGateApprovalRulesReady ready ->
        let* rs =
          decode_list "dashboardGate.approvalRules.rules" decode_gql_gate_rule
            ready.rules
        in
        Ok (rs, None)
    | Dashboard_gate_graphql_t.DashboardGateApprovalRulesUnavailable unavail ->
        let err =
          Option.value (gql_gate_nonblank_opt unavail.rules_error)
            ~default:"rules store unavailable"
        in
        Ok ([], Some err)
  in
  let* recent_resolved, recent_resolved_error, recent_resolved_partial =
    match gate.recent_resolved with
    | Dashboard_gate_graphql_t.DashboardGateRecentResolvedReady ready ->
        let* rows =
          decode_list "dashboardGate.recentResolved.items"
            decode_gql_gate_resolved ready.resolved_items
        in
        let partial = ready.page.truncated || ready.page.scan_exhausted in
        Ok (rows, None, partial)
    | Dashboard_gate_graphql_t.DashboardGateRecentResolvedUnavailable unavail ->
        let err =
          Option.value (gql_gate_nonblank_opt unavail.resolved_error)
            ~default:"audit store unavailable"
        in
        Ok ([], Some err, false)
  in
  let* judge_lane = decode_gql_judge_lane gate.hitl.judge_lane in
  let hitl =
    Some
      {
        gate_mode = decode_gql_gate_mode_status gate.hitl.gate_mode;
        external_gate_mode =
          decode_gql_gate_mode_status gate.hitl.external_gate_mode;
        judge_lane;
      }
  in
  Ok
    {
      generated_at;
      pending;
      pending_error;
      retry_meta;
      rules;
      rules_error;
      recent_resolved;
      recent_resolved_error;
      recent_resolved_partial;
      hitl;
    }

let encode_gate_resolution_with_policy ~id ~approved ~reason ~remember_rule
    ?rule_expires_at ?expected_workspace () =
  let base =
    [
      ("id", `String id);
      ("decision", `String (if approved then "approve" else "reject"));
    ]
  in
  let reason_f =
    match reason with
    | Some r when not (String.equal (String.trim r) "") ->
        [ ("reason", `String (String.trim r)) ]
    | Some _ | None -> []
  in
  let rule_f =
    if not remember_rule then []
    else
      [ ("remember_rule", `Bool true) ]
      @
      match rule_expires_at with
      | Some ts when Float.is_finite ts -> [ ("rule_expires_at", `Float ts) ]
      | Some _ | None -> []
  in
  let ws_f =
    match expected_workspace with
    | Some ws -> [ ("expected_workspace", encode_expected_workspace ws) ]
    | None -> []
  in
  `Assoc (base @ reason_f @ rule_f @ ws_f)

let encode_gate_mode ~mode = `Assoc [ ("mode", `String (gate_mode_to_string mode)) ]

let encode_gate_rule_delete ~id = `Assoc [ ("id", `String (String.trim id)) ]

let encode_gate_retry ?expected_workspace (meta : gate_retry_meta) =
  (* Exact 5-field closed allowlist (+ optional expected_workspace) enforced by
     [Server_dashboard_http.dashboard_gate_retry_http_json]. *)
  let base =
    [
      ("id", `String meta.id);
      ("input_hash", `String meta.input_hash);
      ("sequence", `Int meta.sequence);
      ("exact_attempt", meta.exact_attempt);
      ("summary_attempt_disposition", meta.summary_attempt_disposition);
    ]
  in
  let ws_f =
    match expected_workspace with
    | Some ws -> [ ("expected_workspace", encode_expected_workspace ws) ]
    | None -> []
  in
  `Assoc (base @ ws_f)

type keeper_tool_approval_mode =
  | Approval_auto
  | Approval_yolo

let keeper_tool_approval_mode_of_string raw =
  match String.lowercase_ascii (String.trim raw) with
  | "auto" -> Some Approval_auto
  | "yolo" -> Some Approval_yolo
  | _ -> None

let keeper_tool_approval_mode_to_string = function
  | Approval_auto -> "auto"
  | Approval_yolo -> "yolo"

type tool_approval_modes_snapshot = {
  overrides : (string * keeper_tool_approval_mode) list;
  default_mode : keeper_tool_approval_mode;
  restore_error : string option;
}

let keeper_tool_approval_mode_of_graphql = function
  | Keeper_tool_approval_modes_graphql_t.AUTO -> Approval_auto
  | Keeper_tool_approval_modes_graphql_t.YOLO -> Approval_yolo

let decode_tool_approval_modes json =
  let* data = Planning_graphql_normalize.extract_normalized_data json in
  let* (root : Keeper_tool_approval_modes_graphql_t.query_root) =
    try
      Ok
        (Keeper_tool_approval_modes_graphql_j.query_root_of_string
           (Yojson.Safe.to_string data))
    with
    | Atdgen_runtime.Oj_run.Error msg ->
        Error ("keeperToolApprovalModes GraphQL decode failed: " ^ msg)
    | Yojson.Json_error msg ->
        Error ("keeperToolApprovalModes GraphQL JSON error: " ^ msg)
  in
  let modes =
    root.Keeper_tool_approval_modes_graphql_t.keeper_tool_approval_modes
  in
  let* overrides =
    decode_list "keeperToolApprovalModes.overrides"
      (fun
        (row : Keeper_tool_approval_modes_graphql_t.keeper_tool_approval_mode_override)
      ->
        let keeper = String.trim row.keeper in
        if String.equal keeper "" then
          Error "keeper must not be blank"
        else Ok (keeper, keeper_tool_approval_mode_of_graphql row.mode))
      modes.Keeper_tool_approval_modes_graphql_t.overrides
  in
  Ok
    {
      overrides;
      default_mode =
        keeper_tool_approval_mode_of_graphql
          modes.Keeper_tool_approval_modes_graphql_t.default_mode;
      restore_error =
        nonblank_opt modes.Keeper_tool_approval_modes_graphql_t.restore_error;
    }

let encode_tool_approval_mode_set ~keeper ~mode =
  `Assoc
    [
      ("name", `String (String.trim keeper));
      ("mode", `String (keeper_tool_approval_mode_to_string mode));
    ]

type late_approval_attempt = {
  consume_id : string;
  keeper_name : string;
  tool_name : string;
  args_fingerprint : string;
  consumed_at : float;
}

type late_approval_journal_fault =
  | Late_journal_corrupt
  | Late_journal_unavailable

type late_approval_read =
  | Late_approval_attempts of late_approval_attempt list
  | Late_approval_journal_fault of late_approval_journal_fault

let require_nonblank_late_approval_field field s =
  let trimmed = String.trim s in
  if String.equal trimmed "" then
    Error
      (Printf.sprintf "keeperLateApprovalAttempts.attempts[].%s must not be blank"
         field)
  else Ok trimmed

let decode_late_approval_attempt_row
    (row : Keeper_late_approval_attempts_graphql_t.late_approval_attempt) =
  let* consume_id =
    require_nonblank_late_approval_field "consumeId" row.consume_id
  in
  let* keeper_name =
    require_nonblank_late_approval_field "keeperName" row.keeper_name
  in
  let* tool_name =
    require_nonblank_late_approval_field "toolName" row.tool_name
  in
  let* args_fingerprint =
    require_nonblank_late_approval_field "argsFingerprint" row.args_fingerprint
  in
  let* consumed_at =
    if Float.is_finite row.consumed_at then Ok row.consumed_at
    else Error "keeperLateApprovalAttempts.attempts[].consumedAt must be finite"
  in
  Ok { consume_id; keeper_name; tool_name; args_fingerprint; consumed_at }

let decode_late_approval_attempts json =
  let* data = Planning_graphql_normalize.extract_normalized_data json in
  let* (root : Keeper_late_approval_attempts_graphql_t.query_root) =
    try
      Ok
        (Keeper_late_approval_attempts_graphql_j.query_root_of_string
           (Yojson.Safe.to_string data))
    with
    | Atdgen_runtime.Oj_run.Error msg ->
        Error ("keeperLateApprovalAttempts GraphQL decode failed: " ^ msg)
    | Yojson.Json_error msg ->
        Error ("keeperLateApprovalAttempts GraphQL JSON error: " ^ msg)
  in
  match root.Keeper_late_approval_attempts_graphql_t.keeper_late_approval_attempts with
  | Keeper_late_approval_attempts_graphql_t.KeeperLateApprovalAttempts
      { attempts } ->
      let* rows =
        decode_list "keeperLateApprovalAttempts.attempts"
          decode_late_approval_attempt_row attempts
      in
      Ok (Late_approval_attempts rows)
  | Keeper_late_approval_attempts_graphql_t.KeeperLateApprovalUnavailable
      { reason = Keeper_late_approval_attempts_graphql_t.CORRUPT_JOURNAL } ->
      Ok (Late_approval_journal_fault Late_journal_corrupt)
  | Keeper_late_approval_attempts_graphql_t.KeeperLateApprovalUnavailable
      { reason = Keeper_late_approval_attempts_graphql_t.JOURNAL_UNAVAILABLE } ->
      Ok (Late_approval_journal_fault Late_journal_unavailable)

let encode_hitl_ack_uncertain ~keeper_name ~consume_id =
  (* Strict 3-field closed object enforced by
     [Server_dashboard_http_hitl_recover.parse_ack_fields]. *)
  `Assoc
    [
      ("action", `String "ack_uncertain");
      ("keeper_name", `String (String.trim keeper_name));
      ("consume_id", `String (String.trim consume_id));
    ]

type gate_tool_rejection_row = {
  tool : string;
  reason : string;
  count : int;
}

type gate_queue_latency_summary = {
  depth : int;
  p50_wait_sec : float option;
  p95_wait_sec : float option;
  oldest_pending_sec : float option;
}

type gate_queue_state =
  | Gate_queue_ready of gate_queue_latency_summary
  | Gate_queue_unavailable of string

type gate_tool_events_snapshot = {
  generated_at : float;
  window_minutes : int;
  tool_rejections : gate_tool_rejection_row list;
  queue : gate_queue_state;
}

let require_gate_events_nonblank path s =
  let trimmed = String.trim s in
  if String.equal trimmed "" then
    Error (Printf.sprintf "gateToolEvents.%s must not be blank" path)
  else Ok trimmed

let require_gate_events_count path n =
  if n < 0 then Error (Printf.sprintf "gateToolEvents.%s must be non-negative" path)
  else Ok n

let require_gate_events_seconds path f =
  if Float.is_finite f then Ok f
  else Error (Printf.sprintf "gateToolEvents.%s must be finite" path)

let require_gate_events_optional_seconds path = function
  | None -> Ok None
  | Some f -> Result.map Option.some (require_gate_events_seconds path f)

let gate_queue_unavailable_message ~title ~operator_detail =
  match (String.trim title, String.trim operator_detail) with
  | "", "" -> "approval queue unavailable"
  | title, "" -> title
  | "", detail -> detail
  | title, detail -> title ^ ": " ^ detail

let decode_gate_tool_rejection_row
    (row : Gate_tool_events_graphql_t.gate_tool_rejection) =
  let* tool = require_gate_events_nonblank "toolRejections[].tool" row.tool in
  let* count = require_gate_events_count "toolRejections[].count" row.count in
  Ok { tool; reason = row.reason; count }

let decode_gate_queue_state = function
  | Gate_tool_events_graphql_t.GateApprovalQueue q ->
      let* depth = require_gate_events_count "approvalQueue.depth" q.depth in
      let* p50_wait_sec =
        require_gate_events_optional_seconds "approvalQueue.p50WaitSec"
          q.p50_wait_sec
      in
      let* p95_wait_sec =
        require_gate_events_optional_seconds "approvalQueue.p95WaitSec"
          q.p95_wait_sec
      in
      let* oldest_pending_sec =
        require_gate_events_optional_seconds "approvalQueue.oldestPendingSec"
          q.oldest_pending_sec
      in
      Ok (Gate_queue_ready { depth; p50_wait_sec; p95_wait_sec; oldest_pending_sec })
  | Gate_tool_events_graphql_t.GateApprovalQueueUnavailable u ->
      Ok
        (Gate_queue_unavailable
           (gate_queue_unavailable_message ~title:u.title
              ~operator_detail:u.operator_detail))

let decode_gate_tool_events json =
  let* data = Planning_graphql_normalize.extract_normalized_data json in
  let* (root : Gate_tool_events_graphql_t.query_root) =
    try
      Ok
        (Gate_tool_events_graphql_j.query_root_of_string
           (Yojson.Safe.to_string data))
    with
    | Atdgen_runtime.Oj_run.Error msg ->
        Error ("gateToolEvents GraphQL decode failed: " ^ msg)
    | Yojson.Json_error msg ->
        Error ("gateToolEvents GraphQL JSON error: " ^ msg)
  in
  let events = root.Gate_tool_events_graphql_t.gate_tool_events in
  let* generated_at =
    require_gate_events_seconds "generatedAt" events.generated_at
  in
  let* window_minutes =
    require_gate_events_count "windowMinutes" events.window_minutes
  in
  let* tool_rejections =
    decode_list "gateToolEvents.toolRejections" decode_gate_tool_rejection_row
      events.tool_rejections
  in
  let* queue = decode_gate_queue_state events.approval_queue in
  Ok { generated_at; window_minutes; tool_rejections; queue }
