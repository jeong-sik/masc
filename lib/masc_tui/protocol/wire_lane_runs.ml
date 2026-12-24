open Json_decode_fields
open Wire_common
open Result.Syntax

let exact_lane_runs_path ~limit = Lane_runs_graphql_query.get_path ~limit:(max 1 limit)

let exact_lane_run_detail_path ~run_id =
  Lane_run_detail_graphql_query.get_path ~run_id:(String.trim run_id)

type exact_output_status =
  | Exact_running
  | Exact_succeeded
  | Exact_cancelled
  | Exact_failed of { code : string; detail : string }
  | Exact_completion_persistence_failed
  | Exact_completion_durability_unknown

type task_review_status =
  | Task_review_running
  | Task_review_approved
  | Task_review_rejected
  | Task_review_infrastructure_unavailable
  | Task_review_not_reviewed
  | Task_review_commit_failed
  | Task_review_execution_pending
  | Task_review_execution_repair_required
  | Task_review_raised
  | Task_review_cancelled
  | Task_review_superseded

type goal_review_status =
  | Goal_review_running
  | Goal_review_reviewed
  | Goal_review_committed
  | Goal_review_superseded
  | Goal_review_deferred
  | Goal_review_raised
  | Goal_review_cancelled

type lane_run_status =
  | Exact_output of exact_output_status
  | Task_verification of task_review_status
  | Goal_verification of goal_review_status

type exact_lane_run = {
  run_id : string;
  lane : string;
  subject_id : string option;
  status : lane_run_status;
  started_at_unix : float;
}

(* The spelling the server's registries write for each status; it is the
   word an error names when a run kind cannot end that way. *)
let lane_run_wire_status_name : Lane_runs_graphql_t.status -> string = function
  | Running -> "running"
  | Succeeded -> "succeeded"
  | Cancelled -> "cancelled"
  | Failed -> "failed"
  | Completion_persistence_failed -> "completion_persistence_failed"
  | Completion_durability_unknown -> "completion_durability_unknown"
  | Approved -> "approved"
  | Rejected -> "rejected"
  | Infrastructure_unavailable -> "infrastructure_unavailable"
  | Not_reviewed -> "not_reviewed"
  | Commit_failed -> "commit_failed"
  | Execution_pending -> "execution_pending"
  | Execution_repair_required -> "execution_repair_required"
  | Raised -> "raised"
  | Review_cancelled -> "review_cancelled"
  | Superseded_by -> "superseded_by"
  | Reviewed -> "reviewed"
  | Committed -> "committed"
  | Superseded -> "superseded"
  | Deferred -> "deferred"

let exact_output_status_of_wire ~(failure : Lane_runs_graphql_t.failure option)
    (status : Lane_runs_graphql_t.status) =
  match status with
  | Running -> Ok Exact_running
  | Succeeded -> Ok Exact_succeeded
  | Cancelled -> Ok Exact_cancelled
  | Failed -> (
      match failure with
      | Some { code; detail } -> Ok (Exact_failed { code; detail })
      | None -> Error "laneRuns exact_output run is failed but names no failure")
  | Completion_persistence_failed -> Ok Exact_completion_persistence_failed
  | Completion_durability_unknown -> Ok Exact_completion_durability_unknown
  | Approved | Rejected | Infrastructure_unavailable | Not_reviewed
  | Commit_failed | Execution_pending | Execution_repair_required | Raised
  | Review_cancelled | Superseded_by | Reviewed | Committed | Superseded
  | Deferred ->
      Error
        (Printf.sprintf "unknown exact_output run status %S"
           (lane_run_wire_status_name status))

let task_review_status_of_wire (status : Lane_runs_graphql_t.status) =
  match status with
  | Running -> Ok Task_review_running
  | Approved -> Ok Task_review_approved
  | Rejected -> Ok Task_review_rejected
  | Infrastructure_unavailable -> Ok Task_review_infrastructure_unavailable
  | Not_reviewed -> Ok Task_review_not_reviewed
  | Commit_failed -> Ok Task_review_commit_failed
  | Execution_pending -> Ok Task_review_execution_pending
  | Execution_repair_required -> Ok Task_review_execution_repair_required
  | Raised -> Ok Task_review_raised
  | Review_cancelled -> Ok Task_review_cancelled
  | Superseded_by -> Ok Task_review_superseded
  | Succeeded | Cancelled | Failed | Completion_persistence_failed
  | Completion_durability_unknown | Reviewed | Committed | Superseded
  | Deferred ->
      Error
        (Printf.sprintf "unknown task_verification run status %S"
           (lane_run_wire_status_name status))

let goal_review_status_of_wire (status : Lane_runs_graphql_t.status) =
  match status with
  | Running -> Ok Goal_review_running
  | Reviewed -> Ok Goal_review_reviewed
  | Committed -> Ok Goal_review_committed
  | Superseded -> Ok Goal_review_superseded
  | Deferred -> Ok Goal_review_deferred
  | Raised -> Ok Goal_review_raised
  | Review_cancelled -> Ok Goal_review_cancelled
  | Succeeded | Cancelled | Failed | Completion_persistence_failed
  | Completion_durability_unknown | Approved | Rejected
  | Infrastructure_unavailable | Not_reviewed | Commit_failed
  | Execution_pending | Execution_repair_required | Superseded_by ->
      Error
        (Printf.sprintf "unknown goal_verification run status %S"
           (lane_run_wire_status_name status))

let decode_lane_run (run : Lane_runs_graphql_t.run) =
  let* run_id = required_text ~what:"laneRuns runId" run.run_id in
  let* lane = required_text ~what:"laneRuns lane" run.lane in
  let subject_id =
    Option.bind run.subject_id (fun id ->
        if String.equal (String.trim id) "" then None else Some id)
  in
  let* status =
    match run.run_kind with
    | Exact_output ->
        let* s = exact_output_status_of_wire ~failure:run.failure run.status in
        Ok (Exact_output s)
    | Task_verification ->
        let* s = task_review_status_of_wire run.status in
        Ok (Task_verification s)
    | Goal_verification ->
        let* s = goal_review_status_of_wire run.status in
        Ok (Goal_verification s)
  in
  Ok { run_id; lane; subject_id; status; started_at_unix = run.started_at }

let decode_exact_lane_runs json =
  let* normalized = Planning_graphql_normalize.extract_normalized_data json in
  let* (root : Lane_runs_graphql_t.query_root) =
    try
      Ok
        (Lane_runs_graphql_j.read_query_root
           (Yojson.Safe.init_lexer ())
           (Lexing.from_string (Yojson.Safe.to_string normalized)))
    with
    | Atdgen_runtime.Oj_run.Error msg ->
        Error ("lane runs GraphQL decode failed: " ^ msg)
    | Yojson.Json_error msg -> Error ("lane runs GraphQL JSON error: " ^ msg)
  in
  map_result decode_lane_run root.lane_runs

type exact_lane_run_detail = {
  run_id : string;
  run_kind : string;
  lane : string;
  subject_id : string option;
  actor : string option;
  status : string;
  started_at : float option;
  elapsed_s : float option;
  selected_slot : string option;
  skill_evidence_state : string option;
  input_json : Yojson.Safe.t option;
  output_json : Yojson.Safe.t option;
  raw_json : Yojson.Safe.t;
}

type exact_lane_run_detail_read =
  | Lane_run_detail_found of exact_lane_run_detail
  | Lane_run_detail_not_found of { run_id : string }
  | Lane_run_detail_ambiguous of { run_id : string; reason : string }
  | Lane_run_detail_changed of { run_id : string }

let lane_run_detail_status_name :
    Lane_run_detail_graphql_t.lane_run_status -> string = function
  | Running -> "running"
  | Succeeded -> "succeeded"
  | Cancelled -> "cancelled"
  | Failed -> "failed"
  | Completion_persistence_failed -> "completion_persistence_failed"
  | Completion_durability_unknown -> "completion_durability_unknown"
  | Approved -> "approved"
  | Rejected -> "rejected"
  | Infrastructure_unavailable -> "infrastructure_unavailable"
  | Not_reviewed -> "not_reviewed"
  | Commit_failed -> "commit_failed"
  | Execution_pending -> "execution_pending"
  | Execution_repair_required -> "execution_repair_required"
  | Raised -> "raised"
  | Review_cancelled -> "review_cancelled"
  | Superseded_by -> "superseded_by"
  | Reviewed -> "reviewed"
  | Committed -> "committed"
  | Superseded -> "superseded"
  | Deferred -> "deferred"

let parse_lane_run_payload_json ~field raw =
  match Yojson.Safe.from_string raw with
  | `Null -> Ok None
  | v -> Ok (Some v)
  | exception Yojson.Json_error msg ->
      Error (Printf.sprintf "laneRun.%s invalid JSON: %s" field msg)

let lane_payload_changed (p : Lane_run_detail_graphql_t.lane_run_payload_availability) =
  match p.avail_state, p.error with
  | Avail_unavailable, Some { code = Snapshot_changed } -> true
  | (Avail_available | Avail_not_loaded), _
  | Avail_unavailable, (None | Some { code =
      Source_unavailable | Missing_registration | Missing_completion | Invalid_payload }) -> false

let decode_exact_lane_run_detail_read json =
  let* normalized = Planning_graphql_normalize.extract_normalized_data json in
  let* (root : Lane_run_detail_graphql_t.query_root) =
    try
      Ok
        (Lane_run_detail_graphql_j.query_root_of_string
           (Yojson.Safe.to_string normalized))
    with
    | Atdgen_runtime.Oj_run.Error msg ->
        Error ("laneRun GraphQL decode failed: " ^ msg)
    | Yojson.Json_error msg ->
        Error ("laneRun GraphQL JSON error: " ^ msg)
  in
  let nonblank_opt raw =
    let t = String.trim raw in
    if String.equal t "" then None else Some t
  in
  let required_run_id raw =
    match nonblank_opt raw with
    | Some s -> Ok s
    | None -> Error "laneRun.run.runId must not be blank"
  in
  match root.lane_run with
  | Lane_run_detail_graphql_t.LaneRunDetailNotFound { not_found_run_id } ->
      Ok (Lane_run_detail_not_found { run_id = not_found_run_id })
  | Lane_run_detail_graphql_t.LaneRunDetailAmbiguous
      { ambiguous_run_id; ambiguous_reason } ->
      Ok
        (Lane_run_detail_ambiguous
           { run_id = ambiguous_run_id; reason = ambiguous_reason })
  | Lane_run_detail_graphql_t.LaneRunDetailFound found
    when lane_payload_changed found.input_availability
         || Option.fold ~none:false ~some:lane_payload_changed found.output_availability ->
      let* run_id = required_run_id found.run.row_run_id in
      Ok (Lane_run_detail_changed { run_id })
  | Lane_run_detail_graphql_t.LaneRunDetailFound found ->
      let r = found.run in
      let* run_id = required_run_id r.row_run_id in
      let run_kind =
        match r.run_kind with
        | Lane_run_detail_graphql_t.Exact_output -> "exact_output"
        | Lane_run_detail_graphql_t.Task_verification -> "task_verification"
        | Lane_run_detail_graphql_t.Goal_verification -> "goal_verification"
      in
      let lane = Option.value (nonblank_opt r.lane) ~default:"unknown" in
      let subject_id = Option.bind r.subject_id nonblank_opt in
      let actor = nonblank_opt r.actor in
      let status = lane_run_detail_status_name r.status in
      let started_at =
        if Float.is_finite r.started_at then Some r.started_at else None
      in
      let elapsed_s =
        match r.elapsed_seconds with
        | Some f when Float.is_finite f -> Some f
        | Some _ | None -> None
      in
      let selected_slot = Option.bind r.selected_slot nonblank_opt in
      let skill_evidence_state =
        match found.skill_evidence_state with
        | Lane_run_detail_graphql_t.No_keeper_skills -> Some "no_keeper_skills"
      in
      let* input_json =
        match found.input_availability.avail_state with
        | Lane_run_detail_graphql_t.Avail_available ->
            parse_lane_run_payload_json ~field:"inputJson" found.input_json
        | Lane_run_detail_graphql_t.(Avail_not_loaded | Avail_unavailable) ->
            Ok None
      in
      let* output_json =
        match (found.output_availability, found.output_json) with
        | Some { avail_state = Lane_run_detail_graphql_t.Avail_available }, Some raw
        | None, Some raw ->
            parse_lane_run_payload_json ~field:"outputJson" raw
        | Some { avail_state = Lane_run_detail_graphql_t.(Avail_not_loaded | Avail_unavailable) }, _
        | _, None ->
            Ok None
      in
      let raw_json =
        match member "data" json with
        | `Assoc _ as data -> (
            match member "laneRun" data with
            | `Null -> data
            | lane_run_json -> lane_run_json)
        | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
            json
      in
      Ok
        (Lane_run_detail_found
           {
             run_id;
             run_kind;
             lane;
             subject_id;
             actor;
             status;
             started_at;
             elapsed_s;
             selected_slot;
             skill_evidence_state;
             input_json;
             output_json;
             raw_json;
           })

let decode_exact_lane_run_detail json =
  let* read = decode_exact_lane_run_detail_read json in
  match read with
  | Lane_run_detail_found detail -> Ok detail
  | Lane_run_detail_changed { run_id } ->
      Error (Printf.sprintf "lane run %S changed during payload read" run_id)
  | Lane_run_detail_not_found { run_id } ->
      Error (Printf.sprintf "lane run %S not found" run_id)
  | Lane_run_detail_ambiguous { run_id; reason } ->
      Error (Printf.sprintf "lane run %S ambiguous: %s" run_id reason)
