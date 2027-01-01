open Result.Syntax
open Json_decode_fields
open Wire_common

let verification_requests_path ~view ~limit ~offset =
  Verification_requests_graphql_query.get_path
    ~view:
      (match view with
       | `Pending -> Verification_requests_graphql_t.Requests_awaiting
       | `All -> Verification_requests_graphql_t.Requests_all)
    ~limit:(max 1 limit) ~offset:(max 0 offset)

let verification_verdict_path = "/api/v1/verification/verdict"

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

let review_state_name = function
  | Review_unobserved -> "UNOBSERVED"
  | Review_running -> "RUNNING"
  | Review_approved -> "APPROVED"
  | Review_rejected -> "REJECTED"
  | Review_unavailable -> "UNAVAILABLE"
  | Review_not_reviewed -> "NOT_REVIEWED"
  | Review_commit_failed -> "COMMIT_FAILED"
  | Review_execution_pending -> "EXECUTION_PENDING"
  | Review_execution_repair_required -> "EXECUTION_REPAIR_REQUIRED"
  | Review_failed -> "FAILED"
  | Review_cancelled -> "CANCELLED"
  | Review_superseded -> "SUPERSEDED"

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
  required_artifacts : (string list, string) result;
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
  match request.required_artifacts, request.submitted_evidence with
  | Ok _, Submitted _ -> request.evidence_projection_error
  | Error _, (Submitted _ | Submission_gap _) | Ok _, Submission_gap _ -> None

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

let issue ~what = function
  | None -> Ok None
  | Some text -> Result.map Option.some (nonblank_text ~what text)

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
  let* requirements_error = issue ~what:"requiredArtifactsError" r.required_artifacts_error in
  let* submission_error = issue ~what:"submittedEvidenceError" r.submitted_evidence_error in
  let* evidence_projection_error = issue ~what:"evidenceProjectionError" r.evidence_projection_error in
  let required_artifacts =
    match requirements_error with
    | Some reason -> Error reason
    | None -> Ok r.required_artifacts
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
      required_artifacts;
      submitted_evidence = submitted_evidence_of_graphql ~error:submission_error r.submitted_evidence;
      evidence_projection_error;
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
let decode_verification_snapshot ~view ~offset json =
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
  let* failure = issue ~what:"backlogError" page.backlog_error in
  let* recovery = issue ~what:"backlogRecovery" page.backlog_recovery in
  let* backlog_issue =
    match view, page.awaiting_unresolved_total, failure, recovery with
    | `All, None, None, None | `Pending, Some _, None, None -> Ok None
    | `Pending, Some _, Some reason, None -> Ok (Some (Backlog_unreadable reason))
    | `Pending, Some _, None, Some reason -> Ok (Some (Backlog_recovered reason))
    | `Pending, Some _, Some _, Some _ ->
        Error "verification backlog cannot be both unavailable and recovered"
    | `Pending, None, _, _ | `All, Some _, _, _
    | `All, None, Some _, _ | `All, None, None, Some _ ->
        Error "verification response does not match the requested view"
  in
  let* requests =
    decode_list "requests" decode_verification_request page.requests
  in
  let count = List.length requests in
  let* () =
    if page.total < 0 then Error "negative verification request total"
    else
      let remaining = max 0 (page.total - max 0 offset) in
      if count > remaining || page.truncated <> (count < remaining) then
        Error "verification page disagrees with its total and offset"
      else Ok ()
  in
  let* () =
    let ids = List.map (fun (r : verification_request) -> r.request_id) requests in
    if List.length (List.sort_uniq String.compare ids) = count then Ok ()
    else Error "verification page contains duplicate request ids"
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

let verdict_name = function
  | Verdict_approve -> "approve"
  | Verdict_reject _ -> "reject"

let decode_verification_verdict ~(expected_workspace : expected_workspace)
    ~task_id ~verification_id ~verdict json =
  let* () = validate_response_json json in
  let* workspace = required_member json "workspace" in
  let* base = required_string_field workspace "base_path" in
  let* root = required_string_field workspace "masc_root" in
  let* ok = required_bool_field json "ok" in
  let* noop = required_bool_field json "noop" in
  let* task = required_string_field json "task_id" in
  let* submission = required_string_field json "verification_id" in
  let* decision = required_string_field json "verdict" in
  if ok && not (noop || has_field json "error" || has_field json "error_code")
     && String.equal base expected_workspace.base_path
     && String.equal root expected_workspace.masc_root
     && String.equal task task_id
     && String.equal submission verification_id
     && String.equal decision (verdict_name verdict)
  then Ok ()
  else Error "Verdict not confirmed for this submission. Check the Task before retrying."

let encode_verification_verdict ~expected_workspace ~task_id ~verification_id ~verdict ~notes =
  let verdict_fields =
    ("verdict", `String (verdict_name verdict)) ::
    (match verdict with
     | Verdict_approve -> []
     | Verdict_reject { reason } -> [ "reason", `String reason ])
  in
  let notes_field =
    match notes with None -> [] | Some n -> [ ("notes", `String n) ]
  in
  `Assoc
    ([
       ("expected_workspace", encode_expected_workspace expected_workspace);
       ("task_id", `String task_id);
       ("verification_id", `String verification_id);
     ]
    @ verdict_fields @ notes_field)

(* --- Harness health and verification evidence --- *)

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
  decision : harness_verdict_decision;
  reason : string;
  evaluator_runtime : string;
  notes_hash : string;
  review_request_id : string option;
}

type harness_calibration = {
  total_verdicts : int;
  approve_count : int;
  reject_count : int;
  labeled_count : int;
  false_positive_count : int;
  false_negative_count : int;
  agreement_rate : float option;
  distinct_runtime_count : int;
  verdicts_with_generator_runtime : int;
  distinct_runtime_rate : float option;
  unreadable_record_count : int;
}

type harness_health = {
  generated_at : float;
  scope_note : string;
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

let harness_verdict_decision_to_string = function
  | Harness_approve -> "approve"
  | Harness_reject -> "reject"

type harness_correction = Correction_recorded | Correction_follow_up_unconfirmed

let decode_harness_correction ~notes_hash ~verdict json =
  let* () = require_write_ok json in
  let* () = require_string_value json "state" "recorded" in
  let* () = require_string_value json "notes_hash" notes_hash in
  let* () = require_string_value json "verdict" (harness_verdict_decision_to_string verdict) in
  let* shared = required_bool_field json "shares_submitted_note" in
  let* follow_up = required_string_field json "follow_up" in
  if shared || not (is_valid_notes_hash notes_hash) then Error "Unexpected correction target or sharing choice"
  else match follow_up with
    | "completed" -> Ok Correction_recorded
    | "unconfirmed" -> Ok Correction_follow_up_unconfirmed
    | _ -> Error "Unknown correction follow-up status"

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
    let* review_request_id =
      match row.verification_id with
      | None -> Ok None
      | Some id ->
          Result.map Option.some (nonblank_text ~what:"verificationId" id)
    in
    let decision =
      match row.decision with
      | Harness_health_graphql_t.APPROVE -> Harness_approve
      | Harness_health_graphql_t.REJECT -> Harness_reject
    in
    Ok
      {
        timestamp;
        task_id;
        task_title = row.task_title;
        agent_name = row.agent_name;
        decision;
        reason = row.reason;
        evaluator_runtime = row.evaluator_runtime;
        notes_hash = String.trim row.notes_hash;
        review_request_id;
      }

type latest_label =
  | Submission_outside_window
  | No_readable_label
  | Operator_label of {
      decision : harness_verdict_decision;
      shares_note : bool;
      at : float;
    }

type correction_history = { latest : latest_label; unreadable : int }

let harness_correction_path = Harness_corrections_graphql_query.get_path

let decode_latest_harness_judgment ~notes_hash json =
  let module G = Harness_corrections_graphql_t in
  let* data = Planning_graphql_normalize.extract_normalized_data json in
  let* (root : G.query_root) =
    try Ok (Harness_corrections_graphql_j.query_root_of_string (Yojson.Safe.to_string data)) with
    | Atdgen_runtime.Oj_run.Error _ | Yojson.Json_error _ -> Error "Invalid operator judgment history"
  in
  let { G.recent; unreadable_record_count = unreadable } = root.harness_corrections in
  let matches (row : G.correction) = String.equal row.verdict.notes_hash notes_hash in
  if unreadable < 0 || not (is_valid_notes_hash notes_hash)
     || List.exists (fun (row : G.correction) -> not (is_valid_notes_hash row.verdict.notes_hash)) recent
  then Error "Invalid operator history count or submission"
  else
    let* latest =
      match List.filter matches recent with
      | [] -> Ok Submission_outside_window
      | row :: rest ->
          let label = row.latest_readable_label in
          if List.exists (fun (other : G.correction) -> other.latest_readable_label <> label) rest
          then Error "Conflicting operator labels for one submission"
          else match label with
          | None -> Ok No_readable_label
          | Some current ->
              let* at = require_finite_float "timestamp" current.timestamp in
              let decision = match current.decision with
                | G.APPROVE -> Harness_approve
                | G.REJECT -> Harness_reject
              in
              Ok (Operator_label { decision; shares_note = current.shares_submitted_note; at })
    in
    Ok { latest; unreadable }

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
  let* last_signal_at =
    require_optional_finite_float "overview.lastSignalAt"
      snap.overview.last_signal_at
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
          distinct_runtime_count = cal.distinct_runtime_count;
          verdicts_with_generator_runtime = cal.verdicts_with_generator_runtime;
          distinct_runtime_rate;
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

let evidence_nonblank_text ~what raw =
  match Wire_common.nonblank_text raw with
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
      nonblank_opt_str u.detail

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
        { reference; bytes; sha256; format; body = nonblank_opt_str body }
  | VerificationEvidenceCheck ({ reference; run; _ } as check) ->
      Verif_ev_check { reference; run; files = submitted_files_line check }
  | VerificationEvidenceCollaboration { reference; content; sha256 } ->
      Verif_ev_collab { reference; content; sha256 }
  | VerificationEvidenceUnreadable u ->
      Verif_ev_unreadable
        { reference = Wire_common.nonblank_text u.reference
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
        (false, Wire_common.nonblank_text reason, [])
  in
  Ok
    { task_id
    ; verification_id
    ; producer = nonblank_opt_str evidence.producer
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
