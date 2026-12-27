open Result.Syntax
open Masc_tui_core
open Json_decode_fields
open Wire_common

type goal_resumable = Goal_phase_laws.resumable =
  | Resume_executing
  | Resume_verifying
  | Resume_awaiting_confirmation

type goal_phase = Goal_phase_laws.phase =
  | Executing
  | Verifying
  | Awaiting_confirmation
  | Completed
  | Dropped
  | Paused of goal_resumable
  | Blocked of goal_resumable

type goal_action = Goal_phase_laws.Public_action.t =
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

type goal_proof_refusal =
  | Proof_not_refused
  | Proof_refused of string
  | Proof_unreadable of string

type goal_measurement =
  | Measurement_not_recorded
  | Measurement_reported of {
      observed_value : string;
      evidence : string;
      actor : string;
      recorded_at : string;
    }
  | Measurement_unavailable of string
  | Measurement_criterion_mismatch

type goal = {
  id : string;
  node_id : string;
  title : string;
  phase : goal_phase;
  priority : int;
  due_date : string option;
  measure : string;
  measurement : goal_measurement;
  procedure : string;
  criterion_revision : string option;
  criterion_verdict : goal_criterion_verdict;
  last_review_note : string option;
  last_review_at : string option;
  proof_refusal : goal_proof_refusal;
  created_at : string option;
  updated_at : string option;
  linked_task_count : int Observed.t;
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

let graphql_resumable : goal_resumable -> Planning_graphql_t.goal_resumable_phase =
  function
  | Resume_executing -> Planning_graphql_t.Resume_executing
  | Resume_verifying -> Planning_graphql_t.Resume_verifying
  | Resume_awaiting_confirmation ->
      Planning_graphql_t.Resume_awaiting_confirmation

(* From the phase to the answer, so that a phase added to the laws does not
   compile until the answer has a word for it. *)
let graphql_goal_phase : goal_phase -> Planning_graphql_t.goal_phase = function
  | Executing -> { kind = EXECUTING; resume_phase = None }
  | Verifying -> { kind = VERIFYING; resume_phase = None }
  | Awaiting_confirmation -> { kind = AWAITING_CONFIRMATION; resume_phase = None }
  | Completed -> { kind = COMPLETED; resume_phase = None }
  | Dropped -> { kind = DROPPED; resume_phase = None }
  | Paused r -> { kind = PAUSED; resume_phase = Some (graphql_resumable r) }
  | Blocked r -> { kind = BLOCKED; resume_phase = Some (graphql_resumable r) }

let map_graphql_goal_phase (p : Planning_graphql_t.goal_phase) =
  match
    List.find_opt (fun phase -> graphql_goal_phase phase = p) Goal_phase_laws.all_phases
  with
  | Some phase -> Ok phase
  | None when Option.is_none p.resume_phase ->
      Error "suspended goal requires non-null resumePhase"
  | None -> Error "only PAUSED or BLOCKED goals may carry resumePhase"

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

let map_graphql_proof_refusal :
    Planning_graphql_t.goal_verification_result -> goal_proof_refusal = function
  | Planning_graphql_t.GoalVerificationLedgerError e ->
      Proof_unreadable e.Planning_graphql_t.detail
  | Planning_graphql_t.GoalVerificationRecord r -> (
      match r.Planning_graphql_t.completion with
      | Planning_graphql_t.GoalProofRefuted p -> (
          match nonblank_opt p.Planning_graphql_t.reason with
          | Some reason -> Proof_refused reason
          | None -> Proof_unreadable "the refused proof names no reason")
      | Planning_graphql_t.GoalCompletionIdle _
      | Planning_graphql_t.GoalProofPending _
      | Planning_graphql_t.GoalProofProven _
      | Planning_graphql_t.GoalHumanConfirmed _
      | Planning_graphql_t.GoalStaleCriterion _ ->
          Proof_not_refused)

let review_text (goal : goal) =
  match goal.last_review_note, goal.proof_refusal with
  | Some note, (Proof_not_refused | Proof_refused _ | Proof_unreadable _) ->
      Some note
  | None, (Proof_refused text | Proof_unreadable text) -> Some text
  | None, Proof_not_refused -> None

let map_measurement ~revision (measurement : Planning_graphql_t.goal_measurement) =
  let open Planning_graphql_t in
  let current recorded =
    Option.equal String.equal revision (Some recorded)
  in
  match measurement with
  | GoalMeasurementUnavailable e -> Measurement_unavailable e.detail
  | GoalMeasurementNotRecorded m ->
      if current m.criterion_revision then Measurement_not_recorded
      else Measurement_criterion_mismatch
  | GoalMeasurementReported m ->
      if not (current m.criterion_revision) then Measurement_criterion_mismatch
      else
        let evidence =
          match m.evidence with
          | EvidenceArtifact e | EvidenceBoardPost e | EvidenceNote e
          | EvidenceTask e | EvidenceUnresolvable e -> e.reference
        in
        Measurement_reported {
          observed_value = m.observed_value;
          evidence;
          actor = m.actor;
          recorded_at = m.recorded_at;
        }

let map_graphql_goal (g : Planning_graphql_t.goal) : (goal, string) result =
  let* id = require_nonblank_str "goalId" g.Planning_graphql_t.goal_id in
  let* node_id = require_nonblank_str "id" g.Planning_graphql_t.id in
  let* title = require_nonblank_str "title" g.Planning_graphql_t.title in
  let* phase = map_graphql_goal_phase g.Planning_graphql_t.phase in
  let* measure = map_graphql_measure g.Planning_graphql_t.measure in
  let criterion_revision = nonblank_opt (Some g.Planning_graphql_t.criterion_revision) in
  let* procedure =
    require_nonblank_str "procedure" g.Planning_graphql_t.procedure
  in
  Ok
    {
      id;
      node_id;
      title;
      phase;
      priority = g.Planning_graphql_t.priority;
      due_date = nonblank_opt g.Planning_graphql_t.due_date;
      measure;
      measurement = map_measurement ~revision:criterion_revision g.measurement;
      procedure;
      criterion_revision;
      criterion_verdict =
        map_graphql_criterion_review g.Planning_graphql_t.criterion_review;
      last_review_note = nonblank_opt g.Planning_graphql_t.last_review_note;
      last_review_at = nonblank_opt g.Planning_graphql_t.last_review_at;
      proof_refusal =
        map_graphql_proof_refusal g.Planning_graphql_t.verification;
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

(* A text of several lines gets the sentence the server refuses it with. *)
let measure_label name text =
  Result.map_error (fun reason -> Printf.sprintf "measure: %s %s" name reason)
    (Goal_measure.make_label text)

let parse_goal_measure_input ~kind ~spec =
  let spec = String.trim spec in
  if String.equal spec "" then Error "Goal measure value is required"
  else
    match String.lowercase_ascii (String.trim kind) with
    | "done_when" ->
        let+ condition = measure_label "condition" spec in
        Goal_measure.done_when ~condition
    | "count" -> (
        let total_s, noun = split_first_word spec in
        match Option.map Goal_measure.make_count (int_of_string_opt total_s) with
        | Some (Ok total) when not (String.equal noun "") ->
            let+ noun = measure_label "noun" noun in
            Goal_measure.count ~noun ~total
        | Some (Ok _ | Error _) | None ->
            Error
              "Count measure must be '<positive-int> <noun>' (e.g. '14 files')")
    | "quantity" -> (
        let dir_tok, rest1 = split_first_word spec in
        let dir_opt =
          match String.lowercase_ascii dir_tok with
          | ">=" | "at_least" -> Some Goal_measure.At_least
          | "<=" | "at_most" -> Some Goal_measure.At_most
          | _ -> None
        in
        match dir_opt with
        | None ->
            Error
              "Quantity measure must start with '>=' (at_least) or '<=' (at_most), e.g. '<= 100 ms'"
        | Some direction -> (
            let target_s, unit = split_first_word rest1 in
            match Option.map Goal_measure.make_finite (float_of_string_opt target_s) with
            | Some (Ok target) when not (String.equal unit "") ->
                let+ unit = measure_label "unit" unit in
                Goal_measure.quantity ~unit ~direction ~target
            | Some (Ok _ | Error _) | None ->
                Error
                  "Quantity measure must be '<=|>= <number> <unit>' (e.g. '<= 100 ms')"))
    | _ ->
        Error "Measure kind must be 'done_when', 'count', or 'quantity'"

let encode_goal_upsert ?id ~title ?measure ~procedure ?priority ?due_date
    ?expected_workspace () =
  let opt_str key = function
    | Some v when not (String.equal (String.trim v) "") ->
        [ (key, `String (String.trim v)) ]
    | Some _ | None -> []
  in
  let measure_field =
    match measure with
    | Some m -> [ ("measure", Goal_measure.to_yojson m) ]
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
