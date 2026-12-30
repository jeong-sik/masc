open Result.Syntax
open Json_decode_fields
open Wire_common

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

type decision_route = Dashboard_gate | Keeper_review

let decision_path = function
  | Dashboard_gate -> gate_resolve_path
  | Keeper_review -> "/api/v1/keepers/patchbay-review"

type gate_pending = {
  id : string;
  decision_route : decision_route option;
  keeper : string;
  tool_name : string;
  input_json : string;
  waiting_s : float option;
  phase : string;
}

type rule_result =
  | No_rule_requested
  | Rule_confirmed of string
  | Rule_unconfirmed

type audit_result =
  | No_audit_issue
  | Audit_unconfirmed
  | Audit_write_failed
  | Audit_cleanup_failed

type resolution = { rule : rule_result; audit : audit_result }

let rule_result ~approved ~remember_rule ~rule_expires_at body =
  let rule = required_nullable_nonblank_string_field body "rule_id" in
  let expiry = required_nullable_float_field body "rule_expires_at" in
  match rule, expiry with
  | Ok None, Ok None when not remember_rule -> No_rule_requested
  | Ok (Some id), Ok until
    when approved && remember_rule
         && Option.for_all Float.is_finite until
         && Option.equal Float.equal until rule_expires_at ->
      Rule_confirmed id
  | (Ok _ | Error _), (Ok _ | Error _) -> Rule_unconfirmed

(* An idempotent decision may require no new append. Empty receipts are
   legitimate, but a missing list is not evidence that every append succeeded. *)
let audit_result body =
  let check row =
    match required_nonblank_string row "event", required_bool_field row "recorded" with
    | _, Ok false -> Audit_write_failed
    | Ok _, Ok true when has_field row "cleanup_failure" ->
        (match required_object_field row "cleanup_failure" with
         | Error _ -> Audit_unconfirmed
         | Ok failure ->
             (match required_string_field failure "stage", required_nonblank_string failure "detail" with
              | Ok "append_cleanup", Ok _ -> Audit_cleanup_failed
              | (Ok _ | Error _), (Ok _ | Error _) -> Audit_unconfirmed))
    | Ok _, Ok true when not (has_field row "stage" || has_field row "detail") -> No_audit_issue
    | (Ok _ | Error _), (Ok true | Error _) -> Audit_unconfirmed
  in
  let combine a b =
    match a, b with
    | Audit_write_failed, _ | _, Audit_write_failed -> Audit_write_failed
    | Audit_unconfirmed, _ | _, Audit_unconfirmed -> Audit_unconfirmed
    | Audit_cleanup_failed, _ | _, Audit_cleanup_failed -> Audit_cleanup_failed
    | No_audit_issue, No_audit_issue -> No_audit_issue
  in
  match required_list_field body "audit_receipts" with
  | Error _ -> Audit_unconfirmed
  | Ok rows -> List.fold_left (fun result row -> combine result (check row)) No_audit_issue rows

let decision_name ~approved = if approved then "approve" else "reject"

let decode_resolution ~id ~approved ~remember_rule ~rule_expires_at json =
  let* _, body = unwrap_v2_or_raw json in
  let* ok = required_bool_field body "ok" in
  let* received = required_string_field body "id" in
  let* decision = required_string_field body "decision" in
  if ok && not (has_field body "error" || has_field body "error_code")
     && String.equal received id && String.equal decision (decision_name ~approved)
  then
    Ok { rule = rule_result ~approved ~remember_rule ~rule_expires_at body;
         audit = audit_result body }
  else Error "The gate response does not confirm this decision. Check the current request."

let encode_gate_resolution ~id ~approved ~reason =
  `Assoc
    ([
       ("id", `String id);
       ("decision", `String (decision_name ~approved));
     ]
    @ match reason with None -> [] | Some r -> [ ("reason", `String r) ])

(* --- Gate policy, rules, modes, retry and recovery --- *)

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

type gate_judgment =
  | Judged_approve
  | Judged_deny
  | Judged_require_human

type gate_summary =
  | Summary_not_requested
  | Summary_pending
  | Summary_failed of string option
  | Summary_available of { judgment : gate_judgment; text : string option }

type gate_retry_meta = {
  id : string;
  input_hash : string;
  sequence : int;
  exact_attempt : Yojson.Safe.t;
  summary_attempt_disposition : Yojson.Safe.t;
  summary : gate_summary;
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

type gate_decision_kind =
  | Gate_approved
  | Gate_rejected

type gate_resolved_row = {
  id : string;
  event : string;
  keeper : string;
  tool : string;
  decision : string;
  decision_kind : gate_decision_kind;
  decision_reason : string option;
  decision_source : string option;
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

(* A review that holds another tool's call is stored under a name of its own.
   A person looks for the tool. *)
let gql_gate_called_tool ~held_tool ~tool_name =
  Option.value (Option.bind held_tool gql_gate_nonblank_opt) ~default:tool_name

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

let gate_judgment_of_gql = function
  | Dashboard_gate_graphql_t.Adv_approve -> Judged_approve
  | Dashboard_gate_graphql_t.Adv_deny -> Judged_deny
  | Dashboard_gate_graphql_t.Adv_require_human -> Judged_require_human

let gate_summary_of_gql = function
  | Dashboard_gate_graphql_t.DashboardGateSummaryNotRequested _ -> Summary_not_requested
  | Dashboard_gate_graphql_t.DashboardGateSummaryPending _ -> Summary_pending
  | Dashboard_gate_graphql_t.DashboardGateSummaryFailed f ->
      Summary_failed (gql_gate_nonblank_opt f.summary_failed_reason)
  | Dashboard_gate_graphql_t.DashboardGateSummaryAvailable s ->
      Summary_available
        {
          judgment = gate_judgment_of_gql s.summary.judgment;
          text = gql_gate_nonblank_opt s.summary.context_summary;
        }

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
      decision_route = Option.map
          (function
           | Dashboard_gate_graphql_t.Dashboard_gate -> Dashboard_gate
           | Dashboard_gate_graphql_t.Keeper_review -> Keeper_review)
          p.decision_route;
      keeper;
      tool_name = gql_gate_called_tool ~held_tool:p.pending_held_tool ~tool_name;
      input_json = p.input_json;
      waiting_s = Some waiting_sec;
      phase = gate_phase_of_gql p.phase;
    }
  in
  let retry_meta =
    match gql_gate_nonblank_opt p.pending_input_hash with
    | Some input_hash when p.pending_sequence > 0 ->
        Some
          {
            id;
            input_hash;
            sequence = p.pending_sequence;
            exact_attempt = gate_exact_attempt_to_yojson p.exact_attempt;
            summary_attempt_disposition =
              gate_disposition_to_yojson p.summary_attempt_disposition;
            summary = gate_summary_of_gql p.summary_status;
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
    | Dashboard_gate_graphql_t.Decision_approve -> Gate_approved
    | Dashboard_gate_graphql_t.Decision_reject -> Gate_rejected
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
      tool = gql_gate_called_tool ~held_tool:r.resolved_held_tool ~tool_name:tool;
      decision = r.decision;
      decision_kind;
      decision_reason = Option.bind r.decision_reason gql_gate_nonblank_opt;
      decision_source;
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
      ("decision", `String (decision_name ~approved));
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
        Wire_goals.nonblank_opt modes.Keeper_tool_approval_modes_graphql_t.restore_error;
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
